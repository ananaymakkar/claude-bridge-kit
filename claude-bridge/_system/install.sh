#!/bin/bash
# Setup for the Claude bridge: checks Claude Code, offers a private GitHub backup,
# runs the runner as a background service and adds the session briefing.
# Run it in Terminal:  bash ~/Developer/claude-bridge/_system/install.sh
# Safe to run again: it skips whatever is already done.
#
# The background service runs the runner from an installed copy of its program
# files (~/Library/Application Support/claude-bridge), never from this folder.
# "service.sh install" sets that up, with a 1 PM safety net and the session
# briefing. It installs the guard for unattended runs there too, and the runner
# gives that guard to its own sessions only. When _system/ has changed, running this
# setup again brings the installed copy up to date (the same as "service.sh update").
#
# Each optional step asks first. When nobody can answer (no Terminal, for example a
# pipe or a Claude Code session running this), optional steps are skipped, and the
# end of the setup lists them.
#
#   --update   used by the kit's install.sh after it copied new program files into
#              _system/: skips the sign-in test and the GitHub questions, and
#              installs the new version.
#
# Tests can point it elsewhere with the same settings as service.sh, which it runs:
# BRIDGE_HOME, LAUNCHAGENTS_DIR, LAUNCHCTL, CLAUDE_SETTINGS and RUNNER_MAC_ID.

# The bridge is the folder above this one, wherever it is. BRIDGE_DIR (or the usual
# place) counts only when this file runs from somewhere else.
SELF="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$SELF/runner.sh" ] && [ "${SELF##*/}" = "_system" ]; then
  SYS="$SELF"
  BRIDGE="${SELF%/*}"
else
  BRIDGE="${BRIDGE_DIR:-$HOME/Developer/claude-bridge}"
  case "$BRIDGE" in "~"*) BRIDGE="$HOME${BRIDGE#\~}" ;; esac
  BRIDGE="${BRIDGE%/}"
  SYS="$BRIDGE/_system"
fi
REPO_NAME="claude-bridge"
MIN_VERSION="2.1.285"
BRIDGE_HOME="${BRIDGE_HOME:-$HOME/Library/Application Support/claude-bridge}"
PLIST="${LAUNCHAGENTS_DIR:-$HOME/Library/LaunchAgents}/local.claude-bridge.runner.plist"
SETTINGS="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
CMD="$SYS/Start Bridge Runner.command"
UPDATE=0
[ "${1:-}" = "--update" ] && UPDATE=1
SKIPPED=""

ok()   { printf '  OK   %s\n' "$*"; }
warn() { printf '  !!   %s\n' "$*"; }
info() { printf '       %s\n' "$*"; }
step() { printf '\n%s\n' "$*"; }

# shown PATH: a path the way a person would type it in Terminal.
shown() {
  case "$1" in
    *[!A-Za-z0-9_./~-]*) printf '"%s"' "$1" ;;
    "$HOME"/*) printf '~%s' "${1#"$HOME"}" ;;
    *) printf '%s' "$1" ;;
  esac
}
SVC="bash $(shown "$SYS/service.sh")"

# ask "question" default(y/n) "what the step sets up" -> 0 for yes. Without a
# Terminal nobody can answer, so the step is skipped (no) and listed at the end.
ask() {
  if [ -t 0 ]; then
    printf '  ??   %s ' "$1"; read -r a
    [ -z "$a" ] && a="$2"
  else
    a=n
    info "Skipped, because nobody can answer here (not run in Terminal): $3."
    SKIPPED="${SKIPPED:+$SKIPPED; }$3"
  fi
  case "$a" in [Yy]*) return 0 ;; *) return 1 ;; esac
}

# version_ge A B: true when version A >= version B (numbers separated by dots)
version_ge() {
  a1=$(echo "$1" | cut -d. -f1); a2=$(echo "$1" | cut -d. -f2); a3=$(echo "$1" | cut -d. -f3)
  b1=$(echo "$2" | cut -d. -f1); b2=$(echo "$2" | cut -d. -f2); b3=$(echo "$2" | cut -d. -f3)
  [ "${a1:-0}" -gt "${b1:-0}" ] && return 0; [ "${a1:-0}" -lt "${b1:-0}" ] && return 1
  [ "${a2:-0}" -gt "${b2:-0}" ] && return 0; [ "${a2:-0}" -lt "${b2:-0}" ] && return 1
  [ "${a3:-0}" -ge "${b3:-0}" ]
}

find_claude() {
  c=$(command -v claude 2>/dev/null)
  if [ -n "$c" ]; then echo "$c"; return 0; fi
  for c in "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" /opt/homebrew/bin/claude /usr/local/bin/claude "$HOME/.npm-global/bin/claude" "$HOME"/.nvm/versions/node/*/bin/claude; do
    if [ -x "$c" ]; then echo "$c"; return 0; fi
  done
  return 1
}

# live_runner: the process number of this bridge's runner, if one is running. Live
# means: the process in .runner.lock/pid is alive, is runner.sh, and wrote that file
# after the Mac last started (the same check as service.sh).
live_runner() {
  p=$(cat "$SYS/.runner.lock/pid" 2>/dev/null)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null || return 1
  ps -p "$p" -o command= 2>/dev/null | grep -q 'runner\.sh' || return 1
  b=$(sysctl -n kern.boottime 2>/dev/null | sed -n 's/.*sec = \([0-9]*\).*/\1/p')
  m=$(stat -f %m "$SYS/.runner.lock/pid" 2>/dev/null)
  if [ -n "$b" ] && [ -n "$m" ] && [ "$m" -lt "$b" ]; then return 1; fi
  echo "$p"
}

# same_dir A B: A and B are the same existing folder.
same_dir() { [ -n "$1" ] && [ "$(cd "$1" 2>/dev/null && pwd -P)" = "$(cd "$2" 2>/dev/null && pwd -P)" ]; }

# service_bridge: the bridge folder the installed background service runs.
service_bridge() {
  b=$(plutil -extract EnvironmentVariables.BRIDGE_DIR raw -o - "$PLIST" 2>/dev/null)
  if [ -z "$b" ]; then
    p=$(plutil -extract ProgramArguments.1 raw -o - "$PLIST" 2>/dev/null)
    case "$p" in */_system/run-as-service.sh) b="${p%/_system/run-as-service.sh}" ;; esac
  fi
  printf '%s' "$b"
}

# hook_command PATH: the command settings.json runs for the script at PATH ($HOME
# stays a word, the way Claude Code's own examples write it).
hook_command() {
  case "$1" in
    "$HOME"/*) printf '/bin/bash "$HOME%s"' "$(printf '%s' "${1#"$HOME"}" | sed -e 's/[\\"`$]/\\&/g')" ;;
    *) printf '/bin/bash "%s"' "$(printf '%s' "$1" | sed -e 's/[\\"`$]/\\&/g')" ;;
  esac
}

# in_settings PATH: settings.json runs the script at PATH.
in_settings() {
  [ -f "$SETTINGS" ] || return 1
  case "$1" in "$HOME"/*) grep -qF "\$HOME${1#"$HOME"}" "$SETTINGS" 2>/dev/null && return 0 ;; esac
  grep -qF "$1" "$SETTINGS" 2>/dev/null
}

# old_guard_hook: true if settings.json still has a PreToolUse hook that runs a file
# named exactly unattended-guard.sh. An earlier version put the guard for unattended
# runs there, for every session; "service.sh update" takes it out (the same test).
old_guard_hook() {
  command -v python3 >/dev/null 2>&1 || return 1
  python3 -I - "$SETTINGS" 2>/dev/null <<'PY'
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

# pending: true when "service.sh update" has something to do: nothing is installed
# yet, the service runs an older setup, a program file in _system/ differs from the
# installed copy, the session briefing does not run from the installed copy, or
# settings.json still runs the old guard hook. A guard for unattended runs that
# fails its self-test is never installed, so it counts only once it passes.
pending() {
  [ -f "$BRIDGE_HOME/installed.txt" ] || return 0
  [ "$(plutil -extract ProgramArguments.1 raw -o - "$PLIST" 2>/dev/null)" = "$BRIDGE_HOME/run-as-service.sh" ] || return 0
  files=$(sed -n 's/^FILES="\(.*\)"$/\1/p' "$SYS/service.sh" 2>/dev/null | head -1)
  [ -n "$files" ] || return 0
  for f in $files; do
    a=""
    [ -f "$SYS/$f" ] && a=$(shasum -a 256 < "$SYS/$f" | awk '{ print $1 }')
    b=$(awk -v n="$f" 'length($1) == 64 && $2 == n { print $1 }' "$BRIDGE_HOME/installed.txt" 2>/dev/null)
    [ "$a" = "$b" ] && continue
    if [ "$f" = "unattended-guard.sh" ] && [ -n "$a" ] && [ -z "$b" ] &&
       ! /bin/bash "$SYS/unattended-guard.sh" --self-test >/dev/null 2>&1 </dev/null; then
      continue
    fi
    return 0
  done
  [ -f "$BRIDGE_HOME/session-brief.sh" ] && ! in_settings "$BRIDGE_HOME/session-brief.sh" && return 0
  old_guard_hook && return 0
  return 1
}

# Only the runner Mac named in RUNNER.md starts tasks and syncs, and service.sh
# install makes this Mac the runner Mac. A Mac's id is the first 10 characters of
# the sha256 of its hardware UUID, worked out the same way as in runner.sh.
mac_id() {
  if [ -n "${RUNNER_MAC_ID:-}" ]; then printf '%s\n' "$RUNNER_MAC_ID"; return 0; fi
  u=$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '/"IOPlatformUUID"/ { print $4; exit }')
  [ -n "$u" ] || u=$(cat /etc/machine-id 2>/dev/null)
  [ -n "$u" ] || u="${RUNNER_MAC_NAME:-$(scutil --get ComputerName 2>/dev/null)}"
  [ -n "$u" ] || u=$(hostname 2>/dev/null)
  printf '%s' "$u" | shasum -a 256 | cut -c1-10
}
md_field() {
  K="$1" awk 'BEGIN { k = ENVIRON["K"] ":"; n = length(k) }
    substr($0, 1, n) == k { v = substr($0, n + 1); sub(/^[ \t]+/, "", v); sub(/[ \t\r]+$/, "", v); print v; exit }' "$BRIDGE/RUNNER.md" 2>/dev/null
}
# other_runner_mac: the runner Mac RUNNER.md names, when that is another Mac. A
# placeholder such as "none yet" is no Mac (a Mac id is 10 characters of 0-9, a-f).
other_runner_mac() {
  rid=$(md_field "Runner Mac id")
  case "$rid" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;; *) return 0 ;; esac
  [ "$rid" = "$(mac_id)" ] && return 0
  rname=$(md_field "Runner Mac")
  printf '%s' "${rname:-another Mac}"
}

# claim_ok install|update: service.sh always makes this Mac the runner Mac, so when
# RUNNER.md names another Mac, ask first.
claim_ok() {
  other=$(other_runner_mac)
  [ -n "$other" ] || return 0
  warn "RUNNER.md names another Mac as the runner Mac: $other. Only that Mac's runner starts tasks and syncs."
  ask "Make this Mac the runner Mac instead (the runner on $other then stops starting tasks)? [y/N]" n "making this Mac the runner Mac" && return 0
  info "Left as it is. To make this Mac the runner Mac later: $SVC $1"
  return 1
}

# busy_task: names a task that Claude Code is working on right now: one whose task
# process (its mark in .runner.lock/running/) is still alive, also after its session
# has set the task's Status and is still writing its log entry, or one that says
# "in progress". The runner's own deny-list check (_deny-check) does not count.
busy_task() {
  for m in "$SYS"/.runner.lock/running/*.pid; do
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

# stop_terminal_runner PID: stop a runner that runs without the service, in a
# Terminal window. Version 1.0's runner reacts only after its one-minute sleep, so
# that sleep is ended too; this waits up to 90 seconds.
stop_terminal_runner() {
  kill -TERM "$1" 2>/dev/null
  pkill -TERM -P "$1" -x sleep 2>/dev/null
  i=0
  while kill -0 "$1" 2>/dev/null && [ "$i" -lt 90 ]; do sleep 1; i=$((i + 1)); done
  ! kill -0 "$1" 2>/dev/null
}

# service_do install|update: ask about the runner Mac if needed, then run service.sh.
service_do() { claim_ok "$1" || return 2; run_service "$1"; }

# run_service install|update: run service.sh and show what it says.
run_service() {
  info "Setting up the background service (this can take a minute):"
  bash "$SYS/service.sh" "$1" 2>&1 | while IFS= read -r l; do info "$l"; done
  rc=${PIPESTATUS[0]}
  if [ "$rc" = "0" ]; then
    ok "The runner runs in the background. Check it any time: $SVC status"
  else
    if [ "$1" = "update" ]; then
      warn "The new version is not in use yet: see the lines above. When that is sorted out, run: $SVC update"
    else
      warn "The background service is not set up yet: see the lines above. When that is sorted out, run: $SVC install"
    fi
    [ -f "$PLIST" ] || info "Meanwhile you can start the runner by double-clicking: $(shown "$CMD")"
  fi
  return "$rc"
}

# old_login_item: version 1.0 of the kit could add "Start Bridge Runner.command" to
# the Login Items. With the background service it is not needed: at every login it
# would open a Terminal window and undo a "service.sh stop". Asked once per bridge.
old_login_item() {
  mark="$SYS/runs/login-item-checked"
  [ -f "$mark" ] && return 0
  manual="System Settings > General > Login Items (remove \"Start Bridge Runner.command\" if it is listed)"
  if [ ! -t 0 ]; then
    info "If you added \"Start Bridge Runner.command\" to your Login Items with version 1.0 of this kit, remove it there: System Settings > General > Login Items."
    return 0
  fi
  if ! ask "Version 1.0 of this kit could add \"Start Bridge Runner.command\" to your Login Items. With the background service it would only open a Terminal window at every login. Look for it and remove it? macOS may ask whether Terminal may control System Events. [Y/n]" y "the check for the old Login Item"; then
    info "To check it yourself: $manual."
  else
    n=$(osascript 2>/dev/null <<'AS'
tell application "System Events"
  set found to {}
  repeat with li in (get every login item)
    try
      if (path of li as text) ends with "/Start Bridge Runner.command" then set end of found to (name of li as text)
    end try
  end repeat
  repeat with nm in found
    delete login item (nm as text)
  end repeat
  return count of found
end tell
AS
)
    case "$n" in
      0) ok "It is not in your Login Items." ;;
      [1-9]*) ok "Removed it from your Login Items." ;;
      *) warn "macOS did not allow the check."; info "To check it yourself: $manual."; return 0 ;;
    esac
  fi
  mkdir -p "$SYS/runs" && date '+%d %b %Y' > "$mark"
}

# setup_done: Claude Code has done the one-time setup (SETUP-FOR-CLAUDE-CODE.md).
# The "setup done" log entry moves to log-archive/ over time, so the lasting marks
# count too: a "setup done" line in notes/bridge.md, or the file _system/SETUP-DONE.
setup_done() {
  [ -e "$SYS/SETUP-DONE" ] && return 0
  grep -qi "setup done" "$BRIDGE/notes/bridge.md" "$BRIDGE/log.md" 2>/dev/null && return 0
  grep -rqi --include='*.md' "setup done" "$BRIDGE/log-archive" 2>/dev/null
}

# The lines .gitignore must have: the run logs and the runner's own state, anything
# personal in a folder named private/, and secrets stay on this Mac. Keep it in step
# with the kit's claude-bridge/.gitignore.
gitignore_template() {
  cat <<'EOF'
.DS_Store
_system/runs/
_system/.runner.lock/
__pycache__/
*.pyc
*.swp
*~
# Temporary files the runner and housekeeping write while they change a file
.tmp-*
# Personal notes stay on this Mac and never go to GitHub: a folder named
# private/ at any depth
private/
# Secrets never go to GitHub
.env
.env.*
*.pem
*.key
*.p12
# This Mac's own state
_system/NEEDS-LOGIN
_system/PAUSE
_system/STOPPED
EOF
}

echo "Claude bridge setup"
[ -d "$BRIDGE" ] || { warn "The bridge folder $(shown "$BRIDGE") is missing."; exit 1; }
cd "$BRIDGE" || exit 1
[ "$UPDATE" = "1" ] && info "Updating the bridge at $(shown "$BRIDGE")."

# ---------------------------------------------------------------- 1
step "1. Claude Code"
CLAUDE=$(find_claude)
if [ -z "$CLAUDE" ]; then
  warn "Claude Code's command-line tool is not installed on this Mac."
  info "Install it with Anthropic's installer (see https://code.claude.com/docs/en/setup):"
  info "    curl -fsSL https://claude.ai/install.sh | bash"
  info "Then run 'claude' once to sign in, and run this setup again."
  exit 1
fi
ver=$("$CLAUDE" --version 2>/dev/null | head -1 | sed 's/[^0-9.].*//')
if [ -n "$ver" ] && ! version_ge "$ver" "$MIN_VERSION"; then
  warn "Claude Code $ver is older than $MIN_VERSION, which the runner needs."
  if ask "Update Claude Code now (claude update)? [Y/n]" y "updating Claude Code"; then
    "$CLAUDE" update || true
    ver=$("$CLAUDE" --version 2>/dev/null | head -1 | sed 's/[^0-9.].*//')
  else
    info "Update it later with: claude update"
  fi
fi
ok "Found $CLAUDE (version ${ver:-unknown})"
if [ -n "${ANTHROPIC_API_KEY:-}" ]; then
  info "Note: ANTHROPIC_API_KEY is set in this Terminal. The runner removes it for its runs, so they use your Claude subscription."
fi

# ---------------------------------------------------------------- 2
step "2. Sign-in check (one tiny Claude Code run)"
if [ "$UPDATE" = "1" ]; then
  ok "Skipped on an update. If Claude Code is ever signed out, the runner says so and waits."
else
  chk="$SYS/runs/install-check.json"
  mkdir -p "$SYS/runs"
  ( exec env -u ANTHROPIC_API_KEY "$CLAUDE" -p "Reply with the single word READY and nothing else." --output-format json --max-turns 1 --no-session-persistence ) >"$chk" 2>"$SYS/runs/install-check.err" </dev/null &
  pid=$!
  n=0
  while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 36 ]; do sleep 5; n=$((n + 1)); done
  if kill -0 "$pid" 2>/dev/null; then kill -TERM "$pid" 2>/dev/null; fi
  wait "$pid" 2>/dev/null
  if grep -q 'READY' "$chk" 2>/dev/null && ! grep -q '"is_error" *: *true' "$chk" 2>/dev/null; then
    ok "Claude Code answered, so it is signed in."
  else
    warn "Claude Code did not answer the test. It is probably not signed in for Terminal use."
    info "Run 'claude' in Terminal, sign in with your Claude account, type /exit, then run this setup again."
    info "Details: $(shown "$chk") and $(shown "$SYS/runs/install-check.err")"
    exit 1
  fi
fi

# ---------------------------------------------------------------- 3
step "3. Private GitHub backup"
if [ ! -f .gitignore ]; then
  gitignore_template > .gitignore
  ok "Added .gitignore (run logs, private/ folders and secrets stay on this Mac)."
else
  missing=$(gitignore_template | grep -v '^#' | while IFS= read -r l; do
    [ -n "$l" ] && ! grep -qxF -- "$l" .gitignore && printf '%s\n' "$l"
  done)
  if [ -n "$missing" ]; then
    [ -n "$(tail -c 1 .gitignore)" ] && echo >> .gitignore
    { echo "# Added by the bridge setup on $(date '+%d %b %Y'): these stay on this Mac and never go to GitHub"
      printf '%s\n' "$missing"; } >> .gitignore
    ok "Added to .gitignore: $(printf '%s' "$missing" | tr '\n' ' ')"
  fi
fi
# check_private URL: warn when the remote is not a private GitHub repo (read only).
check_private() {
  command -v gh >/dev/null 2>&1 || return 0
  if [ "$(gh repo view "${1%.git}" --json visibility -q .visibility 2>/dev/null)" != "PRIVATE" ]; then
    warn "That repo is not a private GitHub repo (or gh could not check it), so the runner will not sync to it."
  fi
}
if ! command -v git >/dev/null 2>&1; then
  warn "git is not installed, so the GitHub backup was skipped. The runner still works on this Mac."
elif [ "$UPDATE" = "1" ]; then
  if [ -e .git ] && u=$(git config --get remote.origin.url 2>/dev/null); then
    ok "Backed up to $u"
    check_private "$u"
  else
    info "The bridge has no GitHub backup. To add one, run this setup in Terminal: bash $(shown "$SYS/install.sh")"
  fi
else
  [ -e .git ] || { git init -q && git symbolic-ref HEAD refs/heads/main; }
  first=1
  if ! git rev-parse -q --verify HEAD >/dev/null 2>&1; then
    git add -A
    if git commit -q -m "Claude bridge: first version" 2>/dev/null; then
      ok "Started version history for the bridge."
    else
      first=0
      warn "git could not save the first version, so the GitHub backup was skipped. git may need your name and email:"
      info "    git config --global user.name \"Your Name\""
      info "    git config --global user.email \"you@example.com\""
      info "Then run this setup again. The runner works without the backup meanwhile."
    fi
  fi
  if [ "$first" = "0" ]; then
    :
  elif u=$(git config --get remote.origin.url 2>/dev/null); then
    ok "Already linked to $u"
    check_private "$u"
  elif command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    login=$(gh api user -q .login 2>/dev/null)
    if [ -z "$login" ]; then
      warn "Could not read your GitHub user name from gh. Skipping the backup."
    elif gh repo view "$login/$REPO_NAME" >/dev/null 2>&1; then
      if [ "$(gh repo view "$login/$REPO_NAME" --json visibility -q .visibility 2>/dev/null)" != "PRIVATE" ]; then
        warn "github.com/$login/$REPO_NAME exists but is not private, so the bridge was not linked to it."
        info "Make that repo private, or change REPO_NAME at the top of this file, then run this setup again."
      elif ask "Link the bridge to your private repo github.com/$login/$REPO_NAME and upload it there? [Y/n]" y "linking the bridge to GitHub"; then
        git remote add origin "https://github.com/$login/$REPO_NAME.git"
        if GIT_TERMINAL_PROMPT=0 git push -q -u origin HEAD 2>/dev/null; then
          ok "Linked to the existing private repo github.com/$login/$REPO_NAME"
        else
          warn "github.com/$login/$REPO_NAME already exists and has other history. Ask Claude Code to merge it; the runner works without it meanwhile."
        fi
      else
        [ -t 0 ] && info "Not linked. The runner works without it; run this setup again to add it."
      fi
    elif ask "Create the private repo github.com/$login/$REPO_NAME and upload the bridge to it? [Y/n]" y "creating a private GitHub repo"; then
      if gh repo create "$login/$REPO_NAME" --private --source "$BRIDGE" --remote origin --push \
           --description "Shared desk between Claude chat and Claude Code" >/dev/null 2>&1; then
        ok "Created the private repo github.com/$login/$REPO_NAME and uploaded the bridge."
      else
        warn "Could not create the GitHub repo. The runner still works on this Mac. Try again later."
      fi
    else
      [ -t 0 ] && info "No GitHub backup. The runner works without it; run this setup again to add it."
    fi
  else
    warn "The GitHub command-line tool (gh) is not set up, so the backup was skipped."
    info "To add it later: brew install gh, then gh auth login, then run this setup again."
  fi
fi

# ---------------------------------------------------------------- 4
step "4. Runner files"
# The double-click starter. Older versions named ~/Developer/claude-bridge outright;
# this one works from whichever folder it sits in.
if [ ! -f "$CMD" ] || grep -q 'Developer/claude-bridge/_system/runner.sh' "$CMD" 2>/dev/null; then
  cat > "$CMD" <<'EOF'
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
EOF
  ok "Wrote the double-click starter: $(shown "$CMD")"
fi
# Files saved by an app can carry macOS's "downloaded" flag, which would make
# Finder question the double-click starter. These files were made for this Mac.
command -v xattr >/dev/null 2>&1 && xattr -dr com.apple.quarantine "$BRIDGE" 2>/dev/null
for f in runner.sh install.sh service.sh run-as-service.sh session-brief.sh start-if-not-running.sh unattended-guard.sh housekeeping.py "Start Bridge Runner.command"; do
  [ -f "$SYS/$f" ] && chmod +x "$SYS/$f" 2>/dev/null
done
ok "Runner ready: $(shown "$SYS/runner.sh")"

# ---------------------------------------------------------------- 5
step "5. Start the runner"
running=$(live_runner)
svc_ok=0
other_bridge=""
[ -f "$PLIST" ] && other_bridge=$(service_bridge)
same_dir "$other_bridge" "$BRIDGE" && other_bridge=""
if [ "$(uname)" != "Darwin" ]; then
  info "The background service is for macOS only. Start the runner in a Terminal window: bash $(shown "$SYS/runner.sh")"
elif [ -n "$other_bridge" ]; then
  warn "The background service on this Mac runs another bridge folder: $(shown "$other_bridge")"
  if ask "Switch it to this bridge folder, $(shown "$BRIDGE")? [y/N]" n "switching the background service to this bridge folder"; then
    service_do install && svc_ok=1
  else
    info "Left it as it is. To switch it later: $SVC install"
  fi
elif [ -f "$PLIST" ]; then
  if [ -f "$SYS/STOPPED" ]; then
    if pending; then
      info "The runner was stopped on purpose (service.sh stop), so the new version is not installed yet."
      info "When you want the runner again: $SVC update (it installs the new version and starts the runner)."
    else
      ok "The background service is set up. The runner was stopped on purpose; start it again with: $SVC start"
      svc_ok=1
    fi
  elif pending || [ -z "$running" ]; then
    service_do update && svc_ok=1
  else
    ok "The runner is running in the background (process $running) and is up to date."
    svc_ok=1
  fi
else
  if [ -n "$running" ] && [ -t 0 ]; then
    info "The runner is running in a Terminal window now (process $running). If you say yes below, the background service takes over from it."
  elif [ -n "$running" ]; then
    info "The runner is running in a Terminal window now (process $running)."
  fi
  if ask "Run the runner in the background from now on (it starts at login, no Terminal window)? [Y/n]" y "the background service"; then
    if [ -z "$running" ]; then
      service_do install && svc_ok=1
    elif ! claim_ok install; then
      :
    elif t=$(busy_task); then
      warn "Claude Code is working on $t right now, so the runner in the Terminal window was left running."
      info "Run this setup again when that task has finished."
    else
      info "Stopping the runner in the Terminal window (this can take up to a minute)..."
      if stop_terminal_runner "$running"; then
        run_service install && svc_ok=1
      else
        warn "It did not stop. Stop it in its Terminal window (Ctrl+C), then run: $SVC install"
      fi
    fi
  else
    if [ -n "$running" ] && [ "$UPDATE" = "1" ]; then
      info "The runner in your Terminal window goes on with the old version until you close that window and start it again."
    fi
    info "Start it any time by double-clicking: $(shown "$CMD") (keep that Terminal window open)"
    info "Or run it in the background later: $SVC install"
  fi
fi
[ "$svc_ok" = "1" ] && [ "$UPDATE" = "1" ] && old_login_item

# ---------------------------------------------------------------- 6
step "6. Briefing for every new Claude Code session"
if in_settings "$BRIDGE_HOME/session-brief.sh"; then
  ok "Each new Claude Code session gets the bridge briefing from the installed copy (set in $(shown "$SETTINGS"))."
  if [ -f "$BRIDGE_HOME/unattended-guard.sh" ]; then
    ok "The guard for unattended runs is installed. The runner gives it to its own sessions only."
  fi
elif [ "$svc_ok" = "1" ]; then
  # With the service, the briefing runs from the installed copy only; service.sh sets it.
  warn "The session briefing is not on: the background service could not set it in $(shown "$SETTINGS") (see step 5)."
  info "When that is sorted out, run: $SVC update"
elif grep -q "session-brief.sh" "$SETTINGS" 2>/dev/null; then
  ok "Already set up in $(shown "$SETTINGS")"
elif ! command -v python3 >/dev/null 2>&1; then
  warn "python3 is not installed, so this step was skipped."
  info "Ask Claude Code: \"add a SessionStart hook that runs $(hook_command "$SYS/session-brief.sh")\""
elif ask "Tell each new Claude Code session its project's chat decisions and open tasks by itself? [Y/n]" y "the session briefing"; then
  # The background service points this at its installed copy; without the service
  # it runs the briefing from _system/. The rest of settings.json, and who may read
  # it (600 stays 600), stay as they are.
  python3 -I - "$SETTINGS" "$(hook_command "$SYS/session-brief.sh")" <<'PY'
import json, os, sys, tempfile
path, cmd = sys.argv[1], sys.argv[2]
real = os.path.realpath(os.path.expanduser(path))    # a symlinked settings.json stays a symlink
existed = os.path.exists(real)
text = ""
if existed:
    with open(real, encoding="utf-8") as f:
        text = f.read()
try:
    data = json.loads(text) if text.strip() else {}
except ValueError:
    sys.exit(2)                                     # not valid JSON: change nothing
if not isinstance(data, dict) or not isinstance(data.get("hooks", {}), dict) \
        or not isinstance(data.get("hooks", {}).get("SessionStart", []), list):
    sys.exit(3)
data.setdefault("hooks", {}).setdefault("SessionStart", []).append(
    {"hooks": [{"type": "command", "command": cmd, "timeout": 10}]})
indent = 2
for line in text.splitlines()[1:]:
    body = line.lstrip(" \t")
    if body and len(body) < len(line):
        lead = line[:len(line) - len(body)]
        indent = "\t" if lead.startswith("\t") else len(lead)
        break
mode = (os.stat(real).st_mode & 0o7777) if existed else 0o600
folder = os.path.dirname(real) or "."
os.makedirs(folder, exist_ok=True)
fd, tmp = tempfile.mkstemp(prefix=".settings-", suffix=".bridge-tmp", dir=folder)   # made readable by you only
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(json.dumps(data, indent=indent, ensure_ascii=False) + "\n")
    os.chmod(tmp, mode)
    os.replace(tmp, real)
except BaseException:
    try:
        os.unlink(tmp)
    except OSError:
        pass
    raise
PY
  case $? in
    0) ok "Added one SessionStart hook to $(shown "$SETTINGS") (it only reads the bridge and prints a short briefing)." ;;
    2) warn "$(shown "$SETTINGS") is not valid JSON, so it was left as it was. Fix it, then run this setup again." ;;
    *) warn "Could not change $(shown "$SETTINGS") (its \"hooks\" part is not in the usual form). Nothing was changed." ;;
  esac
fi
# An earlier version ran the guard for unattended runs in every session, from
# settings.json. "service.sh update" takes that out (step 5 runs it when it can).
if old_guard_hook; then
  warn "$(shown "$SETTINGS") still runs the guard for unattended runs in every session (an earlier version put it there)."
  if [ -f "$PLIST" ]; then
    info "To take it out: $SVC update"
  else
    info "To take it out, ask Claude Code: \"remove the PreToolUse hook that runs unattended-guard.sh from $(shown "$SETTINGS")\""
  fi
fi

echo
if [ -n "$(live_runner)" ]; then
  echo "Done. Claude chat can now file tasks marked 'Run: auto' in $(shown "$BRIDGE/tasks/") and the runner starts Claude Code on them."
  echo "Results go into each task file and log.md. You get a notification when a task finishes or needs you."
elif [ -f "$SYS/STOPPED" ]; then
  echo "Done. The runner is stopped on purpose. Start it again with: $SVC start"
else
  echo "Done. The runner is not running yet, so 'Run: auto' tasks wait. Start it by double-clicking $(shown "$CMD"), or in the background: $SVC install"
fi
if [ -n "$SKIPPED" ]; then
  echo
  echo "Skipped, because this was not run in Terminal and nobody could answer: $SKIPPED."
  echo "To set these up, run this in Terminal: bash $(shown "$SYS/install.sh")"
fi
if ! setup_done; then
  echo
  echo "Next: open Claude Code in any project and send this one line:"
  echo "    Read $(shown "$BRIDGE/SETUP-FOR-CLAUDE-CODE.md") and do the setup steps in it."
fi
exit 0
