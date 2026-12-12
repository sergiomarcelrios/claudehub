#!/bin/bash
# ClaudeHub hook: records Claude Code session state in ~/.claude/hub/sessions/<session_id>.json
# Reads the hook JSON on stdin. Prints nothing (stdout of some hooks is fed back to Claude).
# Always exits 0 so it can never block Claude Code.

mkdir -p "$HOME/.claude/hub/sessions"
exec 1>/dev/null 2>>"$HOME/.claude/hub/hook-errors.log"
JQ=$(command -v jq || echo /usr/bin/jq)
DIR="$HOME/.claude/hub/sessions"
mkdir -p "$DIR"

INPUT=$(cat)
SID=$(printf '%s' "$INPUT" | "$JQ" -r '.session_id // empty')
EVENT=$(printf '%s' "$INPUT" | "$JQ" -r '.hook_event_name // empty')
[ -z "$SID" ] && exit 0
FILE="$DIR/$SID.json"

# Idle notice (~60s after Claude finishes): not a request for input. Keep the existing state.
if [ "$EVENT" = "Notification" ]; then
  NTYPE=$(printf '%s' "$INPUT" | "$JQ" -r '.notification_type // empty')
  NMSG=$(printf '%s' "$INPUT" | "$JQ" -r '.message // empty')
  if [ "$NTYPE" = "idle_prompt" ] || { [ -z "$NTYPE" ] && printf '%s' "$NMSG" | grep -qi "waiting for your input"; }; then
    [ -f "$FILE" ] && exit 0
    INPUT=$(printf '%s' "$INPUT" | "$JQ" -c '.hook_event_name = "Stop" | .last_assistant_message = ""')
    EVENT="Stop"
  fi
fi

if [ "$EVENT" = "SessionEnd" ]; then
  rm -f "$FILE"
  exit 0
fi

# Find the claude process: walk up from our parent until comm is "claude".
PID=$PPID
p=$PPID
for _ in 1 2 3 4 5 6; do
  [ -z "$p" ] || [ "$p" -le 1 ] && break
  comm=$(ps -o comm= -p "$p" 2>/dev/null)
  case "$(basename "$comm")" in
    claude|claude-*) PID=$p; break ;;
  esac
  p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
done
TTY=$(ps -o tty= -p "$PID" 2>/dev/null | tr -d ' ')
case "$TTY" in ""|"??") TTY="" ;; *) TTY="/dev/$TTY" ;; esac

# For Stop without last_assistant_message, read the last assistant text from the transcript.
FALLBACK=""
if [ "$EVENT" = "Stop" ]; then
  HAS=$(printf '%s' "$INPUT" | "$JQ" -r '.last_assistant_message // empty | length')
  TP=$(printf '%s' "$INPUT" | "$JQ" -r '.transcript_path // empty')
  if [ -z "$HAS" ] || [ "$HAS" = "0" ]; then
    if [ -n "$TP" ] && [ -f "$TP" ]; then
      FALLBACK=$(tail -n 200 "$TP" | "$JQ" -r 'select(.type=="assistant") | .message.content[]? | select(.type=="text") | .text' 2>/dev/null | tail -n 20)
    fi
  fi
fi

# Session title, as shown in the Terminal tab: /rename name, else Claude's auto title.
TITLE=""
TP=$(printf '%s' "$INPUT" | "$JQ" -r '.transcript_path // empty')
if [ -n "$TP" ] && [ -f "$TP" ]; then
  TITLE=$(grep -a -E '"type":"(custom-title|ai-title)"' "$TP" 2>/dev/null | "$JQ" -rs '
    ((map(select(.type=="custom-title")) | last | .customTitle) // (map(select(.type=="ai-title")) | last | .aiTitle) // "")' 2>/dev/null)
fi

PREV='{}'
[ -f "$FILE" ] && PREV=$(cat "$FILE" 2>/dev/null || echo '{}')

NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
TMP="$FILE.tmp.$$"
printf '%s' "$INPUT" | "$JQ" -c \
  --argjson prev "$PREV" --arg tty "$TTY" --argjson pid "$PID" \
  --arg now "$NOW" --arg fallback "$FALLBACK" --arg title "$TITLE" '
  def trim200: (. // "") | tostring | gsub("[\\s]+"; " ") | ltrimstr(" ") | rtrimstr(" ") | .[0:200];
  .hook_event_name as $e
  | (if $e == "SessionStart" then {state:"idle", reason:"start", message:""}
     elif $e == "UserPromptSubmit" then {state:"working", reason:"prompt", message:(.prompt|trim200)}
     elif $e == "PreToolUse" then {state:"working", reason:"prompt", message:("Running " + (.tool_name // "tool"))}
     elif $e == "Notification" then
        {state:"needs_input",
         reason:(.notification_type //
                 (if ((.message // "") | test("permission"; "i")) then "permission_prompt"
                  elif ((.message // "") | test("waiting for your input"; "i")) then "idle_prompt"
                  else "elicitation_dialog" end)),
         message:(.message|trim200)}
     elif $e == "Stop" then {state:"done", reason:"stop",
         message:((.last_assistant_message // $fallback)|trim200)}
     else {state:($prev.state // "idle"), reason:($prev.reason // "start"), message:($prev.message // "")} end) as $s
  | {session_id: .session_id,
     cwd: (.cwd // $prev.cwd // ""),
     project: ((.cwd // $prev.cwd // "") | split("/") | map(select(length>0)) | last // "session"),
     title: (if $title != "" then $title else ($prev.title // "") end),
     tty: (if $tty != "" then $tty else ($prev.tty // "") end),
     pid: $pid,
     state: $s.state, reason: $s.reason, message: $s.message,
     updated_at: $now}
' > "$TMP" && mv -f "$TMP" "$FILE"
rm -f "$TMP"
exit 0
