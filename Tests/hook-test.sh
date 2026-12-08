#!/bin/sh
# Tests for hooks/ampel-hook.sh. Run: sh Tests/hook-test.sh
set -u
hook="$(cd "$(dirname "$0")/.." && pwd)/hooks/ampel-hook.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export AMPEL_STATE_DIR="$tmp/state" AMPEL_DEBUG_LOG="$tmp/no-debug/debug.log"
fails=0

check() { # name, expected, actual
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails + 1)); fi
}

out=$(printf '%s' '{"session_id":"abc-1","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"}}' | sh "$hook")
check "prints nothing" "" "$out"
check "records event" "PermissionRequest" "$(jq -r .event "$tmp/state/abc-1.json")"
check "records tool" "Bash" "$(jq -r .tool "$tmp/state/abc-1.json")"
check "has ms timestamp" "true" "$(jq '.ts > 1700000000000' "$tmp/state/abc-1.json")"

printf '%s' '{"session_id":"abc-1","hook_event_name":"PreToolUse","tool_name":"Read","agent_id":"sub-7"}' | sh "$hook"
check "subagent events keep main state" "PermissionRequest" "$(jq -r .event "$tmp/state/abc-1.json")"

printf '%s' '{"session_id":"abc-1","hook_event_name":"Notification","notification_type":"idle_prompt"}' | sh "$hook"
check "idle notification keeps main state" "PermissionRequest" "$(jq -r .event "$tmp/state/abc-1.json")"

printf '%s' '{"session_id":"abc-1","hook_event_name":"Notification","notification_type":"permission_prompt"}' | sh "$hook"
check "records notification type" "permission_prompt" "$(jq -r .notification_type "$tmp/state/abc-1.json")"

printf '%s' '{"session_id":"abc-1","hook_event_name":"SessionEnd"}' | sh "$hook"
check "SessionEnd removes state" "no" "$([ -e "$tmp/state/abc-1.json" ] && echo yes || echo no)"

printf '%s' '{"session_id":"../evil","hook_event_name":"Stop"}' | sh "$hook"
check "rejects unsafe session ids" "0" "$(ls "$tmp/state" | wc -l | tr -d ' ')"

printf 'not json' | sh "$hook"; code=$?
check "garbage input exits 0" "0" "$code"

: | sh "$hook"; code=$?
check "empty input exits 0" "0" "$code"

# --- pending background work -------------------------------------------------
st="$tmp/state/bg-1.json"
printf '%s' '{"session_id":"bg-1","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"sleep 20","run_in_background":true},"tool_response":{"backgroundTaskId":"b8d481ow0","stdout":""}}' | sh "$hook"
check "background task becomes pending" "true" "$(jq '.pending | has("b8d481ow0")' "$st")"

printf '%s' '{"session_id":"bg-1","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"x"}}' | sh "$hook"
check "foreground tool keeps pending" "true" "$(jq '.pending | has("b8d481ow0")' "$st")"

printf '%s' '{"session_id":"bg-1","hook_event_name":"Stop"}' | sh "$hook"
check "Stop keeps pending" "Stop true" "$(jq -r '"\(.event) \(.pending | has("b8d481ow0"))"' "$st")"

printf '%s' '{"session_id":"bg-1","hook_event_name":"PostToolUse","tool_name":"Agent","tool_input":{"prompt":"x"},"tool_response":{"isAsync":true,"status":"async_launched","agentId":"a1eabd91"}}' | sh "$hook"
check "async agent becomes pending" "true" "$(jq '.pending | has("a1eabd91")' "$st")"
printf '%s' '{"session_id":"bg-1","hook_event_name":"UserPromptSubmit","prompt":"<task-notification>\n<task-id>a1eabd91</task-id>\n</task-notification>"}' | sh "$hook"
check "agent notification clears pending" "false" "$(jq '.pending | has("a1eabd91")' "$st")"

printf '%s' '{"session_id":"bg-1","hook_event_name":"UserPromptSubmit","prompt":"<task-notification>\n<task-id>b8d481ow0</task-id>\n<status>completed</status>\n</task-notification>"}' | sh "$hook"
check "task notification clears pending" "0" "$(jq '.pending | length' "$st")"

# A task that finishes mid-turn only shows up in the transcript.
printf '%s' '{"session_id":"bg-1","hook_event_name":"PostToolUse","tool_name":"Agent","tool_input":{"prompt":"x"},"tool_response":{"isAsync":true,"agentId":"mid1"}}' | sh "$hook"
printf '%s' '{"session_id":"bg-1","hook_event_name":"PostToolUse","tool_name":"Agent","tool_input":{"prompt":"y"},"tool_response":{"isAsync":true,"agentId":"still2"}}' | sh "$hook"
now_iso=$(date -u +%Y-%m-%dT%H:%M:%S.999Z)
printf '%s\n' "{\"type\":\"attachment\",\"timestamp\":\"$now_iso\",\"attachment\":{\"type\":\"queued_command\",\"prompt\":\"<task-notification>\\n<task-id>mid1</task-id>\\n</task-notification>\"}}" >"$tmp/transcript.jsonl"
printf '%s' "{\"session_id\":\"bg-1\",\"hook_event_name\":\"Stop\",\"transcript_path\":\"$tmp/transcript.jsonl\"}" | sh "$hook"
check "Stop clears tasks the transcript reports finished" "false true" "$(jq -r '"\(.pending | has("mid1")) \(.pending | has("still2"))"' "$st")"
printf '%s' '{"session_id":"bg-1","hook_event_name":"UserPromptSubmit","prompt":"<task-notification>\n<task-id>still2</task-id>\n</task-notification>"}' | sh "$hook"

# An agent that already finished and gets a message works again.
printf '%s' '{"session_id":"bg-1","hook_event_name":"PostToolUse","tool_name":"SendMessage","tool_input":{"to":"a1eabd91","message":"one more thing"},"tool_response":{"success":true,"message":"Message queued"}}' | sh "$hook"
check "message to an agent makes it pending again" "true" "$(jq '.pending | has("a1eabd91")' "$st")"
printf '%s\n' '{"type":"attachment","timestamp":"2020-01-01T00:00:00.000Z","attachment":{"type":"queued_command","prompt":"<task-notification>\n<task-id>a1eabd91</task-id>\n</task-notification>"}}' >"$tmp/transcript.jsonl"
printf '%s' "{\"session_id\":\"bg-1\",\"hook_event_name\":\"Stop\",\"transcript_path\":\"$tmp/transcript.jsonl\"}" | sh "$hook"
check "an older finish in the transcript keeps it pending" "true" "$(jq '.pending | has("a1eabd91")' "$st")"
printf '%s' '{"session_id":"bg-1","hook_event_name":"PostToolUse","tool_name":"SendMessage","tool_input":{"to":"local_1234","message":"hi"},"tool_response":{"success":true}}' | sh "$hook"
check "message to a session is not a task" "false" "$(jq '.pending | has("local_1234")' "$st")"
printf '%s' '{"session_id":"bg-1","hook_event_name":"UserPromptSubmit","prompt":"<task-notification>\n<task-id>a1eabd91</task-id>\n</task-notification>"}' | sh "$hook"

printf '%s' '{"session_id":"bg-1","hook_event_name":"PostToolUse","tool_name":"Workflow","tool_input":{"script":"x"},"tool_response":{"status":"async_launched","taskId":"wlhemszr5","taskType":"local_workflow"}}' | sh "$hook"
check "a started workflow becomes pending" "true" "$(jq '.pending | has("wlhemszr5")' "$st")"
printf '%s' '{"session_id":"bg-1","hook_event_name":"UserPromptSubmit","prompt":"<task-notification>\n<task-id>wlhemszr5</task-id>\n</task-notification>"}' | sh "$hook"
check "workflow notification clears pending" "false" "$(jq '.pending | has("wlhemszr5")' "$st")"

# A workflow can run for many hours. Its transcript folder is kept so the app
# can tell from the files written there that it is still alive.
st="$tmp/state/wf-1.json"
printf '%s' '{"session_id":"wf-1","hook_event_name":"PostToolUse","tool_name":"Workflow","tool_input":{"script":"x"},"tool_response":{"status":"async_launched","taskId":"wlong1","taskType":"local_workflow","transcriptDir":"/home/u/.claude/projects/p/s/subagents/workflows/wf_1"}}' | sh "$hook"
check "a started workflow keeps its folder" "/home/u/.claude/projects/p/s/subagents/workflows/wf_1" "$(jq -r '.dirs.wlong1' "$st")"
old=$(( $(date +%s) * 1000 - 4 * 3600 * 1000 ))
jq -c --argjson old "$old" '.pending = {wlong1: $old, bold: $old} | .dirs.bold = null | del(.dirs.bold)' "$st" >"$st.tmp" && mv "$st.tmp" "$st"
printf '%s' '{"session_id":"wf-1","hook_event_name":"Stop"}' | sh "$hook"
check "a workflow older than 3 h stays pending" "true" "$(jq '.pending | has("wlong1")' "$st")"
check "other tasks older than 3 h are forgotten" "false" "$(jq '.pending | has("bold")' "$st")"
printf '%s' '{"session_id":"wf-1","hook_event_name":"UserPromptSubmit","prompt":"<task-notification>\n<task-id>wlong1</task-id>\n</task-notification>"}' | sh "$hook"
check "workflow notification drops its folder" "false" "$(jq '.dirs // {} | has("wlong1")' "$st")"
printf '%s' '{"session_id":"wf-1","hook_event_name":"PostToolUse","tool_name":"Workflow","tool_input":{},"tool_response":{"status":"async_launched","taskId":"wrel","transcriptDir":"relative/dir"}}' | sh "$hook"
check "only absolute folders are kept" "false" "$(jq '.dirs // {} | has("wrel")' "$st")"
st="$tmp/state/bg-1.json"

# Agents started in parallel fire their hooks at the same moment.
for n in 1 2 3 4 5 6; do
  printf '%s' "{\"session_id\":\"par-1\",\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"Agent\",\"tool_input\":{\"prompt\":\"x\"},\"tool_response\":{\"isAsync\":true,\"agentId\":\"a00$n\"}}" | sh "$hook" &
done
wait
check "parallel agent starts are all pending" "6" "$(jq '.pending | length' "$tmp/state/par-1.json")"

printf '%s' '{"session_id":"bg-1","hook_event_name":"PreToolUse","tool_name":"ScheduleWakeup","tool_input":{"delaySeconds":20,"prompt":"x"}}' | sh "$hook"
check "ScheduleWakeup sets wake_at" "20000" "$(jq '.wake_at - .ts' "$st")"

printf '%s' '{"session_id":"bg-1","hook_event_name":"Stop"}' | sh "$hook"
check "Stop keeps wake_at" "true" "$(jq '.wake_at > 0' "$st")"

printf '%s' '{"session_id":"bg-1","hook_event_name":"UserPromptSubmit","prompt":"something else"}' | sh "$hook"
check "an earlier prompt keeps wake_at" "true" "$(jq '.wake_at > 0' "$st")"

jq '.wake_at = .ts' "$st" >"$st.x" && mv "$st.x" "$st"
printf '%s' '{"session_id":"bg-1","hook_event_name":"UserPromptSubmit","prompt":"wake up"}' | sh "$hook"
check "the fired wakeup clears wake_at" "null" "$(jq '.wake_at' "$st")"

printf '%s' 'not json' | sh "$hook"
printf '%s' '{"session_id":"../x","hook_event_name":"Stop"}' | sh "$hook"
check "bad input writes nothing" "false" "$(test -e "$tmp/state/../x.json" && echo true || echo false)"

printf 'garbage' >"$tmp/state/bad-1.json"
printf '%s' '{"session_id":"bad-1","hook_event_name":"Stop"}' | sh "$hook"
check "corrupt previous state is replaced" "Stop" "$(jq -r .event "$tmp/state/bad-1.json")"

# --- closing questions --------------------------------------------------------
st="$tmp/state/q-1.json"
printf '%s' '{"session_id":"q-1","hook_event_name":"UserPromptSubmit","prompt":"go ahead"}' | sh "$hook"
printf '%s' '{"session_id":"q-1","hook_event_name":"PreToolUse","tool_name":"mcp__ccd_turn__wrap_up","tool_input":{"recap":"x","ask":"Shall I open the PR?","actions":"[]"}}' | sh "$hook"
printf '%s' '{"session_id":"q-1","hook_event_name":"Stop","last_assistant_message":"Done."}' | sh "$hook"
check "wrap_up question marks the stop as asking" "true" "$(jq '.asks' "$st")"

printf '%s' '{"session_id":"q-1","hook_event_name":"UserPromptSubmit","prompt":"yes"}' | sh "$hook"
check "a new prompt clears the question" "false" "$(jq '.asks' "$st")"

printf '%s' '{"session_id":"q-1","hook_event_name":"Stop","last_assistant_message":"All done.\n\nShall I commit this?"}' | sh "$hook"
check "final text ending in a question marks asking" "true" "$(jq '.asks' "$st")"

printf '%s' '{"session_id":"q-1","hook_event_name":"UserPromptSubmit","prompt":"nein"}' | sh "$hook"
printf '%s' '{"session_id":"q-1","hook_event_name":"Stop","last_assistant_message":"Why? Because it is.\n\nDone."}' | sh "$hook"
check "a question earlier in the text does not count" "false" "$(jq '.asks' "$st")"

printf '%s' '{"session_id":"q-1","hook_event_name":"Stop","last_assistant_message":"**Shall I continue?**  "}' | sh "$hook"
check "markdown around the closing question is ignored" "true" "$(jq '.asks' "$st")"

check "no stray temp files" "0" "$(ls -A "$tmp/state" | grep -c '^\.')"

[ "$fails" -eq 0 ] && echo "all hook tests passed" || { echo "$fails failing"; exit 1; }
