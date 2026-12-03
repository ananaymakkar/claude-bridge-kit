#!/bin/bash
# Starts the bridge runner as a background service (no Terminal window).
# macOS runs this file through the LaunchAgent local.claude-bridge.runner: at
# login, and again if the runner ever crashes. service.sh installs that.
#
# A background service starts with a bare PATH, so this first borrows the PATH
# of your normal Terminal (where git, gh, node and claude are found), then hands
# over to runner.sh.

SYS="$(cd "$(dirname "$0")" && pwd)"

tmp=$(mktemp -t bridge-path) || tmp=""
if [ -n "$tmp" ]; then
  ( "${SHELL:-/bin/zsh}" -lic 'printf "%s" "$PATH"' >"$tmp" 2>/dev/null </dev/null ) &
  p=$!
  i=0
  while kill -0 "$p" 2>/dev/null && [ "$i" -lt 20 ]; do sleep 1; i=$((i + 1)); done
  kill -0 "$p" 2>/dev/null && kill -TERM "$p" 2>/dev/null
  P=$(tail -1 "$tmp" 2>/dev/null)
  rm -f "$tmp"
  case "$P" in */*) export PATH="$P" ;; esac
fi
export PATH="$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

echo "$(date '+%d %b %Y %H:%M:%S')  service starting the runner"
exec /bin/bash "$SYS/runner.sh"
