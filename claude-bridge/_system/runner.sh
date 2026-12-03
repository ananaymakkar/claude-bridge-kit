#!/bin/bash
# Claude bridge runner.
# Watches ~/Developer/claude-bridge/tasks/ for task files with "Status: open" and
# "Run: auto", starts Claude Code on each one by itself (several at once, one per
# project), and keeps the bridge in step with its private GitHub copy.
#
# Start:  it runs as a background service once install.sh has set that up.
#         By hand: double-click "Start Bridge Runner.command", or run
#         bash ~/Developer/claude-bridge/_system/runner.sh
# Stop:   Ctrl+C in its window, or (service) see README.md.
# Pause:  create the file ~/Developer/claude-bridge/_system/PAUSE (delete it to resume).
# Alive?  _system/.runner.lock/heartbeat holds the time of the runner's last check.
#
# Written for the bash 3.2 that ships with macOS: no associative arrays, no mapfile.

BRIDGE="${BRIDGE_DIR:-$HOME/Developer/claude-bridge}"
SYS="$BRIDGE/_system"
TASKS="$BRIDGE/tasks"
RUNS="$SYS/runs"
LOCK="$SYS/.runner.lock"
RUNNING="$LOCK/running"

# Settings (override them in _system/config.sh).
POLL_SECONDS=60
MAX_MINUTES=120
MAX_PARALLEL=3
GITHUB_SYNC=1
OWNER_NAME=""
SHARED_NOTES="_all-projects"
[ -f "$SYS/config.sh" ] && . "$SYS/config.sh"
MAX_SECONDS="${MAX_SECONDS:-$((MAX_MINUTES * 60))}"
WHO="${OWNER_NAME:-the owner}"
WAIT_STATUS="waiting on ${OWNER_NAME:-owner}"

# Commands an unattended run may never use. Auto mode allows pushing to a branch,
# so pushing and deploying are denied outright; "mcp__*" removes connector tools
# (mail, browsers, accounts) from unattended runs.
DENY_RULES="Bash(git push *),Bash(git push),Bash(vercel *),Bash(npx vercel *),Bash(npx vercel@latest *),Bash(netlify deploy *),Bash(npx netlify deploy *),Bash(wrangler deploy *),Bash(npx wrangler deploy *),Bash(firebase deploy *),Bash(npx firebase deploy *),Bash(fly deploy *),Bash(flyctl deploy *),Bash(npm publish *),Bash(npm publish),Bash(gh pr merge *),Bash(gh repo delete *),Bash(gh release create *),mcp__*"
# Your own deploy commands go in DENY_EXTRA in _system/config.sh.
[ -n "${DENY_EXTRA:-}" ] && DENY_RULES="$DENY_RULES,$DENY_EXTRA"

CURRENT_PID=""
CURRENT_TASK=""

mkdir -p "$RUNS"

# ---------- small helpers ----------

now_local() { date '+%d %b %Y %H:%M %Z'; }
say() { printf '%s  %s\n' "$(date '+%H:%M:%S')" "$*"; }
lower() { tr '[:upper:]' '[:lower:]'; }

# nap SECONDS: sleep that a stop signal can interrupt at once.
nap() { sleep "$1" & wait $! 2>/dev/null; }

notify() {
  [ "${NOTIFICATIONS:-1}" = "1" ] || return 0
  command -v osascript >/dev/null 2>&1 || return 0
  n_title=$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')
  n_text=$(printf '%s' "$2" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')
  osascript -e "display notification \"$n_text\" with title \"$n_title\"" >/dev/null 2>&1 || true
}

# field FILE NAME: value of the first "NAME: value" line.
field() {
  K="$2" awk 'BEGIN { k = ENVIRON["K"] ":"; n = length(k) }
    substr($0, 1, n) == k { v = substr($0, n + 1); sub(/^[ \t]+/, "", v); sub(/[ \t\r]+$/, "", v); print v; exit }' "$1"
}

# set_field FILE NAME VALUE: replace the first "NAME:" line, or add one after the title.
set_field() {
  tmp=$(mktemp "$1.XXXXXX") || return 1
  K="$2" V="$3" awk 'BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"]; n = length(k) + 1 }
    { line[NR] = $0; if (!f && substr($0, 1, n) == k ":") f = NR }
    END {
      for (i = 1; i <= NR; i++) {
        if (i == f) print k ": " v; else print line[i]
        if (!f && i == 1) print k ": " v
      }
    }' "$1" > "$tmp" && mv "$tmp" "$1"
}

# add_line FILE TEXT: append a line at the end of the file.
add_line() { printf '%s\n' "$2" >> "$1"; }

# json_get FILE KEY: read one top-level key from Claude Code's JSON result.
json_get() {
  if command -v plutil >/dev/null 2>&1; then
    plutil -extract "$2" raw -o - "$1" 2>/dev/null && return 0
  fi
  if command -v python3 >/dev/null 2>&1 && [ "$(uname)" != "Darwin" ]; then
    python3 - "$1" "$2" <<'PY' 2>/dev/null && return 0
import json, sys
d = json.load(open(sys.argv[1]))
if isinstance(d, list):
    d = [m for m in d if isinstance(m, dict) and m.get("type") == "result"][-1]
v = d.get(sys.argv[2], "")
print(str(v).lower() if isinstance(v, bool) else v)
PY
  fi
  sed -n "s/.*\"$2\" *: *\"\{0,1\}\([^\",}]*\).*/\1/p" "$1" | head -1
}

# log_entry PROJECT DID WAITING TASK: put an entry at the top of log.md.
# Several tasks can finish at once, so only one writer at a time.
log_entry() {
  f="$BRIDGE/log.md"
  [ -f "$f" ] || printf '# Claude Code log (newest first)\n' > "$f"
  E=$(printf '## %s · %s (written by the runner)\n- Did: %s\n- Commit / link: none\n- Waiting on %s: %s\n- Task: %s' "$(now_local)" "$1" "$2" "${OWNER_NAME:-owner}" "$3" "$4")
  i=0
  while ! mkdir "$LOCK/log.lock" 2>/dev/null && [ "$i" -lt 20 ]; do sleep 1; i=$((i + 1)); done
  tmp=$(mktemp "$f.XXXXXX") || { rmdir "$LOCK/log.lock" 2>/dev/null; return 1; }
  E="$E" awk 'BEGIN { e = ENVIRON["E"]; done = 0 }
    !done && /^## / { print e; print ""; done = 1 }
    { print }
    END { if (!done) { print ""; print e } }' "$f" > "$tmp" && mv "$tmp" "$f"
  rmdir "$LOCK/log.lock" 2>/dev/null
}

find_claude() {
  if [ -n "${CLAUDE_BIN:-}" ] && [ -x "$CLAUDE_BIN" ]; then echo "$CLAUDE_BIN"; return 0; fi
  c=$(command -v claude 2>/dev/null)
  if [ -n "$c" ]; then echo "$c"; return 0; fi
  for c in "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" /opt/homebrew/bin/claude /usr/local/bin/claude "$HOME/.npm-global/bin/claude" "$HOME"/.nvm/versions/node/*/bin/claude; do
    if [ -x "$c" ]; then echo "$c"; return 0; fi
  done
  return 1
}

project_dir() {
  [ -f "$SYS/projects.txt" ] || return 1
  d=$(P="$1" awk 'BEGIN { p = ENVIRON["P"] } $1 == p { sub(/^[^ \t]+[ \t]+/, ""); sub(/[ \t\r]+$/, ""); print; exit }' "$SYS/projects.txt")
  [ -n "$d" ] || return 1
  case "$d" in "~"*) d="$HOME${d#\~}" ;; esac
  echo "$d"
}

slug() { printf '%s' "$1" | lower | sed -e 's/[^a-z0-9-]/-/g' -e 's/--*/-/g' | cut -c1-40 | sed 's/-$//'; }

# ---------- GitHub sync ----------

SYNC_WARNED_AT=0
OFFLINE=0
git_on() { [ "$GITHUB_SYNC" = "1" ] && [ -d "$BRIDGE/.git" ] && git -C "$BRIDGE" remote get-url origin >/dev/null 2>&1; }

sync_note() { printf '%s  %s\n' "$(now_local)" "$1" >> "$RUNS/sync.log"; }

sync_problem() {
  sync_note "$1"
  nowsec=$(date +%s)
  if [ $((nowsec - SYNC_WARNED_AT)) -ge 3600 ]; then
    SYNC_WARNED_AT=$nowsec
    say "GitHub sync problem: $1 (details in _system/runs/sync.log). The bridge keeps working on this Mac."
    notify "Claude bridge" "GitHub sync needs a look: $1"
  fi
}

# Commit this Mac's changes first, then fetch GitHub's, rebase onto them and
# push. No internet is not a problem: it is noted once, quietly, and retried on
# the next check. A real clash stops the merge (nothing is lost: this Mac keeps
# its commit, GitHub keeps its own) and is reported.
sync_all() {
  git_on || return 0
  if [ -n "$(git -C "$BRIDGE" status --porcelain 2>/dev/null)" ]; then
    git -C "$BRIDGE" add -A >/dev/null 2>&1
    git -C "$BRIDGE" commit -q -m "bridge: $(now_local)" >/dev/null 2>&1 || { sync_problem "could not commit on this Mac"; return 0; }
  fi
  if ! GIT_TERMINAL_PROMPT=0 git -C "$BRIDGE" fetch -q origin >/dev/null 2>&1; then
    if [ "$OFFLINE" = "0" ]; then
      OFFLINE=1
      sync_note "GitHub could not be reached (no internet, most likely). Nothing is lost; the runner keeps trying."
    fi
    return 0
  fi
  if [ "$OFFLINE" = "1" ]; then OFFLINE=0; sync_note "GitHub is reachable again."; fi
  if git -C "$BRIDGE" rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
    if [ -n "$(git -C "$BRIDGE" log --oneline 'HEAD..@{u}' 2>/dev/null)" ]; then
      if ! git -C "$BRIDGE" rebase -q '@{u}' >>"$RUNS/sync.log" 2>&1; then
        git -C "$BRIDGE" rebase --abort >/dev/null 2>&1
        sync_problem "GitHub's copy and this Mac's changed the same lines (both kept; ask Claude Code to merge them)"
        return 0
      fi
    fi
    if [ -n "$(git -C "$BRIDGE" log --oneline '@{u}..HEAD' 2>/dev/null)" ]; then
      GIT_TERMINAL_PROMPT=0 git -C "$BRIDGE" push -q >>"$RUNS/sync.log" 2>&1 || sync_problem "could not push to GitHub"
    fi
  else
    GIT_TERMINAL_PROMPT=0 git -C "$BRIDGE" push -q -u origin HEAD >>"$RUNS/sync.log" 2>&1 || sync_problem "could not push to GitHub"
  fi
}

# Tidying and repeating tasks live in housekeeping.py (log archive, old done
# tasks, tasks/repeat/). Skipped quietly where python3 is missing.
housekeeping() {
  [ -f "$SYS/housekeeping.py" ] || return 0
  command -v python3 >/dev/null 2>&1 || return 0
  out=$(OWNER_NAME="$OWNER_NAME" python3 "$SYS/housekeeping.py" "$BRIDGE" 2>>"$RUNS/housekeeping.err")
  [ -n "$out" ] && printf '%s\n' "$out" | while IFS= read -r l; do say "$l"; done
  return 0
}

# ---------- one task (runs in its own background process) ----------

task_stopped() {
  trap - INT TERM
  if [ -n "$CURRENT_PID" ] && kill -0 "$CURRENT_PID" 2>/dev/null; then
    pkill -TERM -P "$CURRENT_PID" 2>/dev/null
    kill -TERM "$CURRENT_PID" 2>/dev/null
    sleep 2
  fi
  if [ -n "$CURRENT_TASK" ] && [ -f "$CURRENT_TASK" ]; then
    set_field "$CURRENT_TASK" Status "$WAIT_STATUS"
    add_line "$CURRENT_TASK" "- Runner: stopped at $(now_local) while this task was running (the runner was stopped). Set Status back to open to run it again."
  fi
  [ -n "$MY_MARK" ] && rm -f "$MY_MARK"
  exit 0
}

run_task() {
  t="$1"
  MY_MARK="$2"
  trap - EXIT
  trap task_stopped INT TERM
  name=$(basename "$t" .md)
  proj=$(field "$t" Project)
  dir=$(project_dir "$proj")
  if [ -z "$dir" ] || [ ! -d "$dir" ]; then
    set_field "$t" Status "$WAIT_STATUS"
    add_line "$t" "- Runner ($(now_local)): did not start. The project \"$proj\" has no folder in _system/projects.txt, or the folder is missing."
    log_entry "$proj" "Runner could not start $name: no project folder." "add the project's folder to _system/projects.txt" "tasks/$name.md"
    notify "Claude bridge: needs you" "$name: no folder for project $proj"
    say "Skipped $name: no folder for project \"$proj\"."
    rm -f "$MY_MARK"
    return
  fi

  ws=$(field "$t" Workspace | lower)
  model=$(field "$t" Model)
  stamp=$(date '+%Y%m%d-%H%M%S')
  log="$RUNS/$name-$stamp.log"
  out="$RUNS/$name-$stamp.json"

  is_git=0
  git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 && is_git=1

  wt=""
  if [ "$ws" != "main" ] && [ "$is_git" = "1" ]; then
    wt="bridge-$(slug "$name")"
    # Keep Claude's worktrees out of "git status" in the main folder, so deploy
    # scripts that refuse a dirty folder are not upset by them. Local only.
    gd=$(cd "$dir" && cd "$(git rev-parse --git-common-dir)" 2>/dev/null && pwd)
    if [ -n "$gd" ]; then
      mkdir -p "$gd/info"
      grep -qxF '.claude/worktrees/' "$gd/info/exclude" 2>/dev/null || printf '\n.claude/worktrees/\n' >> "$gd/info/exclude"
    fi
    where="You are in a separate git worktree named $wt, on branch worktree-$wt, made from the project's current commit, so the main folder ($dir) and anyone working there are untouched. If a build needs gitignored folders such as media or sources, link them from the main folder the way this project's docs describe; do not copy large folders."
  else
    where="You are working in the project folder itself ($dir)."
  fi

  prompt="You are running unattended. The claude-bridge runner on $WHO's Mac started this session for one task. Nobody is watching and you cannot ask questions mid-way: work the task through, then stop. Other unattended tasks may be running in other projects at the same time, so stay inside this task's project and the bridge files this task names.

Task file: $t
Project: $proj
$where

First read the task file, then $BRIDGE/RULES.md, $BRIDGE/notes/$proj.md (and notes/$SHARED_NOTES.md), and the project's own owner rules and status files that $BRIDGE/projects.md lists for it.

Do the task as far as you can without $WHO. Limits for unattended runs:
- Do not deploy, push to GitHub, merge into the live branch, publish, post, send email or messages, request indexing, or change DNS, accounts or settings outside this computer. Prepare everything up to that point (commits on your branch, a local preview, PDFs or screenshots) and stop there.
- Do not touch uncommitted changes you did not make.
- If something needs $WHO's decision, a login, or a permission you do not have, stop and explain it. Do not guess around it.
- Never write passwords, keys, tokens or OTPs into any file.

When you finish or stop:
1. Fill in the Result section of the task file: date, what changed (files, branch, commit), preview link or file paths, checks you ran, and questions for $WHO.
2. Change the task file's \"Status:\" line to \"$WAIT_STATUS\" if anything needs an OK, a decision or a deploy, or to \"done\" if nothing is left.
3. Add an entry at the top of $BRIDGE/log.md in its usual format.
4. End your reply with one short plain-English paragraph for $WHO."

  # The prompt goes straight after -p; the comma-joined deny list goes last.
  set -- -p "$prompt" --output-format json --permission-mode auto --name "bridge: $name" --add-dir "$BRIDGE"
  [ "$HAS_PERMISSION_PROMPTS" = "1" ] && set -- "$@" --permission-prompts none
  [ -n "$wt" ] && set -- "$@" --worktree "$wt" --settings '{"worktree":{"baseRef":"head"}}'
  [ -n "$model" ] && set -- "$@" --model "$model"
  set -- "$@" --disallowedTools "$DENY_RULES"

  add_line "$t" "- Runner: started $(now_local) (run log: _system/runs/$name-$stamp.log)"
  say "Starting $name in $dir${wt:+ (worktree $wt)}"
  notify "Claude bridge" "Started: $name"

  CURRENT_TASK="$t"
  ( cd "$dir" && exec env -u ANTHROPIC_API_KEY BRIDGE_UNATTENDED=1 "$CLAUDE" "$@" ) >"$out" 2>"$log" &
  CURRENT_PID=$!
  start=$(date +%s)
  timed_out=0
  while kill -0 "$CURRENT_PID" 2>/dev/null; do
    nap 5
    if [ $(( $(date +%s) - start )) -ge "$MAX_SECONDS" ]; then
      timed_out=1
      say "Time limit reached for $name; stopping the session."
      kill -INT "$CURRENT_PID" 2>/dev/null
      i=0
      while kill -0 "$CURRENT_PID" 2>/dev/null && [ "$i" -lt 12 ]; do nap 5; i=$((i + 1)); done
      pkill -TERM -P "$CURRENT_PID" 2>/dev/null
      kill -TERM "$CURRENT_PID" 2>/dev/null
      break
    fi
  done
  wait "$CURRENT_PID" 2>/dev/null
  code=$?
  CURRENT_PID=""
  CURRENT_TASK=""
  mins=$(( ( $(date +%s) - start + 59 ) / 60 ))

  sid=$(json_get "$out" session_id)
  iserr=$(json_get "$out" is_error | lower)
  status=$(field "$t" Status | lower)

  # Signed out? Then nothing ran. Put the task back, wait for the sign-in and
  # start it again by itself (three tries at most, so a stubborn failure still
  # ends up in front of the owner).
  if [ "$timed_out" = "0" ] && [ "$iserr" = "true" ] && grep -qiE 'Failed to authenticate|claude auth login|not logged in|Invalid API key|OAuth token has expired' "$out" 2>/dev/null; then
    tries=$(cat "$LOCK/auth-fails" 2>/dev/null); tries=$(( ${tries:-0} + 1 ))
    echo "$tries" > "$LOCK/auth-fails"
    : > "$SYS/NEEDS-LOGIN"
    if [ "$tries" -le 3 ]; then
      set_field "$t" Status "open"
      add_line "$t" "- Runner ($(now_local)): Claude Code is signed out on this Mac, so this did not run. It starts by itself once someone signs in again (in Terminal: claude auth login)."
      say "$name: Claude Code is signed out. Waiting for a sign-in (claude auth login); the task stays open."
      [ "$tries" = "1" ] && notify "Claude bridge: sign in needed" "Claude Code is signed out. In Terminal run: claude auth login"
      rm -f "$MY_MARK"
      return
    fi
  elif [ "$timed_out" = "0" ] && [ "$iserr" != "true" ] && [ "$code" = "0" ]; then
    rm -f "$SYS/NEEDS-LOGIN" "$LOCK/auth-fails"
  fi

  if [ "$timed_out" = "1" ]; then
    outcome="stopped at the $(( MAX_SECONDS / 60 ))-minute limit"
  elif [ "$code" != "0" ] || [ "$iserr" = "true" ]; then
    outcome="ended with an error (exit $code)"
  else
    outcome="finished"
  fi

  if [ "$status" = "in progress" ]; then
    set_field "$t" Status "$WAIT_STATUS"
    add_line "$t" "- Runner: the session $outcome without updating this task. See the run log; the session can be continued (below)."
    log_entry "$proj" "Runner: $name $outcome without updating the task." "look at the run log, or continue the session" "tasks/$name.md"
    status="$WAIT_STATUS"
  fi

  add_line "$t" "- Runner: $outcome $(now_local) after $mins min (exit $code)."
  if [ -n "$sid" ]; then
    add_line "$t" "- To continue this session in the Claude app, run in Terminal: claude --desktop --resume $sid   (or in Terminal itself: claude --resume $sid)"
  fi

  case "$status" in
    done) notify "Claude bridge: done" "$name" ;;
    *) notify "Claude bridge: needs you" "$name ($status)" ;;
  esac
  say "$name: $outcome; task status is now \"$status\"."
  rm -f "$MY_MARK"
}

# ---------- which tasks are running ----------

# running_count: how many task processes are alive (stale marks are removed).
running_count() {
  n=0
  for m in "$RUNNING"/*.pid; do
    [ -f "$m" ] || continue
    p=$(cat "$m" 2>/dev/null)
    if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then n=$((n + 1)); else rm -f "$m"; fi
  done
  echo "$n"
}

project_busy() {
  m="$RUNNING/$(slug "$1").pid"
  [ -f "$m" ] || return 1
  p=$(cat "$m" 2>/dev/null)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null && return 0
  rm -f "$m"
  return 1
}

# Mark tasks that a previous runner started but never finished (the Mac slept
# through a crash, the runner was killed, and so on).
recover_interrupted() {
  for t in "$TASKS"/*.md; do
    [ -f "$t" ] || continue
    [ "$(field "$t" Status | lower)" = "in progress" ] || continue
    last=$(grep -E '^- Runner: ' "$t" | tail -1)
    case "$last" in
      "- Runner: started"*|"- Runner: picked up"*)
        set_field "$t" Status "$WAIT_STATUS"
        add_line "$t" "- Runner: this run was interrupted (the runner stopped before it finished). Check the run log, then set Status back to open to run it again."
        say "Marked $(basename "$t") as interrupted."
        ;;
    esac
  done
}

cleanup() {
  trap - INT TERM EXIT
  for m in "$RUNNING"/*.pid; do
    [ -f "$m" ] || continue
    p=$(cat "$m" 2>/dev/null)
    [ -n "$p" ] && kill -TERM "$p" 2>/dev/null
  done
  i=0
  while [ "$(running_count)" != "0" ] && [ "$i" -lt 10 ]; do sleep 1; i=$((i + 1)); done
  rm -rf "$LOCK"
  say "Runner stopped."
  exit 0
}

# ---------- start ----------

if mkdir "$LOCK" 2>/dev/null; then
  echo $$ > "$LOCK/pid"
else
  old=$(cat "$LOCK/pid" 2>/dev/null)
  if [ -n "$old" ] && kill -0 "$old" 2>/dev/null; then
    echo "The Claude bridge runner is already running (process $old). Stop that one first if you want to restart it."
    exit 0
  fi
  rm -rf "$LOCK"
  mkdir "$LOCK" && echo $$ > "$LOCK/pid"
fi
mkdir -p "$RUNNING"
trap cleanup INT TERM EXIT

CLAUDE=$(find_claude)
if [ -z "$CLAUDE" ]; then
  echo "Claude Code's command-line tool was not found. Run: bash ~/Developer/claude-bridge/_system/install.sh"
  rm -rf "$LOCK"
  trap - INT TERM EXIT
  exit 1
fi
HAS_PERMISSION_PROMPTS=0
"$CLAUDE" --help 2>/dev/null | grep -q -- '--permission-prompts' && HAS_PERMISSION_PROMPTS=1

# The bridge holds your notes, so the runner only syncs it to a GitHub repo that
# gh confirms is private. See ALLOW_UNVERIFIED_REMOTE in _system/config.sh.
# No answer from GitHub (offline at start-up) is not a "no": it is asked again
# on later checks, and nothing is uploaded until GitHub says the repo is private.
PRIVATE_OK=0
PRIVATE_ASKED_AT=0
WANT_SYNC="$GITHUB_SYNC"
check_private() {
  [ "$WANT_SYNC" = "1" ] || return 0
  [ "${ALLOW_UNVERIFIED_REMOTE:-0}" = "1" ] && return 0
  nowsec=$(date +%s)
  # Once confirmed, ask again only every hour.
  [ "$PRIVATE_OK" = "1" ] && [ $((nowsec - PRIVATE_ASKED_AT)) -lt 3600 ] && return 0
  url=$(git -C "$BRIDGE" remote get-url origin 2>/dev/null) || return 0
  command -v gh >/dev/null 2>&1 || { GITHUB_SYNC=0; return 0; }
  vis=$(gh repo view "${url%.git}" --json visibility -q .visibility 2>/dev/null)
  case "$vis" in
    PRIVATE) PRIVATE_OK=1; PRIVATE_ASKED_AT=$nowsec; GITHUB_SYNC=1; PUBLIC_WARNED=0 ;;
    "") [ "$PRIVATE_OK" = "1" ] || GITHUB_SYNC=0 ;;
    *)
      PRIVATE_OK=0
      GITHUB_SYNC=0
      if [ "${PUBLIC_WARNED:-0}" = "0" ]; then
        PUBLIC_WARNED=1
        say "GitHub copy is OFF: $url is not a private repo ($vis)."
        notify "Claude bridge" "GitHub copy is off: the bridge repo is not private."
      fi
      ;;
  esac
}
check_private

echo
echo "Claude bridge runner"
echo "  Watching: $TASKS (tasks with \"Status: open\" and \"Run: auto\")"
echo "  Claude Code: $CLAUDE ($("$CLAUDE" --version 2>/dev/null | head -1))"
echo "  Tasks at once: up to $MAX_PARALLEL, one per project"
if git_on; then echo "  GitHub copy: $(git -C "$BRIDGE" remote get-url origin)"; else echo "  GitHub copy: off for now"; fi
echo "  Ctrl+C stops the runner. To pause, create _system/PAUSE."
echo

recover_interrupted

while :; do
  # Heartbeat, so chat can tell the runner is alive (stays on this Mac).
  printf '%s\n' "$(now_local)" > "$LOCK/heartbeat" 2>/dev/null
  check_private
  housekeeping
  sync_all
  if [ -f "$SYS/PAUSE" ]; then
    [ "${PAUSED_SAID:-0}" = "1" ] || { say "Paused (delete _system/PAUSE to resume)."; PAUSED_SAID=1; }
  elif [ -f "$SYS/NEEDS-LOGIN" ] && ! "$CLAUDE" auth status 2>/dev/null | grep -q '"loggedIn": *true'; then
    [ "${LOGIN_SAID:-0}" = "1" ] || { say "Claude Code is signed out. No task starts until someone runs: claude auth login"; LOGIN_SAID=1; }
  else
    PAUSED_SAID=0
    [ "${LOGIN_SAID:-0}" = "1" ] && { say "Claude Code is signed in again."; LOGIN_SAID=0; }
    # Signed in again (or the flag is stale): clear it, so nothing reports "signed out".
    [ -f "$SYS/NEEDS-LOGIN" ] && rm -f "$SYS/NEEDS-LOGIN"
    started=0
    for t in "$TASKS"/*.md; do
      [ -f "$t" ] || continue
      case "$(basename "$t")" in _*) continue ;; esac
      [ "$(field "$t" Status | lower)" = "open" ] || continue
      [ "$(field "$t" Run | lower)" = "auto" ] || continue
      [ "$(running_count)" -lt "$MAX_PARALLEL" ] || break
      proj=$(field "$t" Project)
      project_busy "$proj" && continue
      mark="$RUNNING/$(slug "$proj").pid"
      set_field "$t" Status "in progress"
      add_line "$t" "- Runner: picked up $(now_local)"
      run_task "$t" "$mark" &
      echo $! > "$mark"
      started=1
    done
    [ "$started" = "1" ] && sync_all
  fi
  if [ "${RUN_ONCE:-0}" = "1" ]; then
    while [ "$(running_count)" != "0" ]; do nap 2; done
    sync_all
    break
  fi
  nap "$POLL_SECONDS"
done
