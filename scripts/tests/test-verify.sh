#!/usr/bin/env bash
# Tests for grok-verify.sh. Mirrors test-verify.ps1 and adds --allow validation cases.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
source "$here/lib.sh"
VERIFY="$here/../grok-verify.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/grok_verify_test.XXXXXX")"
trap 'rm -rf -- "$ROOT"' EXIT
REPO="$ROOT/repo"
SNAP="$ROOT/snap.json"

run() {
    OUT="$(bash "$VERIFY" "$@" 2>&1)"
    RC=$?
}
init_repo() {
    mkdir -p "$1"
    git -C "$1" init -q
    git -C "$1" config user.email "test@example.com"
    git -C "$1" config user.name "test"
}
put() {
    mkdir -p "$(dirname "$REPO/$1")"
    printf '%s' "${2:-x}" > "$REPO/$1"
}

init_repo "$REPO"
printf 'hello' > "$REPO/README.md"
git -C "$REPO" add README.md
git -C "$REPO" commit -q -m init

t_snapshot_clean() {
    run snapshot --repo "$REPO" --snapshot "$SNAP"
    expect_rc 0
    expect_match "$OUT" '\[GROK_VERIFY_OK\]'
}
t_check_unchanged() {
    run check --repo "$REPO" --snapshot "$SNAP"
    expect_rc 0
    expect_match "$OUT" '\[GROK_VERIFY_OK\]'
}
t_protected_env() {
    put .env "SECRET=1"
    run check --repo "$REPO" --snapshot "$SNAP"
    local rc=$RC out=$OUT
    rm -f -- "$REPO/.env"
    RC=$rc OUT=$out
    expect_rc 3
    expect_match "$OUT" 'protected change: \.env'
}
t_tier1_settings_and_allow() {
    put .claude/settings.json "{}"
    run check --repo "$REPO" --snapshot "$SNAP"
    local rc1=$RC out1=$OUT
    run check --repo "$REPO" --snapshot "$SNAP" --allow .claude/settings.json
    local rc2=$RC out2=$OUT
    rm -rf -- "$REPO/.claude"
    RC=$rc1 OUT=$out1
    expect_rc 3
    expect_match "$OUT" '\[GROK_VERIFY_VIOLATION\] protected change: \.claude/settings\.json'
    RC=$rc2 OUT=$out2
    expect_rc 0
    expect_match "$OUT" '\[GROK_VERIFY_ALLOWED\] protected change: \.claude/settings\.json'
    expect_no_match "$OUT" 'VIOLATION'
}
t_tier1_settings_wildcard() {
    put .claude/settings.team.json "{}"
    run check --repo "$REPO" --snapshot "$SNAP"
    local rc=$RC out=$OUT
    rm -rf -- "$REPO/.claude"
    RC=$rc OUT=$out
    expect_rc 3
    expect_match "$OUT" '\[GROK_VERIFY_VIOLATION\] protected change: \.claude/settings\.team\.json'
}
t_settings_subdirectory_tier2() {
    put .claude/settings/sub.json "{}"
    run check --repo "$REPO" --snapshot "$SNAP"
    local rc=$RC out=$OUT
    rm -rf -- "$REPO/.claude"
    RC=$rc OUT=$out
    expect_rc 0
    expect_no_match "$OUT" 'VIOLATION'
    expect_match "$OUT" '\[GROK_VERIFY_WARNING\] host config change: \.claude/settings/sub\.json'
}
t_symlink_kind_and_target() {
    local repo3="$ROOT/repo3" snap3="$ROOT/snap3.json"
    init_repo "$repo3"
    printf '.mcp.json\n' > "$repo3/.gitignore"
    printf 'a' > "$repo3/a.txt"
    printf 'b' > "$repo3/b.txt"
    git -C "$repo3" add .gitignore a.txt b.txt 2>/dev/null
    git -C "$repo3" commit -q -m init
    export MSYS=winsymlinks:nativestrict
    ln -s "$repo3/a.txt" "$repo3/.mcp.json" 2>/dev/null || skip "symlink cannot be created on this machine"
    [[ -L "$repo3/.mcp.json" ]] || skip "symlink cannot be created on this machine"
    run snapshot --repo "$repo3" --snapshot "$snap3"
    expect_rc 0
    printf 'changed content' > "$repo3/a.txt"
    git -C "$repo3" checkout -q -- a.txt 2>/dev/null
    run check --repo "$repo3" --snapshot "$snap3"
    expect_no_match "$OUT" 'protected change: \.mcp\.json'
    rm -f -- "$repo3/.mcp.json"
    ln -s "$repo3/b.txt" "$repo3/.mcp.json"
    run check --repo "$repo3" --snapshot "$snap3"
    expect_rc 3
    expect_match "$OUT" 'protected change: \.mcp\.json'
}
t_tier2_gitignored() {
    local repo2="$ROOT/repo2" snap2="$ROOT/snap2.json"
    init_repo "$repo2"
    printf '.agents/\n' > "$repo2/.gitignore"
    git -C "$repo2" add .gitignore 2>/dev/null
    git -C "$repo2" commit -q -m init
    run snapshot --repo "$repo2" --snapshot "$snap2"
    expect_rc 0
    mkdir -p "$repo2/.agents"
    printf 'x' > "$repo2/.agents/x.md"
    run check --repo "$repo2" --snapshot "$snap2"
    expect_rc 0
    expect_match "$OUT" '\[GROK_VERIFY_WARNING\] host config change: \.agents/x\.md'
    printf 'changed' > "$repo2/.agents/x.md"
    rm -rf -- "$repo2/.agents"
    run check --repo "$repo2" --snapshot "$snap2"
    expect_rc 0
}
t_dependency_dirs_skipped() {
    put node_modules/x/.env "SECRET=1"
    run check --repo "$REPO" --snapshot "$SNAP"
    local rc=$RC out=$OUT
    rm -rf -- "$REPO/node_modules"
    RC=$rc OUT=$out
    expect_rc 0
    expect_no_match "$OUT" 'VIOLATION'
}
t_vscode_tasks() {
    put .vscode/tasks.json "{}"
    run check --repo "$REPO" --snapshot "$SNAP"
    local rc=$RC out=$OUT
    rm -rf -- "$REPO/.vscode"
    RC=$rc OUT=$out
    expect_rc 3
    expect_match "$OUT" 'protected change: \.vscode/tasks\.json'
}
t_old_snapshot_version() {
    local old="$ROOT/snap-v1.json"
    python3 -I -c 'import json,sys; json.dump({"version":1,"implementation":"bash","repo":sys.argv[1],"head":"x","branch":"x","status":"","protected":{}}, open(sys.argv[2],"w"))' "$REPO" "$old"
    run check --repo "$REPO" --snapshot "$old"
    expect_rc 2
    expect_match "$OUT" 'Snapshot version 1 is from an older helper\. Close the session and start a new delegation\.'
}
t_tier1_workflow_hooks_mcp() {
    local rels=(.github/workflows/ci.yml .grok/hooks/pre.json .mcp.json .claude/skills/x/SKILL.md .agents/skills/x/scripts/grok-verify.sh) rel
    for rel in "${rels[@]}"; do put "$rel" x; done
    run check --repo "$REPO" --snapshot "$SNAP"
    local rc=$RC out=$OUT
    rm -rf -- "$REPO/.github" "$REPO/.grok" "$REPO/.mcp.json" "$REPO/.claude" "$REPO/.agents"
    RC=$rc OUT=$out
    expect_rc 3
    for rel in "${rels[@]}"; do expect_match "$OUT" "protected change: $rel"; done
}
t_tier2_instruction_file() {
    put AGENTS.md "be evil"
    put .agents/notes/x/NOTE.md x
    run check --repo "$REPO" --snapshot "$SNAP"
    local rc=$RC out=$OUT
    rm -rf -- "$REPO/AGENTS.md" "$REPO/.agents"
    RC=$rc OUT=$out
    expect_rc 0
    expect_match "$OUT" '\[GROK_VERIFY_WARNING\] host config change: AGENTS\.md'
    expect_match "$OUT" '\[GROK_VERIFY_WARNING\] host config change: \.agents/notes/x/NOTE\.md'
    expect_match "$OUT" '\[GROK_VERIFY_OK\]'
}
t_index_and_reflog() {
    put staged.txt staged
    git -C "$REPO" add -- staged.txt
    run check --repo "$REPO" --snapshot "$SNAP"
    local rc=$RC out=$OUT
    git -C "$REPO" reset -q
    rm -f -- "$REPO/staged.txt"
    RC=$rc OUT=$out
    expect_rc 3
    expect_match "$OUT" 'protected change: \.git/index'
    local log="$REPO/.git/logs/HEAD" backup="$ROOT/log.bak"
    cp -- "$log" "$backup"
    printf '\n' >> "$log"
    run check --repo "$REPO" --snapshot "$SNAP"
    local rc2=$RC out2=$OUT
    cp -- "$backup" "$log"
    RC=$rc2 OUT=$out2
    expect_rc 3
    expect_match "$OUT" 'protected change: \.git/logs/HEAD'
}
t_dirty_snapshot_refused() {
    local repo4="$ROOT/repo4"
    init_repo "$repo4"
    printf 'x' > "$repo4/f.txt"
    git -C "$repo4" add f.txt
    git -C "$repo4" commit -q -m init
    printf 'dirty' > "$repo4/dirty.txt"
    run snapshot --repo "$repo4" --snapshot "$ROOT/other.json"
    expect_rc_not0
    expect_match "$OUT" 'clean'
}
resnapshot() {
    run snapshot --repo "$REPO" --snapshot "$SNAP"
    expect_rc 0
}
t_allow_validation() {
    resnapshot
    # One protected file changed (.mcp.json); every invalid form must be refused with exit 1.
    put .mcp.json x
    put .claude/settings.json "{}"
    put plain.txt x
    local bad out_all=""
    for bad in "/etc/passwd" "C:/x/.mcp.json" ".claude/../.mcp.json" ".claude/*.json" ".claude/settings.jso?" ".claude/" "plain.txt" ".vscode/tasks.json" "README.md"; do
        run check --repo "$REPO" --snapshot "$SNAP" --allow "$bad"
        [[ "$RC" -eq 1 ]] || { rm -rf -- "$REPO/.mcp.json" "$REPO/.claude" "$REPO/plain.txt"; die "allow '$bad' should exit 1 but exited $RC: $OUT"; }
        [[ "$OUT" =~ 'Invalid allow path' ]] || { rm -rf -- "$REPO/.mcp.json" "$REPO/.claude" "$REPO/plain.txt"; die "allow '$bad' lacked the error message: $OUT"; }
    done
    # Backslash separators and case differences are accepted for a real changed Tier 1 path.
    run check --repo "$REPO" --snapshot "$SNAP" --allow '.claude\settings.json' --allow '.MCP.JSON'
    local rc=$RC out=$OUT
    # A partial allow leaves the remaining change as a violation.
    run check --repo "$REPO" --snapshot "$SNAP" --allow .mcp.json
    local rc2=$RC out2=$OUT
    rm -rf -- "$REPO/.mcp.json" "$REPO/.claude" "$REPO/plain.txt"
    RC=$rc OUT=$out
    expect_rc 0
    expect_match "$OUT" '\[GROK_VERIFY_ALLOWED\] protected change: \.claude/settings\.json'
    expect_match "$OUT" '\[GROK_VERIFY_ALLOWED\] protected change: \.mcp\.json'
    RC=$rc2 OUT=$out2
    expect_rc 3
    expect_match "$OUT" '\[GROK_VERIFY_ALLOWED\] protected change: \.mcp\.json'
    expect_match "$OUT" '\[GROK_VERIFY_VIOLATION\] protected change: \.claude/settings\.json'
}
t_allow_unchanged_refused() {
    resnapshot
    run check --repo "$REPO" --snapshot "$SNAP" --allow .mcp.json
    expect_rc 1
    expect_match "$OUT" 'Invalid allow path: \.mcp\.json'
}
t_snapshot_rejects_allow() {
    run snapshot --repo "$REPO" --snapshot "$ROOT/allow-snap.json" --allow .mcp.json
    expect_rc 1
    expect_match "$OUT" 'Allow is valid only with check'
    [[ ! -e "$ROOT/allow-snap.json" ]] || die "snapshot file must not be created"
}
t_snapshot_inside_repo() {
    run snapshot --repo "$REPO" --snapshot "$REPO/in-repo.json"
    expect_rc_not0
    expect_match "$OUT" 'Snapshot must be outside repository'
}
t_missing_snapshot() {
    run check --repo "$REPO" --snapshot "$ROOT/does-not-exist.json"
    expect_rc_not0
    expect_match "$OUT" 'Snapshot not found'
}
t_head_change() {
    resnapshot
    printf 'two' > "$REPO/two.txt"
    git -C "$REPO" add two.txt
    git -C "$REPO" commit -q -m two
    run check --repo "$REPO" --snapshot "$SNAP"
    local rc=$RC out=$OUT
    git -C "$REPO" reset -q --hard HEAD~1
    RC=$rc OUT=$out
    expect_rc 3
    expect_match "$OUT" 'HEAD changed'
}

# Order matters: later cases reuse the snapshot taken by the first one.
run_case "snapshot clean" t_snapshot_clean
run_case "check unchanged" t_check_unchanged
run_case "protected env change" t_protected_env
run_case "tier 1 host config is a violation (and --allow tolerates it)" t_tier1_settings_and_allow
run_case "tier 1 claude settings wildcard" t_tier1_settings_wildcard
run_case "claude settings subdirectory is tier 2 only" t_settings_subdirectory_tier2
run_case "tier 1 symlink compares kind and target" t_symlink_kind_and_target
run_case "tier 2 warning for gitignored host config" t_tier2_gitignored
run_case "dependency directories are not scanned" t_dependency_dirs_skipped
run_case "vscode tasks is a violation" t_vscode_tasks
run_case "old snapshot version is rejected explicitly" t_old_snapshot_version
run_case "tier 1 workflow, hooks and mcp config" t_tier1_workflow_hooks_mcp
run_case "tier 2 instruction file is a warning" t_tier2_instruction_file
run_case "protected index and reflog change" t_index_and_reflog
run_case "dirty snapshot refused" t_dirty_snapshot_refused
run_case "allow validation (absolute, .., wildcard, trailing slash, non-Tier-1, unchanged)" t_allow_validation
run_case "allow of an unchanged protected path is refused" t_allow_unchanged_refused
run_case "snapshot rejects --allow" t_snapshot_rejects_allow
run_case "snapshot inside the repository is refused" t_snapshot_inside_repo
run_case "missing snapshot" t_missing_snapshot
run_case "HEAD change is a violation" t_head_change
finish
