#!/bin/bash
# Claude bridge kit: one-step install, and one-step update.
#
#   git clone https://github.com/ananaymakkar/claude-bridge-kit.git ~/claude-bridge-kit
#   bash ~/claude-bridge-kit/install.sh
#
# First time: copies the claude-bridge folder to ~/Developer/claude-bridge and runs
# its setup (Claude Code check, optional private GitHub copy, background runner,
# session briefing). Every step asks before it changes anything outside the folder.
#
# Later: run it again after "git pull" to update. An update replaces only the
# runner's own scripts in _system/. Your notes, tasks, log, projects and settings
# are never touched.

KIT="$(cd "$(dirname "$0")" && pwd)"
TARGET="${BRIDGE_DIR:-$HOME/Developer/claude-bridge}"
SCRIPTS="runner.sh housekeeping.py session-brief.sh service.sh run-as-service.sh install.sh"

[ -d "$KIT/claude-bridge/_system" ] || { echo "Run this from the kit folder: the claude-bridge folder is missing next to install.sh."; exit 1; }

if [ -d "$TARGET/_system" ]; then
  echo "Updating the bridge at $TARGET (scripts only; your notes, tasks and settings stay as they are)."
  for f in $SCRIPTS; do
    # Copy beside the old file, then swap, so a running runner is never cut in half.
    cp "$KIT/claude-bridge/_system/$f" "$TARGET/_system/.$f.new" && chmod +x "$TARGET/_system/.$f.new" && mv "$TARGET/_system/.$f.new" "$TARGET/_system/$f" || { echo "Could not update $f."; exit 1; }
  done
  mkdir -p "$TARGET/tasks/repeat"
  [ -e "$TARGET/tasks/repeat/_bridge-waiting-list.md" ] || [ -e "$TARGET/tasks/repeat/bridge-waiting-list.md" ] || cp "$KIT/claude-bridge/tasks/repeat/_bridge-waiting-list.md" "$TARGET/tasks/repeat/"
  grep -qxF '_system/NEEDS-LOGIN' "$TARGET/.gitignore" 2>/dev/null || printf '%s\n' "# This Mac's own state" '_system/NEEDS-LOGIN' >> "$TARGET/.gitignore"
  echo "Scripts updated."
  if [ "${1:-}" != "--copy-only" ]; then
    if [ "$(uname)" = "Darwin" ] && [ -f "$HOME/Library/LaunchAgents/local.claude-bridge.runner.plist" ]; then
      bash "$TARGET/_system/service.sh" restart
    else
      echo "If the runner is open in a Terminal window, stop it there (Ctrl+C) so the new version can start."
    fi
  fi
elif [ -e "$TARGET" ]; then
  echo "$TARGET exists but is not a bridge folder. Move it away, or set BRIDGE_DIR to another place, and run this again."
  exit 1
else
  mkdir -p "$(dirname "$TARGET")" && cp -R "$KIT/claude-bridge" "$TARGET" || { echo "Could not copy the folder to $TARGET."; exit 1; }
  echo "Copied the bridge folder to $TARGET."
fi

[ "${1:-}" = "--copy-only" ] && exit 0
echo
exec bash "$TARGET/_system/install.sh"
