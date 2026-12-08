#!/bin/bash
# Claude bridge kit: one-step install, and one-step update.
#
#   git clone https://github.com/ananaymakkar/claude-bridge-kit.git ~/claude-bridge-kit
#   bash ~/claude-bridge-kit/install.sh
#
# First time: copies the claude-bridge folder to ~/Developer/claude-bridge (set
# BRIDGE_DIR to put it somewhere else; an empty folder there is fine) and runs its
# setup: Claude Code check, then two optional steps, a private GitHub copy and the
# background runner (which brings the session briefing with it; the briefing is
# offered on its own only when the runner is declined). Each optional step asks
# first; when nobody can answer (not run in Terminal), it is skipped and the setup
# says how to add it later.
#
# Later: run it again after "git pull" to update. It finds your bridge by itself
# (also one outside ~/Developer), copies the runner's program files into its
# _system/ folder and installs them (the same as "service.sh update"). Your notes,
# tasks, log, projects and settings (config.sh, projects.txt) are never touched. It
# adds lines that .gitignore lacks and template files you do not have yet, and says
# which docs and settings in the kit are newer.
#
#   --copy-only   copy the files and stop there: nothing is installed or restarted.
#
# Tests can point it (and service.sh) elsewhere with BRIDGE_HOME and LAUNCHAGENTS_DIR.

KIT="$(cd "$(dirname "$0")" && pwd)"
SRC="$KIT/claude-bridge"
DEFAULT="$HOME/Developer/claude-bridge"
BRIDGE_HOME="${BRIDGE_HOME:-$HOME/Library/Application Support/claude-bridge}"
PLIST="${LAUNCHAGENTS_DIR:-$HOME/Library/LaunchAgents}/local.claude-bridge.runner.plist"
# The runner's program files: an update replaces these, and nothing else.
PROGRAMS="runner.sh housekeeping.py session-brief.sh service.sh run-as-service.sh start-if-not-running.sh unattended-guard.sh install.sh"
STARTER="Start Bridge Runner.command"
COPY_ONLY=0
[ "${1:-}" = "--copy-only" ] && COPY_ONLY=1

[ -d "$SRC/_system" ] || { echo "Run this from the kit folder: the claude-bridge folder is missing next to install.sh."; exit 1; }

# shown PATH: a path the way a person would type it in Terminal.
shown() {
  case "$1" in
    *[!A-Za-z0-9_./~-]*) printf '"%s"' "$1" ;;
    "$HOME"/*) printf '~%s' "${1#"$HOME"}" ;;
    *) printf '%s' "$1" ;;
  esac
}
is_bridge() { [ -n "$1" ] && [ -d "$1/_system" ] && { [ -f "$1/_system/runner.sh" ] || [ -d "$1/tasks" ]; }; }
same_dir() { [ -n "$1" ] && [ "$(cd "$1" 2>/dev/null && pwd -P)" = "$(cd "$2" 2>/dev/null && pwd -P)" ]; }
# empty_dir DIR: DIR is a folder with nothing in it (a .DS_Store from Finder aside).
empty_dir() { [ -d "$1" ] && [ -z "$(ls -A "$1" 2>/dev/null | grep -vx '\.DS_Store')" ]; }

# busy: names a task Claude Code is working on in the bridge right now (the update
# waits for it, so a running task never sees half old, half new program files): one
# whose task process (its mark in .runner.lock/running/) is still alive, also after
# its session has set the task's Status and is still writing its log entry, or one
# that says "in progress". The runner's own deny-list check (_deny-check) does not count.
busy() {
  p=$(cat "$TARGET/_system/.runner.lock/pid" 2>/dev/null)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null && ps -p "$p" -o command= 2>/dev/null | grep -q 'runner\.sh' || return 1
  b=$(sysctl -n kern.boottime 2>/dev/null | sed -n 's/.*sec = \([0-9]*\).*/\1/p')
  m=$(stat -f %m "$TARGET/_system/.runner.lock/pid" 2>/dev/null)
  if [ -n "$b" ] && [ -n "$m" ] && [ "$m" -lt "$b" ]; then return 1; fi
  for m in "$TARGET"/_system/.runner.lock/running/*.pid; do
    [ -f "$m" ] || continue
    case "$(basename "$m")" in _*) continue ;; esac
    p=$(cat "$m" 2>/dev/null)
    [ -n "$p" ] && kill -0 "$p" 2>/dev/null || continue
    case "$(ps -p "$p" -o command= 2>/dev/null)" in *bash*runner.sh) ;; *) continue ;; esac
    s=$(cat "${m%.pid}.session" 2>/dev/null)
    n=""
    [ -n "$s" ] && n=$(ps -p "$s" -o command= 2>/dev/null | sed -n 's/.* --name bridge: \(.*\) --add-dir .*/\1/p' | head -1)
    if [ -n "$n" ]; then echo "$n.md"; else echo "a task for $(basename "$m" .pid)"; fi
    return 0
  done
  for t in "$TARGET"/tasks/*.md; do
    [ -f "$t" ] || continue
    case "$(basename "$t")" in _*) continue ;; esac
    if grep -qi '^Status: *in progress' "$t"; then basename "$t"; return 0; fi
  done
  return 1
}

# add_missing FILE: copy the kit's FILE (a path inside the bridge) when the bridge has none.
add_missing() {
  [ -f "$SRC/$1" ] && [ ! -e "$TARGET/$1" ] || return 0
  mkdir -p "$(dirname "$TARGET/$1")" && cp "$SRC/$1" "$TARGET/$1" && echo "Added $1 (it was missing)."
}

# Which bridge: BRIDGE_DIR if set, else the one the background service on this Mac
# uses (it may be outside ~/Developer), else ~/Developer/claude-bridge.
in_use=""
[ -f "$BRIDGE_HOME/installed.txt" ] && in_use=$(sed -n 's/^Bridge folder: //p' "$BRIDGE_HOME/installed.txt" | head -1)
if [ -z "$in_use" ] && [ -f "$PLIST" ]; then
  in_use=$(plutil -extract EnvironmentVariables.BRIDGE_DIR raw -o - "$PLIST" 2>/dev/null)
  if [ -z "$in_use" ]; then
    p=$(plutil -extract ProgramArguments.1 raw -o - "$PLIST" 2>/dev/null)
    case "$p" in */_system/run-as-service.sh) in_use="${p%/_system/run-as-service.sh}" ;; esac
  fi
fi
is_bridge "$in_use" || in_use=""
if [ -n "${BRIDGE_DIR:-}" ]; then
  TARGET="$BRIDGE_DIR"
  case "$TARGET" in "~"*) TARGET="$HOME${TARGET#\~}" ;; /*) ;; *) TARGET="$PWD/$TARGET" ;; esac
  TARGET="${TARGET%/}"
elif [ -n "$in_use" ] && ! same_dir "$in_use" "$DEFAULT"; then
  if is_bridge "$DEFAULT"; then
    echo "This Mac has two bridge folders: $(shown "$in_use") (the background service uses it) and $(shown "$DEFAULT")."
    echo "Say which one to update, for example: BRIDGE_DIR=$(shown "$in_use") bash $(shown "$KIT/install.sh")"
    exit 1
  fi
  TARGET="$in_use"
else
  TARGET="$DEFAULT"
fi

if is_bridge "$TARGET"; then
  if t=$(busy); then
    echo "Claude Code is working on $t right now. Run this again when that task has finished; nothing was changed."
    exit 1
  fi
  echo "Updating the bridge at $(shown "$TARGET"): the runner's program files only. Your notes, tasks, log, projects and settings stay as they are."
  # Copy each changed file beside the old one first, then swap them in, so a running
  # runner is never cut in half and a failed copy changes nothing.
  changed=""
  for f in $PROGRAMS "$STARTER"; do
    [ -f "$SRC/_system/$f" ] || continue
    cmp -s "$SRC/_system/$f" "$TARGET/_system/$f" && continue
    if ! { cp "$SRC/_system/$f" "$TARGET/_system/.$f.new" && chmod 755 "$TARGET/_system/.$f.new"; }; then
      echo "Could not copy $f into $(shown "$TARGET/_system"). Nothing was changed."
      for g in $PROGRAMS "$STARTER"; do rm -f "$TARGET/_system/.$g.new"; done
      exit 1
    fi
    changed="$changed|$f"
  done
  for f in $PROGRAMS "$STARTER"; do
    case "$changed|" in *"|$f|"*) mv -f "$TARGET/_system/.$f.new" "$TARGET/_system/$f" || { echo "Could not update $f."; exit 1; } ;; esac
  done
  if [ -n "$changed" ]; then echo "Updated: $(printf '%s' "${changed#|}" | sed 's/|/, /g')."; else echo "The program files were already up to date."; fi

  # New template files, only where the bridge has none. The waiting-list task counts
  # as there once it is switched on (renamed without the "_").
  [ -e "$TARGET/tasks/repeat/bridge-waiting-list.md" ] || add_missing tasks/repeat/_bridge-waiting-list.md
  for f in notes/bridge.md notes/_TEMPLATE.md tasks/_TEMPLATE.md _system/config.sh _system/projects.txt; do add_missing "$f"; done

  # .gitignore: add the kit's lines that are missing (personal and secret files, and
  # this Mac's own state, stay off GitHub).
  if [ ! -f "$TARGET/.gitignore" ]; then
    cp "$SRC/.gitignore" "$TARGET/.gitignore" && echo "Added .gitignore."
  else
    missing=$(grep -v '^#' "$SRC/.gitignore" | while IFS= read -r l; do
      [ -n "$l" ] && ! grep -qxF -- "$l" "$TARGET/.gitignore" && printf '%s\n' "$l"
    done)
    if [ -n "$missing" ]; then
      [ -n "$(tail -c 1 "$TARGET/.gitignore")" ] && echo >> "$TARGET/.gitignore"
      { echo "# Added by the kit's update on $(date '+%d %b %Y'): these stay on this Mac and never go to GitHub"
        printf '%s\n' "$missing"; } >> "$TARGET/.gitignore"
      echo "Added to .gitignore: $(printf '%s' "$missing" | tr '\n' ' ')"
    fi
  fi

  # What the update leaves alone, though the kit has something newer.
  differ=""
  for f in README.md RULES.md SETUP-FOR-CLAUDE-CODE.md tasks/_TEMPLATE.md notes/_TEMPLATE.md; do
    [ -f "$SRC/$f" ] && [ -f "$TARGET/$f" ] && ! cmp -s "$SRC/$f" "$TARGET/$f" && differ="$differ, $f"
  done
  [ -n "$differ" ] && echo "Left as they are (they may hold your own changes), though the kit's copies differ: ${differ#, }. The kit's copies are in $(shown "$SRC")."
  new=""
  for k in $(sed -n 's/^\([A-Z][A-Z0-9_]*\)=.*/\1/p' "$SRC/_system/config.sh"); do
    grep -q "^[[:space:]]*\(export[[:space:]]\{1,\}\)\{0,1\}$k=" "$TARGET/_system/config.sh" 2>/dev/null || new="$new, $k"
  done
  [ -n "$new" ] && echo "Your _system/config.sh does not set these newer settings, so the runner uses their defaults: ${new#, }. The kit's copy explains them: $(shown "$SRC/_system/config.sh")"

  if [ "$COPY_ONLY" = "1" ]; then
    echo "Copied only: nothing was installed or restarted."
    if [ -f "$PLIST" ]; then
      echo "To start using the new version: bash $(shown "$TARGET/_system/service.sh") update"
    else
      echo "To set it up: bash $(shown "$TARGET/_system/install.sh")"
    fi
    exit 0
  fi
  echo
  exec bash "$TARGET/_system/install.sh" --update
elif [ -e "$TARGET" ] && ! empty_dir "$TARGET"; then
  # The example names a place that is free: not this one, and empty or not there yet.
  alt="$HOME/claude-bridge-new"
  for a in "$DEFAULT" "$HOME/claude-bridge" "$HOME/Developer/claude-bridge-2" "$HOME/claude-bridge-2"; do
    if [ ! -e "$a" ] || empty_dir "$a"; then alt="$a"; break; fi
  done
  echo "$(shown "$TARGET") exists but is not a bridge folder. Move it away, or put the bridge somewhere else with BRIDGE_DIR, for example:"
  echo "    BRIDGE_DIR=$(shown "$alt") bash $(shown "$KIT/install.sh")"
  exit 1
else
  # A new folder, or an empty one that is already there (the bridge goes into it).
  if [ -d "$TARGET" ]; then
    cp -R "$SRC/" "$TARGET" || { echo "Could not copy the bridge into $(shown "$TARGET")."; exit 1; }
  else
    mkdir -p "$(dirname "$TARGET")" && cp -R "$SRC" "$TARGET" || { echo "Could not copy the folder to $(shown "$TARGET")."; exit 1; }
  fi
  echo "Copied the bridge folder to $(shown "$TARGET")."
  # The bridge's own line in projects.txt names the usual place; point it here.
  if [ "$TARGET" != "$DEFAULT" ] && [ -f "$TARGET/_system/projects.txt" ]; then
    case "$TARGET" in "$HOME"/*) d="~${TARGET#"$HOME"}" ;; *) d="$TARGET" ;; esac
    D="$d" awk 'BEGIN { d = ENVIRON["D"] } !done && $1 == "bridge" { printf "%-16s%s\n", "bridge", d; done = 1; next } { print }' \
      "$TARGET/_system/projects.txt" > "$TARGET/_system/.projects.txt.new" && mv -f "$TARGET/_system/.projects.txt.new" "$TARGET/_system/projects.txt"
  fi
  if [ "$COPY_ONLY" = "1" ]; then
    echo "To set it up: bash $(shown "$TARGET/_system/install.sh")"
    exit 0
  fi
  echo
  exec bash "$TARGET/_system/install.sh"
fi
