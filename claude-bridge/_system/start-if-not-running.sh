#!/bin/bash
# Safety net: starts the bridge runner's background service unless the runner is
# already running or was stopped on purpose.
# Run daily at 1 PM (this Mac's time) by the LaunchAgent local.claude-bridge.runner-1pm,
# from the installed copy (~/Library/Application Support/claude-bridge). service.sh
# installs both. It never opens a Terminal window.
# It does nothing while _system/STOPPED exists ("service.sh stop"), and never starts
# a second runner: if the pid in .runner.lock/pid is alive, is runner.sh and was
# written since the Mac last started, it exits quietly.

HERE="$(cd "$(dirname "$0")" && pwd)"
ENV_BRIDGE_DIR="${BRIDGE_DIR:-}"
BRIDGE_DIR=""
[ -f "$HERE/config.sh" ] && . "$HERE/config.sh" >/dev/null 2>&1
BRIDGE="${ENV_BRIDGE_DIR:-$BRIDGE_DIR}"
[ -z "$BRIDGE" ] && [ -f "$HERE/installed.txt" ] && BRIDGE=$(sed -n 's/^Bridge folder: //p' "$HERE/installed.txt" | head -1)
[ -z "$BRIDGE" ] && [ "${HERE##*/}" = "_system" ] && BRIDGE="${HERE%/*}"
BRIDGE="${BRIDGE:-$HOME/Developer/claude-bridge}"
SYS="$BRIDGE/_system"
PIDFILE="$SYS/.runner.lock/pid"
LAUNCHCTL="${LAUNCHCTL:-launchctl}"
PLIST="${LAUNCHAGENTS_DIR:-$HOME/Library/LaunchAgents}/local.claude-bridge.runner.plist"

[ -d "$SYS" ] || exit 0              # the service itself reports a missing bridge folder
[ -f "$SYS/STOPPED" ] && exit 0      # stopped on purpose: leave it off

pid=$(cat "$PIDFILE" 2>/dev/null)
if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null \
   && ps -p "$pid" -o command= 2>/dev/null | grep -q 'runner\.sh'; then
  boot=$(sysctl -n kern.boottime 2>/dev/null | sed -n 's/.*sec = \([0-9]*\).*/\1/p')
  made=$(stat -f %m "$PIDFILE" 2>/dev/null)
  if [ -z "$boot" ] || [ -z "$made" ] || [ "$made" -ge "$boot" ]; then
    exit 0
  fi
fi

if [ -f "$PLIST" ]; then
  echo "$(date '+%d %b %Y %H:%M:%S')  1 PM safety net: the runner was not running; starting the service." >> "$SYS/runs/runner-service.log" 2>/dev/null
  "$LAUNCHCTL" bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null
  exec "$LAUNCHCTL" kickstart "gui/$(id -u)/local.claude-bridge.runner"
fi
echo "$(date '+%d %b %Y %H:%M:%S')  1 PM safety net: no background service is installed, so there is nothing to start. Set it up with: bash $SYS/service.sh install"
exit 0
