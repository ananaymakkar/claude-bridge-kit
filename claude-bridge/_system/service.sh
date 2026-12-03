#!/bin/bash
# Controls the bridge runner's background service on macOS.
#   bash service.sh install    run the runner in the background from now on:
#                              it starts at login and restarts if it crashes
#   bash service.sh status     is it running?
#   bash service.sh restart    stop and start it (needed after editing runner.sh or config.sh)
#   bash service.sh stop       stop it until the next login (use _system/PAUSE to pause instead)
#   bash service.sh uninstall  remove the service; the runner can still be started by hand

SYS="$(cd "$(dirname "$0")" && pwd)"
LABEL="local.claude-bridge.runner"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"
LOCK="$SYS/.runner.lock"

runner_pid() {
  p=$(cat "$LOCK/pid" 2>/dev/null)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null && ps -p "$p" -o command= 2>/dev/null | grep -q "runner.sh" && echo "$p"
}

stop_runner() {
  launchctl bootout "$DOMAIN/$LABEL" >/dev/null 2>&1
  p=$(runner_pid)
  if [ -n "$p" ]; then
    kill -TERM "$p" 2>/dev/null
    i=0
    while kill -0 "$p" 2>/dev/null && [ "$i" -lt 30 ]; do sleep 1; i=$((i + 1)); done
  fi
  [ -z "$(runner_pid)" ]
}

write_plist() {
  mkdir -p "$HOME/Library/LaunchAgents" "$SYS/runs"
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/bash</string>
		<string>$SYS/run-as-service.sh</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>ThrottleInterval</key>
	<integer>60</integer>
	<key>ProcessType</key>
	<string>Background</string>
	<key>WorkingDirectory</key>
	<string>$HOME</string>
	<key>StandardOutPath</key>
	<string>$SYS/runs/runner-service.log</string>
	<key>StandardErrorPath</key>
	<string>$SYS/runs/runner-service.log</string>
</dict>
</plist>
EOF
}

start_service() {
  launchctl bootstrap "$DOMAIN" "$PLIST" 2>/dev/null || launchctl kickstart "$DOMAIN/$LABEL" 2>/dev/null
  i=0
  while [ -z "$(runner_pid)" ] && [ "$i" -lt 45 ]; do sleep 1; i=$((i + 1)); done
  [ -n "$(runner_pid)" ]
}

case "${1:-status}" in
  install|restart)
    [ "$(uname)" = "Darwin" ] || { echo "The background service is for macOS only."; exit 1; }
    for t in "$SYS"/../tasks/*.md; do
      [ -f "$t" ] || continue
      case "$(basename "$t")" in _*) continue ;; esac
      if grep -qi '^Status: *in progress' "$t"; then
        echo "Claude Code is working on $(basename "$t") right now. Try again when that task has finished."
        exit 1
      fi
    done
    stop_runner || { echo "The runner that is already going did not stop. Close its Terminal window and try again."; exit 1; }
    write_plist
    if start_service; then
      echo "The runner is running in the background (process $(runner_pid)). It starts at login and restarts itself after a crash."
      echo "Its output: $SYS/runs/runner-service.log"
    else
      echo "The service did not start. See $SYS/runs/runner-service.log"
      exit 1
    fi
    ;;
  stop)
    stop_runner && echo "Runner stopped. It starts again at the next login, or with: bash $SYS/service.sh restart"
    ;;
  uninstall)
    stop_runner
    rm -f "$PLIST"
    echo "Service removed. Start the runner by hand with \"Start Bridge Runner.command\" when you want it."
    ;;
  status)
    p=$(runner_pid)
    if [ -n "$p" ]; then
      echo "Running (process $p), last check: $(cat "$LOCK/heartbeat" 2>/dev/null)"
    else
      echo "Not running."
    fi
    if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then echo "Background service: installed."; else echo "Background service: not installed."; fi
    [ -f "$SYS/PAUSE" ] && echo "Paused: _system/PAUSE exists (delete it to resume)."
    [ -f "$SYS/NEEDS-LOGIN" ] && echo "Waiting for a sign-in: Claude Code is signed out. In Terminal run: claude auth login"
    ;;
  *)
    echo "Usage: bash service.sh install | status | restart | stop | uninstall"
    exit 1
    ;;
esac
