#!/bin/bash
# Controls the bridge runner's background service on macOS.
#   bash service.sh install    set it up: copy the runner's program files from this _system
#                              folder into the installed copy (see below), run the runner in
#                              the background (it starts at login and restarts if it crashes),
#                              add the 1 PM safety net and the session briefing, and make this
#                              Mac the runner Mac (RUNNER.md)
#   bash service.sh update     the same as install: run it after any change to _system/
#   bash service.sh status     is it running? (exit code 0: running, and nothing needs you)
#   bash service.sh stop       stop it; it stays stopped (also at login and at 1 PM) until
#                              "start" (to hold back new tasks only, create a file named PAUSE
#                              at the top of the bridge instead)
#   bash service.sh start      start it again after a stop
#   bash service.sh restart    stop it and start it again
#   bash service.sh uninstall  remove the service, the 1 PM safety net, the session briefing
#                              and the installed copy; the runner can still be started by
#                              hand ("Start Bridge Runner.command")
#
# The runner, the 1 PM safety net and the briefing run from the installed copy
# (~/Library/Application Support/claude-bridge), never from the bridge folder, so
# a change that reaches _system/ (from GitHub or anywhere else) does nothing until
# someone runs "update" here. The guard for unattended runs is installed there too,
# but only when its self-test passes; the runner gives it to its own sessions as a
# hook, so it is not in Claude Code's settings.json (an entry an earlier version put
# there is taken out). The runner's state (lock, run logs, _system/PAUSE, STOPPED,
# NEEDS-LOGIN) stays in the bridge's _system/ folder.
# Tests can point these elsewhere: BRIDGE_HOME (the installed copy), LAUNCHAGENTS_DIR,
# LAUNCHCTL (the launchctl command) and CLAUDE_SETTINGS (Claude Code's settings.json).

SYS="$(cd "$(dirname "$0")" && pwd)"
BRIDGE="$(dirname "$SYS")"
BRIDGE_HOME="${BRIDGE_HOME:-$HOME/Library/Application Support/claude-bridge}"
LAUNCHAGENTS_DIR="${LAUNCHAGENTS_DIR:-$HOME/Library/LaunchAgents}"
LAUNCHCTL="${LAUNCHCTL:-launchctl}"
CLAUDE_SETTINGS="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
LABEL="local.claude-bridge.runner"
LABEL_1PM="local.claude-bridge.runner-1pm"
PLIST="$LAUNCHAGENTS_DIR/$LABEL.plist"
PLIST_1PM="$LAUNCHAGENTS_DIR/$LABEL_1PM.plist"
DOMAIN="gui/$(id -u)"
LOCK="$SYS/.runner.lock"
# The files the installed copy holds. runner.sh and run-as-service.sh must exist;
# the others are copied when they exist here (and leave the copy when they do not).
FILES="runner.sh run-as-service.sh housekeeping.py session-brief.sh start-if-not-running.sh unattended-guard.sh config.sh projects.txt"

# shown PATH: a path the way a person would type it in Terminal.
shown() {
  case "$1" in
    *[!A-Za-z0-9_./~-]*) printf '"%s"' "$1" ;;
    "$HOME"/*) printf '~%s' "${1#"$HOME"}" ;;
    *) printf '%s' "$1" ;;
  esac
}
SVC="bash $(shown "$SYS/service.sh")"

# ---------- is the runner running? ----------

boot_time() { sysctl -n kern.boottime 2>/dev/null | sed -n 's/.*sec = \([0-9]*\).*/\1/p'; }

# runner_pid: prints the live runner's process number. Live means: the process in
# .runner.lock/pid is alive, is runner.sh, and wrote that file after the Mac last
# started (a lock left behind by a crash or a power cut is not a runner).
runner_pid() {
  p=$(cat "$LOCK/pid" 2>/dev/null)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null || return 1
  ps -p "$p" -o command= 2>/dev/null | grep -q 'runner\.sh' || return 1
  b=$(boot_time)
  m=$(stat -f %m "$LOCK/pid" 2>/dev/null)
  if [ -n "$b" ] && [ -n "$m" ] && [ "$m" -lt "$b" ]; then return 1; fi
  echo "$p"
}

# busy: names a task that Claude Code is working on right now (a restart would stop
# it): one whose task process (its mark in .runner.lock/running/) is still alive,
# also after its session has set the task's Status and is still writing its log
# entry, or one that says "in progress". A task left "in progress" by a runner that
# is gone does not count: the runner marks such a task as interrupted when it starts
# again. Nor does the runner's own deny-list check (_deny-check): a stop ends it safely.
busy() {
  [ -n "$(runner_pid)" ] || return 1
  for m in "$LOCK"/running/*.pid; do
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
  for t in "$BRIDGE"/tasks/*.md; do
    [ -f "$t" ] || continue
    case "$(basename "$t")" in _*) continue ;; esac
    if grep -qi '^Status: *in progress' "$t"; then basename "$t"; return 0; fi
  done
  return 1
}

# wrapping_up: true when no session is working on a task any more, but the runner is
# still wrapping one up: the session has ended (the runner notices within 5 seconds)
# and the runner writes the task's last lines. No task may say "in progress".
wrapping_up() {
  for wf in "$BRIDGE"/tasks/*.md; do
    [ -f "$wf" ] || continue
    case "$(basename "$wf")" in _*) continue ;; esac
    grep -qi '^Status: *in progress' "$wf" && return 1
  done
  for wf in "$LOCK"/running/*.session; do
    [ -f "$wf" ] || continue
    case "$(basename "$wf")" in _*) continue ;; esac
    wp=$(cat "$wf" 2>/dev/null)
    [ -n "$wp" ] && kill -0 "$wp" 2>/dev/null && return 1
  done
  return 0
}

# busy_wait: the same as busy, but while the runner is only wrapping up a finished
# task (a few seconds), it waits for that, at most 30 seconds, before it answers.
busy_wait() {
  w=0
  while t=$(busy); do
    if [ "$w" -ge 30 ] || ! wrapping_up; then echo "$t"; return 0; fi
    [ "$w" = 0 ] && echo "The runner is finishing $t. Waiting for it (at most 30 seconds)..." >&2
    sleep 1; w=$((w + 1))
  done
  return 1
}

# end_long_sleep PID: end PID's own "sleep N" child when N is 10 or more. The 1.0
# runner waits between checks with a plain "sleep 60", and only reacts to a stop
# once that sleep is over (a 1.1 runner reacts at once, but leaves its sleep
# behind). Short sleeps (a stopping runner waits for its tasks with those) are
# left alone.
end_long_sleep() {
  for c in $(pgrep -P "$1" -x sleep 2>/dev/null); do
    a=$(ps -o args= -p "$c" 2>/dev/null)
    a=${a#sleep }
    case "$a" in ""|*[!0-9]*) continue ;; esac
    [ "$a" -ge 10 ] && kill -TERM "$c" 2>/dev/null
  done
  return 0
}

# stop_runner: stop the service and the runner. The runner gets TERM (an older one
# also has its long sleep ended) and up to 90 seconds to stop its tasks and finish.
# Only as a last resort is it stopped by force (KILL), and only while its command
# line still says runner.sh; tasks it left "in progress" are marked as interrupted
# when the runner next starts.
stop_runner() {
  "$LAUNCHCTL" bootout "$DOMAIN/$LABEL" >/dev/null 2>&1
  p=$(runner_pid)
  if [ -n "$p" ]; then
    kill -TERM "$p" 2>/dev/null
    end_long_sleep "$p"
    i=0
    while kill -0 "$p" 2>/dev/null && [ "$i" -lt 90 ]; do
      sleep 1; i=$((i + 1))
      [ "$i" = 5 ] && end_long_sleep "$p"
    done
    if kill -0 "$p" 2>/dev/null && ps -p "$p" -o command= 2>/dev/null | grep -q 'runner\.sh'; then
      kill -KILL "$p" 2>/dev/null
      i=0
      while kill -0 "$p" 2>/dev/null && [ "$i" -lt 5 ]; do sleep 1; i=$((i + 1)); done
    fi
  fi
  # launchctl bootout can return before launchd has let go of the service (one that
  # is slow to stop). Wait for that too, up to its ExitTimeOut and a little more, so
  # the next start does not meet the old service on its way out.
  i=0
  while [ "$i" -lt 40 ] && "$LAUNCHCTL" print "$DOMAIN/$LABEL" >/dev/null 2>&1; do sleep 1; i=$((i + 1)); done
  [ -z "$(runner_pid)" ]
}

start_service() {
  "$LAUNCHCTL" bootstrap "$DOMAIN" "$PLIST" 2>/dev/null || "$LAUNCHCTL" kickstart "$DOMAIN/$LABEL" 2>/dev/null
  i=0
  while [ -z "$(runner_pid)" ] && [ "$i" -lt 60 ]; do
    sleep 1; i=$((i + 1))
    # If launchd was still letting go of the old service when bootstrap ran, the
    # kickstart did nothing and the service is gone by now: load it again.
    "$LAUNCHCTL" print "$DOMAIN/$LABEL" >/dev/null 2>&1 || "$LAUNCHCTL" bootstrap "$DOMAIN" "$PLIST" 2>/dev/null
  done
  [ -n "$(runner_pid)" ]
}

# plist_program PLIST: the script a LaunchAgent runs.
plist_program() { plutil -extract ProgramArguments.1 raw -o - "$1" 2>/dev/null; }

# ---------- the installed copy ----------

# sums FOLDER: sha256 and name of each program file in FOLDER.
sums() {
  ( cd "$1" 2>/dev/null || exit 0
    set --
    for f in $FILES; do [ -f "$f" ] && set -- "$@" "$f"; done
    [ $# -gt 0 ] && shasum -a 256 "$@" 2>/dev/null )
}

# differs FOLDER: the program files in FOLDER that are not what installed.txt records.
differs() {
  now=$(sums "$1")
  out=""
  for f in $FILES; do
    a=$(printf '%s\n' "$now" | awk -v n="$f" '$2 == n { print $1 }')
    b=$(awk -v n="$f" 'length($1) == 64 && $2 == n { print $1 }' "$BRIDGE_HOME/installed.txt" 2>/dev/null)
    [ "$a" = "$b" ] || out="$out $f"
  done
  printf '%s' "${out# }"
}

# install_copy: copy the program files from _system/ into BRIDGE_HOME, check every
# copy, then lock them against changes (chflags uchg) and record them in installed.txt.
install_copy() {
  mkdir -p "$BRIDGE_HOME" || return 1
  for f in runner.sh run-as-service.sh; do
    [ -f "$SYS/$f" ] || { echo "$(shown "$SYS/$f") is missing."; return 1; }
  done
  # 1. A checked copy of each file next to its place. Nothing in use changes yet.
  #    The guard for unattended runs only when its self-test passed (GUARD_OK);
  #    otherwise an installed one is taken out, and the runner reports it missing.
  for f in $FILES; do
    rm -f "$BRIDGE_HOME/.$f.new"
    [ -f "$SYS/$f" ] || continue
    [ "$f" = "unattended-guard.sh" ] && [ "${GUARD_OK:-1}" != "1" ] && continue
    cp "$SYS/$f" "$BRIDGE_HOME/.$f.new" || return 1
    [ "$(shasum -a 256 <"$SYS/$f")" = "$(shasum -a 256 <"$BRIDGE_HOME/.$f.new")" ] || { echo "The copy of $f came out different."; return 1; }
    case "$f" in *.sh|*.py) chmod 755 "$BRIDGE_HOME/.$f.new" ;; *) chmod 644 "$BRIDGE_HOME/.$f.new" ;; esac
  done
  # 2. Unlock the old files and move the new ones into place (each move is atomic,
  #    and a script that is running keeps reading its old copy).
  for f in $FILES installed.txt; do
    [ -e "$BRIDGE_HOME/$f" ] && chflags nouchg "$BRIDGE_HOME/$f" 2>/dev/null
  done
  for f in $FILES; do
    if [ -f "$BRIDGE_HOME/.$f.new" ]; then
      mv -f "$BRIDGE_HOME/.$f.new" "$BRIDGE_HOME/$f" || return 1
    else
      rm -f "$BRIDGE_HOME/$f"
    fi
  done
  # 3. Record what is installed, then lock it all.
  { echo "# The Claude bridge runner's program files, installed by service.sh. Do not edit them here:"
    echo "# change them in the bridge's _system/ folder, then run: bash <bridge>/_system/service.sh update"
    echo "Installed: $(date '+%d %b %Y %H:%M %Z')"
    echo "Source folder: $SYS"
    echo "Bridge folder: $BRIDGE"
    sums "$BRIDGE_HOME"
  } > "$BRIDGE_HOME/.installed.txt.new" && mv -f "$BRIDGE_HOME/.installed.txt.new" "$BRIDGE_HOME/installed.txt" || return 1
  chmod 644 "$BRIDGE_HOME/installed.txt"
  for f in $FILES installed.txt; do
    [ -f "$BRIDGE_HOME/$f" ] && chflags uchg "$BRIDGE_HOME/$f"
  done
  return 0
}

remove_copy() {
  [ -d "$BRIDGE_HOME" ] || return 0
  for f in $FILES installed.txt; do
    [ -e "$BRIDGE_HOME/$f" ] || continue
    chflags nouchg "$BRIDGE_HOME/$f" 2>/dev/null
    rm -f "$BRIDGE_HOME/$f"
  done
  for f in $FILES installed.txt; do rm -f "$BRIDGE_HOME/.$f.new"; done
  rm -f "$BRIDGE_HOME/service.log" "$BRIDGE_HOME/bridge-missing.said" "$BRIDGE_HOME/runner-missing.said"
  rmdir "$BRIDGE_HOME" 2>/dev/null && return 0
  left=$(ls -A "$BRIDGE_HOME" 2>/dev/null | tr '\n' ' ')
  echo "Left $(shown "$BRIDGE_HOME") in place, because it also holds files service.sh did not make: ${left% }"
}

# ---------- the two LaunchAgents ----------

xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

# write_plists: the service (local.claude-bridge.runner) and, when the installed copy
# has start-if-not-running.sh, the 1 PM safety net (local.claude-bridge.runner-1pm).
# Both run from the installed copy and tell it where the bridge is (BRIDGE_DIR).
write_plists() {
  mkdir -p "$LAUNCHAGENTS_DIR" "$SYS/runs" || return 1
  H=$(xml "$BRIDGE_HOME")
  B=$(xml "$BRIDGE")
  U=$(xml "$HOME")
  cat > "$PLIST.new" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/bash</string>
		<string>$H/run-as-service.sh</string>
	</array>
	<key>EnvironmentVariables</key>
	<dict>
		<key>BRIDGE_DIR</key>
		<string>$B</string>
	</dict>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>ThrottleInterval</key>
	<integer>60</integer>
	<key>ExitTimeOut</key>
	<integer>30</integer>
	<key>ProcessType</key>
	<string>Standard</string>
	<key>WorkingDirectory</key>
	<string>$U</string>
	<key>StandardOutPath</key>
	<string>$H/service.log</string>
	<key>StandardErrorPath</key>
	<string>$H/service.log</string>
</dict>
</plist>
EOF
  plutil -lint "$PLIST.new" >/dev/null 2>&1 && mv -f "$PLIST.new" "$PLIST" || { rm -f "$PLIST.new"; return 1; }
  if [ ! -f "$BRIDGE_HOME/start-if-not-running.sh" ]; then
    rm -f "$PLIST_1PM"
    return 0
  fi
  cat > "$PLIST_1PM.new" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL_1PM</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/bash</string>
		<string>$H/start-if-not-running.sh</string>
	</array>
	<key>EnvironmentVariables</key>
	<dict>
		<key>BRIDGE_DIR</key>
		<string>$B</string>
	</dict>
	<key>StartCalendarInterval</key>
	<dict>
		<key>Hour</key>
		<integer>13</integer>
		<key>Minute</key>
		<integer>0</integer>
	</dict>
	<key>RunAtLoad</key>
	<false/>
	<key>StandardOutPath</key>
	<string>$H/service.log</string>
	<key>StandardErrorPath</key>
	<string>$H/service.log</string>
</dict>
</plist>
EOF
  plutil -lint "$PLIST_1PM.new" >/dev/null 2>&1 && mv -f "$PLIST_1PM.new" "$PLIST_1PM" || { rm -f "$PLIST_1PM.new"; return 1; }
}

# load_1pm: (re)load the 1 PM safety net so launchd uses the new file.
load_1pm() {
  "$LAUNCHCTL" bootout "$DOMAIN/$LABEL_1PM" >/dev/null 2>&1
  [ -f "$PLIST_1PM" ] && "$LAUNCHCTL" bootstrap "$DOMAIN" "$PLIST_1PM" >/dev/null 2>&1
  return 0
}

# ---------- Claude Code's settings.json: the briefing ----------

# hook_path FILE: where settings.json finds FILE of the installed copy ($HOME stays
# a word, the way Claude Code's own examples write it).
hook_path() {
  case "$BRIDGE_HOME/$1" in
    "$HOME"/*) printf '$HOME%s' "${BRIDGE_HOME#"$HOME"}/$1" ;;
    *) printf '%s' "$BRIDGE_HOME/$1" ;;
  esac
}
hook_command() {
  p="$BRIDGE_HOME/$1"
  case "$p" in
    "$HOME"/*) printf '/bin/bash "$HOME%s"' "$(printf '%s' "${p#"$HOME"}" | sed -e 's/[\\"`$]/\\&/g')" ;;
    *) printf '/bin/bash "%s"' "$(printf '%s' "$p" | sed -e 's/[\\"`$]/\\&/g')" ;;
  esac
}

# set_hooks install|remove: point the SessionStart hook at the installed
# session-brief.sh, or take it out. A PreToolUse hook for the guard for unattended
# runs, which an earlier version put there, is always taken out: the runner gives
# the guard to its own sessions, so sessions someone starts by hand never run it.
# Only a hook whose command runs a file named exactly unattended-guard.sh counts;
# every other hook stays as it is. The rest of settings.json and its permissions
# (600 stays 600) are kept, and nothing is written when nothing changes. Prints one
# word: changed, changed-guard (changed, and an old guard hook was taken out),
# unchanged, not-json (the file is not valid JSON: nothing was changed), odd-hooks
# or no-python.
set_hooks() {
  command -v python3 >/dev/null 2>&1 || { echo "no-python"; return 1; }
  brief=""
  if [ "$1" = "install" ]; then
    [ -f "$BRIDGE_HOME/session-brief.sh" ] && brief=$(hook_command session-brief.sh)
  fi
  python3 -I - "$1" "$CLAUDE_SETTINGS" "$brief" <<'PY'
import json, os, re, sys, tempfile

action, path, brief = sys.argv[1:4]
real = os.path.realpath(os.path.expanduser(path))   # a symlinked settings.json stays a symlink
existed = os.path.exists(real)
text = ""
if existed:
    with open(real, encoding="utf-8") as f:
        text = f.read()
try:
    data = json.loads(text) if text.strip() else {}
except ValueError:
    print("not-json"); sys.exit(0)
if not isinstance(data, dict):
    print("not-json"); sys.exit(0)
if not isinstance(data.get("hooks", {}), dict):
    print("odd-hooks"); sys.exit(0)

# (event, file name that marks the bridge's hook, new command or "" to remove, matcher)
WANT = [("SessionStart", "session-brief.sh", brief, None),
        ("PreToolUse", "unattended-guard.sh", "", None)]

# The old guard hook: a command that runs a file named exactly unattended-guard.sh
# (a whole path part, so my-unattended-guard.sh or unattended-guard.sh.bak do not count).
GUARD_FILE = re.compile(r"""(?:^|[\s"'/])unattended-guard\.sh(?=$|[\s"';|&)])""")

def ours(h, name):
    if not (isinstance(h, dict) and isinstance(h.get("command"), str)):
        return False
    if name == "unattended-guard.sh":
        return bool(GUARD_FILE.search(h["command"]))
    return name in h["command"]

hooks = data.get("hooks", {})
changed = False
guard_out = False
for event, name, cmd, matcher in WANT:
    groups = hooks.get(event, [])
    if not isinstance(groups, list):
        continue
    found = False
    kept_groups = []
    for g in groups:
        if not isinstance(g, dict) or not isinstance(g.get("hooks"), list):
            kept_groups.append(g); continue
        had_ours = False
        kept = []
        for h in g["hooks"]:
            if ours(h, name):
                had_ours = True
                if not cmd or found:          # taken out, or a second copy (it would run twice)
                    changed = True
                    if name == "unattended-guard.sh":
                        guard_out = True
                    continue
                found = True
                if h.get("command") != cmd:
                    h["command"] = cmd; changed = True
            kept.append(h)
        g["hooks"] = kept
        if kept or not had_ours:
            kept_groups.append(g)
    if cmd and not found:
        entry = {"hooks": [{"type": "command", "command": cmd, "timeout": 10}]}
        if matcher:
            entry = {"matcher": matcher, "hooks": entry["hooks"]}
        kept_groups.append(entry); changed = True
    if kept_groups:
        hooks[event] = kept_groups
    elif event in hooks:
        del hooks[event]
if hooks:
    data["hooks"] = hooks
elif "hooks" in data and changed:
    del data["hooks"]

if not changed:
    print("unchanged"); sys.exit(0)

indent = 2
for line in text.splitlines()[1:]:
    body = line.lstrip(" \t")
    if body and len(body) < len(line):
        lead = line[:len(line) - len(body)]
        indent = "\t" if lead.startswith("\t") else len(lead)
        break
out = json.dumps(data, indent=indent, ensure_ascii=False) + "\n"
mode = (os.stat(real).st_mode & 0o7777) if existed else 0o600
folder = os.path.dirname(real) or "."
os.makedirs(folder, exist_ok=True)
fd, tmp = tempfile.mkstemp(prefix=".settings-", suffix=".bridge-tmp", dir=folder)
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(out)
    os.chmod(tmp, mode)
    os.replace(tmp, real)
except BaseException:
    try:
        os.unlink(tmp)
    except OSError:
        pass
    raise
print("changed-guard" if guard_out else "changed")
PY
}

# old_guard_hook: true if settings.json still has a PreToolUse hook that runs a file
# named exactly unattended-guard.sh (the same test set_hooks uses to take it out).
old_guard_hook() {
  command -v python3 >/dev/null 2>&1 || return 1
  python3 -I - "$CLAUDE_SETTINGS" 2>/dev/null <<'PY'
import json, re, sys
GUARD_FILE = re.compile(r"""(?:^|[\s"'/])unattended-guard\.sh(?=$|[\s"';|&)])""")
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        groups = json.load(f).get("hooks", {}).get("PreToolUse", [])
    found = any(isinstance(h, dict) and isinstance(h.get("command"), str) and GUARD_FILE.search(h["command"])
                for g in groups if isinstance(g, dict) and isinstance(g.get("hooks"), list) for h in g["hooks"])
except Exception:
    found = False
sys.exit(0 if found else 1)
PY
}

# ---------- the runner Mac (RUNNER.md) ----------

# Only the runner Mac's runner starts tasks and syncs with GitHub. runner.sh writes
# RUNNER.md; this reads it. A Mac's id is the first 10 characters of the sha256 of
# its hardware UUID, worked out the same way as in runner.sh. In tests,
# RUNNER_MAC_ID stands in for this Mac's id (and RUNNER_MAC_NAME for its name),
# for both files.
mac_id() {
  if [ -n "${RUNNER_MAC_ID:-}" ]; then printf '%s\n' "$RUNNER_MAC_ID"; return 0; fi
  u=$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '/"IOPlatformUUID"/ { print $4; exit }')
  [ -n "$u" ] || u=$(cat /etc/machine-id 2>/dev/null)
  [ -n "$u" ] || u=$(scutil --get ComputerName 2>/dev/null)
  [ -n "$u" ] || return 1
  printf '%s' "$u" | shasum -a 256 | cut -c1-10
}

# runner_md FIELD: the value of the first "FIELD: value" line in RUNNER.md.
runner_md() {
  K="$1" awk 'BEGIN { k = ENVIRON["K"] ":"; n = length(k) }
    substr($0, 1, n) == k { v = substr($0, n + 1); sub(/^[ \t]+/, "", v); sub(/[ \t\r]+$/, "", v); print v; exit }' "$BRIDGE/RUNNER.md" 2>/dev/null
}

# claim_mac: make this Mac the runner Mac. The installed runner.sh writes RUNNER.md
# (so the file has one format and one writer); this says what changed.
claim_mac() {
  oldname=$(runner_md "Runner Mac")
  oldid=$(runner_md "Runner Mac id")
  if ! out=$(BRIDGE_DIR="$BRIDGE" /bin/bash "$BRIDGE_HOME/runner.sh" --claim-this-mac 2>&1); then
    echo "Could not name this Mac as the runner Mac in RUNNER.md: $out"
    return 1
  fi
  name=$(runner_md "Runner Mac")
  id=$(runner_md "Runner Mac id")
  if [ -n "$oldid" ] && [ "$oldid" != "$id" ]; then
    echo "This Mac ($name) is now the runner Mac (RUNNER.md). Before, it was $oldname; the runner on that Mac stops starting tasks and syncing."
  elif [ -z "$oldid" ]; then
    echo "This Mac ($name) is now the runner Mac (RUNNER.md)."
  else
    echo "This Mac ($name) is the runner Mac (RUNNER.md)."
  fi
}

# ---------- small messages ----------

pending_note() {
  [ -f "$BRIDGE_HOME/installed.txt" ] || return 0
  pend=$(differs "$SYS")
  [ -n "$pend" ] && echo "Note: _system/ has changes that are not in use yet ($pend). To use them: $SVC update"
  return 0
}

hooks_note() { # hooks_note RESULT WHAT
  case "$1" in
    changed|changed-guard|unchanged) ;;
    not-json) echo "$(shown "$CLAUDE_SETTINGS") is not valid JSON, so service.sh left it as it was (nothing changed for $2). Fix the file, then run this command again." ;;
    odd-hooks) echo "The \"hooks\" part of $(shown "$CLAUDE_SETTINGS") is not in the usual form, so service.sh left the file as it was (nothing changed for $2)." ;;
    no-python) echo "python3 is missing, so service.sh left $(shown "$CLAUDE_SETTINGS") as it was (nothing changed for $2)." ;;
    *) echo "Could not change $(shown "$CLAUDE_SETTINGS") for $2: ${1:-unknown problem}" ;;
  esac
}

case "${1:-status}" in
  install|update)
    [ "$(uname)" = "Darwin" ] || { echo "The background service is for macOS only."; exit 1; }
    case "$BRIDGE_HOME/" in "$BRIDGE"/*) echo "The installed copy ($BRIDGE_HOME) must be outside the bridge folder."; exit 1 ;; esac
    if t=$(busy_wait); then
      echo "Claude Code is working on $t right now. Try again when that task has finished."
      exit 1
    fi
    stop_runner || { echo "The runner that is already going did not stop. Close its Terminal window and try again."; exit 1; }
    # The guard for unattended runs is installed only when its self-test passes.
    GUARD_OK=1
    GUARD_MSG=""
    if [ -f "$SYS/unattended-guard.sh" ] && ! GUARD_MSG=$(/bin/bash "$SYS/unattended-guard.sh" --self-test 2>&1 </dev/null); then
      GUARD_OK=0
    fi
    if ! install_copy; then
      echo "Could not install the program files in $(shown "$BRIDGE_HOME")."
      [ -f "$PLIST" ] && start_service && echo "The runner is running again as it was before (process $(runner_pid))."
      exit 1
    fi
    echo "Installed the runner's program files in $(shown "$BRIDGE_HOME") (locked against changes)."
    echo "After any change to _system/, run: $SVC update"
    write_plists || { echo "Could not write the LaunchAgents in $(shown "$LAUNCHAGENTS_DIR")."; exit 1; }
    if [ "$GUARD_OK" = "0" ]; then
      echo "The guard for unattended runs failed its self-test, so it was not installed. Tasks still run (with the deny list and auto mode's limits), and RUNNER.md lists the problem:"
      printf '%s\n' "$GUARD_MSG" | head -5
    elif [ -f "$BRIDGE_HOME/unattended-guard.sh" ]; then
      echo "The runner gives the guard for unattended runs to its own sessions only (sessions you start yourself never run it)."
    fi
    r=$(set_hooks install)
    case "$r" in
      changed|changed-guard|unchanged)
        [ -f "$BRIDGE_HOME/session-brief.sh" ] && echo "Claude Code runs the session briefing from the installed copy (set in $(shown "$CLAUDE_SETTINGS"))."
        [ "$r" = "changed-guard" ] && echo "Took the guard for unattended runs out of $(shown "$CLAUDE_SETTINGS"), where an earlier version had put it."
        ;;
      *) hooks_note "$r" "the session briefing" ;;
    esac
    claim_mac
    rm -f "$SYS/STOPPED"
    load_1pm
    if start_service; then
      echo "The runner is running in the background (process $(runner_pid)). It starts at login and restarts itself after a crash."
      [ -f "$PLIST_1PM" ] && echo "A safety net starts it at 1 PM (this Mac's time) if it is not running and was not stopped on purpose."
      echo "Its output: $(shown "$SYS/runs/runner-service.log")"
    else
      echo "The service did not start. See $(shown "$SYS/runs/runner-service.log") and $(shown "$BRIDGE_HOME/service.log")"
      exit 1
    fi
    ;;
  start)
    [ "$(uname)" = "Darwin" ] || { echo "The background service is for macOS only."; exit 1; }
    [ -f "$PLIST" ] || { echo "The background service is not installed. Set it up with: $SVC install"; exit 1; }
    rm -f "$SYS/STOPPED"
    p=$(runner_pid)
    if [ -n "$p" ]; then echo "The runner is already running (process $p)."; pending_note; exit 0; fi
    prog=$(plist_program "$PLIST")
    if [ -n "$prog" ] && [ ! -f "$prog" ]; then
      echo "The service's program ($(shown "$prog")) is missing. Set it up again with: $SVC install"
      exit 1
    fi
    if start_service; then
      echo "The runner is running in the background (process $(runner_pid))."
      pending_note
    else
      echo "The service did not start. See $(shown "$SYS/runs/runner-service.log") and $(shown "$BRIDGE_HOME/service.log")"
      exit 1
    fi
    ;;
  restart)
    [ "$(uname)" = "Darwin" ] || { echo "The background service is for macOS only."; exit 1; }
    if t=$(busy_wait); then
      echo "Claude Code is working on $t right now. Try again when that task has finished."
      exit 1
    fi
    [ -f "$PLIST" ] || { echo "The background service is not installed. Set it up with: $SVC install"; exit 1; }
    stop_runner || { echo "The runner that is already going did not stop. Close its Terminal window and try again."; exit 1; }
    rm -f "$SYS/STOPPED"
    if start_service; then
      echo "The runner is running in the background (process $(runner_pid))."
      pending_note
    else
      echo "The service did not start. See $(shown "$SYS/runs/runner-service.log") and $(shown "$BRIDGE_HOME/service.log")"
      exit 1
    fi
    ;;
  stop)
    # STOPPED keeps it off: the service, the runner and the 1 PM safety net all
    # leave it alone while this file exists. "start", "restart" and "install" remove it.
    : > "$SYS/STOPPED" || { echo "Could not write $(shown "$SYS/STOPPED")."; exit 1; }
    if stop_runner; then
      echo "Runner stopped. It stays stopped, also after a restart of the Mac and at 1 PM, until you run: $SVC start"
    else
      echo "The runner did not stop. Close its Terminal window, or try again."
      exit 1
    fi
    ;;
  uninstall)
    : > "$SYS/STOPPED" 2>/dev/null   # so the runner records in RUNNER.md that it was stopped on purpose
    stop_runner || echo "The runner did not stop. Close its Terminal window."
    "$LAUNCHCTL" bootout "$DOMAIN/$LABEL_1PM" >/dev/null 2>&1
    rm -f "$PLIST" "$PLIST_1PM"
    r=$(set_hooks remove)
    hooks_note "$r" "the session briefing"
    remove_copy
    rm -f "$SYS/STOPPED"
    case "$r" in
      changed|changed-guard|unchanged) echo "Removed the background service, the 1 PM safety net, the session briefing, the guard for unattended runs and the installed copy." ;;
      *) echo "Removed the background service, the 1 PM safety net and the installed copy." ;;
    esac
    echo "Nothing starts the runner by itself now. To run it in a Terminal window, double-click \"Start Bridge Runner.command\" in _system/; to set the service up again: $SVC install"
    if [ -n "$(mac_id)" ] && [ "$(runner_md "Runner Mac id")" = "$(mac_id)" ]; then
      echo "RUNNER.md still names this Mac as the runner Mac. To move the runner to another Mac, run service.sh install there."
    fi
    ;;
  status)
    ok=1
    p=$(runner_pid)
    if [ -n "$p" ]; then
      echo "Running (process $p), last check: $(cat "$LOCK/heartbeat" 2>/dev/null || echo "not yet")"
    elif [ -f "$SYS/STOPPED" ]; then
      echo "Stopped on purpose (service.sh stop). Start it again with: $SVC start"
      ok=0
    else
      echo "Not running."
      ok=0
    fi
    if "$LAUNCHCTL" print "$DOMAIN/$LABEL" >/dev/null 2>&1; then svc="installed"
    elif [ -f "$PLIST" ] && [ -f "$SYS/STOPPED" ]; then svc="installed, not loaded while the runner is stopped on purpose"
    elif [ -f "$PLIST" ]; then svc="installed but not loaded (it loads at the next login, or run: $SVC start)"
    else svc="not installed (set it up with: $SVC install)"; ok=0
    fi
    prog=$(plist_program "$PLIST")
    if [ -n "$prog" ] && [ "$prog" != "$BRIDGE_HOME/run-as-service.sh" ]; then
      svc="$svc, but it is an older setup that runs the runner from the bridge folder (run: $SVC update)"
      ok=0
    fi
    echo "Background service: $svc."
    if [ -f "$PLIST_1PM" ]; then echo "1 PM safety net: installed."; else echo "1 PM safety net: not installed."; fi
    if [ -f "$BRIDGE_HOME/installed.txt" ]; then
      echo "Installed copy: $(shown "$BRIDGE_HOME") (installed $(sed -n 's/^Installed: //p' "$BRIDGE_HOME/installed.txt" | head -1))."
      chg=$(differs "$BRIDGE_HOME")
      [ -n "$chg" ] && { echo "Warning: these installed files were changed after the install: $chg. Put them back with: $SVC update"; ok=0; }
      pend=$(differs "$SYS")
      [ -n "$pend" ] && echo "Changes in _system/ that are not in use yet: $pend. To use them: $SVC update"
    else
      echo "Installed copy: none (set it up with: $SVC install)."
      ok=0
    fi
    if grep -qF "$(hook_path session-brief.sh)" "$CLAUDE_SETTINGS" 2>/dev/null; then echo "Session briefing: on."; else echo "Session briefing: off."; fi
    gd="$SYS"; [ -f "$BRIDGE_HOME/installed.txt" ] && gd="$BRIDGE_HOME"
    if [ -f "$gd/unattended-guard.sh" ]; then
      echo "Guard for unattended runs: on (the runner gives it to its own sessions)."
    else
      echo "Guard for unattended runs: not installed, so tasks run without it (it failed its self-test, or is missing). To install it: $SVC update"
      ok=0
    fi
    old_guard_hook && echo "Note: $(shown "$CLAUDE_SETTINGS") still runs the guard for every session (an earlier version put it there). To take it out: $SVC update"
    rmac=$(runner_md "Runner Mac")
    rid=$(runner_md "Runner Mac id")
    me=$(mac_id)
    if [ -z "$rid" ]; then
      echo "Runner Mac: none named in RUNNER.md yet (the first runner that starts names its Mac)."
    elif [ -n "$me" ] && [ "$rid" = "$me" ]; then
      echo "Runner Mac: this Mac ($rmac)."
    else
      echo "Runner Mac: $rmac (id $rid). This is not that Mac, so the runner here starts no tasks and does not sync. To make this Mac the runner Mac: $SVC install"
      ok=0
    fi
    st=$(runner_md State)
    lc=$(runner_md "Last daily check")
    [ -n "$st" ] && echo "State in RUNNER.md: $st (last daily check: ${lc:-not yet})."
    if [ -f "$SYS/NEEDS-LOGIN" ]; then
      echo "Claude Code sign-in: signed out, so no task starts. In Terminal run: claude auth login"
      ok=0
    else
      echo "Claude Code sign-in: no problem reported by the runner."
    fi
    ex=$(runner_md "Claude Code sign-in expires")
    case "$ex" in
      ""|"not known") ;;
      *) echo "The sign-in that unattended runs use ends: $ex. Sign in again before then with: claude auth login" ;;
    esac
    [ -e "$BRIDGE/PAUSE" ] && echo "Paused: the file PAUSE at the top of the bridge exists, so no new task starts (delete it to resume, here or in the GitHub copy)."
    [ -e "$SYS/PAUSE" ] && echo "Paused: _system/PAUSE exists, so no new task starts (delete it to resume)."
    probs=$(awk '/^Problems:/ { p = 1; next } /^[^- \t]/ { p = 0 } p && /^- / && tolower($0) !~ /^- *none *$/ { print }' "$BRIDGE/RUNNER.md" 2>/dev/null)
    if [ -n "$probs" ]; then
      echo "Problems in RUNNER.md:"
      printf '%s\n' "$probs"
      ok=0
    fi
    exit $((1 - ok))
    ;;
  *)
    echo "Usage: bash service.sh install | update | status | start | stop | restart | uninstall"
    exit 1
    ;;
esac
