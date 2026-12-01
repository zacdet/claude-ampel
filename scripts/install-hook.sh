#!/bin/sh
# Installs the Claude Ampel hook into ~/.claude/settings.json.
#
# - copies hooks/ampel-hook.sh to ~/.claude/ampel/hook.sh
# - adds one Ampel entry per lifecycle event (idempotent)
# - backs up settings.json before changing it (settings.json.bak-ampel-<timestamp>)
#
# Usage: scripts/install-hook.sh [--uninstall] [--remote user@host]
#   --remote  install on an SSH host instead of this Mac (needs jq there)
set -eu

mode=install
remote=""
settings_only=0
while [ $# -gt 0 ]; do
  case "$1" in
    --uninstall) mode=uninstall ;;
    --remote) remote="${2:?--remote needs a host}"; shift ;;
    --settings-only) settings_only=1 ;;   # internal: used on the remote side
    *) echo "usage: $0 [--uninstall] [--remote user@host]" >&2; exit 2 ;;
  esac
  shift
done

repo_dir=$(cd "$(dirname "$0")/.." && pwd)

if [ -n "$remote" ]; then
  case "$remote" in -* | *[!A-Za-z0-9@._-]*) echo "invalid host: $remote" >&2; exit 2 ;; esac
  if ! ssh -- "$remote" 'command -v jq >/dev/null'; then
    echo "jq is missing on $remote. Without the hook the Ampel still shows busy/waiting/idle from the session files." >&2
    exit 1
  fi
  ssh -- "$remote" 'mkdir -p "$HOME/.claude/ampel/state"'
  scp -q -- "$repo_dir/hooks/ampel-hook.sh" "$remote:.claude/ampel/hook.sh"
  extra=""
  [ "$mode" = uninstall ] && extra=" --uninstall"
  ssh -- "$remote" "sh -s -- --settings-only$extra" <"$0"
  exit 0
fi

settings="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
ampel_dir="$HOME/.claude/ampel"
hook_cmd='if [ -r "$HOME/.claude/ampel/hook.sh" ]; then sh "$HOME/.claude/ampel/hook.sh"; else cat >/dev/null 2>&1 || :; fi'
events='["UserPromptSubmit","PreToolUse","PostToolUse","PermissionRequest","Notification","Stop","StopFailure","SessionEnd"]'

command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }
mkdir -p "$(dirname "$settings")"
[ -f "$settings" ] || echo '{}' >"$settings"

mkdir -p "$ampel_dir/state"
if [ "$settings_only" = 0 ]; then
  cp "$repo_dir/hooks/ampel-hook.sh" "$ampel_dir/hook.sh"
fi
chmod +x "$ampel_dir/hook.sh" 2>/dev/null || true

tmp=$(mktemp "$settings.XXXXXX")
jq --arg cmd "$hook_cmd" --argjson events "$events" --arg mode "$mode" '
  # drop every ampel hook command, then matcher groups / events that became empty
  def strip: map(.hooks |= map(select((.command // "") | contains(".claude/ampel/hook.sh") | not)))
             | map(select((.hooks | length) > 0));
  .hooks = ((.hooks // {}) | with_entries(.value |= strip) | with_entries(select((.value | length) > 0)))
  | if $mode == "install" then
      reduce $events[] as $e (.; .hooks[$e] = ((.hooks[$e] // []) + [{hooks: [{type: "command", command: $cmd}]}]))
    else . end
  | if (.hooks | length) == 0 then del(.hooks) else . end
' "$settings" >"$tmp"

if cmp -s "$tmp" "$settings"; then
  rm -f "$tmp"
  echo "settings.json already up to date (hook script refreshed)."
  exit 0
fi

backup="$settings.bak-ampel-$(date +%Y%m%d-%H%M%S)"
cp "$settings" "$backup"
mv "$tmp" "$settings"

echo "Ampel hook ${mode}ed. Backup: $backup"
