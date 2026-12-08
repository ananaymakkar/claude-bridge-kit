#!/bin/bash
# Double-click to start the Claude bridge runner.
# With the background service installed, this starts the service (the same as
# "bash service.sh start"); otherwise the runner runs in this Terminal window
# (keep it open). Either way it undoes a "service.sh stop".
SYS="$(cd "$(dirname "$0")" && pwd)"
if [ -f "${LAUNCHAGENTS_DIR:-$HOME/Library/LaunchAgents}/local.claude-bridge.runner.plist" ]; then
  exec /bin/bash "$SYS/service.sh" start
fi
rm -f "$SYS/STOPPED"
exec /bin/bash "$SYS/runner.sh"
