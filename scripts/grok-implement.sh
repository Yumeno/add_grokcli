#!/usr/bin/env bash
# Bash port of grok-implement.ps1. Requires python3, git, and grok-wrapper.sh.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
spec_file=""
repo=""
model=""
timeout="600"
session=""
close_session=0
adopt=0
allow_media=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --spec-file) spec_file="${2:-}"; shift 2 ;;
        --repo) repo="${2:-}"; shift 2 ;;
        --model) model="${2:-}"; shift 2 ;;
        --timeout) timeout="${2:-}"; shift 2 ;;
        --session) session="${2:-}"; shift 2 ;;
        --close-session) close_session=1; shift ;;
        --adopt-changes) adopt=1; shift ;;
        --allow-media) allow_media=1; shift ;;
        *) printf '[GROK_IMPLEMENT_ERROR] Unknown argument: %s\n' "$1"; exit 1 ;;
    esac
done
fail() { printf '[GROK_IMPLEMENT_ERROR] %s\n' "$1"; printf 'Error: %s\n' "$1" >&2; exit "${2:-1}"; }
[[ "$close_session" -eq 1 && -z "$session" ]] && fail "--close-session requires --session."
[[ "$close_session" -eq 1 && -n "$spec_file" ]] && fail "--close-session cannot be combined with --spec-file."
[[ "$adopt" -eq 1 && ( -z "$session" || "$close_session" -eq 1 ) ]] && fail "--adopt-changes is only valid when continuing a session."
[[ "$close_session" -eq 0 && -z "$spec_file" ]] && fail "--spec-file is required unless --close-session is given."
[[ -n "$spec_file" && ! -f "$spec_file" ]] && fail "Spec file not found: $spec_file"
[[ -d "$repo" ]] || fail "Repository not found: $repo"
root="$(git -C "$repo" -c core.excludesFile= rev-parse --show-toplevel)" || fail "Target is not a Git working tree"
root="$(cd "$root" && pwd -P)"
command -v python3 >/dev/null 2>&1 || fail "python3 is required"
exec python3 - "$here" "$root" "$spec_file" "$model" "$timeout" "$session" "$close_session" "$adopt" "$allow_media" <<'PY'
import json, os, re, subprocess, sys, tempfile, uuid
here, root, spec_file, model, timeout, session, close_session, adopt, allow_media = sys.argv[1:]
close_session = close_session == "1"
adopt = adopt == "1"
allow_media = allow_media == "1"
media_re = re.compile(
    r"(画像生成|画像編集|動画生成|動画編集|image_gen|image_edit|image_to_video|reference_to_video|"
    r"\b(?:t2i|i2i|r2i|t2v|i2v|r2v)\b|grok imagine|imagine-spec|静止画|動画を(?:作|生成|編集)|"
    r"generate (?:an? )?image|edit (?:the |an? )?image|generate (?:a )?video|edit (?:the |a )?video|"
    r"image to video|text to image|text to video)",
    re.IGNORECASE,
)
def fail(message, code=1):
    print(f"[GROK_IMPLEMENT_ERROR] {message}")
    print(f"Error: {message}", file=sys.stderr)
    sys.exit(code)
def git(*args):
    result = subprocess.run(["git", "-C", root, "-c", "core.excludesFile=", *args], capture_output=True)
    if result.returncode != 0:
        fail("Could not read Git status")
    return result.stdout.decode("utf-8", "surrogateescape")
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
if session:
    session_path = os.path.abspath(session)
    if os.path.commonpath([root, session_path]) == root:
        fail(f"Session file must be outside the repository: {session}")
    sidecar = session_path + ".snapshot"
    if close_session:
        if not os.path.isfile(session_path):
            fail(f"Session file not found: {session}")
        os.remove(session_path)
        if os.path.exists(sidecar):
            os.remove(sidecar)
        print(f"[GROK_SESSION] closed path={session_path}")
        sys.exit(0)
else:
    session_path = ""
    sidecar = ""
if session and os.path.isfile(session_path):
    data = json.load(open(session_path, encoding="utf-8"))
    if data.get("version") != 1 or os.path.normcase(data.get("repo", "")) != os.path.normcase(root):
        fail("Session file is invalid.")
    grok_session = data["grok_session"]
    owned = list(data.get("owned") or [])
    outside = [path for path in dirty_paths() if path not in owned]
    if outside and not adopt:
        fail("Working tree has changes outside this delegation session: " + ",".join(outside))
    if outside and adopt:
        owned = sorted(set(owned + outside))
        print(f"[GROK_SESSION] adopted={len(outside)} paths={','.join(outside)}")
    round_no = int(data["round"]) + 1
    snapshot = sidecar
else:
    if adopt:
        fail("--adopt-changes is only valid when continuing a session.")
    if git("status", "--porcelain=v1", "--untracked-files=all").strip():
        fail("Working tree is not clean. Commit or stash changes before delegation.")
    grok_session = str(uuid.uuid4())
    owned = []
    round_no = 1
    if session:
        snapshot = sidecar
        if os.path.exists(snapshot):
            fail(f"Session snapshot already exists: {snapshot}")
    else:
        snapshot = os.path.join(tempfile.gettempdir(), f"grok-verify-{uuid.uuid4().hex}.json")
    verify = subprocess.run(["bash", os.path.join(here, "grok-verify.sh"), "snapshot", "--repo", root, "--snapshot", snapshot])
    if verify.returncode != 0:
        fail("Could not create pre-execution snapshot.", verify.returncode)
    if session:
        json.dump({"version": 1, "repo": root, "snapshot": snapshot, "round": 1, "owned": [], "grok_session": grok_session}, open(session_path, "w", encoding="utf-8"))
spec = open(spec_file, encoding="utf-8").read()
safety = open(os.path.join(here, "grok-implement-safety.txt"), encoding="utf-8").read()
prompt_path = os.path.join(tempfile.gettempdir(), f"grok-impl-prompt-{uuid.uuid4().hex}.txt")
open(prompt_path, "w", encoding="utf-8").write(safety + "\n\n---\n\n" + spec)
cmd = ["bash", os.path.join(here, "grok-wrapper.sh"), "--mode", "implement", "--prompt-file", prompt_path, "--workdir", root, "--timeout", timeout]
if session and round_no > 1:
    cmd += ["--resume", grok_session]
else:
    cmd += ["--session-id", grok_session]
if model:
    cmd += ["--model", model]
if allow_media or media_re.search(spec):
    cmd += ["--allow-media"]
wrapper = subprocess.run(cmd)
verify = subprocess.run(["bash", os.path.join(here, "grok-verify.sh"), "check", "--repo", root, "--snapshot", snapshot])
if session:
    owned = sorted(set(owned + dirty_paths()))
    json.dump({"version": 1, "repo": root, "snapshot": snapshot, "round": round_no, "owned": owned, "grok_session": grok_session}, open(session_path, "w", encoding="utf-8"))
    print(f"[GROK_SESSION] round={round_no} owned={len(owned)} path={session_path}")
else:
    os.remove(snapshot)
os.remove(prompt_path)
if verify.returncode != 0:
    fail("Post-execution verification failed. Changes were not rolled back.", verify.returncode)
if wrapper.returncode != 0:
    fail(f"Grok run failed with exit code {wrapper.returncode}. See the wrapper output above.", wrapper.returncode)
PY
