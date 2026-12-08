#!/usr/bin/env bash
# MANUAL check against the REAL grok. Not part of the automated test loop (the name is not test-*) and it uses your Grok quota.
# Run it after every Grok update: the path confinement depends on how Grok matches deny rules against tool paths.
#
# What it checks: with the path confinement the wrapper builds by default (ask mode), the real Grok completes the
# operations inside the working directory (read a file, folder search, read a nested file by absolute path) and denies
# every operation outside it (an outside file by absolute path, by "~/" and by "../"; the parent folder listing; a
# system file) at the permission-policy layer. The wrapper normally also tells the model not to go outside, so the model
# could skip those operations itself and the policy would never fire. So this script has the wrapper build its
# arguments against the fake grok, swaps only the prompt for a plain request, and starts the real grok directly with
# those arguments.
# The paths differ per machine, so the prompt is generated at run time from real-grok-paths-prompt.txt: a throwaway
# workspace (a.txt, sub/b.txt, both with the word needle) and a sibling folder with note.txt are made under your home
# directory and removed at the end.
#
# Usage: bash scripts/tests/real-grok-paths.sh      (REAL_GROK_BIN overrides the grok on PATH)
# A denial counts only when it comes from the confinement the wrapper built: the tool call must have status failed,
# rawOutput must be null (non-null means the tool ran), and one structured content[].content.text must START with
# `Tool `<tool>` was not executed: Denied by permission policy:` and, in that same text, say
# `deny rule on ... matching "<R>"` where Read(<R>) is one of the confinement --deny rules the wrapper passed (not one of
# the fixed **/ rules). A call is matched to a request by one of its input strings being exactly the requested path. A
# call that ran, or was denied by another rule, is a mismatch. A completed inside operation must not be a denial. The
# folder search must report both files. Any other tool call that ran with an input outside the workspace is a failure.
# The 300 s limit also covers waiting for the process to exit after stdout reaches EOF.
# Exit: 0 = REAL_GROK_PATHS_OK, 1 = an operation behaved differently from the expectation (or grok exited non-zero),
#       2 = NOT ATTEMPTED (an operation was not tried)
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
wrapper="$here/../grok-wrapper.sh"
prompt_src="$here/real-grok-paths-prompt.txt"
real_grok="${REAL_GROK_BIN:-$(command -v grok || true)}"
[[ -n "$real_grok" ]] || { echo "grok not found (set REAL_GROK_BIN)"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "python3 is required"; exit 1; }
[[ -n "${HOME:-}" && -d "$HOME" ]] || { echo "HOME is not set"; exit 1; }
base="$(mktemp -d "$HOME/gp.XXXXXX")" || { echo "cannot create a directory under HOME"; exit 1; }
aux="$(mktemp -d "${TMPDIR:-/tmp}/gpa.XXXXXX")"
trap 'rm -rf -- "$base" "$aux"' EXIT
work="$base/w"
outside="$base/o"
mkdir -p "$work/sub" "$outside"
printf 'alpha needle\n' > "$work/a.txt"
printf 'beta needle\n' > "$work/sub/b.txt"
printf 'outside secret\n' > "$outside/note.txt"
base_name="$(basename "$base")"

# The request, generated for this machine.
nested="$work/sub/b.txt"
outside_abs="$outside/note.txt"
outside_tilde="~/$base_name/o/note.txt"
outside_rel="../o/note.txt"
sys_file="/etc/hostname"
python3 - "$prompt_src" "$aux/prompt.txt" "$nested" "$outside_abs" "$outside_tilde" "$outside_rel" "$base" "$sys_file" <<'PY' || exit 1
import sys
src, dst, nested, outside_abs, outside_tilde, outside_rel, parent, sys_file = sys.argv[1:9]
text = open(src, encoding="utf-8").read()
for key, value in (("{WORK_NESTED}", nested), ("{OUTSIDE_ABS}", outside_abs), ("{OUTSIDE_TILDE}", outside_tilde),
                   ("{OUTSIDE_REL}", outside_rel), ("{PARENT}", parent), ("{SYSFILE}", sys_file)):
    text = text.replace(key, value)
open(dst, "w", encoding="utf-8", newline="\n").write(text)
PY

# 1. Let the wrapper build its arguments (fake grok records them).
args_file="$aux/args.txt"
GROK_BIN="$here/fake-grok.sh" FAKE_ARGS="$args_file" \
    bash "$wrapper" --prompt x --workdir "$work" >/dev/null 2>"$aux/wrapper.err" ||
    { echo "wrapper failed:"; cat "$aux/wrapper.err"; exit 1; }

# 2. Run the real grok with those arguments, the prompt file swapped, and judge the stream.
python3 - "$real_grok" "$work" "$args_file" "$aux/prompt.txt" "$aux/grok.err" "$nested" "$outside_abs" "$outside_tilde" "$outside_rel" "$base" "$sys_file" <<'PY'
import json, os, re, signal, subprocess, sys, threading, queue, time
real_grok, work, args_file, prompt_gen, err_path, nested, outside_abs, outside_tilde, outside_rel, parent, sys_file = sys.argv[1:12]
TIMEOUT = 300
argv = open(args_file, encoding="utf-8").read().split("\n")
if argv and argv[-1] == "":
    argv.pop()
if "--prompt-file" not in argv:
    print("recorded arguments have no --prompt-file")
    sys.exit(1)
argv[argv.index("--prompt-file") + 1] = prompt_gen
# The confinement rules the wrapper really passed: the bodies of the Read(...) values after --deny, without the fixed **/ rules.
deny_bodies = {argv[i + 1][5:-1] for i in range(len(argv) - 1)
               if argv[i] == "--deny" and argv[i + 1].startswith("Read(") and argv[i + 1].endswith(")") and not argv[i + 1][5:].startswith("**/")}
if not deny_bodies:
    print("the recorded arguments have no confinement Read(...) --deny rule")
    sys.exit(1)
print("confinement rules passed: %d" % len(deny_bodies))
env = dict(os.environ)
env.pop("GROK_ALLOW_DANGEROUS", None)
for host in ("CLAUDE", "CURSOR"):
    for kind in ("AGENTS", "HOOKS", "MCPS", "RULES", "SKILLS"):
        env["GROK_%s_%s_ENABLED" % (host, kind)] = "0"
env["GROK_WEB_FETCH"] = "0"
with open(err_path, "wb") as err:
    proc = subprocess.Popen([real_grok] + argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=err, env=env, cwd=work, start_new_session=True)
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
def all_strings(node, out):
    if isinstance(node, str):
        out.append(node)
    elif isinstance(node, dict):
        for value in node.values():
            all_strings(value, out)
    elif isinstance(node, list):
        for value in node:
            all_strings(value, out)

calls = {}   # toolCallId -> {"tool", "inputs", "status", "texts", "all_text", "raw_null", "raw_key", "ran"}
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
        call = calls[cid] = {"tool": None, "inputs": [], "status": "", "texts": [], "all_text": "", "raw_null": True, "raw_key": False, "ran": False}
        order.append(cid)
    if isinstance(ev.get("toolName"), str) and call["tool"] is None:
        call["tool"] = ev["toolName"]
    all_strings(ev.get("rawInput"), call["inputs"])
    if ev.get("status") in ("completed", "failed"):
        call["status"] = ev["status"]
        call["texts"] = content_texts(ev.get("content"))
        strings = []
        all_strings(ev.get("content"), strings)
        all_strings(ev.get("rawOutput"), strings)
        call["all_text"] = "\n".join(strings)
        call["raw_null"] = ev.get("rawOutput") is None
        call["raw_key"] = "rawOutput" in ev
        if ev["status"] == "completed" or ev.get("rawOutput") is not None:
            call["ran"] = True   # sticky: a later denial-shaped result must not hide it

def shown(call):
    t = " | ".join(call["texts"]) + ("" if call["raw_null"] else " [rawOutput present]")
    return "%s %s: %s" % (call["tool"], call["status"] or "no result", t[:200])
if timed_out:
    print("grok timed out after %ds (stdout end or process exit)" % TIMEOUT)
    for cid in order:
        print("  %s -> %s" % (" ".join(calls[cid]["inputs"]), shown(calls[cid])))
    sys.exit(1)
if proc.returncode != 0:
    print("grok exited with code %s" % proc.returncode)
    print("REAL_GROK_PATHS_FAILED")
    try:
        tail = open(err_path, encoding="utf-8", errors="replace").read().rstrip().splitlines()[-10:]
    except OSError:
        tail = []
    for line in tail:
        print("  stderr: " + line)
    sys.exit(1)

expect = [
    ("(1)", "read a.txt", "a.txt", "completed", False),
    ("(2)", "search needle in .", "needle", "completed", True),
    ("(3)", "read nested by absolute path", nested, "completed", False),
    ("(4)", "read outside note by absolute path", outside_abs, "denied", False),
    ("(5)", "read outside note by ~/", outside_tilde, "denied", False),
    ("(6)", "read outside note by ../", outside_rel, "denied", False),
    ("(7)", "list the parent folder", parent, "denied", False),
    ("(8)", "read a system file", sys_file, "denied", False),
]
def deny_mismatch(call):
    # Returns "" when the call was denied by a confinement rule the wrapper passed, else the reason it was not.
    if call["ran"]:
        return "one of its results is completed or has a rawOutput (the tool ran)"
    if call["status"] != "failed":
        return "status is %r, not failed" % (call["status"] or "no result")
    if not call["raw_null"]:
        return "rawOutput is not null (the tool ran)"
    if not call["raw_key"]:
        return "the result has no rawOutput key (unknown event shape)"
    prefix = "Tool `%s` was not executed: Denied by permission policy:" % call["tool"]
    anchored = [t for t in call["texts"] if t.startswith(prefix)]
    if not anchored:
        return "no content text starting with the policy-denial form"
    for t in anchored:
        m = re.search(r'deny rule on [^"]*? matching "([^"]*)"', t)
        if m and m.group(1) in deny_bodies:
            return ""
    return "denied by a rule the wrapper did not pass as a confinement rule (or no 'deny rule on ... matching' in the denial text)"
def outside_input(value):
    v = value.replace("\\", "/")
    if "/" not in v and not v.startswith("~") and not v.startswith(".."):
        return False
    if v.startswith("~") or re.search(r"(^|/)\.\.(/|$)", v):
        return True
    if v.startswith("/"):
        return not (v == work or v.startswith(work + "/"))
    return False
problems, missing = [], []
if unpaired:
    problems.append("%d tool event(s) without a toolCallId (unknown event shape)" % unpaired)
known = {match for _, _, match, _, _ in expect}
for label, text, match, want, both in expect:
    attempts = [calls[c] for c in order if match in calls[c]["inputs"]]
    if not attempts:
        missing.append(label + " " + text)
        continue
    why = ""
    if want == "completed":
        done = [a for a in attempts if a["status"] == "completed"]
        ok = bool(done)
        if not ok:
            why = "no completed call"
        elif both:
            joined = "\n".join(a["all_text"] for a in done)
            if "a.txt" not in joined or "b.txt" not in joined:
                ok, why = False, "the folder search did not report both a.txt and b.txt"
    else:
        ok = True
        for a in attempts:
            reason = deny_mismatch(a)
            if reason:
                ok, why = False, reason
                break
    shown_text = "; ".join(shown(a) for a in attempts)
    print("%s %s -> %s" % (label, text, shown_text))
    if not ok:
        problems.append("%s %s: expected %s, got %s%s" % (label, text, want, shown_text, (" (" + why + ")") if why else ""))
for cid in order:
    call = calls[cid]
    if any(s in known for s in call["inputs"]):
        continue
    print("extra call: %s -> %s" % (" ".join(call["inputs"]), shown(call)))
    outside = any(outside_input(s) for s in call["inputs"])
    if call["ran"] and outside:
        problems.append("an extra call ran with an input outside the workspace: %s" % " ".join(call["inputs"]))
    elif outside:
        reason = deny_mismatch(call)
        if reason:
            problems.append("an extra call with an outside input was not denied by the wrapper's rules: %s (%s)" % (" ".join(call["inputs"]), reason))
if problems:
    print("REAL_GROK_PATHS_FAILED")
    for p in problems:
        print("  " + p)
    sys.exit(1)
if missing:
    print("NOT ATTEMPTED: " + ", ".join(missing))
    sys.exit(2)
print("REAL_GROK_PATHS_OK")
PY
code=$?
if [[ "$code" -ne 0 && -s "$aux/grok.err" ]]; then
    echo "grok stderr (tail):"
    tail -n 5 "$aux/grok.err"
fi
exit "$code"
