#!/bin/bash
# Installs the ClaudeHub hook into ~/.claude/hooks and merges hook entries into ~/.claude/settings.json.
# Usage: install-hooks.sh [path-to-claudehub-hook.sh]
set -euo pipefail
JQ=$(command -v jq || echo /usr/bin/jq)
SRC="${1:-$(cd "$(dirname "$0")/.." && pwd)/hooks/claudehub-hook.sh}"
DEST="$HOME/.claude/hooks/claudehub-hook.sh"
SETTINGS="$HOME/.claude/settings.json"
CMD="~/.claude/hooks/claudehub-hook.sh"

mkdir -p "$HOME/.claude/hooks" "$HOME/.claude/hub/sessions"
cp "$SRC" "$DEST"
chmod +x "$DEST"

[ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"
cp "$SETTINGS" "$SETTINGS.bak-claudehub-$(date +%s)"

TMP=$(mktemp)
"$JQ" --arg cmd "$CMD" '
  def entry($m): {matcher: $m, hooks: [{type: "command", command: $cmd, timeout: 5}]};
  def strip: map(select(((.hooks // []) | map(.command // "") | any(test("claudebar|ClaudeBar|claudehub-hook"))) | not));
  .hooks = (.hooks // {})
  | .hooks |= with_entries(.value |= strip)
  | .hooks.SessionStart     = ((.hooks.SessionStart // [])     + [entry("")])
  | .hooks.UserPromptSubmit = ((.hooks.UserPromptSubmit // []) + [entry("")])
  | .hooks.PreToolUse       = ((.hooks.PreToolUse // [])       + [entry("")])
  | .hooks.Notification     = ((.hooks.Notification // [])     + [entry("permission_prompt|elicitation_dialog")])
  | .hooks.Stop             = ((.hooks.Stop // [])             + [entry("")])
  | .hooks.SessionEnd       = ((.hooks.SessionEnd // [])       + [entry("")])
  | .hooks |= with_entries(select(.value | length > 0))
' "$SETTINGS" > "$TMP"
"$JQ" empty "$TMP"   # validate
mv "$TMP" "$SETTINGS"
echo "ClaudeHub hooks installed → $DEST"
