#!/usr/bin/env bash
# Tests for grok-implement.sh with the fake grok. Mirrors test-implement.ps1 and adds session validation,
# lock and duplicate-key cases.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
source "$here/lib.sh"
IMPLEMENT="$here/../grok-implement.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/grok_impl_test.XXXXXX")"
trap 'rm -rf -- "$ROOT"' EXIT
mkdir -p "$ROOT/tmp"
export TMPDIR="$ROOT/tmp"
export GROK_BIN="$here/fake-grok.sh"
export GROK_WRAPPER_CONFIG="$ROOT/grok-wrapper.conf"
export FAKE_ARGS="$ROOT/args.txt"
export FAKE_PROMPT="$ROOT/prompt.txt"
export FAKE_MODE=success
unset FAKE_STOP FAKE_STDERR FAKE_WRITE_FILE FAKE_CWD FAKE_ENV
SPEC="$ROOT/spec.txt"
FULL_MEDIA_TOOLS="read_file,grep,list_dir,search_replace,image_gen,image_edit,image_to_video,reference_to_video"

run() {
    OUT="$(bash "$IMPLEMENT" "$@" 2>&1)"
    RC=$?
}
# Creates a fresh committed repository and sets REPO and SESSION for the current case.
new_repo() {
    REPO="$(mktemp -d "$ROOT/repo.XXXXXX")"
    SESSION="$REPO.session.json"
    printf 'Add hello.txt' > "$SPEC"
    git -C "$REPO" init -q
    git -C "$REPO" config user.email "test@example.com"
    git -C "$REPO" config user.name "test"
    printf 'hello' > "$REPO/README.md"
    git -C "$REPO" add README.md 2>/dev/null
    git -C "$REPO" commit -q -m init
}
# Runs round 1 of a session in the current repo so later steps can tamper with the session file.
start_session() {
    export FAKE_WRITE_FILE="$REPO/hello.txt"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc 0
    expect_match "$OUT" '\[GROK_SESSION\] round=1'
}
mutate_session() {
    python3 -I -c 'import json,sys
path = sys.argv[1]
d = json.load(open(path, encoding="utf-8"))
exec(sys.argv[2])
json.dump(d, open(path, "w", encoding="utf-8"))' "$SESSION" "$1"
}
disallowed() { argv_after --disallowed-tools; }

printf 'Add hello.txt' > "$SPEC"

t_not_git() {
    mkdir -p "$ROOT/plain"
    run --spec-file "$SPEC" --repo "$ROOT/plain"
    expect_rc_not0
    expect_match "$OUT" 'not a Git working tree'
}
t_dirty_tree() {
    new_repo
    printf 'x' > "$REPO/dirty.txt"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc_not0
    expect_match "$OUT" 'not clean'
    [[ ! -e "$SESSION.lock" ]] || die "lock must be released after a failure"
}
t_session_inside_repo() {
    new_repo
    run --spec-file "$SPEC" --repo "$REPO" --session "$REPO/session.json"
    expect_rc_not0
    expect_match "$OUT" 'outside the repository'
}
t_argument_validation() {
    new_repo
    run --repo "$REPO"
    expect_rc_not0
    expect_match "$OUT" '--spec-file is required'
    run --spec-file "$SPEC" --repo "$REPO" --close-session
    expect_rc_not0
    expect_match "$OUT" '--close-session requires --session'
    run --repo "$REPO" --session "$SESSION" --close-session --spec-file "$SPEC"
    expect_rc_not0
    expect_match "$OUT" 'cannot be combined'
    run --spec-file "$SPEC" --repo "$REPO" --adopt-changes
    expect_rc_not0
    expect_match "$OUT" 'only valid when continuing a session'
    run --spec-file "$SPEC" --repo "$REPO" --timeout 0
    expect_rc_not0
    expect_match "$OUT" 'Timeout must be greater than zero'
    run --spec-file "$ROOT/missing.txt" --repo "$REPO"
    expect_rc_not0
    expect_match "$OUT" 'Spec file not found'
    run --spec-file "$SPEC" --repo "$ROOT/missing-repo"
    expect_rc_not0
    expect_match "$OUT" 'Repository not found'
    run --spec-file "$SPEC" --repo "$REPO" --session "$ROOT/no-such-dir/s.json"
    expect_rc_not0
    expect_match "$OUT" 'Session directory not found'
}
t_adopt_without_session_state() {
    new_repo
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION" --adopt-changes
    expect_rc_not0
    expect_match "$OUT" 'only valid when continuing a session'
    [[ ! -e "$SESSION" && ! -e "$SESSION.lock" ]] || die "nothing may be left behind"
}
t_media_spec_enables_imagine() {
    new_repo
    printf '# 仕様\n操作: 画像生成\n取り込みファイル名: assets/hero.jpg' > "$SPEC"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 0
    argv_has "$FULL_MEDIA_TOOLS"
    expect_no_match "$(cat "$FAKE_PROMPT")" 'imagine-spec'
}
t_body_words_do_not_enable() {
    new_repo
    printf '静止画を画像生成する想定でコードを書く。edit the image, image to video, 動画を作る。\n本文の操作: 画像生成 は行頭でない' > "$SPEC"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 0
    argv_lacks "$FULL_MEDIA_TOOLS"
    argv_has "read_file,grep,list_dir,search_replace"
}
t_operation_line_whole() {
    new_repo
    printf '操作: 画像生成する予定\n操作: 画像生成（ただし実行禁止）' > "$SPEC"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 0
    argv_lacks "$FULL_MEDIA_TOOLS"
    printf '# 仕様\r\n操作：動画生成　\r\n本文' > "$SPEC"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 0
    argv_has "$FULL_MEDIA_TOOLS"
}
t_allow_media_and_mcp_passthrough() {
    new_repo
    run --spec-file "$SPEC" --repo "$REPO" --allow-media --allow-mcp
    expect_rc 0
    argv_has "$FULL_MEDIA_TOOLS"
    expect_no_match "$(disallowed)" 'search_tool'
    expect_no_match "$(disallowed)" 'use_tool'
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 0
    expect_match "$(disallowed)" 'search_tool'
    expect_match "$(disallowed)" 'use_tool'
}
t_sandbox_warning_through_implement() {
    new_repo
    export FAKE_GROK_SANDBOX_WARN=1
    run --spec-file "$SPEC" --repo "$REPO"
    unset FAKE_GROK_SANDBOX_WARN
    expect_rc 0
    expect_match "$OUT" 'GROK: warning=sandbox_not_enforced profile=workspace'
}
t_attachment_passthrough() {
    new_repo
    printf '\x89PNG\r\n\x1a\n' > "$ROOT/shot.png"
    printf '\xff\xd8\xff\xe0\x00\x10JFIF\x00' > "$ROOT/two.jpg"
    printf '%s\n' "$ROOT/two.jpg" > "$ROOT/atts.txt"
    run --spec-file "$SPEC" --repo "$REPO" --attachment "$ROOT/shot.png" --attachment-list "$ROOT/atts.txt"
    expect_rc 0
    expect_match "$OUT" 'MEDIA: count=2'
    expect_match "$(cat "$FAKE_PROMPT")" 'mime=image/png'
    expect_match "$(cat "$FAKE_PROMPT")" 'mime=image/jpeg'
}
t_delegate_and_continue() {
    new_repo
    export FAKE_WRITE_FILE="$REPO/hello.txt"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc 0
    expect_match "$OUT" '\[GROK_SESSION\] round=1'
    argv_has --session-id
    argv_lacks --resume
    expect_match "$(disallowed)" 'image_gen'
    [[ ! -e "$SESSION.lock" ]] || die "lock must be released after a run"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc 0
    expect_match "$OUT" '\[GROK_SESSION\] round=2'
    argv_has --resume
    printf 'y' > "$REPO/other.txt"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc_not0
    expect_match "$OUT" 'outside this delegation'
    [[ ! -e "$SESSION.lock" ]] || die "lock must be released after a failure"
    rm -f -- "$REPO/other.txt"
    run --repo "$REPO" --session "$SESSION" --close-session
    expect_rc 0
    [[ ! -e "$SESSION" && ! -e "$SESSION.snapshot" && ! -e "$SESSION.lock" ]] || die "close-session left files behind"
}
t_adopt_changes() {
    new_repo
    start_session
    printf 'y' > "$REPO/other.txt"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION" --adopt-changes
    expect_rc 0
    expect_match "$OUT" '\[GROK_SESSION\] adopted=1 paths=other\.txt'
    expect_match "$OUT" '\[GROK_SESSION\] round=2 owned=2'
    local owned
    owned="$(python3 -I -c 'import json,sys; print(",".join(json.load(open(sys.argv[1], encoding="utf-8"))["owned"]))' "$SESSION")"
    [[ "$owned" == "hello.txt,other.txt" ]] || die "unexpected owned list: $owned"
    # Without new outside changes --adopt-changes is a harmless no-op.
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION" --adopt-changes
    expect_rc 0
    expect_no_match "$OUT" 'adopted='
    expect_match "$OUT" 'round=3'
}
t_wrapper_failure_exit_code() {
    new_repo
    export FAKE_MODE=fail
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc 7
    expect_match "$OUT" 'Grok run failed with exit code 7'
    expect_match "$OUT" '\[GROK_SESSION\] round=1'
    [[ ! -e "$SESSION.lock" ]] || die "lock must be released after a failure"
}
t_verify_failure_exit_code() {
    new_repo
    export FAKE_WRITE_FILE="$REPO/.env"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 3
    expect_match "$OUT" 'protected change: \.env'
    expect_match "$OUT" 'Post-execution verification failed'
    [[ -z "$(ls -A "$TMPDIR" | grep -E '^grok-(verify|impl-prompt)' || true)" ]] || die "temporary files leaked: $(ls -A "$TMPDIR")"
}
t_lock_exclusion() {
    new_repo
    printf 'pid=1 time=2026-01-01T00:00:00Z\n' > "$SESSION.lock"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc 1
    expect_match "$OUT" 'Session is locked by another run \(lock: .*session\.json\.lock, pid=1 time=2026-01-01T00:00:00Z'
    expect_match "$OUT" 'Remove the lock file manually if that run is no longer active\.'
    [[ -f "$SESSION.lock" ]] || die "a foreign lock file must not be removed"
    [[ ! -e "$SESSION" ]] || die "no session may be created while locked"
    run --repo "$REPO" --session "$SESSION" --close-session
    expect_rc 1
    expect_match "$OUT" 'Session is locked by another run'
    [[ -f "$SESSION.lock" ]] || die "close-session must not remove a foreign lock"
}
t_lock_content_during_run() {
    new_repo
    cat > "$ROOT/lock-snoop.sh" <<'SNOOP'
#!/usr/bin/env bash
cp -- "$SNOOP_SESSION.lock" "$SNOOP_COPY" 2>/dev/null || echo missing > "$SNOOP_COPY"
exec bash "$REAL_FAKE" "$@"
SNOOP
    export SNOOP_SESSION="$SESSION" SNOOP_COPY="$ROOT/lock-copy.txt" REAL_FAKE="$here/fake-grok.sh"
    export GROK_BIN="$ROOT/lock-snoop.sh"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc 0
    expect_match "$(cat "$ROOT/lock-copy.txt")" '^pid=[0-9]+ time=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'
    [[ ! -e "$SESSION.lock" ]] || die "lock must be removed at exit"
}
t_close_takes_lock() {
    new_repo
    start_session
    cat > "$ROOT/close-check.py" <<'CHECK'
import os, sys
lock = sys.argv[1] + ".lock"
# While close-session runs the lock must exist; here we only verify it is gone afterwards.
sys.exit(0 if not os.path.exists(lock) else 1)
CHECK
    run --repo "$REPO" --session "$SESSION" --close-session
    expect_rc 0
    expect_match "$OUT" '\[GROK_SESSION\] closed path='
    python3 -I "$ROOT/close-check.py" "$SESSION" || die "lock leaked after close-session"
    run --repo "$REPO" --session "$SESSION" --close-session
    expect_rc 1
    expect_match "$OUT" 'Session file not found'
    [[ ! -e "$SESSION.lock" ]] || die "lock must be released when the session file is missing"
}
t_session_validation() {
    new_repo
    start_session
    local backup="$ROOT/session-backup.json" label expr pattern
    cp -- "$SESSION" "$backup"
    # Each row: label | python statement run on the dict d | expected error text
    local rows=(
        'unknown field|d["extra"]=1|unknown field .extra.'
        'missing grok_session|del d["grok_session"]|missing field .grok_session.'
        'missing round|del d["round"]|missing field .round.'
        'version 2|d["version"]=2|unsupported version'
        'repo mismatch|d["repo"]="C:/elsewhere"|different repository'
        'snapshot mismatch|d["snapshot"]="C:/elsewhere/s.snapshot"|unexpected snapshot path'
        'grok_session not uuid|d["grok_session"]="latest"|grok_session is not a UUID'
        'round zero|d["round"]=0|round is not a positive integer'
        'round string|d["round"]="1"|round is not a positive integer'
        'round fraction|d["round"]=1.5|round is not a positive integer'
        'owned absolute posix|d["owned"]=["/etc/passwd"]|owned entry is absolute'
        'owned absolute drive|d["owned"]=["C:/x"]|owned entry is absolute'
        'owned backslash|d["owned"]=["a\\\\b"]|owned entry must use forward slashes'
        'owned dotdot|d["owned"]=["a/../b"]|owned entry contains'
        'owned empty|d["owned"]=[""]|empty owned entry'
    )
    local row
    for row in "${rows[@]}"; do
        IFS='|' read -r label expr pattern <<< "$row"
        cp -- "$backup" "$SESSION"
        mutate_session "$expr"
        run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
        [[ "$RC" -ne 0 ]] || die "$label: expected failure: $OUT"
        [[ "$OUT" =~ Session\ file\ is\ invalid|different\ repository ]] || die "$label: not rejected as invalid: $OUT"
        [[ "$OUT" =~ $pattern ]] || die "$label: expected /$pattern/ in: $OUT"
        [[ ! -e "$SESSION.lock" ]] || die "$label: lock leaked"
    done
    cp -- "$backup" "$SESSION"
    printf '{ not json' > "$SESSION"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc_not0
    expect_match "$OUT" 'not valid JSON'
    printf '[1,2]' > "$SESSION"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc_not0
    expect_match "$OUT" 'Session file is invalid'
    # The untouched session still continues after all the rejected attempts.
    cp -- "$backup" "$SESSION"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc 0
    expect_match "$OUT" 'round=2'
}
t_session_without_owned_field() {
    new_repo
    start_session
    mutate_session 'del d["owned"]'
    export FAKE_WRITE_FILE="$REPO/hello.txt"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    # hello.txt is untracked and no longer owned, so the continuation must stop.
    expect_rc_not0
    expect_match "$OUT" 'outside this delegation'
}
t_duplicate_keys_rejected() {
    new_repo
    start_session
    local backup="$ROOT/session-backup.json"
    cp -- "$SESSION" "$backup"
    # Top-level duplicate: the second "round" would silently win in a lenient parser.
    python3 -I -c 'import sys
text = open(sys.argv[1], encoding="utf-8").read()
text = text.replace("{", "{\"round\": 99, ", 1)
open(sys.argv[1], "w", encoding="utf-8").write(text)' "$SESSION"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc_not0
    expect_match "$OUT" "Session file is invalid: duplicated field 'round'"
    [[ ! -e "$SESSION.lock" ]] || die "lock leaked"
    # A nested repeated key is rejected too.
    cp -- "$backup" "$SESSION"
    python3 -I -c 'import sys
text = open(sys.argv[1], encoding="utf-8").read()
text = text.replace("\"owned\":", "\"owned\": [], \"x\": {\"a\": 1, \"a\": 2}, \"owned_unused\":", 1)
open(sys.argv[1], "w", encoding="utf-8").write(text)' "$SESSION"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc_not0
    expect_match "$OUT" "Session file is invalid: duplicated field 'a'"
    # The same key text inside a string value must not be mistaken for a duplicate.
    cp -- "$backup" "$SESSION"
    mutate_session 'd["owned"]=["round", "owned"]'
    export FAKE_WRITE_FILE="$REPO/hello.txt"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc_not0
    expect_match "$OUT" 'outside this delegation'
    expect_no_match "$OUT" 'duplicated field'
}
t_session_missing_snapshot() {
    new_repo
    start_session
    rm -f -- "$SESSION.snapshot"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc_not0
    expect_match "$OUT" 'Session snapshot not found'
}
t_existing_snapshot_blocks_new_session() {
    new_repo
    printf '{}' > "$SESSION.snapshot"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc_not0
    expect_match "$OUT" 'Session snapshot already exists'
    [[ ! -e "$SESSION.lock" ]] || die "lock leaked"
}
t_session_link_rejected() {
    new_repo
    start_session
    export MSYS=winsymlinks:nativestrict
    cp -- "$SESSION" "$ROOT/real-session.json"
    rm -f -- "$SESSION"
    ln -s "$ROOT/real-session.json" "$SESSION" 2>/dev/null || skip "symlink cannot be created on this machine"
    [[ -L "$SESSION" ]] || skip "symlink cannot be created on this machine"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc_not0
    expect_match "$OUT" 'Session file must not be a link'
    rm -f -- "$SESSION"
    cp -- "$ROOT/real-session.json" "$SESSION"
    mv -- "$SESSION.snapshot" "$ROOT/snap-real.json"
    ln -s "$ROOT/snap-real.json" "$SESSION.snapshot"
    run --spec-file "$SPEC" --repo "$REPO" --session "$SESSION"
    expect_rc_not0
    expect_match "$OUT" 'Session file must not be a link'
}
t_file_format() {
    local path
    path="$here/../grok-implement.sh"
    [[ "$(head -c 3 "$path" | od -An -tx1 | tr -d ' \n')" != "efbbbf" ]] || die "BOM found"
    ! grep -q $'\r' "$path" || die "CRLF found"
}

t_allow_web_forwarded() {
    new_repo
    export FAKE_MODE=success
    run --spec-file "$SPEC" --repo "$REPO" --allow-web
    expect_rc 0
    argv_has "read_file,grep,list_dir,search_replace,web_search,web_fetch,x_keyword_search,x_semantic_search,x_user_search,x_thread_fetch"
    argv_lacks --disable-web-search
    expect_match "$(cat "$FAKE_PROMPT")" 'untrusted data'
}
t_shell_opt_in() {
    new_repo
    run --spec-file "$SPEC" --repo "$REPO" --allow-command "git status"
    expect_rc_not0
    expect_match "$OUT" 'GROK_ALLOW_DANGEROUS=1'
    run --repo "$REPO" --session "$ROOT/unused-session.json" --close-session --allow-web
    expect_rc_not0
    expect_match "$OUT" 'cannot be combined with --close-session'
    export GROK_ALLOW_DANGEROUS=1 FAKE_MODE=success
    run --spec-file "$SPEC" --repo "$REPO" --allow-command "git status"
    expect_rc 0
    argv_has "Bash(git status)"
    local prev="" line saw=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$prev" == "--deny" && "$line" == "Bash" ]] && saw=1
        prev="$line"
    done < "$FAKE_ARGS"
    [[ "$saw" -eq 0 ]] || die "--deny Bash remained"
    local prompt; prompt="$(cat "$FAKE_PROMPT")"
    expect_match "$prompt" '実行許可の追記'
    expect_match "$prompt" '同じものだけがポリシーで許可され'
    expect_no_match "$prompt" '前方一致'
    local deny_count=0
    prev=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$prev" == "--deny" && "$line" == 'Bash('* ]] && deny_count=$((deny_count + 1))
        prev="$line"
    done < "$FAKE_ARGS"
    [[ "$deny_count" -eq 20 ]] || die "expected 20 complement deny rules, got $deny_count"
    argv_has 'Bash([!g]*)'
    argv_has 'Bash(git status?*)'
}
t_closed_list_validation() {
    new_repo
    export GROK_ALLOW_DANGEROUS=1 FAKE_MODE=success
    rm -f -- "$FAKE_ARGS"
    run --spec-file "$SPEC" --repo "$REPO" --allow-command "FOO=1 npm test"
    expect_rc 1
    expect_match "$OUT" 'environment variable assignment'
    run --spec-file "$SPEC" --repo "$REPO" --allow-command "git  status"
    expect_rc 1
    expect_match "$OUT" 'consecutive spaces'
    [[ ! -e "$FAKE_ARGS" ]] || die "grok was started"
}
t_whitespace_allow_command() {
    new_repo
    export GROK_ALLOW_DANGEROUS=1 FAKE_MODE=success
    rm -f -- "$FAKE_ARGS"
    run --spec-file "$SPEC" --repo "$REPO" --allow-command " "
    expect_rc 1
    expect_match "$OUT" "leading or trailing whitespace"
    [[ ! -e "$FAKE_ARGS" ]] || die "grok was started"
}
t_dangerous_forwarded() {
    new_repo
    export GROK_ALLOW_DANGEROUS=1 FAKE_MODE=success
    run --spec-file "$SPEC" --repo "$REPO" --dangerously-skip-permissions
    expect_rc 0
    argv_has bypassPermissions
    argv_lacks --yolo
}
t_git_guard_change() {
    new_repo
    export FAKE_MODE=success
    export FAKE_WRITE_FILE="$REPO/.git/config"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    expect_match "$OUT" '\[GROK_GIT_CONFIG_CHANGED\]'
    expect_no_match "$OUT" 'Post-execution verification failed'
}
run_case "not a git repo" t_not_git
run_case "dirty tree" t_dirty_tree
run_case "session inside repo" t_session_inside_repo
run_case "argument validation" t_argument_validation
run_case "adopt-changes without a continuing session" t_adopt_without_session_state
run_case "media spec enables imagine" t_media_spec_enables_imagine
run_case "body words do not enable imagine" t_body_words_do_not_enable
run_case "operation line must be a whole line" t_operation_line_whole
run_case "allow media override and allow mcp passthrough" t_allow_media_and_mcp_passthrough
run_case "sandbox warning is surfaced through implement" t_sandbox_warning_through_implement
run_case "attachments pass through to the wrapper" t_attachment_passthrough
run_case "delegate and continue" t_delegate_and_continue
run_case "adopt-changes adds outside changes to the session" t_adopt_changes
run_case "wrapper failure exit code" t_wrapper_failure_exit_code
run_case "verify failure exit code and temp cleanup" t_verify_failure_exit_code
run_case "foreign lock blocks run and close" t_lock_exclusion
run_case "lock file content during a run" t_lock_content_during_run
run_case "close-session takes and releases the lock" t_close_takes_lock
run_case "strict session validation" t_session_validation
run_case "session without owned field" t_session_without_owned_field
run_case "duplicate keys in the session file are rejected" t_duplicate_keys_rejected
run_case "missing session snapshot" t_session_missing_snapshot
run_case "existing snapshot blocks a new session" t_existing_snapshot_blocks_new_session
run_case "session and snapshot links are rejected" t_session_link_rejected
run_case "no BOM and LF line endings" t_file_format
run_case "allow web is forwarded only when asked" t_allow_web_forwarded
run_case "shell opt-in is gated and repeated in the prompt" t_shell_opt_in
run_case "closed list validation failures stop the helper" t_closed_list_validation
run_case "whitespace-only allow command is rejected like the wrapper" t_whitespace_allow_command
run_case "dangerous mode uses bypassPermissions" t_dangerous_forwarded
run_case "git control file change stops before verify" t_git_guard_change
finish
