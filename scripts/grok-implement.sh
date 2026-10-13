#!/usr/bin/env bash
# Bash port of grok-implement.ps1. Requires python3, git, grok-wrapper.sh and grok-verify.sh.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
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
root="$(git -C "$repo" -c core.excludesFile= rev-parse --show-toplevel 2>/dev/null)" || fail "Target is not a Git working tree"
[[ -n "$root" ]] || fail "Target is not a Git working tree"
command -v python3 >/dev/null 2>&1 || fail "python3 is required"
bash_bin="${BASH:-bash}"
exec python3 - "$here" "$root" "$spec_file" "$model" "$timeout" "$session" "$close_session" "$adopt" "$allow_media" "$allow_mcp" "$bash_bin" "$attachment_list" ${attachments+"${attachments[@]}"} <<'PY'
import atexit, datetime, json, os, re, shutil, subprocess, sys, tempfile, uuid
here, root, spec_file, model, timeout, session, close_session, adopt, allow_media, allow_mcp, bash_bin, attachment_list = sys.argv[1:13]
attachments = sys.argv[13:]
close_session = close_session == "1"
adopt = adopt == "1"
allow_media = allow_media == "1"
allow_mcp = allow_mcp == "1"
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
def run_bash(script, *args):
    return subprocess.run([shutil.which("bash") or bash_bin, os.path.join(here, script), *args])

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

prompt_path = os.path.join(tempfile.gettempdir(), f"grok-impl-prompt-{uuid.uuid4().hex}.txt")
try:
    spec = open(spec_file, encoding="utf-8-sig").read()
    safety = open(os.path.join(here, "grok-implement-safety.txt"), encoding="utf-8-sig").read()
    with open(prompt_path, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(safety + "\n\n---\n\n" + spec)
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
    wrapper = run_bash("grok-wrapper.sh", *cmd)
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
