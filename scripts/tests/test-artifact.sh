#!/usr/bin/env bash
# Tests for grok-artifact.sh. Mirrors test-artifact.ps1.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
source "$here/lib.sh"
ARTIFACT="$here/../grok-artifact.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/grok_artifact_test.XXXXXX")"
trap 'rm -rf -- "$ROOT"' EXIT
REPO="$ROOT/repo"
SESSIONS="$ROOT/sessions"
SESSION_ID="11111111-1111-1111-1111-111111111111"
IMAGE_DIR="$SESSIONS/encoded/$SESSION_ID/images"
SOURCE="$IMAGE_DIR/1.jpg"
mkdir -p "$IMAGE_DIR" "$REPO/assets"
git -C "$REPO" init -q
git -C "$REPO" config user.email "test@example.com"
git -C "$REPO" config user.name "test"
printf 'hello' > "$REPO/README.md"
git -C "$REPO" add README.md 2>/dev/null
git -C "$REPO" commit -q -m init
# Minimal 1x1 JPEG (SOI, JFIF APP0, SOF0 1x1, SOS, EOI), the same bytes as the PowerShell test.
printf '\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xc0\x00\x0b\x08\x00\x01\x00\x01\x01\x01\x11\x00\xff\xda\x00\x08\x01\x01\x00\x00\x3f\x00\x7f\xff\xd9' > "$SOURCE"
export GROK_SESSIONS_DIR="$SESSIONS"
DEST="$REPO/assets/hero.jpg"

run() {
    OUT="$(bash "$ARTIFACT" "$@" 2>&1)"
    RC=$?
}

t_import_jpeg() {
    run import --repo "$REPO" --session-id "$SESSION_ID" --source "$SOURCE" --destination "$DEST"
    expect_rc 0
    expect_match "$OUT" '\[GROK_ARTIFACT_OK\] type=jpeg width=1 height=1'
    [[ -f "$DEST" ]] || die "destination missing"
    cmp -s "$SOURCE" "$DEST" || die "imported bytes differ from the source"
}
t_refuse_overwrite() {
    run import --repo "$REPO" --session-id "$SESSION_ID" --source "$SOURCE" --destination "$DEST"
    expect_rc_not0
    expect_match "$OUT" 'already exists'
}
t_overwrite_flag() {
    run import --repo "$REPO" --session-id "$SESSION_ID" --source "$SOURCE" --destination "$DEST" --overwrite
    expect_rc 0
    expect_match "$OUT" '\[GROK_ARTIFACT_OK\]'
}
t_refuse_outside_session() {
    cp -- "$SOURCE" "$ROOT/other.jpg"
    run import --repo "$REPO" --session-id "$SESSION_ID" --source "$ROOT/other.jpg" --destination "$REPO/assets/other.jpg"
    expect_rc_not0
    expect_match "$OUT" 'sessions directory'
}
t_refuse_protected_destination() {
    run import --repo "$REPO" --session-id "$SESSION_ID" --source "$SOURCE" --destination "$REPO/.env"
    expect_rc_not0
    expect_match "$OUT" 'protected'
}
t_refuse_wrong_extension() {
    run import --repo "$REPO" --session-id "$SESSION_ID" --source "$SOURCE" --destination "$REPO/assets/hero.png"
    expect_rc_not0
    expect_match "$OUT" 'extension does not match'
}
t_refuse_bad_session_id() {
    run import --repo "$REPO" --session-id "latest" --source "$SOURCE" --destination "$REPO/assets/x.jpg"
    expect_rc_not0
    expect_match "$OUT" 'Invalid session id'
}

run_case "import jpeg" t_import_jpeg
run_case "refuse overwrite" t_refuse_overwrite
run_case "overwrite flag replaces" t_overwrite_flag
run_case "refuse outside session" t_refuse_outside_session
run_case "refuse protected destination" t_refuse_protected_destination
run_case "refuse mismatched extension" t_refuse_wrong_extension
run_case "refuse bad session id" t_refuse_bad_session_id
finish
