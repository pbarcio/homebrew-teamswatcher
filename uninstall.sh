#!/bin/bash
# Removes TeamsWatcher, and optionally ownscribe. Your transcripts in ~/ownscribe are always kept.
# Installed by Homebrew as `teamswatcher-uninstall`; run it before `brew uninstall teamswatcher`.
set -euo pipefail

APP_NAME="TeamsWatcher"
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

# What ownscribe is doing now, as in teamswatcher-setup: "ownscribe mcp" (the read-only server that
# Claude Code keeps running) doesn't count.
ownscribe_jobs() {
  ps -axww -o pid=,etime=,args= | OWNSCRIBE_EXE="$HOME/.local/bin/ownscribe" awk '
    {
      exe = ENVIRON["OWNSCRIBE_EXE"]
      at = index($0, exe)
      if (!at || $3 ~ /(^|\/)script$/) next
      rest = substr($0, at + length(exe))
      if (rest != "" && substr(rest, 1, 1) != " ") next
      sub(/^ +/, "", rest)
      if (rest ~ /^mcp( |$)/) next
      if (rest == "" || rest ~ /^-/ || rest ~ /^(transcribe|resume|recover|import)( |$)/) what = "recording or transcribing a call"
      else what = "ownscribe " substr(rest, 1, 80)
      printf "  %s  %s  %s\n", $1, $2, what
    }'
}

jobs="$(ownscribe_jobs)"
if [[ -n "$jobs" ]]; then
  printf '%s\n' "ownscribe is still running (process, running for, what):" "$jobs" >&2
  echo "Re-run when it has finished." >&2
  exit 1
fi

echo "Removing $APP_NAME..."
if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
  osascript -e "quit app \"$APP_NAME\"" >/dev/null 2>&1 || pkill -x "$APP_NAME" || true
  sleep 1
fi
osascript -e "tell application \"System Events\" to delete (every login item whose name is \"$APP_NAME\")" >/dev/null 2>&1 || true
rm -rf "/Applications/$APP_NAME.app" "$HOME/Applications/$APP_NAME.app"
rm -rf "$HOME/.config/teamswatcher" "$HOME/Library/Logs/TeamsWatcher"
echo "$APP_NAME removed. You can also remove its entries under Privacy & Security in System Settings."

read -r -p "Also uninstall ownscribe and its config? [y/N] " answer
if [[ "$answer" =~ ^[Yy] ]]; then
  uv tool uninstall ownscribe >/dev/null 2>&1 || true
  rm -rf "$HOME/.config/ownscribe"
  echo "ownscribe removed."
  echo "Downloaded models remain in ~/.cache/huggingface (shared with other tools); delete them there if you like."
fi

echo "Transcripts in ~/ownscribe were left in place."
if [[ -d "$HOME/.local/share/ownscribe" ]]; then
  echo "The voices you named are still in ~/.local/share/ownscribe; delete that folder to forget them."
fi
if command -v brew >/dev/null 2>&1 && brew list --formula teamswatcher >/dev/null 2>&1; then
  echo "To finish, run: brew uninstall teamswatcher"
fi
