#!/usr/bin/env bash
# Shared helpers for the bash tests. Source this file; do not run it.
# Each case runs in a subshell so environment changes do not leak. Assertions call `die`, which ends the case.
PASSED=0
FAILED=0

die() { printf '%s\n' "$*"; exit 1; }
expect_rc() { [[ "$RC" -eq "$1" ]] || die "expected exit $1 but got $RC: $OUT"; }
expect_rc_not0() { [[ "$RC" -ne 0 ]] || die "expected non-zero exit: $OUT"; }
expect_match() { [[ "$1" =~ $2 ]] || die "expected /$2/ in: $1"; }
expect_no_match() { [[ ! "$1" =~ $2 ]] || die "unexpected /$2/ in: $1"; }
# argv helpers read the one-argument-per-line file written by fake-grok.sh.
argv_has() { grep -Fxq -- "$1" "$FAKE_ARGS" || die "argv missing $1"; }
argv_lacks() { ! grep -Fxq -- "$1" "$FAKE_ARGS" || die "argv must not contain $1"; }
argv_after() {
    local flag="$1" prev="" line value=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$prev" == "$flag" ]] && value="$line"
        prev="$line"
    done < "$FAKE_ARGS"
    printf '%s' "$value"
}
write_file() { printf '%s' "$2" > "$1"; }

run_case() {
    local name="$1" fn="$2" output rc
    output="$( ( "$fn" ) 2>&1 )"
    rc=$?
    if [[ "$rc" -eq 0 ]]; then
        PASSED=$((PASSED + 1))
        printf 'PASS %s\n' "$name"
    elif [[ "$rc" -eq 77 ]]; then
        PASSED=$((PASSED + 1))
        printf 'PASS %s (skipped: %s)\n' "$name" "$output"
    else
        FAILED=$((FAILED + 1))
        printf 'FAIL %s -- %s\n' "$name" "$output"
    fi
}
skip() { printf '%s' "$*"; exit 77; }

finish() {
    if [[ "$FAILED" -gt 0 ]]; then
        printf 'FAILED %d / %d\n' "$FAILED" "$((PASSED + FAILED))"
        exit 1
    fi
    printf 'OK %d\n' "$PASSED"
}
