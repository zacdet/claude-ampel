#!/bin/sh
# Claude Ampel hook.
#
# Records the latest Claude Code lifecycle event of a session as a small JSON
# file in $AMPEL_STATE_DIR (default ~/.claude/ampel/state/<session_id>.json).
# The Ampel menu bar app reads those files to colour its LEDs.
#
# Rules for a well-behaved hook: print nothing, never block, always exit 0.
# (Stdout of some events is fed back into Claude's context or read as a
# decision, so silence matters.)

state_dir="${AMPEL_STATE_DIR:-$HOME/.claude/ampel/state}"
debug_log="${AMPEL_DEBUG_LOG:-$HOME/.claude/ampel/debug.log}"

payload=$(cat 2>/dev/null)

{
  [ -n "$payload" ] || exit 0
  command -v jq >/dev/null 2>&1 || exit 0
  mkdir -p "$state_dir" || exit 0

  # Optional raw capture for debugging: touch ~/.claude/ampel/debug to enable.
  if [ -e "${debug_log%/*}/debug" ]; then
    printf '%s\n' "$payload" | jq -c '{ts: (now*1000|floor), hook_event_name, session_id, tool_name, notification_type, message, agent_id, agent_type}' >>"$debug_log"
  fi

  # "<session id> <event>", only for events about the main session, so that
  # e.g. subagent activity or an idle notification cannot overwrite a pending
  # permission prompt.
  set -- $(printf '%s' "$payload" | jq -r '
    select(.agent_id == null)
    | select(.hook_event_name != "Notification"
             or (.notification_type | IN("permission_prompt", "elicitation_dialog")))
    | select(.session_id | strings | test("^[A-Za-z0-9_-]+$"))
    | "\(.session_id) \(.hook_event_name)"')
  [ $# -eq 2 ] || exit 0
  sid=$1
  target="$state_dir/$sid.json"
  if [ "$2" = SessionEnd ]; then
    rm -f "$target"
    exit 0
  fi

  # A task that finishes while Claude is mid-turn is handed over inside that
  # turn, without a UserPromptSubmit. So at the end of a turn with open tasks,
  # look up which of them the transcript already reports as finished.
  finished='[]'
  if [ "$2" = Stop ] && grep -q '"pending":{"' "$target" 2>/dev/null; then
    transcript=$(printf '%s' "$payload" | jq -r '.transcript_path // empty')
    if [ -r "$transcript" ]; then
      finished=$(grep -o '<task-id>[A-Za-z0-9_-]*</task-id>' "$transcript" \
        | sed 's/<[^>]*>//g' | sort -u | jq -R . | jq -sc .) || finished='[]'
    fi
  fi

  # Carry over work Claude started that will resume the session on its own:
  # background tasks (until their <task-notification> arrives) and
  # ScheduleWakeup timers. While any is open the Ampel shows "working".
  record=$(printf '%s' "$payload" | jq -c --arg prev "$(cat "$target" 2>/dev/null)" --argjson finished "$finished" '
    . as $in
    | ($prev | (try fromjson catch {}) | (objects // {})) as $prev
    | {session_id, event: .hook_event_name, tool: (.tool_name // null),
       notification_type: (.notification_type // null), ts: (now * 1000 | floor)} as $rec
    | ($prev.pending // {}) as $pending
    | ($in.tool_input // {}) as $input
    | (if ($in.tool_response | type) == "object" then $in.tool_response else {} end) as $resp
    # Bash/Agent with run_in_background, or an Agent the app starts async by default
    | (if $rec.event == "PostToolUse"
          and ($input.run_in_background == true or $resp.isAsync == true) then
         ($resp.backgroundTaskId // $resp.agentId // $resp.taskId) as $id
         | if ($id | type) == "string" then $pending + {($id): $rec.ts} else $pending end
       elif $rec.event == "UserPromptSubmit"
            and (($in.prompt // "") | tostring | startswith("<task-notification>")) then
         ((($in.prompt | capture("<task-id>(?<id>[^<]+)</task-id>")) // {}).id) as $id
         | if $id then $pending | del(.[$id]) else $pending end
       else $pending end
       | with_entries(select(.key | IN($finished[]) | not))) as $pending
    | (if $rec.event == "PreToolUse" and $rec.tool == "ScheduleWakeup"
          and ($input.delaySeconds | type) == "number" then
         $rec.ts + ($input.delaySeconds * 1000 | floor)
       # the wakeup fired: its prompt arrives at (or just before) the due time
       elif $rec.event == "UserPromptSubmit" and ($prev.wake_at // 0) <= $rec.ts + 5000 then null
       else $prev.wake_at end) as $wake
    # Did Claude end the turn with a question for the user? Either the Claude
    # app closing card (wrap_up with "ask"/"blocked") or a final line that
    # ends in "?". Cleared by the next prompt.
    | (($input.ask // $input.blocked // "") | tostring | length > 0) as $wrapAsks
    | (($in.last_assistant_message // "") | tostring
        | split("\n") | map(gsub("[\\s*_\\x60\\x29]+$"; "")) | map(select(length > 0)) | last // ""
        | endswith("?")) as $endsWithQuestion
    | (if $rec.event == "UserPromptSubmit" then false
       elif $rec.event == "PreToolUse" and ($rec.tool // "" | endswith("wrap_up")) and $wrapAsks then true
       elif $rec.event == "Stop" then (($prev.asks // false) or $endsWithQuestion)
       else ($prev.asks // false) end) as $asks
    # forget entries older than 3 h (missed notifications, killed tasks)
    | ($pending | with_entries(select(.value > $rec.ts - 10800000))) as $pending
    | $rec + {pending: $pending, asks: $asks}
    + (if $wake != null and $wake > $rec.ts - 120000 then {wake_at: $wake} else {} end)
  ') || exit 0

  tmp="$state_dir/.$sid.$$"
  printf '%s\n' "$record" >"$tmp" && mv -f "$tmp" "$target"
} >/dev/null 2>&1

exit 0
