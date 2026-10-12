#!/usr/bin/env bash
# Import a Grok Imagine file from the session directory into a Git repository.
set -euo pipefail
cmd="${1:-}"
shift || true
repo=""
source_path=""
destination=""
session_id=""
overwrite=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo) repo="${2:-}"; shift 2 ;;
        --source) source_path="${2:-}"; shift 2 ;;
        --destination) destination="${2:-}"; shift 2 ;;
        --session-id) session_id="${2:-}"; shift 2 ;;
        --overwrite) overwrite=1; shift ;;
        *) printf '[GROK_ARTIFACT_ERROR] Unknown argument: %s\n' "$1"; exit 1 ;;
    esac
done
[[ "$cmd" == "import" ]] || { printf '[GROK_ARTIFACT_ERROR] Command must be import\n'; exit 1; }
exec python3 - "$repo" "$source_path" "$destination" "$session_id" "$overwrite" <<'PY'
import hashlib, os, pathlib, re, shutil, sys
repo, source, destination, session_id, overwrite = sys.argv[1:]
overwrite = overwrite == "1"
MAX_DIM, MAX_PIXELS, MAX_VIDEO = 8192, 64_000_000, 512 * 1024 * 1024

def fail(message):
    print(f"[GROK_ARTIFACT_ERROR] {message}")
    raise SystemExit(1)

def real(path):
    return os.path.realpath(path)

if "\n" in source or "\r" in source or "\n" in destination or "\r" in destination:
    fail("path contains a line break")
if not re.fullmatch(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}", session_id):
    fail(f"Invalid session id: {session_id}")
if not os.path.isdir(repo):
    fail(f"Repository not found: {repo}")
import subprocess
done = subprocess.run(["git", "-C", repo, "-c", "core.excludesFile=", "rev-parse", "--show-toplevel"], capture_output=True, text=True)
if done.returncode != 0 or not done.stdout.strip():
    fail(f"Not a Git repository: {repo}")
root = real(done.stdout.strip())
sessions = os.environ.get("GROK_SESSIONS_DIR") or os.path.join(os.path.expanduser("~"), ".grok", "sessions")
if not os.path.isdir(sessions):
    fail(f"Sessions directory not found: {sessions}")
sessions = real(sessions)
if not os.path.isfile(source):
    fail(f"Source not found: {source}")
current = source
while True:
    if os.path.islink(current):
        fail("Source path must not contain a link")
    parent = os.path.dirname(current)
    if not parent or parent == current:
        break
    current = parent
source_real = real(source)
prefix = sessions.rstrip("/\\") + os.sep
if not source_real.lower().startswith(prefix.lower()):
    fail("Source is not inside the Grok sessions directory")
parts = source_real[len(prefix):].split(os.sep)
if len(parts) != 4 or parts[1].lower() != session_id.lower() or parts[2] not in ("images", "videos"):
    fail(f"Source is not images or videos directly under session {session_id}")
data = pathlib.Path(source_real).read_bytes()
if not data:
    fail(f"Source file is empty: {source}")
kind, width, height = None, 0, 0
if parts[2] == "images" and data.startswith(b"\x89PNG\r\n\x1a\n") and len(data) >= 24 and data[12:16] == b"IHDR":
    kind = "png"
    width = int.from_bytes(data[16:20], "big")
    height = int.from_bytes(data[20:24], "big")
elif parts[2] == "images" and data.startswith(b"\xff\xd8\xff"):
    kind = "jpeg"
    pos = 2
    found = False
    while pos + 2 <= len(data):
        if data[pos] != 0xFF:
            pos += 1
            continue
        marker = data[pos + 1]
        if marker == 0xFF:
            pos += 1
            continue
        if 0xD0 <= marker <= 0xD7 or marker in (0x01, 0xD8):
            pos += 2
            continue
        if marker in (0xD9, 0xDA):
            break
        if pos + 4 > len(data):
            fail("could not read image dimensions")
        seg_len = int.from_bytes(data[pos + 2:pos + 4], "big")
        if seg_len < 2 or pos + 2 + seg_len > len(data):
            fail("could not read image dimensions")
        if 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC):
            height = int.from_bytes(data[pos + 5:pos + 7], "big")
            width = int.from_bytes(data[pos + 7:pos + 9], "big")
            found = True
            break
        pos += 2 + seg_len
    if not found:
        fail("could not read image dimensions")
elif parts[2] == "videos" and len(data) >= 12 and data[4:8] == b"ftyp":
    kind = "mp4"
    if len(data) > MAX_VIDEO:
        fail("video is larger than the import guard")
else:
    fail("unsupported or unrecognized media content")
if kind != "mp4" and (width <= 0 or height <= 0 or width > MAX_DIM or height > MAX_DIM or width * height > MAX_PIXELS):
    fail(f"image dimensions out of range: {width}x{height}")
dest = destination if os.path.isabs(destination) else os.path.join(root, destination)
parent = os.path.dirname(dest)
if not parent or not os.path.isdir(parent):
    fail(f"Destination parent directory does not exist: {parent}")
parent_real = real(parent)
name = os.path.basename(dest)
dest_resolved = os.path.join(parent_real, name)
root_prefix = root.rstrip("/\\") + os.sep
if not dest_resolved.lower().startswith(root_prefix.lower()):
    fail(f"Destination must be inside the repository: {destination}")
rel = dest_resolved[len(root_prefix):].replace("\\", "/")
base = os.path.basename(rel)
if rel == ".git" or rel.startswith(".git/") or base == ".env" or base.startswith(".env.") or base.lower().endswith((".pem", ".key", ".p12", ".pfx")):
    fail(f"Destination is a protected path: {rel}")
ext = os.path.splitext(name)[1].lower()
ok = (kind == "png" and ext == ".png") or (kind == "jpeg" and ext in (".jpg", ".jpeg")) or (kind == "mp4" and ext == ".mp4")
if not ok:
    fail(f"destination extension does not match media type {kind}")
if os.path.lexists(dest_resolved) and not overwrite:
    fail(f"Destination already exists: {rel}")
digest = hashlib.sha256(data).hexdigest()
temp = os.path.join(parent_real, ".grok-artifact-" + os.urandom(8).hex() + ".tmp")
pathlib.Path(temp).write_bytes(data)
if hashlib.sha256(pathlib.Path(temp).read_bytes()).hexdigest() != digest:
    os.remove(temp)
    fail("Copied file hash does not match source")
os.replace(temp, dest_resolved)
print(f"[GROK_ARTIFACT_OK] type={kind} width={width} height={height} bytes={len(data)} sha256={digest} source={source_real} destination={rel}")
PY
