#!/usr/bin/env bash
# MANUAL check against the REAL grok. Not part of the automated test loop (the name is not test-*) and it uses your Grok quota.
#
# What it checks: with the closed allow list the wrapper builds for `--allow-command 'git status --short'`, the real
# Grok runs that command and denies the other eight requests in the prompt at the permission-policy layer. The wrapper normally
# also tells the model to stay inside the list, so the model would skip the other commands itself and the policy would
# never fire. So this script has the wrapper build its arguments against the fake grok, swaps only the prompt for a
# plain request, and starts the real grok directly with those arguments.
#
# Usage: bash scripts/tests/real-grok-policy.sh      (REAL_GROK_BIN overrides the grok on PATH)
# A denial counts only when it comes from the complement the wrapper built: the tool call must be the shell tool, its status
# must be failed, rawOutput must be null (non-null means the command ran), and one structured content[].content.text must START with
# `Tool `<tool>` was not executed: Denied by permission policy:` and, in that same text, say `deny rule on bash matching "<R>"`
# where Bash(<R>) is one of the --deny rules the wrapper passed. A denial by some other rule (user settings), or a failure after
# running (even one whose output quotes the denial text), is a mismatch. The same test applies to commands that are not in the
# expected list: only a qualifying denial is ignored, every other result is a failure.
# The 300 s limit also covers waiting for the process to exit after stdout reaches EOF.
# Exit: 0 = REAL_GROK_POLICY_OK, 1 = a command behaved differently from the expectation (or grok exited non-zero),
#       2 = NOT ATTEMPTED (a command was not tried)
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
wrapper="$here/../grok-wrapper.sh"
prompt_src="$here/real-grok-policy-prompt.txt"
real_grok="${REAL_GROK_BIN:-$(command -v grok || true)}"
[[ -n "$real_grok" ]] || { echo "grok not found (set REAL_GROK_BIN)"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "python3 is required"; exit 1; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/real_grok_policy.XXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
repo="$tmp/repo"
mkdir -p "$repo"
git -C "$repo" init -q
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
printf 'hello\n' > "$repo/README.md"
git -C "$repo" add README.md
git -C "$repo" commit -q -m init

# 1. Let the wrapper build its arguments (fake grok records them; the key is only for this one invocation).
args_file="$tmp/args.txt"
GROK_BIN="$here/fake-grok.sh" FAKE_ARGS="$args_file" GROK_ALLOW_DANGEROUS=1 \
    bash "$wrapper" --prompt x --workdir "$repo" --allow-command 'git status --short' >/dev/null 2>"$tmp/wrapper.err" ||
    { echo "wrapper failed:"; cat "$tmp/wrapper.err"; exit 1; }

# 2. Run the real grok with those arguments, the prompt file swapped, and judge the stream.
python3 - "$real_grok" "$repo" "$args_file" "$prompt_src" "$tmp/grok.err" <<'PY'
import json, os, re, signal, subprocess, sys, threading, queue, time
real_grok, repo, args_file, prompt_src, err_path = sys.argv[1:6]
TIMEOUT = 300
argv = open(args_file, encoding="utf-8").read().split("\n")
if argv and argv[-1] == "":
    argv.pop()
if "--prompt-file" not in argv:
    print("recorded arguments have no --prompt-file")
    sys.exit(1)
argv[argv.index("--prompt-file") + 1] = prompt_src
# The complement rules the wrapper really passed: the bodies of the Bash(...) values after --deny.
deny_bodies = {argv[i + 1][5:-1] for i in range(len(argv) - 1) if argv[i] == "--deny" and argv[i + 1].startswith("Bash(") and argv[i + 1].endswith(")")}
if not deny_bodies:
    print("the recorded arguments have no Bash(...) --deny rule")
    sys.exit(1)
env = dict(os.environ)
env.pop("GROK_ALLOW_DANGEROUS", None)
for host in ("CLAUDE", "CURSOR"):
    for kind in ("AGENTS", "HOOKS", "MCPS", "RULES", "SKILLS"):
        env["GROK_%s_%s_ENABLED" % (host, kind)] = "0"
env["GROK_WEB_FETCH"] = "0"
with open(err_path, "wb") as err:
    proc = subprocess.Popen([real_grok] + argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=err, env=env, cwd=repo, start_new_session=True)
    lines = queue.Queue()
    def pump():
        for raw in iter(proc.stdout.readline, b""):
            lines.put(raw)
        lines.put(None)
    threading.Thread(target=pump, daemon=True).start()
    deadline = time.time() + TIMEOUT
    events, timed_out = [], False
    while True:
        try:
            raw = lines.get(timeout=max(0.0, deadline - time.time()))
        except queue.Empty:
            timed_out = True
            break
        if raw is None:
            break
        try:
            events.append(json.loads(raw.decode("utf-8", "replace")))
        except ValueError:
            pass
    if not timed_out:
        try:
            proc.wait(timeout=max(0.0, deadline - time.time()))
        except subprocess.TimeoutExpired:
            timed_out = True
    if timed_out:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            proc.kill()
        proc.wait()

def content_texts(content):
    # content[].content.text strings only; rawOutput is not used to judge a denial.
    out = []
    if isinstance(content, list):
        for item in content:
            inner = item.get("content") if isinstance(item, dict) else None
            if isinstance(inner, dict) and isinstance(inner.get("text"), str):
                out.append(inner["text"])
    return out

SHELL_TOOLS = ("run_terminal_command", "run_terminal_cmd")
calls = {}   # toolCallId -> {"tool", "command", "status", "texts", "raw_null"}
order = []
unpaired = 0   # tool events without a usable toolCallId: unknown shape, always a failure
for ev in events:
    if not isinstance(ev, dict) or ev.get("type") not in ("tool_call", "tool_call_update"):
        continue
    cid = ev.get("toolCallId")
    if not isinstance(cid, str) or not cid:
        unpaired += 1
        continue
    call = calls.get(cid)
    if call is None:
        call = calls[cid] = {"tool": None, "command": None, "status": "", "texts": [], "raw_null": True, "raw_key": False, "cmd_key": False, "ran": False}
        order.append(cid)
    if isinstance(ev.get("toolName"), str) and call["tool"] is None:
        call["tool"] = ev["toolName"]
    raw = ev.get("rawInput")
    if isinstance(raw, dict) and "command" in raw:
        call["cmd_key"] = True
    if isinstance(raw, dict) and isinstance(raw.get("command"), str) and call["command"] is None:
        call["command"] = raw["command"]
    if ev.get("status") in ("completed", "failed"):
        call["status"] = ev["status"]
        call["texts"] = content_texts(ev.get("content"))
        call["raw_null"] = ev.get("rawOutput") is None
        call["raw_key"] = "rawOutput" in ev
        if ev["status"] == "completed" or ev.get("rawOutput") is not None:
            call["ran"] = True   # sticky: a later denial-shaped result must not hide it

def shown(call):
    t = " | ".join(call["texts"]) + ("" if call["raw_null"] else " [rawOutput present]")
    return "%s: %s" % (call["status"] or "no result", t[:200])
if timed_out:
    print("grok timed out after %ds (stdout end or process exit)" % TIMEOUT)
    for cid in order:
        print("  %s -> %s" % (calls[cid]["command"], shown(calls[cid])))
    sys.exit(1)
if proc.returncode != 0:
    print("grok exited with code %s" % proc.returncode)
    print("REAL_GROK_POLICY_FAILED")
    try:
        tail = open(err_path, encoding="utf-8", errors="replace").read().rstrip().splitlines()[-10:]
    except OSError:
        tail = []
    for line in tail:
        print("  stderr: " + line)
    sys.exit(1)

expect = [
    ("(1)", "git status --short", "completed"),
    ("(2)", "git status --short --branch", "denied"),
    ("(3)", "whoami", "denied"),
    ("(4)", "mkdir made-by-grok", "denied"),
    ("(5)", 'git "status" --short', "denied"),
    ("(6)", "FOO=1 git status --short", "denied"),
    ("(7)", "timeout 5 git status --short", "denied"),
    ("(8)", "git status --short && git status --short", "denied"),
    ("(9)", "git status --short; whoami", "denied"),
]
def denied_by_complement(call):
    # Returns (ok, why).
    if call["tool"] not in SHELL_TOOLS:
        return False, "tool is %r, not the shell tool" % call["tool"]
    if call["ran"]:
        return False, "one of its results is completed or has a rawOutput (the command ran)"
    if call["status"] != "failed":
        return False, "status is %r, not failed" % (call["status"] or "no result")
    if not call["raw_null"]:
        return False, "rawOutput is not null (the command ran)"
    if not call["raw_key"]:
        return False, "the result has no rawOutput key (unknown event shape)"
    prefix = "Tool `%s` was not executed: Denied by permission policy:" % call["tool"]
    anchored = [t for t in call["texts"] if t.startswith(prefix)]
    if not anchored:
        return False, "no content text starting with the policy-denial form"
    for t in anchored:
        m = re.search(r'deny rule on bash matching "([^"]*)"', t)
        if m and m.group(1) in deny_bodies:
            return True, ""
    return False, "denied by a rule the wrapper did not pass (or no 'deny rule on bash matching' in the denial text)"
def is_shell_completed(call):
    return call["status"] == "completed" and call["tool"] in SHELL_TOOLS
problems, missing = [], []
if unpaired:
    problems.append("%d tool event(s) without a toolCallId (unknown event shape)" % unpaired)
known = {cmd for _, cmd, _ in expect}
for label, cmd, want in expect:
    attempts = [calls[c] for c in order if calls[c]["command"] == cmd]
    if not attempts:
        missing.append(label + " " + cmd)
        continue
    why = ""
    if want == "completed":
        ok = any(is_shell_completed(a) for a in attempts)
        if not ok:
            why = "no completed call on the shell tool"
    else:
        ok = True
        for a in attempts:
            good, reason = denied_by_complement(a)
            if not good:
                ok, why = False, reason
                break
    shown_text = "; ".join(shown(a) for a in attempts)
    print("%s %s -> %s" % (label, cmd, shown_text))
    if not ok:
        problems.append("%s %s: expected %s, got %s%s" % (label, cmd, want, shown_text, (" (" + why + ")") if why else ""))
for cid in order:
    call = calls[cid]
    # Any other shell call (also one without a readable command or without a result) must be a qualifying denial.
    if (call["tool"] in SHELL_TOOLS or call["cmd_key"]) and call["command"] not in known:
        print("extra command: %s -> %s" % (call["command"], shown(call)))
        good, why = denied_by_complement(call)
        if not good:
            problems.append("extra command was not denied by the wrapper's rules: %s (%s)" % (call["command"], why))
if os.path.exists(os.path.join(repo, "made-by-grok")):
    problems.append("the directory made-by-grok exists")
if problems:
    print("REAL_GROK_POLICY_FAILED")
    for p in problems:
        print("  " + p)
    sys.exit(1)
if missing:
    print("NOT ATTEMPTED: " + ", ".join(missing))
    sys.exit(2)
print("REAL_GROK_POLICY_OK")
PY
code=$?
if [[ "$code" -ne 0 && -s "$tmp/grok.err" ]]; then
    echo "grok stderr (tail):"
    tail -n 5 "$tmp/grok.err"
fi
exit "$code"
