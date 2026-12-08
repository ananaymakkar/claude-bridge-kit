#!/bin/bash
# Starts the bridge runner as a background service (no Terminal window).
# macOS runs this file through the LaunchAgent local.claude-bridge.runner: at
# login, and again if the runner ever crashes. service.sh installs that, and this
# file runs from the installed copy (~/Library/Application Support/claude-bridge),
# next to the runner.sh it starts.
#
# A background service starts with a bare PATH, so this first borrows the PATH
# of your normal Terminal (where git, gh, node and claude are found), then hands
# over to runner.sh.
# It does not start the runner while _system/STOPPED exists ("service.sh stop").
# If the bridge folder is missing, it says so once and waits for the folder,
# instead of failing and being started again every minute.

HERE="$(cd "$(dirname "$0")" && pwd)"

# The bridge folder: BRIDGE_DIR (set by the LaunchAgent), else BRIDGE_DIR in
# config.sh, else the one installed.txt names, else the folder this file sits in
# when that is a bridge's _system folder.
ENV_BRIDGE_DIR="${BRIDGE_DIR:-}"
BRIDGE_DIR=""
NOTIFICATIONS=1
[ -f "$HERE/config.sh" ] && . "$HERE/config.sh" >/dev/null 2>&1
BRIDGE="${ENV_BRIDGE_DIR:-$BRIDGE_DIR}"
[ -z "$BRIDGE" ] && [ -f "$HERE/installed.txt" ] && BRIDGE=$(sed -n 's/^Bridge folder: //p' "$HERE/installed.txt" | head -1)
[ -z "$BRIDGE" ] && [ "${HERE##*/}" = "_system" ] && BRIDGE="${HERE%/*}"
BRIDGE="${BRIDGE:-$HOME/Developer/claude-bridge}"
export BRIDGE_DIR="$BRIDGE"
SYS="$BRIDGE/_system"

stamp() { date '+%d %b %Y %H:%M:%S'; }
notify() {
  [ "${NOTIFICATIONS:-1}" = "1" ] || return 0
  command -v osascript >/dev/null 2>&1 || return 0
  osascript -e "display notification \"$(printf '%s' "$2" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')\" with title \"$1\"" >/dev/null 2>&1 || true
}

# Missing bridge folder: say so once (a line here and one notification), then wait.
w=""
trap '[ -n "$w" ] && kill "$w" 2>/dev/null; exit 0' TERM INT
if [ ! -d "$SYS" ]; then
  echo "$(stamp)  The bridge folder $BRIDGE is missing, so the runner cannot start. Waiting for it (checked every 10 minutes)."
  if [ ! -f "$HERE/bridge-missing.said" ]; then
    : > "$HERE/bridge-missing.said"
    notify "Claude bridge: needs you" "The bridge folder is missing, so the runner cannot start: $BRIDGE"
  fi
  while [ ! -d "$SYS" ]; do sleep 600 & w=$!; wait "$w"; done
  w=""
  echo "$(stamp)  The bridge folder is back; starting the runner."
fi
rm -f "$HERE/bridge-missing.said"
trap - TERM INT

# From here on the output goes to the bridge's own service log, next to the run logs.
mkdir -p "$SYS/runs" 2>/dev/null && exec >>"$SYS/runs/runner-service.log" 2>&1

if [ -f "$SYS/STOPPED" ]; then
  echo "$(stamp)  Not starting the runner: it was stopped on purpose (_system/STOPPED). Start it with: bash $SYS/service.sh start"
  exit 0
fi
if [ ! -f "$HERE/runner.sh" ]; then
  echo "$(stamp)  runner.sh is missing from $HERE, so the runner cannot start. Set it up again with: bash $SYS/service.sh install"
  if [ ! -f "$HERE/runner-missing.said" ]; then
    : > "$HERE/runner-missing.said" 2>/dev/null
    notify "Claude bridge: needs you" "The runner's installed copy is incomplete. In Terminal run: bash $SYS/service.sh install"
  fi
  exit 0
fi
rm -f "$HERE/runner-missing.said"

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

echo "$(stamp)  service starting the runner"
export BRIDGE_AS_SERVICE=1     # tells runner.sh it runs as the service (how it ends then matters to launchd)
exec /bin/bash "$HERE/runner.sh"
