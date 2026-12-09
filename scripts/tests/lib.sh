#!/usr/bin/env bash
# Shared helpers for the bash tests. Source this file; do not run it.
# Each case runs in a subshell so environment changes do not leak. Assertions call `die`, which ends the case.
PASSED=0
FAILED=0
# --filter <text>: run only the cases whose name contains <text> (case-insensitive). TOTAL counts every case, MATCHED the ones run.
# GROK_TEST_TIMING=1: PASS lines get the elapsed seconds and a slowest-first summary is printed before the final line.
FILTER=""
FILTER_LC=""
TOTAL=0
MATCHED=0
TIMING_LINES=""

parse_test_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --filter)
                [[ $# -ge 2 ]] || { printf 'ERROR: --filter needs a value\n' >&2; exit 1; }
                FILTER="$2"
                FILTER_LC="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"
                shift 2 ;;
            *) printf 'ERROR: unknown argument: %s\n' "$1" >&2; exit 1 ;;
        esac
    done
}

# Nanoseconds since the epoch; falls back to whole seconds where date has no %N (macOS, Bash 3.2).
now_ns() {
    local t
    t="$(date +%s%N)"
    case "$t" in
        *N*) t="$(( $(date +%s) * 1000000000 ))" ;;
    esac
    printf '%s' "$t"
}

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
    local name="$1" fn="$2" output rc t0="" t1 tenths="" suffix="" name_lc
    TOTAL=$((TOTAL + 1))
    if [[ -n "$FILTER" ]]; then
        name_lc="$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')"
        [[ "$name_lc" == *"$FILTER_LC"* ]] || return 0
    fi
    MATCHED=$((MATCHED + 1))
    [[ "${GROK_TEST_TIMING:-}" == "1" ]] && t0="$(now_ns)"
    output="$( ( "$fn" ) 2>&1 )"
    rc=$?
    if [[ -n "$t0" ]]; then
        t1="$(now_ns)"
        tenths=$(( (t1 - t0 + 50000000) / 100000000 ))
        suffix=" ($((tenths / 10)).$((tenths % 10))s)"
        TIMING_LINES="${TIMING_LINES}${tenths}	${name}
"
    fi
    if [[ "$rc" -eq 0 ]]; then
        PASSED=$((PASSED + 1))
        printf 'PASS %s%s\n' "$name" "$suffix"
    elif [[ "$rc" -eq 77 ]]; then
        PASSED=$((PASSED + 1))
        printf 'PASS %s (skipped: %s)%s\n' "$name" "$output" "$suffix"
    else
        FAILED=$((FAILED + 1))
        printf 'FAIL %s -- %s\n' "$name" "$output"
    fi
}
skip() { printf '%s' "$*"; exit 77; }

print_timing_summary() {
    local sum=0 t name
    [[ "${GROK_TEST_TIMING:-}" == "1" ]] || return 0
    printf 'TIMING slowest 10 cases:\n'
    printf '%s' "$TIMING_LINES" | sort -rn -k1,1 | head -n 10 | while IFS=$'\t' read -r t name; do
        printf '  %d.%ds  %s\n' "$((t / 10))" "$((t % 10))" "$name"
    done
    while IFS=$'\t' read -r t name; do
        [[ -n "$t" ]] && sum=$((sum + t))
    done <<< "$TIMING_LINES"
    printf 'TIMING total %d.%ds\n' "$((sum / 10))" "$((sum % 10))"
}

finish() {
    local tail_text=""
    if [[ -n "$FILTER" ]]; then
        if [[ "$MATCHED" -eq 0 ]]; then
            printf 'ERROR: no case matches filter "%s" (0 of %d cases)\n' "$FILTER" "$TOTAL" >&2
            exit 1
        fi
        tail_text=" (filter: \"$FILTER\", $MATCHED of $TOTAL cases)"
    fi
    print_timing_summary
    if [[ "$FAILED" -gt 0 ]]; then
        printf 'FAILED %d / %d%s\n' "$FAILED" "$((PASSED + FAILED))" "$tail_text"
        exit 1
    fi
    printf 'OK %d%s\n' "$PASSED" "$tail_text"
}
