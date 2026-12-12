#!/usr/bin/env bash
# Fake grok for the bash tests. Same environment contract as fake-grok.ps1.
[[ -n "${FAKE_ARGS:-}" ]] && printf '%s\n' "$@" > "$FAKE_ARGS"
[[ -n "${FAKE_CWD:-}" ]] && pwd > "$FAKE_CWD"
if [[ -n "${FAKE_ENV:-}" ]]; then
    env | grep '^GROK_' | LC_ALL=C sort > "$FAKE_ENV" || true
fi
prompt_path=""
args=("$@")
for ((i = 0; i < ${#args[@]} - 1; i++)); do
    [[ "${args[$i]}" == "--prompt-file" ]] && prompt_path="${args[$((i + 1))]}"
done
if [[ -n "$prompt_path" && -n "${FAKE_PROMPT:-}" && -f "$prompt_path" ]]; then
    cp -f -- "$prompt_path" "$FAKE_PROMPT"
fi
[[ -n "${FAKE_WRITE_FILE:-}" ]] && printf '%s' "${FAKE_WRITE_CONTENT:-fake change}" > "$FAKE_WRITE_FILE"
[[ -n "${FAKE_STDERR:-}" ]] && printf '%s\n' "$FAKE_STDERR" >&2
[[ -n "${FAKE_GROK_SANDBOX_WARN:-}" ]] && printf '%s\n' "warning: sandbox could not be applied: this build has no sandbox enforcement for this platform. The 'read-only' profile is not in effect." >&2
mode="${FAKE_MODE:-success}"
if [[ "$mode" == "sleep" ]]; then sleep 5; mode="success"; fi
# leftover-end / leftover-noend: a child that outlives this process keeps holding the output pipes (it ends by itself after 10 s).
# leftover-end writes text and end; leftover-noend writes text only.
no_end=""
if [[ "$mode" == "leftover-end" || "$mode" == "leftover-noend" ]]; then
    [[ "$mode" == "leftover-noend" ]] && no_end=1
    sleep 10 &
    mode="success"
fi
# leftover-flood: like leftover-end, but the child keeps writing lines to stdout without a pause (it ends by itself after 20 s).
if [[ "$mode" == "leftover-flood" ]]; then
    timeout 20 bash -c 'while :; do echo leftover-noise; done' &
    mode="success"
fi
if [[ "$mode" == "fail" ]]; then echo "fake failure" >&2; exit 7; fi
[[ "$mode" == "malformed" ]] && printf 'not json\n'
[[ "$mode" == "tool" ]] && printf '%s\n' '{"type":"tool_call","toolCallId":"call_1","toolName":"read_file","status":"in_progress"}'
[[ "$mode" == "denied" ]] && printf '%s\n' '{"type":"tool_call_update","toolCallId":"call_1","toolName":"run_terminal_cmd","status":"denied"}'
if [[ "$mode" == "policy-denied" ]]; then
    printf '%s\n' '{"type":"tool_call","toolCallId":"call-1-0","toolName":"read_file","status":"pending"}'
    printf '%s\n' '{"type":"tool_call_update","toolCallId":"call-1-0"}'
    printf '%s\n' '{"type":"tool_call_update","toolCallId":"call-1-0","status":"failed","content":[{"type":"content","content":{"type":"text","text":"Tool `read_file` was not executed: Denied by permission policy: deny rule on read matching \"**/.env\""}}]}'
fi
if [[ "$mode" == "policy-denied-upper" ]]; then
    printf '%s\n' '{"type":"tool_call","toolCallId":"call-2-0","toolName":"read_file","status":"pending"}'
    printf '%s\n' '{"type":"tool_call_update","toolCallId":"call-2-0","status":"FAILED","content":[{"type":"content","content":{"type":"text","text":"Tool `read_file` was not executed: Denied by permission policy: deny rule on read matching \"**/.env\""}}]}'
fi
if [[ "$mode" == "failed-plain" ]]; then
    printf '%s\n' '{"type":"tool_call","toolCallId":"call-3-0","toolName":"read_file","status":"pending"}'
    printf '%s\n' '{"type":"tool_call_update","toolCallId":"call-3-0","status":"failed","content":[{"type":"content","content":{"type":"text","text":"boom"}}]}'
fi
if [[ "$mode" == "failed-rawoutput-lure" ]]; then
    printf '%s\n' '{"type":"tool_call","toolCallId":"call-4-0","toolName":"read_file","status":"pending"}'
    printf '%s\n' '{"type":"tool_call_update","toolCallId":"call-4-0","status":"failed","content":[{"type":"content","content":{"type":"text","text":"boom"}}],"rawOutput":"Tool x was not executed: Denied by permission policy: lure"}'
fi
[[ "$mode" == "error" ]] && printf '%s\n' '{"type":"error","message":"boom"}'
if [[ "$mode" != "empty" && "$mode" != "denied" && "$mode" != "error" ]]; then
    printf '%s\n' '{"type":"text","data":"fake response"}'
fi
[[ -n "$no_end" ]] && exit 0
printf '{"type":"end","stopReason":"%s","sessionId":"00000000-0000-0000-0000-000000000001"}\n' "${FAKE_STOP:-EndTurn}"
exit 0
