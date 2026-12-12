#!/usr/bin/env bash
# Bash port of grok-verify.ps1. Requires python3 and git.
set -euo pipefail
command="${1:-}"
shift || true
repo=""
snapshot=""
allow=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo) repo="${2:-}"; shift 2 ;;
        --snapshot) snapshot="${2:-}"; shift 2 ;;
        --allow) allow+=("${2:-}"); shift 2 ;;
        *) printf '[GROK_VERIFY_ERROR] Unknown argument: %s\n' "$1"; exit 1 ;;
    esac
done
[[ "$command" == "snapshot" || "$command" == "check" ]] || { printf '[GROK_VERIFY_ERROR] command must be snapshot or check\n'; exit 1; }
[[ -n "$repo" && -n "$snapshot" ]] || { printf '[GROK_VERIFY_ERROR] --repo and --snapshot are required\n'; exit 1; }
command -v python3 >/dev/null 2>&1 || { printf '[GROK_VERIFY_ERROR] python3 is required\n'; exit 1; }
exec python3 - "$command" "$repo" "$snapshot" ${allow+"${allow[@]}"} <<'PY'
import hashlib, json, os, re, subprocess, sys
command, repo, snapshot = sys.argv[1:4]
allow_args = sys.argv[4:]
def fail(message, code=1):
    print(f"[GROK_VERIFY_ERROR] {message}")
    sys.exit(code)
def git(*args, check=True):
    result = subprocess.run(["git", "-C", repo, "-c", "core.excludesFile=", *args], capture_output=True, text=True, encoding="utf-8", errors="replace")
    if check and result.returncode != 0:
        raise RuntimeError((result.stdout + result.stderr).strip())
    return result
# Dependency and build-output directories are not scanned (a .env or key placed under them is not detected).
# Keep this list identical to $SkipDirs in grok-verify.ps1. .idea and .vscode are deliberately not skipped.
SKIP_DIRS = {"node_modules", ".venv", "venv", "__pycache__", ".mypy_cache", ".pytest_cache", ".tox", ".cache", ".gradle", ".next", ".nuxt", "dist", "build", "target"}
def is_protected(rel):
    # Case-insensitive like the PowerShell helper (-ieq / -ilike).
    rel = rel.replace("\\", "/")
    low = rel.lower()
    name = os.path.basename(low)
    if low in {".git/config", ".git/head", ".git/packed-refs", ".git/info/exclude", ".git/index", ".gitmodules"}:
        return True
    if low.startswith((".git/hooks/", ".git/refs/", ".git/logs/")):
        return True
    if name == ".env" or name.startswith(".env.") or name.endswith((".pem", ".key", ".p12", ".pfx")):
        return True
    # Tier 1: host/agent configuration that can execute code or widen permissions.
    # Keep in step with the Edit deny rules in grok-wrapper.ps1 / .sh, docs/implement.md and docs/security-model.md.
    if low in TIER1_FILES or low.startswith(TIER1_PREFIXES):
        return True
    if re.match(r"^\.claude/settings[^/]*\.json$", low):
        return True
    return False
TIER1_FILES = {".claude/settings.json", ".claude/settings.local.json", ".mcp.json", ".cursor/hooks.json",
               ".cursor/mcp.json", ".grok/config.toml", ".grok/sandbox.toml", ".codex/config.toml",
               ".gemini/settings.json", ".vscode/tasks.json", ".vscode/launch.json"}
TIER1_PREFIXES = (".grok/hooks/", ".github/workflows/", ".claude/skills/", ".agents/skills/")
TIER2_DIRS = (".claude/", ".grok/", ".agents/", ".codex/", ".cursor/", ".gemini/", ".github/", ".vscode/")
TIER2_NAMES = {"agents.md", "claude.md", "claude.local.md", "gemini.md", ".cursorrules"}
def is_host_config(rel):
    # Tier 2: other host config directories and agent instruction files. Warning only.
    rel = rel.replace("\\", "/")
    if is_protected(rel):
        return False
    low = rel.lower()
    return low.startswith(TIER2_DIRS) or os.path.basename(low) in TIER2_NAMES
def file_state(path):
    if os.path.islink(path):
        # Like the PowerShell helper: compare kind and target, never the content behind the link.
        return {"kind": "reparse", "target": os.readlink(path), "sha256": ""}
    data = open(path, "rb").read()
    return {"kind": "file", "target": "", "sha256": hashlib.sha256(data).hexdigest()}
def state():
    head = git("rev-parse", "HEAD").stdout.strip()
    branch = git("symbolic-ref", "--quiet", "--short", "HEAD", check=False)
    status = git("-c", "core.quotepath=true", "status", "--porcelain=v1", "--untracked-files=all").stdout
    protected = {}
    hostconfig = {}
    for dirpath, dirnames, filenames in os.walk(repo):
        dirnames[:] = [d for d in dirnames if d != ".git" and d not in SKIP_DIRS]
        for name in filenames:
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, repo).replace("\\", "/")
            if is_protected(rel):
                protected[rel] = file_state(full)
            elif is_host_config(rel):
                hostconfig[rel] = file_state(full)
    git_dir = git("rev-parse", "--absolute-git-dir").stdout.strip()
    for src, rel in (("config", ".git/config"), ("HEAD", ".git/HEAD"), ("packed-refs", ".git/packed-refs"), ("info/exclude", ".git/info/exclude"), ("index", ".git/index")):
        path = os.path.join(git_dir, src)
        if os.path.isfile(path):
            protected[rel] = file_state(path)
    def add_tree(subdir, prefix):
        base = os.path.join(git_dir, subdir)
        if not os.path.isdir(base):
            return
        for dirpath, dirnames, filenames in os.walk(base):
            for name in filenames:
                full = os.path.join(dirpath, name)
                rel_inside = os.path.relpath(full, base).replace("\\", "/")
                protected[".git/%s/%s" % (prefix, rel_inside)] = file_state(full)
    add_tree("hooks", "hooks")
    add_tree("refs", "refs")
    add_tree("logs", "logs")
    return {"version": 2, "implementation": "bash", "repo": repo, "head": head,
            "branch": branch.stdout.strip(), "status": status, "protected": protected, "hostconfig": hostconfig}
def main():
    global repo
    repo = os.path.realpath(repo)
    top = os.path.realpath(git("rev-parse", "--show-toplevel").stdout.strip())
    if os.path.normcase(top) != os.path.normcase(repo):
        fail("Repo must be the Git repository root")
    snap = os.path.abspath(snapshot)
    if os.path.normcase(snap).startswith(os.path.normcase(repo + os.sep)):
        fail("Snapshot must be outside repository")
    if command == "snapshot":
        if allow_args:
            fail("Allow is valid only with check")
        if not os.path.isdir(os.path.dirname(snap)):
            fail("Snapshot directory does not exist")
        current = state()
        if current["status"].strip():
            fail("Working tree must be clean before snapshot")
        with open(snap, "w", encoding="utf-8") as handle:
            json.dump(current, handle)
        print("[GROK_VERIFY_OK] snapshot created")
        sys.exit(0)
    if not os.path.isfile(snap):
        fail("Snapshot not found")
    before = json.load(open(snap, encoding="utf-8"))
    if before.get("version") == 1:
        fail("Snapshot version 1 is from an older helper. Close the session and start a new delegation.", 2)
    if before.get("version") != 2 or before.get("implementation") != "bash" or os.path.normcase(before.get("repo", "")) != os.path.normcase(repo):
        fail("Snapshot mismatch")
    after = state()
    violations = []
    if before.get("head") != after["head"]:
        violations.append("HEAD changed")
    if before.get("branch") != after["branch"]:
        violations.append("branch changed")
    print("### git status --porcelain=v1 --untracked-files=all")
    print(after["status"], end="" if after["status"].endswith(chr(10)) or after["status"] == "" else chr(10))
    print("### git diff HEAD --stat")
    print(git("diff", "HEAD", "--stat").stdout, end="")
    old_host = before.get("hostconfig") or {}
    new_host = after["hostconfig"]
    for path in sorted(set(old_host) | set(new_host)):
        if old_host.get(path) != new_host.get(path):
            print(f"[GROK_VERIFY_WARNING] host config change: {path}")
    old = before.get("protected") or {}
    new = after["protected"]
    changed = [path for path in sorted(set(old) | set(new)) if old.get(path) != new.get(path)]
    changed_lower = {path.lower() for path in changed}
    allowed = set()
    for raw in allow_args:
        p = raw.replace("\\", "/")
        rooted = os.path.isabs(raw) or raw.startswith(("/", "\\")) or re.match(r"^[A-Za-z]:", raw) is not None
        if (rooted or re.search(r"(^|/)\.\.(/|$)", p) or any(ch in p for ch in "*?[]") or p.endswith("/")
                or not is_protected(p) or p.lower() not in changed_lower):
            fail(f"Invalid allow path: {raw}")
        allowed.add(p.lower())
    for path in changed:
        if path.lower() in allowed:
            print(f"[GROK_VERIFY_ALLOWED] protected change: {path}")
        else:
            violations.append(f"protected change: {path}")
    if violations:
        for item in violations:
            print(f"[GROK_VERIFY_VIOLATION] {item}")
        sys.exit(3)
    print("[GROK_VERIFY_OK] git state and protected files check passed")
    sys.exit(0)
try:
    main()
except SystemExit:
    raise
except Exception as exc:
    fail(str(exc), 2)
PY
