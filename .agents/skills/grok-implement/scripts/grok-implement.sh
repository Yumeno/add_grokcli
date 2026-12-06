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
allow_web=0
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
# Validate shell opt-in before git, snapshot, or lock. The wrapper owns the real checks.
# A value it must reject is passed through unchanged. An unexpected acceptance is still refused.
shell_opt_in=0
[[ "$allow_command_set" -eq 1 || "$allow_command_file_set" -eq 1 || "$dangerous" -eq 1 ]] && shell_opt_in=1
if [[ "$close_session" -eq 1 && ( "$shell_opt_in" -eq 1 || "$allow_web" -eq 1 ) ]]; then
    fail "--allow-command, --allow-command-file, --dangerously-skip-permissions and --allow-web cannot be combined with --close-session."
fi
allow_run_file=""
allow_passthrough=0
cleanup_allow() { [[ -n "${allow_run_file:-}" ]] && rm -f -- "$allow_run_file"; }
trap cleanup_allow EXIT
if [[ "$shell_opt_in" -eq 1 ]]; then
    command -v python3 >/dev/null 2>&1 || fail "python3 is required"
    allow_prep="$(python3 - "$allow_command_set" "$allow_command" "$allow_command_file_set" "$allow_command_file" <<'PY'
import os, sys, unicodedata, uuid, tempfile
cmd_set, cmd, file_set, file_path = sys.argv[1:5]
cmd_set = cmd_set == "1"
file_set = file_set == "1"
def bad_text(value):
    if "\ufeff" in value:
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
    if cmd_set and body.startswith("\ufeff"):
        body = body[1:]
    temp_text += body
path = os.path.join(tempfile.gettempdir(), "grok-allow-" + uuid.uuid4().hex + ".txt")
with open(path, "w", encoding="utf-8", newline="") as handle:
    handle.write(temp_text)
print(path)
PY
)" || fail "Could not prepare the allow-command file."
    validate_args=()
    if [[ "$allow_prep" == "PASSTHROUGH" ]]; then
        allow_passthrough=1
        [[ "$allow_command_set" -eq 1 ]] && validate_args+=(--allow-command "$allow_command")
        [[ "$allow_command_file_set" -eq 1 ]] && validate_args+=(--allow-command-file "$allow_command_file")
    else
        allow_run_file="$allow_prep"
        validate_args+=(--allow-command-file "$allow_run_file")
    fi
    [[ "$dangerous" -eq 1 ]] && validate_args+=(--dangerously-skip-permissions)
    set +e
    bash "$here/grok-wrapper.sh" --validate-exec-opt-in-only ${validate_args+"${validate_args[@]}"}
    validate_code=$?
    set -e
    if [[ "$validate_code" -ne 0 ]]; then
        exit "$validate_code"
    fi
    if [[ "$allow_passthrough" -eq 1 ]]; then
        fail "The allow command options were not accepted."
    fi
fi
root="$(git -C "$repo" -c core.excludesFile= rev-parse --show-toplevel 2>/dev/null)" || fail "Target is not a Git working tree"
[[ -n "$root" ]] || fail "Target is not a Git working tree"
command -v python3 >/dev/null 2>&1 || fail "python3 is required"
bash_bin="${BASH:-bash}"
# exec replaces this process, so the EXIT trap must not delete the allow file the child still needs.
trap - EXIT
exec python3 - "$here" "$root" "$spec_file" "$model" "$timeout" "$session" "$close_session" "$adopt" "$allow_media" "$allow_mcp" "$allow_web" "$dangerous" "$allow_run_file" "$bash_bin" "$attachment_list" ${attachments+"${attachments[@]}"} <<'PY'
import atexit, datetime, hashlib, json, os, re, shutil, stat, subprocess, sys, tempfile, uuid
here, root, spec_file, model, timeout, session, close_session, adopt, allow_media, allow_mcp, allow_web, dangerous, allow_file, bash_bin, attachment_list = sys.argv[1:16]
attachments = sys.argv[16:]
close_session = close_session == "1"
adopt = adopt == "1"
allow_media = allow_media == "1"
allow_mcp = allow_mcp == "1"
allow_web = allow_web == "1"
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

def _guard_space(ch):
    return ch in (" ", "\t", "\n", "\r")
def _config_includes(text):
    # Mirrors git's config.c the same way grok-implement.ps1 does. includeIf conditions are not evaluated.
    n = len(text)
    i = 0
    isinc = False
    result = []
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
        quote = False
        spaces = 0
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
                    spaces += 1
                continue
            if not quote and c in (";", "#"):
                comment = True
                continue
            while spaces > 0:
                val.append(" ")
                spaces -= 1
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
                continue
            if c == '"':
                quote = not quote
                continue
            val.append(c)
        if isinc and key == "path":
            result.append("".join(val))
    return result
def _resolve_include(value, source):
    if not value:
        raise RuntimeError("empty include path")
    if value.startswith("~/"):
        home = os.environ.get("HOME") or os.environ.get("USERPROFILE")
        if not home:
            raise RuntimeError("no home directory for include path %s" % value)
        return os.path.abspath(os.path.join(home, value[2:]))
    if value.startswith("~"):
        raise RuntimeError("unsupported include path (~user): %s" % value)
    if value.startswith("%(prefix)/"):
        raise RuntimeError("unsupported include path (%(prefix)): %s" % value)
    path = value.replace("/", os.sep)
    if not os.path.isabs(path):
        path = os.path.join(os.path.dirname(source), path)
    return os.path.abspath(path)
def _hash_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    text = digest.hexdigest()
    if len(text) != 64:
        raise RuntimeError("hash failed: %s" % path)
    return "file " + text
def _guard_entry(path):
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
    return _hash_file(path)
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
def _add_config(state, path, depth, ctx):
    if depth > 10:
        raise RuntimeError("config include nesting is deeper than 10 at %s" % path)
    full = os.path.abspath(path)
    if full in ctx["stack"]:
        raise RuntimeError("config include cycle at %s" % path)
    if full in ctx["done"]:
        return
    ctx["stack"].add(full)
    raw = open(path, "rb").read()
    text = raw.decode("utf-8", "replace").replace("\r\n", "\n")
    if text.startswith("\ufeff"):
        text = text[1:]
    try:
        includes = _config_includes(text)
    except RuntimeError as exc:
        raise RuntimeError("cannot parse config file %s: %s" % (path, exc))
    for value in includes:
        try:
            target = _resolve_include(value, path)
        except RuntimeError as exc:
            raise RuntimeError("cannot resolve include path '%s' in %s: %s" % (value, path, exc))
        if not os.path.lexists(target):
            state[target] = "missing"
            continue
        if is_link(target):
            state[target] = _guard_entry(target)
            try:
                followed = os.stat(target)
            except OSError:
                state[target + " (link content)"] = "missing"
                continue
            if stat.S_ISDIR(followed.st_mode):
                raise RuntimeError("included path is not a file: %s" % target)
            state[target + " (link content)"] = _hash_file(target)
            _add_config(state, target, depth + 1, ctx)
        elif os.path.isdir(target):
            raise RuntimeError("included path is not a file: %s" % target)
        else:
            state[target] = _guard_entry(target)
            _add_config(state, target, depth + 1, ctx)
    ctx["stack"].discard(full)
    ctx["done"].add(full)
def _guard_tree(state, directory):
    for name in os.listdir(directory):
        path = os.path.join(directory, name)
        if is_link(path) or not os.path.isdir(path):
            state[path] = _guard_entry(path)
        else:
            _guard_tree(state, path)
def _resolve_dir(base, value):
    path = value
    if not os.path.isabs(path):
        path = os.path.join(base, path)
    return os.path.abspath(path)
def git_guard_state(repo_root):
    state = {}
    ctx = {"stack": set(), "done": set()}
    dot = os.path.join(repo_root, ".git")
    git_dir = dot
    if not (os.path.isdir(dot) and not is_link(dot)):
        _add_file_entry(state, dot + " (gitdir file)", dot)
        text = open(dot, "rb").read().decode("utf-8", "replace")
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
        common_text = open(common_file, "rb").read().decode("utf-8", "replace").strip()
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
                _add_file_entry(state, path, path)
                _add_config(state, os.path.abspath(path), 0, ctx)
    hooks = os.path.join(common, "hooks")
    if os.path.lexists(hooks):
        if is_link(hooks) or not os.path.isdir(hooks):
            state[hooks] = _guard_entry(hooks)
        else:
            state[hooks] = "dir"
            _guard_tree(state, hooks)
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
        parts.append("許可されたコマンドは、依頼の検証に必要な範囲でだけ実行する。実行した場合は結果を報告し、実行しなかった・できなかったものは `### Verification Plan` に書く。")
        parts.append("第 1〜4 項の制約(対象リポジトリ外の変更、`.git`・認証情報・`.env` の変更、破壊的 Git 操作、commit、push、PR 作成、依存追加)は変わらない。許可されたコマンドの実行を口実にこれらを行わない。")
        addendum = "\n".join(parts)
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
    if allow_file:
        cmd += ["--allow-command-file", allow_file]
    if dangerous:
        cmd += ["--dangerously-skip-permissions"]
    try:
        guard_before = git_guard_state(root)
    except Exception as exc:
        print("GROK: git guard: cannot record the Git control files: %s" % exc, file=sys.stderr)
        print("[GROK_GIT_GUARD_FAILED] The state of the files that control Git execution could not be recorded, so grok was not started and no further git command was run. %s" % exc)
        sys.exit(7)
    wrapper = run_bash("grok-wrapper.sh", *cmd)
    try:
        guard_changes = compare_git_guard(guard_before, git_guard_state(root))
    except Exception as exc:
        guard_changes = ["unverifiable: %s" % exc]
    if guard_changes:
        for change in guard_changes:
            print("GROK: git guard: %s" % change, file=sys.stderr)
        print("[GROK_GIT_CONFIG_CHANGED] Files that control Git execution changed during the run, so no git command was run (no verification, no session update; the working tree was left as is). Changed: " + "; ".join(guard_changes))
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
