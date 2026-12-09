#!/usr/bin/env bash
# Tests for grok-implement.sh with the fake grok. Mirrors test-implement.ps1 and adds session validation,
# lock and duplicate-key cases.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
source "$here/lib.sh"
parse_test_args "$@"
IMPLEMENT="$here/../grok-implement.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/grok_impl_test.XXXXXX")"
trap 'rm -rf -- "$ROOT"' EXIT
mkdir -p "$ROOT/tmp"
export TMPDIR="$ROOT/tmp"
# The pending marks go to a directory of this test only; ~/.local/state/add_grokcli is never touched.
export GROK_IMPLEMENT_STATE_DIR="$ROOT/state"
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
    chmod +x "$ROOT/lock-snoop.sh"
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
t_allow_outside_paths_forwarded() {
    new_repo
    export FAKE_MODE=success
    # Without the switch the wrapper confines paths (Edit twins of the Read rules, implement mode).
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 0
    expect_match "$OUT" 'GROK: path_confine=1 roots=1 rules='
    argv_has 'Edit(..)'
    argv_has 'Read(..)'
    local prompt; prompt="$(cat "$FAKE_PROMPT")"
    expect_no_match "$prompt" '## 対象外の読み取りの追記'
    expect_match "$prompt" '依存追加は、依頼に明示されているときだけ行い'
    expect_match "$prompt" 'Reading or editing anything outside the working directory is denied by policy'
    new_repo
    run --spec-file "$SPEC" --repo "$REPO" --allow-outside-paths
    expect_rc 0
    expect_match "$OUT" 'GROK: path_confine=0 edit_confine=1 roots=1 rules='
    argv_has 'Edit(..)'
    argv_lacks 'Read(..)'
    prompt="$(cat "$FAKE_PROMPT")"
    expect_match "$prompt" '## 対象外の読み取りの追記\(この呼び出しのみ。第 2 項の例外\)'
    expect_match "$prompt" '対象リポジトリの外のファイルの読み取り、列挙、検索が許可されている'
    expect_match "$prompt" '第 1 項\(対象リポジトリ内のファイルだけを変更する\)と第 3 項は変わらない'
    expect_match "$prompt" '「対象外の読み取りの追記」があるときの、その範囲の読み取り、列挙、検索、'
    expect_match "$prompt" 'Editing anything outside the working directory is denied by policy, so do not retry it\.'
    expect_no_match "$prompt" '## 実行許可の追記'
    # The outside-read addendum sits between the safety text and the spec, after the execution addendum when both are given.
    export GROK_ALLOW_DANGEROUS=1
    new_repo
    run --spec-file "$SPEC" --repo "$REPO" --allow-outside-paths --allow-command "git status"
    expect_rc 0
    prompt="$(cat "$FAKE_PROMPT")"
    expect_match "$prompt" '## 実行許可の追記.*## 対象外の読み取りの追記.*---'
    expect_match "$prompt" '依頼に明示されていない依存追加'
    unset GROK_ALLOW_DANGEROUS
    run --repo "$REPO" --session "$ROOT/unused-session.json" --close-session --allow-outside-paths
    expect_rc_not0
    expect_match "$OUT" 'cannot be combined with --close-session'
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
    expect_match "$prompt" '依頼の遂行と検証に必要な範囲でだけ実行する'
    expect_match "$prompt" '追記があるときは、許可されたコマンドによるファイルの変更を妨げない'
    expect_match "$prompt" '実行許可の追記で実行したものは結果を報告し'
    expect_no_match "$prompt" '依頼の検証に必要な範囲でだけ'
    expect_no_match "$prompt" '（自身では実行しない。'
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
# A copy of the scripts directory (files only), so a case can let the fake grok rewrite the helper's own files without
# touching the real ones. With "stub", grok-verify.sh becomes a stub that logs every call (arguments and whether
# GROK_ALLOW_DANGEROUS is in its environment) to $VERIFY_LOG and then runs the real grok-verify. With "stubwrap",
# grok-wrapper.sh becomes a stub that logs every call to $WRAPPER_LOG (and creates $WRAPPER_TOUCH when set), then runs
# the real one. Sets SCRIPTS and IMPLEMENT.
new_scripts_copy() {
    SCRIPTS="$(mktemp -d "$ROOT/scripts.XXXXXX")"
    local f arg
    for f in "$here"/../*; do [[ -f "$f" ]] && cp -- "$f" "$SCRIPTS/"; done
    for arg in "$@"; do
        if [[ "$arg" == stub ]]; then
            mv -- "$SCRIPTS/grok-verify.sh" "$SCRIPTS/grok-verify-real.sh"
            cat > "$SCRIPTS/grok-verify.sh" <<'STUB'
#!/usr/bin/env bash
printf 'verify %s key=%s pass=%s\n' "$*" "${GROK_ALLOW_DANGEROUS-unset}" "${GROK_IMPLEMENT_KEY_PASSTHROUGH-unset}" >> "$VERIFY_LOG"
exec bash "$(dirname "${BASH_SOURCE[0]}")/grok-verify-real.sh" "$@"
STUB
        elif [[ "$arg" == stubwrap ]]; then
            mv -- "$SCRIPTS/grok-wrapper.sh" "$SCRIPTS/grok-wrapper-real.sh"
            cat > "$SCRIPTS/grok-wrapper.sh" <<'STUBW'
#!/usr/bin/env bash
if [[ -n "${WRAPPER_LOG:-}" ]]; then printf 'wrapper %s\n' "$*" >> "$WRAPPER_LOG"; fi
if [[ -n "${WRAPPER_TOUCH:-}" ]]; then printf x > "$WRAPPER_TOUCH"; fi
exec bash "$(dirname "${BASH_SOURCE[0]}")/grok-wrapper-real.sh" "$@"
STUBW
        fi
    done
    IMPLEMENT="$SCRIPTS/grok-implement.sh"
}
t_git_guard_change() {
    new_repo
    new_scripts_copy stub
    export VERIFY_LOG="$ROOT/verify-config.log"
    export FAKE_MODE=success
    export FAKE_WRITE_FILE="$REPO/.git/config"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    expect_match "$OUT" '\[GROK_GIT_CONFIG_CHANGED\]'
    expect_no_match "$OUT" 'Post-execution verification failed'
    expect_match "$(cat "$VERIFY_LOG")" 'verify snapshot'
    expect_no_match "$(cat "$VERIFY_LOG")" 'verify check'
}
t_helper_change() {
    local variant name log
    for variant in modify add; do
        new_repo
        new_scripts_copy stub
        log="$ROOT/verify-helper-$variant.log"
        export VERIFY_LOG="$log"
        if [[ "$variant" == modify ]]; then name="grok-verify.sh"; else name="extra-helper.sh"; fi
        export FAKE_WRITE_FILE="$SCRIPTS/$name"
        run --spec-file "$SPEC" --repo "$REPO"
        [[ "$RC" -eq 6 ]] || die "$variant: expected exit 6 but got $RC: $OUT"
        expect_match "$OUT" '\[GROK_HELPER_CHANGED\]'
        expect_match "$OUT" "$name"
        expect_no_match "$OUT" 'Post-execution verification failed'
        expect_no_match "$(cat "$log")" 'verify check'
        unset FAKE_WRITE_FILE
        run --spec-file "$SPEC" --repo "$REPO"
        [[ "$RC" -eq 6 ]] || die "$variant: the next run was not blocked: $OUT"
        expect_match "$OUT" '\[GROK_GUARD_PENDING\]'
    done
}
t_pending_mark() {
    new_repo
    cp -- "$REPO/.git/config" "$ROOT/config-pending.bak"
    export FAKE_WRITE_FILE="$REPO/.git/config"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    expect_match "$OUT" 'Could not confirm'
    expect_no_match "$OUT" 'Changed:'
    cp -- "$ROOT/config-pending.bak" "$REPO/.git/config"
    unset FAKE_WRITE_FILE
    rm -f -- "$FAKE_ARGS"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    expect_match "$OUT" '\[GROK_GUARD_PENDING\]'
    expect_match "$OUT" 'GROK_GIT_CONFIG_CHANGED'
    expect_match "$OUT" 'unverifiable: .*config'
    [[ ! -e "$FAKE_ARGS" ]] || die "grok was started although a mark was pending"
    [[ "$OUT" =~ run\ again:\ ([^[:space:]]+) ]] || die "no mark path in: $OUT"
    local mark="${BASH_REMATCH[1]}"
    [[ -f "$mark" ]] || die "the mark file named in the message does not exist: $mark"
    rm -f -- "$mark"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 0
}
t_key_not_passed() {
    new_repo
    new_scripts_copy stub
    local shim real_git
    shim="$(mktemp -d "$ROOT/shim.XXXXXX")"
    real_git="$(command -v git)"
    cat > "$shim/git" <<'GITSHIM'
#!/usr/bin/env bash
printf 'git key=%s pass=%s\n' "${GROK_ALLOW_DANGEROUS-unset}" "${GROK_IMPLEMENT_KEY_PASSTHROUGH-unset}" >> "$GIT_ENV_LOG"
exec "$REAL_GIT" "$@"
GITSHIM
    chmod +x "$shim/git"
    export REAL_GIT="$real_git" GIT_ENV_LOG="$ROOT/git-env.log" VERIFY_LOG="$ROOT/verify-key.log"
    export PATH="$shim:$PATH"
    export GROK_ALLOW_DANGEROUS=1
    run --spec-file "$SPEC" --repo "$REPO" --allow-command "git status"
    expect_rc 0
    argv_has "Bash(git status)"
    expect_match "$(cat "$GIT_ENV_LOG")" 'git key=unset'
    expect_no_match "$(cat "$GIT_ENV_LOG")" 'git key=1'
    expect_no_match "$(cat "$GIT_ENV_LOG")" 'pass=1'
    expect_match "$(cat "$VERIFY_LOG")" 'verify check'
    expect_no_match "$(cat "$VERIFY_LOG")" 'key=1'
    expect_no_match "$(cat "$VERIFY_LOG")" 'pass=1'
}
t_git_env_vars() {
    new_repo
    local name
    for name in GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_COUNT GIT_CONFIG_KEY_0; do
        rm -f -- "$FAKE_ARGS"
        export "$name=x"
        run --spec-file "$SPEC" --repo "$REPO"
        unset "$name"
        [[ "$RC" -eq 1 ]] || die "$name: expected exit 1 but got $RC: $OUT"
        expect_match "$OUT" '\[GROK_IMPLEMENT_ERROR\] Git environment variables'
        expect_match "$OUT" "$name"
        [[ ! -e "$FAKE_ARGS" ]] || die "$name: grok was started"
    done
}
t_missing_include() {
    new_repo
    printf '[includeIf "gitdir:/nowhere/"]\n\tpath = late.cfg\n[include]\n\tpath = ~/definitely-missing-add-grokcli.cfg\n\tpath = /no-such-dir-add-grokcli/x.cfg\n' >> "$REPO/.git/config"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 0
    expect_no_match "$OUT" 'GROK_GIT_GUARD_FAILED'
    export FAKE_WRITE_FILE="$REPO/.git/late.cfg" FAKE_WRITE_CONTENT='# harmless'
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    expect_match "$OUT" '\[GROK_GIT_CONFIG_CHANGED\].*Changed: modified: .*late\.cfg'
}
t_include_whitespace_variants() {
    local variant
    for variant in space tab; do
        new_repo
        printf '[include]\n\tpath = ab\tc.cfg\n' >> "$REPO/.git/config"
        if [[ "$variant" == space ]]; then export FAKE_WRITE_FILE="$REPO/.git/ab c.cfg"; else export FAKE_WRITE_FILE="$(printf '%s/.git/ab\tc.cfg' "$REPO")"; fi
        export FAKE_WRITE_CONTENT='# harmless'
        run --spec-file "$SPEC" --repo "$REPO"
        [[ "$RC" -eq 6 ]] || die "$variant: expected exit 6 but got $RC: $OUT"
        expect_match "$OUT" 'Changed: modified: .*/ab'
    done
}
t_hooks_path_external() {
    new_repo
    local ext="$ROOT/ext-hooks.$$"
    mkdir -p "$ext"
    printf '#!/bin/sh\n' > "$ext/pre-commit"
    chmod +x "$ext/pre-commit"
    git -C "$REPO" config core.hooksPath "$ext"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 0
    export FAKE_WRITE_FILE="$ext/pre-commit"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    expect_match "$OUT" '\[GROK_GIT_CONFIG_CHANGED\]'
    expect_match "$OUT" 'pre-commit'
}
t_hook_exec_bit() {
    new_repo
    local hook="$REPO/.git/hooks/pre-commit"
    printf '#!/bin/sh\n' > "$hook"
    chmod +x "$hook"
    cat > "$ROOT/chmod-fake.sh" <<'CHMODFAKE'
#!/usr/bin/env bash
chmod -x "$HOOK_TO_CHANGE"
exec bash "$REAL_FAKE" "$@"
CHMODFAKE
    chmod +x "$ROOT/chmod-fake.sh"
    export HOOK_TO_CHANGE="$hook" REAL_FAKE="$here/fake-grok.sh" GROK_BIN="$ROOT/chmod-fake.sh"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    expect_match "$OUT" '\[GROK_GIT_CONFIG_CHANGED\]'
    expect_match "$OUT" 'pre-commit'
}
t_hook_mode_bits() {
    new_repo
    local hook="$REPO/.git/hooks/pre-commit"
    printf '#!/bin/sh\n' > "$hook"
    chmod 755 "$hook"
    cat > "$ROOT/chmod700-fake.sh" <<'CHMODFAKE'
#!/usr/bin/env bash
chmod 700 "$HOOK_TO_CHANGE"
exec bash "$REAL_FAKE" "$@"
CHMODFAKE
    chmod +x "$ROOT/chmod700-fake.sh"
    export HOOK_TO_CHANGE="$hook" REAL_FAKE="$here/fake-grok.sh" GROK_BIN="$ROOT/chmod700-fake.sh"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    expect_match "$OUT" 'modified: .*pre-commit'
}
t_pending_before_wrapper() {
    new_repo
    new_scripts_copy stub stubwrap
    export VERIFY_LOG="$ROOT/verify-pending-first.log" WRAPPER_LOG="$ROOT/wrapper-pending.log"
    export FAKE_WRITE_FILE="$SCRIPTS/extra-helper.sh"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    [[ -n "$(ls -A "$GROK_IMPLEMENT_STATE_DIR/guard-pending" 2>/dev/null)" ]] || die "no mark was written under the state directory"
    unset FAKE_WRITE_FILE
    rm -f -- "$WRAPPER_LOG" "$FAKE_ARGS"
    export GROK_ALLOW_DANGEROUS=1
    run --spec-file "$SPEC" --repo "$REPO" --allow-command "git status"
    expect_rc 6
    expect_match "$OUT" '\[GROK_GUARD_PENDING\]'
    [[ ! -e "$WRAPPER_LOG" ]] || die "the wrapper was started although a mark was pending: $(cat "$WRAPPER_LOG")"
    [[ ! -e "$FAKE_ARGS" ]] || die "grok was started although a mark was pending"
}
t_pending_linked_worktree() {
    new_repo
    new_scripts_copy stub stubwrap
    local tree="$ROOT/tree-$RANDOM$RANDOM"
    git -C "$REPO" worktree add -q -b linked-tree "$tree" >/dev/null 2>&1 || die "git worktree add failed"
    export VERIFY_LOG="$ROOT/verify-tree.log" WRAPPER_LOG="$ROOT/wrapper-tree.log"
    export FAKE_WRITE_FILE="$SCRIPTS/extra-helper.sh"
    run --spec-file "$SPEC" --repo "$tree"
    expect_rc 6
    unset FAKE_WRITE_FILE
    rm -f -- "$WRAPPER_LOG" "$FAKE_ARGS"
    # the main working tree shares the configuration and the hooks with the linked one, so it must stop too
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    expect_match "$OUT" '\[GROK_GUARD_PENDING\]'
    [[ ! -e "$WRAPPER_LOG" ]] || die "the wrapper was started in the main working tree although a mark was pending"
    [[ ! -e "$FAKE_ARGS" ]] || die "grok was started in the main working tree although a mark was pending"
}
t_pending_dir_unreadable() {
    new_repo
    local bad="$ROOT/state7"
    mkdir -p "$bad"
    printf 'not a directory' > "$bad/guard-pending"
    export GROK_IMPLEMENT_STATE_DIR="$bad"
    rm -f -- "$FAKE_ARGS"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 7
    expect_match "$OUT" '\[GROK_GIT_GUARD_FAILED\]'
    [[ ! -e "$FAKE_ARGS" ]] || die "grok was started"
}
t_pending_not_saved() {
    new_repo
    new_scripts_copy stub stubwrap
    local bad="$ROOT/state-nosave"
    mkdir -p "$bad"
    export GROK_IMPLEMENT_STATE_DIR="$bad" WRAPPER_TOUCH="$bad/guard-pending" VERIFY_LOG="$ROOT/verify-nosave.log"
    export FAKE_WRITE_FILE="$SCRIPTS/extra-helper.sh"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    expect_match "$OUT" '\[GROK_HELPER_CHANGED\][^$]*\[GROK_GUARD_PENDING_NOT_SAVED\]'
}
t_hooks_path_names_only() {
    local variant ext hooks_dir hook
    for variant in elsewhere dot; do
        new_repo
        ext="$ROOT/names-hooks.$variant.$$"
        mkdir -p "$ext"
        printf '#!/bin/sh\n' > "$ext/pre-commit"
        chmod +x "$ext/pre-commit"
        if [[ "$variant" == dot ]]; then hooks_dir="$REPO"; git -C "$REPO" config core.hooksPath .; else hooks_dir="$ext"; git -C "$REPO" config core.hooksPath "$ext"; fi
        # files that are not hook names change (a lookalike with an extension included): the run goes on
        export FAKE_WRITE_FILE="$hooks_dir/notes-$variant.txt"
        run --spec-file "$SPEC" --repo "$REPO"
        [[ "$RC" -eq 0 ]] || die "$variant: a non-hook file stopped the run: $RC $OUT"
        rm -f -- "$FAKE_WRITE_FILE"
        export FAKE_WRITE_FILE="$hooks_dir/pre-commit.sample"
        run --spec-file "$SPEC" --repo "$REPO"
        [[ "$RC" -eq 0 ]] || die "$variant: a lookalike file stopped the run: $RC $OUT"
        rm -f -- "$FAKE_WRITE_FILE"
        # a hook name that did not exist is created during the run
        export FAKE_WRITE_FILE="$hooks_dir/post-commit"
        run --spec-file "$SPEC" --repo "$REPO"
        [[ "$RC" -eq 6 ]] || die "$variant: a new hook was not detected: $RC $OUT"
        expect_match "$OUT" '\[GROK_GIT_CONFIG_CHANGED\]'
        expect_match "$OUT" 'post-commit'
    done
}
t_hooks_path_global() {
    new_repo
    local home="$ROOT/home.$$" gh="$ROOT/ghooks.$$"
    mkdir -p "$home" "$gh"
    printf '#!/bin/sh\n' > "$gh/pre-commit"
    chmod +x "$gh/pre-commit"
    printf '[core]\n\thooksPath = %s\n' "$gh" > "$home/.gitconfig"
    export HOME="$home" XDG_CONFIG_HOME="$home/xdg"
    run --spec-file "$SPEC" --repo "$REPO"
    [[ "$RC" -eq 0 ]] || die "an unchanged global hooks directory stopped the run: $RC $OUT"
    export FAKE_WRITE_FILE="$gh/pre-commit"
    run --spec-file "$SPEC" --repo "$REPO"
    [[ "$RC" -eq 6 ]] || die "a changed global hook was not detected: $RC $OUT"
    expect_match "$OUT" '\[GROK_GIT_CONFIG_CHANGED\]'
    expect_match "$OUT" 'pre-commit'
}
t_hook_symlinks() {
    new_repo
    local target="$ROOT/real-hook.sh" extdir="$ROOT/real-hooks-dir"
    printf '#!/bin/sh\n' > "$target"
    chmod +x "$target"
    ln -s "$target" "$REPO/.git/hooks/pre-commit" 2>/dev/null || skip "symlink cannot be created on this machine"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 0
    # the link string is unchanged, the content behind it changes
    export FAKE_WRITE_FILE="$target"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    expect_match "$OUT" 'link content'
    # a hooks directory that is itself a link
    new_repo
    mkdir -p "$extdir"
    printf '#!/bin/sh\n' > "$extdir/pre-push"
    rm -rf -- "$REPO/.git/hooks"
    ln -s "$extdir" "$REPO/.git/hooks"
    unset FAKE_WRITE_FILE
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 0
    export FAKE_WRITE_FILE="$extdir/pre-push"
    run --spec-file "$SPEC" --repo "$REPO"
    expect_rc 6
    expect_match "$OUT" 'pre-push'
}
t_dot_git_link() {
    new_repo
    mv -- "$REPO/.git" "$ROOT/gitreal.$$"
    ln -s "$ROOT/gitreal.$$" "$REPO/.git" 2>/dev/null || skip "symlink cannot be created on this machine"
    run --spec-file "$SPEC" --repo "$REPO"
    [[ "$RC" -eq 7 ]] || die "expected exit 7 but got $RC: $OUT"
    expect_match "$OUT" '\[GROK_GIT_GUARD_FAILED\]'
    expect_match "$OUT" 'link to a directory'
}
t_allow_file_bare_cr() {
    new_repo
    export GROK_ALLOW_DANGEROUS=1
    printf 'git status\r' > "$ROOT/allow-cr.txt"
    run --spec-file "$SPEC" --repo "$REPO" --allow-command-file "$ROOT/allow-cr.txt"
    expect_rc 1
    expect_match "$OUT" 'control character'
    printf 'git status\r\n' > "$ROOT/allow-crlf.txt"
    run --spec-file "$SPEC" --repo "$REPO" --allow-command-file "$ROOT/allow-crlf.txt"
    expect_rc 0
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
run_case "allow outside paths is forwarded to the wrapper and refused with close session" t_allow_outside_paths_forwarded
run_case "shell opt-in is gated and repeated in the prompt" t_shell_opt_in
run_case "closed list validation failures stop the helper" t_closed_list_validation
run_case "whitespace-only allow command is rejected like the wrapper" t_whitespace_allow_command
run_case "dangerous mode uses bypassPermissions" t_dangerous_forwarded
run_case "git control file change stops before verify" t_git_guard_change
run_case "helper script change stops before verify" t_helper_change
run_case "exit 6 leaves a pending mark that blocks the next run until it is deleted" t_pending_mark
run_case "the shell opt-in key reaches the wrapper, not git or grok-verify" t_key_not_passed
run_case "git environment variables stop the helper" t_git_env_vars
run_case "a missing include target does not stop the run, creating it does" t_missing_include
run_case "unquoted whitespace in an include path is followed in both readings" t_include_whitespace_variants
run_case "a core.hooksPath directory outside .git/hooks is guarded" t_hooks_path_external
run_case "a hook losing its exec bit is detected" t_hook_exec_bit
run_case "a hook whose permission bits change is detected" t_hook_mode_bits
run_case "a pending mark stops before the wrapper, even with a shell opt-in" t_pending_before_wrapper
run_case "a pending mark from a linked worktree stops the main working tree" t_pending_linked_worktree
run_case "an unreadable pending directory stops with 7" t_pending_dir_unreadable
run_case "a mark that cannot be saved is reported after the marker line" t_pending_not_saved
run_case "a core.hooksPath directory records hook names only" t_hooks_path_names_only
run_case "a core.hooksPath in the global configuration is guarded" t_hooks_path_global
run_case "symlinked hooks and hooks directory are followed to their content" t_hook_symlinks
run_case ".git that is a link to a directory stops with 7" t_dot_git_link
run_case "an allow command file ending in a bare CR is rejected" t_allow_file_bare_cr
finish
