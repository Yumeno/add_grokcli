#!/usr/bin/env bash
# Bash port of grok-implement.ps1. Requires python3, git, grok-wrapper.sh and grok-verify.sh.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# The shell opt-in key is taken out of this process's environment at once. It is handed only to the process that
# starts the wrapper (the pre-check and the real run); git and grok-verify never see it.
danger_key_set=0
danger_key=""
if [[ -n "${GROK_ALLOW_DANGEROUS+x}" ]]; then danger_key_set=1; danger_key="$GROK_ALLOW_DANGEROUS"; fi
unset GROK_ALLOW_DANGEROUS
spec_file=""
repo=""
attachments=()
attachment_list=""
model=""
timeout="600"
session=""
close_session=0
adopt=0
allow_media=0
allow_mcp=0
allow_web=0
allow_outside_paths=0
allow_command=""
allow_command_set=0
allow_command_file=""
allow_command_file_set=0
dangerous=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --spec-file) spec_file="${2:-}"; shift 2 ;;
        --repo) repo="${2:-}"; shift 2 ;;
        --attachment) attachments+=("${2:-}"); shift 2 ;;
        --attachment-list) attachment_list="${2:-}"; shift 2 ;;
        --model) model="${2:-}"; shift 2 ;;
        --timeout) timeout="${2:-}"; shift 2 ;;
        --session) session="${2:-}"; shift 2 ;;
        --close-session) close_session=1; shift ;;
        --adopt-changes) adopt=1; shift ;;
        --allow-media) allow_media=1; shift ;;
        --allow-mcp) allow_mcp=1; shift ;;
        --allow-web)
            [[ "$allow_web" -eq 0 ]] || { printf '[GROK_IMPLEMENT_ERROR] --allow-web can be given only once.\n'; exit 1; }
            allow_web=1; shift ;;
        --allow-outside-paths)
            [[ "$allow_outside_paths" -eq 0 ]] || { printf '[GROK_IMPLEMENT_ERROR] --allow-outside-paths can be given only once.\n'; exit 1; }
            allow_outside_paths=1; shift ;;
        --allow-command)
            [[ "$allow_command_set" -eq 0 ]] || { printf '[GROK_IMPLEMENT_ERROR] --allow-command can be given only once.\n'; exit 1; }
            allow_command="${2:-}"; allow_command_set=1; shift 2 ;;
        --allow-command-file)
            [[ "$allow_command_file_set" -eq 0 ]] || { printf '[GROK_IMPLEMENT_ERROR] --allow-command-file can be given only once.\n'; exit 1; }
            allow_command_file="${2:-}"; allow_command_file_set=1; shift 2 ;;
        --dangerously-skip-permissions)
            [[ "$dangerous" -eq 0 ]] || { printf '[GROK_IMPLEMENT_ERROR] --dangerously-skip-permissions can be given only once.\n'; exit 1; }
            dangerous=1; shift ;;
        *) printf '[GROK_IMPLEMENT_ERROR] Unknown argument: %s\n' "$1"; exit 1 ;;
    esac
done
fail() { printf '[GROK_IMPLEMENT_ERROR] %s\n' "$1"; printf 'Error: %s\n' "$1" >&2; exit "${2:-1}"; }
[[ "$close_session" -eq 1 && -z "$session" ]] && fail "--close-session requires --session."
[[ "$close_session" -eq 1 && -n "$spec_file" ]] && fail "--close-session cannot be combined with --spec-file."
[[ "$adopt" -eq 1 && ( -z "$session" || "$close_session" -eq 1 ) ]] && fail "--adopt-changes is only valid when continuing a session."
[[ "$close_session" -eq 0 && -z "$spec_file" ]] && fail "--spec-file is required unless --close-session is given."
[[ -n "$spec_file" && ! -f "$spec_file" ]] && fail "Spec file not found: $spec_file"
[[ -n "$repo" && -d "$repo" ]] || fail "Repository not found: $repo"
[[ "$timeout" =~ ^[1-9][0-9]*$ ]] || fail "Timeout must be greater than zero."
# Environment variables that change which configuration or repository Git reads. The git guard follows the files
# under .git and the include chain from there, so it cannot follow the effective configuration through these.
git_env_names=""
for _name in $(compgen -e); do
    case "$_name" in
        GIT_DIR|GIT_COMMON_DIR|GIT_WORK_TREE|GIT_CONFIG|GIT_CONFIG_GLOBAL|GIT_CONFIG_SYSTEM|GIT_CONFIG_COUNT|GIT_CONFIG_PARAMETERS|GIT_CONFIG_KEY_*|GIT_CONFIG_VALUE_*)
            git_env_names="${git_env_names:+$git_env_names, }$_name" ;;
    esac
done
[[ -z "$git_env_names" ]] || fail "Git environment variables that change which configuration or repository Git reads are set ($git_env_names). The git guard cannot follow the effective configuration through them, so nothing was started. Unset them and run again."
command -v python3 >/dev/null 2>&1 || fail "python3 is required"
# Source shared by the pre-checks below and the main script (passed in as an argument): the helper's own directory is
# recorded before anything is delegated and compared after grok exits, before grok-verify is started (the delegate can
# usually edit it when the skill is installed inside the target repository; entry format: file <sha256> | symlink
# <target> | dir | other), and the pending mark of an earlier run that stopped with exit 6 (see below).
IFS= read -r -d '' helper_py <<'HPY' || true
import datetime, hashlib, os, re, stat, sys
def helper_dir_state(directory):
    def digest(path):
        h = hashlib.sha256()
        with open(path, "rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                h.update(chunk)
        return h.hexdigest()
    state = {}
    for name in sorted(os.listdir(directory)):
        path = os.path.join(directory, name)
        mode = os.lstat(path).st_mode
        if stat.S_ISLNK(mode):
            state[name] = "symlink " + os.readlink(path)
            if os.path.isfile(path):
                try:
                    state[name + " (link content)"] = "file " + digest(path)
                except OSError:
                    state[name + " (link content)"] = "missing"
            else:
                state[name + " (link content)"] = "missing" if not os.path.exists(path) else "dir"
        elif stat.S_ISDIR(mode):
            state[name] = "dir"
        elif stat.S_ISREG(mode):
            state[name] = "file " + digest(path)
        else:
            state[name] = "other"
    return state
# Pending mark. When a run stops with exit 6 (a Git control file or a helper script changed, or that could not be
# confirmed), the working tree is left as is and any later git command could execute what was planted. So a mark is
# left in a fixed per-user directory outside the repository (${XDG_STATE_HOME:-$HOME/.local/state}/add_grokcli/guard-pending,
# or GROK_IMPLEMENT_STATE_DIR/guard-pending when that is set: for tests), one file per working tree root plus one for
# the repository a linked worktree belongs to. The next helper
# start looks for it right after it has found the root (the only git command run before) and stops (exit 6) until the
# person has checked the files by hand and deleted the mark. A directory that cannot be read stops with exit 7.
def pending_dir():
    base = os.environ.get("GROK_IMPLEMENT_STATE_DIR")
    if base:
        if not os.path.isabs(base):
            raise RuntimeError("GROK_IMPLEMENT_STATE_DIR must be an absolute path: %s" % base)
    else:
        state_home = os.environ.get("XDG_STATE_HOME")
        if not state_home or not os.path.isabs(state_home):
            home = os.environ.get("HOME")
            if not home:
                raise RuntimeError("HOME is not set, so the directory for the pending marks is unknown")
            state_home = os.path.join(home, ".local", "state")
        base = os.path.join(state_home, "add_grokcli")
    return os.path.join(base, "guard-pending")
def pending_mark_paths(root, common):
    # One mark for the working tree root, and one more for the repository the tree belongs to (the parent of the
    # common Git directory, or that directory itself when it is not named .git) when that is a different place:
    # linked worktrees share the configuration and the default hooks, so a stop in one tree must stop the others too.
    keys = [os.path.realpath(root)]
    if common:
        shared = os.path.realpath(common)
        if os.path.basename(shared) == ".git":
            shared = os.path.dirname(shared)
        if os.path.normcase(shared) != os.path.normcase(keys[0]):
            keys.append(shared)
    directory = pending_dir()
    return [os.path.join(directory, hashlib.sha256(os.path.normcase(key).encode("utf-8", "surrogateescape")).hexdigest()[:32] + ".txt") for key in keys]
def pending_cli(root, common, helper_directory):
    sys.stdout.reconfigure(encoding="utf-8", newline="\n", line_buffering=True)
    sys.stderr.reconfigure(encoding="utf-8", newline="\n", line_buffering=True)
    try:
        directory = pending_dir()
        marks = pending_mark_paths(root, common)
        try:
            os.listdir(directory)
        except FileNotFoundError:
            return 0
        found = []
        for mark in marks:
            try:
                os.lstat(mark)
                found.append(mark)
            except FileNotFoundError:
                pass
        if not found:
            return 0
        mark = found[0]
    except Exception as exc:
        print("GROK: guard: cannot check the pending marks: %s" % exc, file=sys.stderr)
        print("[GROK_GIT_GUARD_FAILED] The directory for the pending marks could not be read, so nothing was started and no further git command was run. %s" % exc)
        return 7
    try:
        with open(mark, encoding="utf-8", errors="replace") as handle:
            detail = " | ".join(handle.read().strip().splitlines())
    except OSError:
        detail = "(the mark could not be read)"
    print("GROK: guard pending: %s" % " ; ".join(found), file=sys.stderr)
    print("[GROK_GUARD_PENDING] An earlier run on this repository (this working tree, or another working tree of the same repository) stopped with exit 6 and has not been cleared, so nothing was started (the only git command run was the one that finds the repository root). Recorded: %s. Git commands read the repository configuration and can run what a delegate planted there. First read .git/config, config.worktree, the files they include, .git/hooks (or the directory core.hooksPath names) and the helper scripts directory (%s) as plain files, without git. Once you have checked them or restored them, delete the mark (every path listed here, separated by \" ; \") and run again: %s" % (detail, helper_directory, " ; ".join(found)))
    return 6
def write_pending_mark(root, common, marker, details):
    lines = ["marker=%s" % marker, "root=%s" % os.path.realpath(root), "time=%s" % datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")]
    lines += ["detail=" + re.sub(r"\r?\n", r"\\n", item) for item in details]
    try:
        for mark in pending_mark_paths(root, common):
            os.makedirs(os.path.dirname(mark), exist_ok=True)
            with open(mark, "w", encoding="utf-8", errors="surrogateescape", newline="\n") as handle:
                handle.write("\n".join(lines) + "\n")
    except Exception as exc:
        print("GROK: guard: could not write the pending mark: %s" % exc, file=sys.stderr)
        print("[GROK_GUARD_PENDING_NOT_SAVED] The pending mark could not be saved (%s), so the next run is not guaranteed to stop on this mark. Before running any git command in this repository, check .git/config, config.worktree, the files they include, .git/hooks (or the directory core.hooksPath names) and the helper scripts directory as plain files, without git." % exc)
HPY
# Validate shell opt-in before git status, snapshot, or lock (after the root lookup, the pending-mark check and the
# helper hash). The wrapper owns the real checks.
# A value it must reject is passed through unchanged. An unexpected acceptance is still refused.
shell_opt_in=0
[[ "$allow_command_set" -eq 1 || "$allow_command_file_set" -eq 1 || "$dangerous" -eq 1 ]] && shell_opt_in=1
if [[ "$close_session" -eq 1 && ( "$shell_opt_in" -eq 1 || "$allow_web" -eq 1 || "$allow_outside_paths" -eq 1 ) ]]; then
    fail "--allow-command, --allow-command-file, --dangerously-skip-permissions, --allow-web and --allow-outside-paths cannot be combined with --close-session."
fi
allow_run_file=""
allow_passthrough=0
# The EXIT trap must return 0: under set -e a failing trap would replace the exit code of the run.
cleanup_allow() { if [[ -n "${allow_run_file:-}" ]]; then rm -f -- "$allow_run_file"; fi; return 0; }
trap cleanup_allow EXIT
# Order: argument format checks (inside this helper) -> Git environment variables -> the root (one rev-parse) ->
# the pending mark -> the hash of the helper's directory -> the wrapper's pre-check of the shell opt-in. While a mark
# is pending, neither the wrapper nor any other git command is started.
if [[ "$shell_opt_in" -eq 1 ]]; then
    allow_prep="$(python3 - "$allow_command_set" "$allow_command" "$allow_command_file_set" "$allow_command_file" <<'PY'
import os, sys, unicodedata, uuid, tempfile
cmd_set, cmd, file_set, file_path = sys.argv[1:5]
cmd_set = cmd_set == "1"
file_set = file_set == "1"
def bad_text(value):
    if "﻿" in value:
        return True
    return any(unicodedata.category(ch) == "Cc" for ch in value)
cmd_ok = cmd_set and len(cmd) > 0 and not cmd.isspace() and not bad_text(cmd)
file_text = None
file_ok = False
if file_set:
    try:
        file_text = open(file_path, "rb").read().decode("utf-8")
        file_ok = True
    except Exception:
        file_ok = False
if (cmd_set and not cmd_ok) or (file_set and not file_ok):
    print("PASSTHROUGH")
    raise SystemExit(0)
temp_text = ""
if cmd_set:
    temp_text = cmd + "\n"
if file_set:
    body = file_text
    if cmd_set and body.startswith("﻿"):
        body = body[1:]
    temp_text += body
path = os.path.join(tempfile.gettempdir(), "grok-allow-" + uuid.uuid4().hex + ".txt")
with open(path, "w", encoding="utf-8", newline="") as handle:
    handle.write(temp_text)
print(path)
PY
)" || fail "Could not prepare the allow-command file."
    if [[ "$allow_prep" == "PASSTHROUGH" ]]; then allow_passthrough=1; else allow_run_file="$allow_prep"; fi
fi
root_out="$(git -C "$repo" -c core.excludesFile= rev-parse --show-toplevel --git-common-dir 2>/dev/null)" || fail "Target is not a Git working tree"
root="${root_out%%$'\n'*}"
[[ -n "$root" ]] || fail "Target is not a Git working tree"
# The common Git directory (shared by linked worktrees) is the second key of the pending mark. git prints it relative
# to the directory it ran in.
common_dir=""
if [[ "$root_out" == *$'\n'* ]]; then
    common_dir="${root_out#*$'\n'}"
    if [[ -n "$common_dir" && "$common_dir" != /* && ! "$common_dir" =~ ^[A-Za-z]:[\\/] ]]; then common_dir="$repo/$common_dir"; fi
fi
if [[ "$close_session" -eq 0 ]]; then
    pending_code=0
    python3 -c "$helper_py
import sys
sys.exit(pending_cli(sys.argv[1], sys.argv[2], sys.argv[3]))" "$root" "$common_dir" "$here" || pending_code=$?
    [[ "$pending_code" -eq 0 ]] || exit "$pending_code"
fi
helper_before=""
if [[ "$close_session" -eq 0 ]]; then
    helper_before="$(python3 -c "$helper_py
import json, sys
print(json.dumps(helper_dir_state(sys.argv[1]), sort_keys=True))" "$here" 2>&1)" || {
        printf 'GROK: helper guard: cannot record the helper scripts: %s\n' "$helper_before" >&2
        printf '[GROK_GIT_GUARD_FAILED] The state of the helper'"'"'s own scripts could not be recorded, so nothing was started. %s\n' "$helper_before"
        exit 7
    }
fi
if [[ "$shell_opt_in" -eq 1 ]]; then
    validate_args=()
    if [[ "$allow_passthrough" -eq 1 ]]; then
        [[ "$allow_command_set" -eq 1 ]] && validate_args+=(--allow-command "$allow_command")
        [[ "$allow_command_file_set" -eq 1 ]] && validate_args+=(--allow-command-file "$allow_command_file")
    else
        validate_args+=(--allow-command-file "$allow_run_file")
    fi
    [[ "$dangerous" -eq 1 ]] && validate_args+=(--dangerously-skip-permissions)
    set +e
    if [[ "$danger_key_set" -eq 1 ]]; then
        GROK_ALLOW_DANGEROUS="$danger_key" bash "$here/grok-wrapper.sh" --validate-exec-opt-in-only ${validate_args+"${validate_args[@]}"}
    else
        bash "$here/grok-wrapper.sh" --validate-exec-opt-in-only ${validate_args+"${validate_args[@]}"}
    fi
    validate_code=$?
    set -e
    if [[ "$validate_code" -ne 0 ]]; then
        exit "$validate_code"
    fi
    if [[ "$allow_passthrough" -eq 1 ]]; then
        fail "The allow command options were not accepted."
    fi
fi
bash_bin="${BASH:-bash}"
# exec replaces this process, so the EXIT trap must not delete the allow file the child still needs.
trap - EXIT
# The key goes to the Python process in its environment (not in its command line) and is removed from there at once.
GROK_IMPLEMENT_KEY_PASSTHROUGH="$danger_key" exec python3 - "$here" "$root" "$spec_file" "$model" "$timeout" "$session" "$close_session" "$adopt" "$allow_media" "$allow_mcp" "$allow_web" "$dangerous" "$allow_run_file" "$bash_bin" "$attachment_list" "$danger_key_set" "$helper_before" "$helper_py" "$common_dir" "$allow_outside_paths" ${attachments+"${attachments[@]}"} <<'PY'
import atexit, datetime, hashlib, json, os, re, shutil, stat, subprocess, sys, tempfile, uuid
here, root, spec_file, model, timeout, session, close_session, adopt, allow_media, allow_mcp, allow_web, dangerous, allow_file, bash_bin, attachment_list, danger_key_set, helper_before_json, helper_py_source, common_dir, allow_outside_paths = sys.argv[1:21]
attachments = sys.argv[21:]
danger_key_set = danger_key_set == "1"
# The key arrived in the environment, not in the command line. It is taken out of the environment at once, so git and
# grok-verify never inherit it; it is handed only to the process that starts the wrapper (run_bash with_key).
danger_key = os.environ.pop("GROK_IMPLEMENT_KEY_PASSTHROUGH", "")
exec(helper_py_source)
close_session = close_session == "1"
adopt = adopt == "1"
allow_media = allow_media == "1"
allow_mcp = allow_mcp == "1"
allow_web = allow_web == "1"
allow_outside_paths = allow_outside_paths == "1"
dangerous = dangerous == "1"
def _drop_allow_file():
    if allow_file:
        try:
            os.remove(allow_file)
        except OSError:
            pass
atexit.register(_drop_allow_file)
sys.stdout.reconfigure(encoding="utf-8", newline="\n", line_buffering=True)
sys.stderr.reconfigure(encoding="utf-8", newline="\n", line_buffering=True)
UUID_RE = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
# Only a whole operation line (anchored at both ends) unlocks Imagine tools; words in the body do not.
media_re = re.compile(r"^[ \t　]*操作[ \t　]*[:：][ \t　]*(画像生成|画像編集|動画生成|動画編集)[ \t　]*\r?$", re.MULTILINE)
lock_path = None
lock_held = False
def release_lock():
    global lock_held
    if lock_held:
        try:
            os.remove(lock_path)
        except OSError:
            pass
        lock_held = False
atexit.register(release_lock)
def fail(message, code=1):
    print(f"[GROK_IMPLEMENT_ERROR] {message}")
    print(f"Error: {message}", file=sys.stderr)
    sys.exit(code)
def same_path(left, right):
    return os.path.normcase(os.path.normpath(left)) == os.path.normcase(os.path.normpath(right))
def inside(path, parent):
    path = os.path.normcase(os.path.normpath(path))
    parent = os.path.normcase(os.path.normpath(parent))
    return path == parent or path.startswith(parent.rstrip("\\/") + os.sep)
root = os.path.realpath(root)
def git(*args):
    result = subprocess.run(["git", "-C", root, "-c", "core.excludesFile=", *args], capture_output=True)
    if result.returncode != 0:
        fail("Could not read Git status")
    return result.stdout.decode("utf-8", "surrogateescape")
def join_display(items):
    return ",".join(re.sub(r"\r?\n", r"\\n", item) for item in items)
def dirty_paths():
    raw = git("status", "--porcelain=v1", "--untracked-files=all", "-z")
    fields = [item for item in raw.split("\0") if item]
    paths = []
    index = 0
    while index < len(fields):
        entry = fields[index]
        if len(entry) < 3:
            index += 1
            continue
        paths.append(entry[3:].replace("\\", "/"))
        if entry[0] == "R" or entry[1] == "R":
            index += 1
            if index < len(fields):
                paths.append(fields[index].replace("\\", "/"))
        index += 1
    return sorted(set(paths))
def is_link(path):
    if not os.path.lexists(path):
        return False
    if os.path.islink(path):
        return True
    attributes = getattr(os.lstat(path), "st_file_attributes", 0)
    return bool(attributes & 0x400)  # FILE_ATTRIBUTE_REPARSE_POINT
def enter_lock(path):
    global lock_path, lock_held
    lock_path = path + ".lock"
    try:
        descriptor = os.open(lock_path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
    except OSError:
        info = ""
        try:
            info = open(lock_path, encoding="utf-8", errors="replace").read()
        except OSError:
            pass
        fail(f"Session is locked by another run (lock: {lock_path}, {info}). Remove the lock file manually if that run is no longer active.")
    with os.fdopen(descriptor, "w", encoding="utf-8", newline="\n") as handle:
        handle.write("pid=%d time=%s\n" % (os.getpid(), datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")))
    lock_held = True
def owned_path_check(path):
    if path == "":
        fail("Session file is invalid: empty owned entry.")
    if path.startswith(("/", "\\")) or re.match(r"^[A-Za-z]:", path):
        fail(f"Session file is invalid: owned entry is absolute: {path}")
    if "\\" in path:
        fail(f"Session file is invalid: owned entry must use forward slashes: {path}")
    if any(segment == ".." for segment in path.split("/")):
        fail(f"Session file is invalid: owned entry contains '..': {path}")
def read_session_strict(path, expected_snapshot):
    raw = open(path, encoding="utf-8-sig").read()
    duplicates = []
    def pairs(items):
        seen = set()
        for key, _ in items:
            if key in seen:
                duplicates.append(key)
            seen.add(key)
        return dict(items)
    try:
        obj = json.loads(raw, object_pairs_hook=pairs)
    except ValueError:
        fail("Session file is invalid: not valid JSON.")
    if duplicates:
        fail(f"Session file is invalid: duplicated field '{duplicates[0]}'.")
    if not isinstance(obj, dict):
        fail("Session file is invalid: not a JSON object.")
    known = ("version", "repo", "snapshot", "round", "owned", "grok_session")
    for key in obj:
        if key not in known:
            fail(f"Session file is invalid: unknown field '{key}'.")
    for key in ("version", "repo", "snapshot", "round", "grok_session"):
        if key not in obj:
            fail(f"Session file is invalid: missing field '{key}'.")
    version = obj["version"]
    if isinstance(version, bool) or not isinstance(version, (int, float)) or version != 1:
        fail("Session file is invalid: unsupported version.")
    if not isinstance(obj["repo"], str) or not same_path(obj["repo"], root):
        fail(f"Session belongs to a different repository: {obj['repo']}")
    if not isinstance(obj["snapshot"], str) or not same_path(obj["snapshot"], expected_snapshot):
        fail(f"Session file is invalid: unexpected snapshot path: {obj['snapshot']}")
    if not isinstance(obj["grok_session"], str) or not UUID_RE.match(obj["grok_session"]):
        fail("Session file is invalid: grok_session is not a UUID.")
    round_value = obj["round"]
    round_ok = not isinstance(round_value, bool) and isinstance(round_value, (int, float)) and float(round_value).is_integer() and round_value >= 1
    if not round_ok:
        fail(f"Session file is invalid: round is not a positive integer: {round_value}")
    owned_value = obj.get("owned")
    if owned_value is None:
        owned_list = []
    elif isinstance(owned_value, list):
        owned_list = owned_value
    else:
        owned_list = [owned_value]
    for entry in owned_list:
        if not isinstance(entry, str):
            fail("Session file is invalid: owned entry is not a string.")
        owned_path_check(entry)
    return {"round": int(round_value), "owned": list(owned_list), "grok_session": obj["grok_session"]}
def write_session(path, snap, round_no, owned_list, grok_session_id):
    data = {"version": 1, "repo": root, "snapshot": snap, "round": round_no, "owned": list(owned_list), "grok_session": grok_session_id}
    with open(path, "w", encoding="utf-8", newline="\n") as handle:
        json.dump(data, handle, indent=2, ensure_ascii=False)
def run_bash(script, *args, with_key=False):
    # The opt-in key goes only to the process that starts the wrapper (with_key). git and grok-verify never get it.
    env = dict(os.environ)
    env.pop("GROK_ALLOW_DANGEROUS", None)
    if with_key and danger_key_set:
        env["GROK_ALLOW_DANGEROUS"] = danger_key
    return subprocess.run([shutil.which("bash") or bash_bin, os.path.join(here, script), *args], env=env)

# The pending mark (check before the first git command, write after exit 6) is in the shared source above.

session_path = ""
sidecar = ""
if session:
    full = os.path.abspath(session)
    parent = os.path.dirname(full)
    if not os.path.isdir(parent):
        fail(f"Session directory not found: {parent}")
    session_path = os.path.join(os.path.realpath(parent), os.path.basename(full))
    if inside(session_path, root):
        fail(f"Session file must be outside the repository: {session}")
    sidecar = session_path + ".snapshot"
    if is_link(session_path) or is_link(sidecar):
        fail("Session file must not be a link.")
if close_session:
    enter_lock(session_path)
    if not os.path.isfile(session_path):
        fail(f"Session file not found: {session}")
    for target in (session_path, sidecar):
        try:
            os.remove(target)
        except OSError:
            pass
    print(f"[GROK_SESSION] closed path={session_path}")
    sys.exit(0)
if session:
    enter_lock(session_path)

owned = []
round_no = 1
grok_session = ""
if session and os.path.isfile(session_path):
    parsed = read_session_strict(session_path, sidecar)
    snapshot = sidecar
    if not os.path.isfile(snapshot):
        fail(f"Session snapshot not found: {snapshot}")
    try:
        snap_obj = json.load(open(snapshot, encoding="utf-8-sig"))
    except ValueError:
        fail("Session snapshot is invalid: not valid JSON.")
    snap_repo = snap_obj.get("repo") if isinstance(snap_obj, dict) else None
    if snap_repo and not same_path(str(snap_repo), root):
        fail(f"Session snapshot belongs to a different repository: {snap_repo}")
    owned = list(parsed["owned"])
    round_no = parsed["round"] + 1
    grok_session = parsed["grok_session"]
    owned_lower = {item.lower() for item in owned}
    outside = [item for item in dirty_paths() if item.lower() not in owned_lower]
    if outside:
        if not adopt:
            fail("Working tree has changes outside this delegation session: " + join_display(outside))
        owned = sorted(set(owned + outside))
        print(f"[GROK_SESSION] adopted={len(outside)} paths={join_display(outside)}")
else:
    if adopt:
        fail("--adopt-changes is only valid when continuing a session.")
    if git("status", "--porcelain=v1", "--untracked-files=all").strip():
        fail("Working tree is not clean. Commit or stash changes before delegation.")
    grok_session = str(uuid.uuid4())
    if session:
        snapshot = sidecar
        if os.path.lexists(snapshot):
            fail(f"Session snapshot already exists: {snapshot}")
    else:
        snapshot = os.path.join(tempfile.gettempdir(), f"grok-verify-{uuid.uuid4().hex}.json")
    created = run_bash("grok-verify.sh", "snapshot", "--repo", root, "--snapshot", snapshot)
    if created.returncode != 0:
        fail("Could not create pre-execution snapshot.", created.returncode)
    if session:
        try:
            descriptor = os.open(session_path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
            os.close(descriptor)
        except OSError:
            fail(f"Could not create session file exclusively: {session_path}")
        write_session(session_path, snapshot, 1, [], grok_session)

def _guard_space(ch):
    return ch in (" ", "\t", "\n", "\r")
def _config_includes(text):
    # Mirrors git's config.c the same way grok-implement.ps1 does. includeIf conditions are not evaluated.
    # Returns (include.path values, core.hooksPath values). Unquoted whitespace inside a value is kept as typed by
    # newer git and turned into one space per character by older git (checked: git 2.56 keeps a tab, git 2.43 writes
    # a space). Both readings are returned when they differ, and both are followed.
    n = len(text)
    i = 0
    isinc = False
    iscore = False
    result = []
    hooks_paths = []
    while i < n:
        c = text[i]
        if _guard_space(c):
            i += 1
            continue
        if c in ("#", ";"):
            while i < n and text[i] != "\n":
                i += 1
            continue
        if c == "[":
            i += 1
            sec = []
            while True:
                if i >= n:
                    raise RuntimeError("unterminated section header")
                c = text[i]
                i += 1
                if c == "]":
                    break
                if _guard_space(c):
                    if c == "\n":
                        raise RuntimeError("bad section header")
                    while True:
                        if i >= n:
                            raise RuntimeError("bad section header")
                        c = text[i]
                        i += 1
                        if c == "\n":
                            raise RuntimeError("bad section header")
                        if not _guard_space(c):
                            break
                    if c != '"':
                        raise RuntimeError("bad section header")
                    while True:
                        if i >= n:
                            raise RuntimeError("bad section header")
                        c = text[i]
                        i += 1
                        if c == "\n":
                            raise RuntimeError("bad section header")
                        if c == '"':
                            break
                        if c == "\\":
                            if i >= n:
                                raise RuntimeError("bad section header")
                            c = text[i]
                            i += 1
                            if c == "\n":
                                raise RuntimeError("bad section header")
                    if i >= n or text[i] != "]":
                        raise RuntimeError("bad section header")
                    i += 1
                    break
                if re.match(r"[A-Za-z0-9.\-]", c):
                    sec.append(c)
                else:
                    raise RuntimeError("bad section header")
            section = "".join(sec).lower()
            first = section.split(".", 1)[0]
            isinc = first in ("include", "includeif")
            iscore = first == "core"
            continue
        if not re.match(r"[A-Za-z]", c):
            raise RuntimeError("bad config line")
        name = []
        while i < n and re.match(r"[A-Za-z0-9\-]", text[i]):
            name.append(text[i])
            i += 1
        key = "".join(name).lower()
        while i < n and text[i] in (" ", "\t"):
            i += 1
        if i >= n or text[i] == "\n":
            if isinc and key == "path":
                raise RuntimeError("include path without a value")
            continue
        if text[i] != "=":
            raise RuntimeError("bad config line")
        i += 1
        val = []
        raw = []
        pend = []
        quote = False
        comment = False
        while True:
            if i >= n:
                c = "\n"
            else:
                c = text[i]
                i += 1
            if c == "\n":
                if quote:
                    raise RuntimeError("unterminated quote")
                break
            if comment:
                continue
            if not quote and _guard_space(c):
                if val:
                    pend.append(c)
                continue
            if not quote and c in (";", "#"):
                comment = True
                continue
            if pend:
                raw.extend(pend)
                val.extend(" " * len(pend))
                pend = []
            if c == "\\":
                if i >= n:
                    c = "\n"
                else:
                    c = text[i]
                    i += 1
                if c == "\n":
                    continue
                mapped = {"t": "\t", "b": "\b", "n": "\n", "\\": "\\", '"': '"'}.get(c)
                if mapped is None:
                    raise RuntimeError("invalid escape sequence")
                val.append(mapped)
                raw.append(mapped)
                continue
            if c == '"':
                quote = not quote
                continue
            val.append(c)
            raw.append(c)
        target = None
        if isinc and key == "path":
            target = result
        elif iscore and key == "hookspath":
            target = hooks_paths
        if target is not None:
            target.append("".join(val))
            if "".join(raw) != "".join(val):
                target.append("".join(raw))
    return result, hooks_paths
def _resolve_path(value, base_dir, normalize=True):
    # normalize=False returns the joined path as written (".." kept), for a caller that resolves links itself
    # None for a path that cannot be resolved without git's own help (~user/, %(prefix)/, characters the OS
    # rejects): the caller records that as "unresolved". An empty value, or ~/ without a home directory, raises.
    if not value:
        raise RuntimeError("empty path")
    if value.startswith("~/"):
        home = os.environ.get("HOME") or os.environ.get("USERPROFILE")
        if not home:
            raise RuntimeError("no home directory for path %s" % value)
        joined = os.path.join(home, value[2:])
        return os.path.abspath(joined) if normalize else joined
    if value.startswith("~") or value.startswith("%(prefix)/"):
        return None
    path = value.replace("/", os.sep)
    if "\0" in path:
        return None
    if not os.path.isabs(path):
        path = os.path.join(base_dir, path)
    return os.path.abspath(path) if normalize else path
def _sha_text(raw):
    return "file " + hashlib.sha256(raw).hexdigest()
def _read_bytes(path):
    # only a regular file is opened: opening a FIFO or a device could block the comparison for ever
    if not stat.S_ISREG(os.stat(path).st_mode):
        raise OSError("not a regular file: %s" % path)
    with open(path, "rb") as handle:
        return handle.read()
def _mode_text(path):
    # the permission bits (octal, e.g. 755) of the file itself, the one behind a link: a hook runs only if it is executable
    return "mode=%o" % (os.stat(path).st_mode & 0o777)
def _hash_file(path, with_mode=False):
    result = _sha_text(_read_bytes(path))
    if with_mode:
        result += " " + _mode_text(path)
    return result
def _guard_entry(path, with_mode=False):
    if is_link(path):
        try:
            target = os.readlink(path)
        except OSError as exc:
            return "symlink (reparse point, target unavailable: %s)" % exc
        return "symlink " + target
    mode = os.lstat(path).st_mode
    if stat.S_ISDIR(mode):
        raise RuntimeError("unexpected directory: %s" % path)
    if not stat.S_ISREG(mode):
        return "other"
    return _hash_file(path, with_mode)
def _add_file_entry(state, key, path):
    state[key] = _guard_entry(path)
    if not is_link(path):
        return
    try:
        followed = os.stat(path)
    except OSError:
        state[key + " (link content)"] = "missing"
        return
    if stat.S_ISDIR(followed.st_mode):
        raise RuntimeError("guarded path is a link to a directory: %s" % path)
    state[key + " (link content)"] = _hash_file(path)
def _add_config_file_entry(state, key, path):
    # Like _add_file_entry for config / config.worktree, but the content is read once: the hash and the parse come from
    # the same bytes (returned). A link whose target is missing, or one that leads to a directory, is a failure.
    if is_link(path):
        state[key] = _guard_entry(path)
        try:
            followed = os.stat(path)
        except OSError:
            state[key + " (link content)"] = "missing"
            raise RuntimeError("config file is a link whose target is missing: %s" % path)
        if stat.S_ISDIR(followed.st_mode):
            raise RuntimeError("guarded path is a link to a directory: %s" % path)
        raw = _read_bytes(path)
        state[key + " (link content)"] = _sha_text(raw)
        return raw
    mode = os.lstat(path).st_mode
    if stat.S_ISDIR(mode):
        raise RuntimeError("unexpected directory: %s" % path)
    if not stat.S_ISREG(mode):
        raise RuntimeError("guarded config file is not a regular file: %s" % path)
    raw = _read_bytes(path)
    state[key] = _sha_text(raw)
    return raw
def _add_include_target(state, target, depth, ctx):
    # A target that does not exist is recorded as "missing", one that cannot be opened as "unreadable", a directory
    # as "directory": git ignores a missing include without a word, so none of these stops the run, but a later
    # change (grok creating the file) shows up as a difference. The content is read once: the hash and the parse
    # come from the same bytes.
    if not os.path.lexists(target):
        state[target] = "missing"
        return
    raw = None
    try:
        if is_link(target):
            state[target] = _guard_entry(target)
            try:
                followed = os.stat(target)
            except OSError:
                state[target + " (link content)"] = "missing"
                return
            if stat.S_ISDIR(followed.st_mode):
                state[target + " (link content)"] = "directory"
                return
            raw = _read_bytes(target)
            state[target + " (link content)"] = _sha_text(raw)
        elif os.path.isdir(target):
            state[target] = "directory"
            return
        else:
            kind = os.lstat(target).st_mode
            raw = _read_bytes(target)
            state[target] = _sha_text(raw) if stat.S_ISREG(kind) else "other"
    except OSError:
        state[target] = "unreadable"
        return
    _add_config(state, target, depth + 1, ctx, raw)
def _add_config(state, path, depth, ctx, raw):
    # parses the bytes of an already recorded config file, records every include target and collects core.hooksPath values
    if depth > 10:
        raise RuntimeError("config include nesting is deeper than 10 at %s" % path)
    full = os.path.abspath(path)
    if full in ctx["stack"]:
        raise RuntimeError("config include cycle at %s" % path)
    if full in ctx["done"]:
        return
    ctx["stack"].add(full)
    text = raw.decode("utf-8", "replace").replace("\r\n", "\n")
    if text.startswith("\ufeff"):
        text = text[1:]
    try:
        includes, hooks_paths = _config_includes(text)
    except RuntimeError as exc:
        raise RuntimeError("cannot parse config file %s: %s" % (path, exc))
    ctx["hooks_paths"].extend(hooks_paths)
    for value in includes:
        try:
            target = _resolve_path(value, os.path.dirname(path))
        except RuntimeError as exc:
            raise RuntimeError("cannot resolve include path '%s' in %s: %s" % (value, path, exc))
        if target is None:
            state["include '%s' in %s" % (value, path)] = "unresolved"
            continue
        _add_include_target(state, target, depth, ctx)
    ctx["stack"].discard(full)
    ctx["done"].add(full)
# A link below hooks: the string of the target is recorded, and so is what it points to ("<path> (link content)"):
# the hash and exec bit of a file, "dir" for a directory (not descended into), "missing" for a dangling or unreadable
# target. A hook that is executed is the file behind the link, so a change of the target has to show.
def _add_link_content(state, key, path):
    try:
        followed = os.stat(path)
    except OSError:
        state[key + " (link content)"] = "missing"
        return
    if stat.S_ISDIR(followed.st_mode):
        state[key + " (link content)"] = "dir"
        return
    try:
        state[key + " (link content)"] = _hash_file(path, True)
    except OSError:
        state[key + " (link content)"] = "missing"
def _add_hook_entry(state, path):
    state[path] = _guard_entry(path, True)
    if is_link(path):
        _add_link_content(state, path, path)
def _guard_tree(state, directory):
    for name in os.listdir(directory):
        path = os.path.join(directory, name)
        if is_link(path) or not os.path.isdir(path):
            _add_hook_entry(state, path)
        else:
            _guard_tree(state, path)
# The names git looks for in a hooks directory (githooks(5)). In a directory named by core.hooksPath (outside
# .git/hooks) git runs <dir>/<hook name> only, so only entries with such a name are recorded, and a hook name with no
# file is recorded as "absent" (a hook created during the run shows up as a difference). On Windows the name is compared
# without case and without its extension (pre-commit.exe).
HOOK_NAMES = ("applypatch-msg", "pre-applypatch", "post-applypatch", "pre-commit", "pre-merge-commit", "prepare-commit-msg",
    "commit-msg", "post-commit", "pre-rebase", "post-checkout", "post-merge", "pre-push", "pre-receive", "update",
    "proc-receive", "post-receive", "post-update", "reference-transaction", "push-to-checkout", "pre-auto-gc",
    "post-rewrite", "sendemail-validate", "fsmonitor-watchman", "p4-changelist", "p4-prepare-changelist",
    "p4-post-changelist", "p4-pre-submit", "post-index-change")
def _hook_key(name):
    if os.name == "nt":
        base, ext = os.path.splitext(name)
        # an executable extension is accepted on Windows; pre-commit.sample or pre-commit.md is not a hook
        return base.lower() if ext.lower() in ("", ".exe", ".bat", ".cmd", ".com") else name.lower()
    return name
def _add_hooks_path_dir(state, directory):
    if not os.path.lexists(directory):
        state[directory] = "missing"
        return
    try:
        if is_link(directory):
            state[directory] = _guard_entry(directory)
            _add_link_content(state, directory, directory)
            if state[directory + " (link content)"] != "dir":
                return
        elif not os.path.isdir(directory):
            state[directory] = "not a directory"
            return
        else:
            state[directory] = "dir"
        names = sorted(os.listdir(directory))
    except OSError:
        state[directory + " (children)"] = "missing"
        return
    hook_set = set(HOOK_NAMES)
    for name in names:
        if _hook_key(name) not in hook_set:
            continue
        path = os.path.join(directory, name)
        try:
            if is_link(path) or not os.path.isdir(path):
                _add_hook_entry(state, path)
            else:
                state[path] = "dir"
        except OSError:
            state[path] = "missing"
    present = {name.lower() if os.name == "nt" else name for name in names}
    for hook in HOOK_NAMES:
        if hook not in present:
            state[os.path.join(directory, hook)] = "absent"
def _resolve_dir(base, value):
    path = value
    if not os.path.isabs(path):
        path = os.path.join(base, path)
    return os.path.abspath(path)
def git_effective_hooks_path(repo_root):
    # Asked of git itself once, before grok starts (the configuration is trusted at that point): the effective value
    # of core.hooksPath, including the global and system configuration the file parse does not see. No value (exit 1)
    # is normal; any other failure stops the run. Returns a list of 0 or 1 raw values.
    result = subprocess.run(["git", "-C", repo_root, "config", "--get", "core.hooksPath"], capture_output=True)
    if result.returncode == 1:
        return []
    if result.returncode != 0:
        raise RuntimeError("git config --get core.hooksPath failed with exit %d" % result.returncode)
    value = result.stdout.decode("utf-8", "surrogateescape")
    if value.endswith(chr(10)):
        value = value[:-1]
    if value.endswith(chr(13)):
        value = value[:-1]
    return [value]
def git_guard_state(repo_root, known_hooks_paths=()):
    # known_hooks_paths: core.hooksPath values obtained from git before the run (git_effective_hooks_path). After the
    # run git is not asked again: these directories are checked again, together with the ones the parse of the
    # configuration files finds then.
    state = {}
    ctx = {"stack": set(), "done": set(), "hooks_paths": []}
    dot = os.path.join(repo_root, ".git")
    git_dir = dot
    if is_link(dot) and os.path.isdir(dot):
        raise RuntimeError(".git is a link to a directory (symbolic link or junction), which the guard cannot follow: %s" % dot)
    if not os.path.isdir(dot):
        _add_file_entry(state, dot + " (gitdir file)", dot)
        text = _read_bytes(dot).decode("utf-8", "replace")   # regular file only: a FIFO here would block for ever
        match = re.search(r"(?m)^gitdir:\s*(.+?)\s*$", text)
        if not match:
            raise RuntimeError(".git file has no gitdir line")
        git_dir = _resolve_dir(repo_root, match.group(1).strip())
        if not os.path.isdir(git_dir):
            raise RuntimeError("gitdir not found: %s" % git_dir)
    common = git_dir
    common_file = os.path.join(git_dir, "commondir")
    if os.path.lexists(common_file):
        _add_file_entry(state, common_file, common_file)
        common_text = _read_bytes(common_file).decode("utf-8", "replace").strip()
        if not common_text:
            raise RuntimeError("commondir is empty: %s" % common_file)
        common = _resolve_dir(git_dir, common_text)
        if not os.path.isdir(common):
            raise RuntimeError("commondir target not found: %s" % common)
    seen = []
    for directory in (common, git_dir):
        if directory in seen:
            continue
        seen.append(directory)
        for name in ("config", "config.worktree"):
            path = os.path.join(directory, name)
            if os.path.lexists(path):
                raw = _add_config_file_entry(state, path, path)
                _add_config(state, os.path.abspath(path), 0, ctx, raw)
    hooks = os.path.join(common, "hooks")
    if os.path.lexists(hooks):
        if is_link(hooks):
            # hooks itself is a link: the target string, and what the link leads to (the files inside it too)
            state[hooks] = _guard_entry(hooks)
            _add_link_content(state, hooks, hooks)
            if state[hooks + " (link content)"] == "dir":
                _guard_tree(state, hooks)
        elif not os.path.isdir(hooks):
            state[hooks] = _guard_entry(hooks)
        else:
            state[hooks] = "dir"
            _guard_tree(state, hooks)
    # core.hooksPath set in any config file that was read: a directory other than .git/hooks is recorded as well
    # (git resolves a relative value against the directory the hooks run in, the working tree root).
    default_hooks = os.path.normcase(os.path.abspath(hooks))
    seen_hooks = []
    for value in list(known_hooks_paths) + ctx["hooks_paths"]:
        if not value or value in seen_hooks:   # an empty core.hooksPath names no directory to record
            continue
        seen_hooks.append(value)
        try:
            target = _resolve_path(value, repo_root, normalize=False)
        except RuntimeError as exc:
            raise RuntimeError("cannot resolve core.hooksPath '%s': %s" % (value, exc))
        if target is None:
            state["core.hooksPath '%s'" % value] = "unresolved"
            continue
        # resolved the way the OS does it (a link is followed before a later ".." is applied), so the directory
        # recorded is the one git uses; the path reaches realpath as written, not collapsed first
        target = os.path.realpath(target)
        if os.path.normcase(target).rstrip("\\/") in (default_hooks.rstrip("\\/"), os.path.normcase(os.path.realpath(hooks)).rstrip("\\/")):
            continue
        _add_hooks_path_dir(state, target)
    return state
def compare_git_guard(before, after):
    changes = []
    for key in sorted(before):
        if key not in after:
            changes.append("removed: %s" % key)
        elif after[key] != before[key]:
            changes.append("modified: %s" % key)
    for key in sorted(after):
        if key not in before:
            changes.append("added: %s" % key)
    return changes
def allow_lines_for_prompt(path):
    if not path:
        return []
    text = open(path, "rb").read().decode("utf-8")
    lines = []
    for number, line in enumerate(text.splitlines(), 1):
        if number == 1 and line.startswith("\ufeff"):
            line = line[1:]
        if line.strip(" \t") == "":
            continue
        lines.append(line)
    return lines

prompt_path = os.path.join(tempfile.gettempdir(), f"grok-impl-prompt-{uuid.uuid4().hex}.txt")
try:
    spec = open(spec_file, encoding="utf-8-sig").read()
    safety = open(os.path.join(here, "grok-implement-safety.txt"), encoding="utf-8-sig").read()
    addendum = ""
    listed = allow_lines_for_prompt(allow_file)
    if listed or dangerous:
        parts = ["## 実行許可の追記(この呼び出しのみ。第 6 項の例外)"]
        if dangerous:
            parts.append("呼び出し元の明示的な指示により、この呼び出しではシェルコマンドの実行が承認なしで許可されている。")
        if listed and dangerous:
            parts.append("呼び出し元の明示的な指示により、この呼び出しでは次のコマンドの実行が許可されている。`;` や `&&` でつないだ列は、呼び出し元が許可した範囲ではない。")
            parts.extend("- %s" % item for item in listed)
        elif listed:
            parts.append("呼び出し元の明示的な指示により、この呼び出しでは次のコマンドの実行が許可されている。先頭の空白を除いたコマンド文字列が列挙したものと同じものだけがポリシーで許可される。引数の追加、引用符での言い換え、環境変数代入や `timeout` の前置、連結は、実測した形では拒否された。別のコマンドも拒否される想定である。")
            parts.extend("- %s" % item for item in listed)
        parts.append("許可されたコマンドは、依頼の遂行と検証に必要な範囲でだけ実行する。実行した場合は結果を報告し、実行しなかった・できなかったものは `### Verification Plan` に書く。")
        parts.append("第 1〜4 項の制約(対象リポジトリ外の変更、`.git`・認証情報・`.env` の変更、破壊的 Git 操作、commit、push、PR 作成、依頼に明示されていない依存追加)は変わらない。許可されたコマンドの実行を口実にこれらを行わない。")
        addendum = "\n".join(parts)
    if allow_outside_paths:
        outside = ["## 対象外の読み取りの追記(この呼び出しのみ。第 2 項の例外)",
                   "呼び出し元の明示的な指示により、この呼び出しでは対象リポジトリの外のファイルの読み取り、列挙、検索が許可されている(第 2 項の例外)。依頼の遂行に必要な範囲でだけ行う。",
                   "第 1 項(対象リポジトリ内のファイルだけを変更する)と第 3 項は変わらない。秘密情報と設定のディレクトリの読み取りは、引き続きポリシーで拒否される。"]
        addendum = (addendum + "\n\n" if addendum else "") + "\n".join(outside)
    prompt_text = safety + "\n\n" + (addendum + "\n\n" if addendum else "") + "---\n\n" + spec
    with open(prompt_path, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(prompt_text)
    cmd = ["--mode", "implement", "--prompt-file", prompt_path, "--workdir", root, "--timeout", timeout]
    if session and round_no > 1:
        cmd += ["--resume", grok_session]
    else:
        cmd += ["--session-id", grok_session]
    for item in attachments:
        if item:
            cmd += ["--attachment", item]
    if attachment_list:
        cmd += ["--attachment-list", attachment_list]
    if model:
        cmd += ["--model", model]
    if allow_media or media_re.search(spec):
        cmd += ["--allow-media"]
    if allow_mcp:
        cmd += ["--allow-mcp"]
    if allow_web:
        cmd += ["--allow-web"]
    if allow_outside_paths:
        cmd += ["--allow-outside-paths"]
    if allow_file:
        cmd += ["--allow-command-file", allow_file]
    if dangerous:
        cmd += ["--dangerously-skip-permissions"]
    try:
        known_hooks_paths = git_effective_hooks_path(root)
        guard_before = git_guard_state(root, known_hooks_paths)
    except Exception as exc:
        print("GROK: git guard: cannot record the Git control files: %s" % exc, file=sys.stderr)
        print("[GROK_GIT_GUARD_FAILED] The state of the files that control Git execution could not be recorded, so grok was not started and no further git command was run. %s" % exc)
        sys.exit(7)
    wrapper = run_bash("grok-wrapper.sh", *cmd, with_key=True)
    try:
        guard_changes = compare_git_guard(guard_before, git_guard_state(root, known_hooks_paths))
    except Exception as exc:
        guard_changes = ["unverifiable: %s" % exc]
    try:
        helper_changes = compare_git_guard(json.loads(helper_before_json), helper_dir_state(here))
    except Exception as exc:
        helper_changes = ["unverifiable: %s" % exc]
    if guard_changes or helper_changes:
        mark_details = []
        if helper_changes:
            for change in helper_changes:
                print("GROK: helper guard: %s" % change, file=sys.stderr)
            if helper_changes[0].startswith("unverifiable:"):
                print("[GROK_HELPER_CHANGED] Could not confirm that the helper's own scripts in %s are unchanged, so grok-verify was not started (no verification, no session update; the working tree was left as is). %s" % (here, helper_changes[0]))
            else:
                print("[GROK_HELPER_CHANGED] Files in the helper's own directory %s changed during the run, so grok-verify was not started (no verification, no session update; the changes were left as they are). Changed: %s" % (here, "; ".join(helper_changes)))
            mark_details += ["helper: " + change for change in helper_changes]
        if guard_changes:
            for change in guard_changes:
                print("GROK: git guard: %s" % change, file=sys.stderr)
            if guard_changes[0].startswith("unverifiable:"):
                print("[GROK_GIT_CONFIG_CHANGED] Could not confirm that the files that control Git execution are unchanged, so no git command was run (no verification, no session update; the working tree was left as is). %s" % guard_changes[0])
            else:
                print("[GROK_GIT_CONFIG_CHANGED] Files that control Git execution changed during the run, so no git command was run (no verification, no session update; the working tree was left as is). Changed: " + "; ".join(guard_changes))
            mark_details += ["git: " + change for change in guard_changes]
        write_pending_mark(root, common_dir, "GROK_HELPER_CHANGED" if helper_changes else "GROK_GIT_CONFIG_CHANGED", mark_details)
        sys.exit(6)
    verify = run_bash("grok-verify.sh", "check", "--repo", root, "--snapshot", snapshot)
    session_write_failed = False
    if session:
        final_dirty = dirty_paths()
        by_lower = {}
        for item in list(owned) + final_dirty:
            by_lower.setdefault(item.lower(), item)
        new_owned = sorted(by_lower.values())
        try:
            write_session(session_path, snapshot, round_no, new_owned, grok_session)
            print(f"[GROK_SESSION] round={round_no} owned={len(new_owned)} path={session_path}")
        except OSError:
            session_write_failed = True
    if session_write_failed:
        print(f"[GROK_IMPLEMENT_ERROR] Could not update session file {session_path} (wrapper_exit={wrapper.returncode} verify_exit={verify.returncode})", file=sys.stderr)
        sys.exit(4)
    if verify.returncode != 0:
        fail("Post-execution verification failed. Changes were not rolled back.", verify.returncode)
    if wrapper.returncode != 0:
        fail(f"Grok run failed with exit code {wrapper.returncode}. See the wrapper output above.", wrapper.returncode)
finally:
    if not session:
        try:
            os.remove(snapshot)
        except OSError:
            pass
    try:
        os.remove(prompt_path)
    except OSError:
        pass
PY
