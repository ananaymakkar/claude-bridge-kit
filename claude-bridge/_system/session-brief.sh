#!/bin/bash
# Briefing for a new Claude Code session, added to the session automatically
# (a SessionStart hook in ~/.claude/settings.json runs this file from the installed
# copy, ~/Library/Application Support/claude-bridge; service.sh sets that up).
# It works out which bridge project the session's folder belongs to (a git worktree
# of a project, such as <project>/.claude/worktrees/<name>, counts as that project)
# and prints:
#   - decisions made in chat that Claude Code has not yet marked as synced, each with
#     the indented lines under it (replies and follow-ups),
#   - the tasks filed for that project and their status,
#   - what needs the owner: the runner stopped, not running or signed out, a sign-in
#     that ends within 7 days, problems listed in RUNNER.md, housekeeping warnings,
#   - where the "waiting on you" list is.
# It only reads files. Its settings (config.sh, projects.txt) come from the folder it
# runs from; notes, tasks and the runner's state come from the bridge.
# It prints nothing for folders that are not a bridge project and for unattended
# runs started by the runner (they get their own instructions).

[ "${BRIDGE_UNATTENDED:-0}" = "1" ] && exit 0
HERE="$(cd "$(dirname "$0")" && pwd)"
[ -f "$HERE/projects.txt" ] || exit 0

# The bridge folder: BRIDGE_DIR, else BRIDGE_DIR in config.sh, else the one
# installed.txt names, else the folder this file sits in when that is _system.
ENV_BRIDGE_DIR="${BRIDGE_DIR:-}"
BRIDGE_DIR=""
OWNER_NAME=""
SHARED_NOTES="_all-projects"
[ -f "$HERE/config.sh" ] && . "$HERE/config.sh" >/dev/null 2>&1
BRIDGE="${ENV_BRIDGE_DIR:-$BRIDGE_DIR}"
[ -z "$BRIDGE" ] && [ -f "$HERE/installed.txt" ] && BRIDGE=$(sed -n 's/^Bridge folder: //p' "$HERE/installed.txt" | head -1)
[ -z "$BRIDGE" ] && [ "${HERE##*/}" = "_system" ] && BRIDGE="${HERE%/*}"
BRIDGE="${BRIDGE:-$HOME/Developer/claude-bridge}"
SYS="$BRIDGE/_system"
[ -d "$BRIDGE" ] || exit 0
WHO="${OWNER_NAME:-the owner}"
TAB="$(printf '\t')"

# The hook hands over a small JSON on standard input; the folder is in "cwd".
input=$(cat 2>/dev/null)
cwd=$(printf '%s' "$input" | sed -n 's/.*"cwd"[ ]*:[ ]*"\([^"]*\)".*/\1/p' | head -1)
[ -n "$cwd" ] || cwd="$PWD"
cwd="${cwd%/}"

# Each project folder, with a flag: 1 when it holds other projects' folders.
# (The "(pattern)" form of case is needed inside $( ) for the bash 3.2 of macOS.)
dirs=$(awk '!/^[ \t]*#/ && NF >= 2 { n = $1; sub(/^[^ \t]+[ \t]+/, ""); sub(/[ \t\r]+$/, ""); print n "\t" $0 }' "$HERE/projects.txt" |
  while IFS="$TAB" read -r name dir; do
    case "$dir" in ("~"*) dir="$HOME${dir#\~}" ;; esac
    printf '%s\t%s\n' "$name" "${dir%/}"
  done)
list=$(printf '%s\n' "$dirs" | while IFS="$TAB" read -r name dir; do
    [ -n "$name" ] || continue
    holds=0
    while IFS="$TAB" read -r n2 d2; do
      [ "$n2" != "$name" ] && case "$d2/" in ("$dir"/*) holds=1 ;; esac
    done <<EOF
$dirs
EOF
    printf '%s\t%s\t%s\n' "$name" "$dir" "$holds"
  done)

# find_project FOLDER: sets proj to the bridge project FOLDER belongs to. The longest
# matching folder wins. A folder that holds other projects' folders (a catch-all such
# as ~/Developer) only matches itself, never what is inside it.
find_project() {
  proj=""
  best=""
  while IFS="$TAB" read -r name dir holds; do
    [ -n "$name" ] || continue
    hit=0
    if [ "$1" = "$dir" ]; then hit=1
    elif [ "$holds" = "0" ]; then case "$1/" in "$dir"/*) hit=1 ;; esac
    fi
    if [ "$hit" = "1" ] && [ "${#dir}" -gt "${#best}" ]; then best="$dir"; proj="$name"; fi
  done <<EOF
$list
EOF
  [ -n "$proj" ]
}

# main_worktree FOLDER: the main folder of the git worktree FOLDER is in, when it is
# a linked worktree (its .git is a file that points into <main>/.git/worktrees/).
main_worktree() {
  d="$1"
  while [ -n "$d" ]; do
    if [ -f "$d/.git" ]; then
      g=""
      read -r g < "$d/.git" 2>/dev/null
      g="${g#gitdir:}"
      g="${g# }"
      case "$g" in "") return 1 ;; /*) ;; *) g="$d/$g" ;; esac
      case "$g" in
        */.git/worktrees/*) (cd "${g%%/.git/worktrees/*}" 2>/dev/null && pwd) ; return $? ;;
      esac
      return 1
    fi
    [ -d "$d/.git" ] && return 1
    d="${d%/*}"
  done
  return 1
}

if ! find_project "$cwd"; then
  base=""
  case "$cwd/" in */.claude/worktrees/*) base="${cwd%%/.claude/worktrees/*}" ;; esac
  if ! { [ -n "$base" ] && find_project "$base"; }; then
    main=$(main_worktree "$cwd") && find_project "$main" || exit 0
  fi
fi

# Items under "## From chat" that carry no "synced <date>" or "read by Claude Code"
# mark: each top-level "- " line with the indented lines under it. An item counts as
# synced when its first line, or its last indented line, has the mark. The mark is the
# word "synced" followed by a date ("synced 22 Nov 2026", "Synced on Dec 3",
# "synced: 2026-12-03"), so an item that only uses the word, such as "keep it synced
# while ...", still shows. At most 8 items, 5 lines each.
unsynced() {
  [ -f "$1" ] || return 0
  awk 'function marked(s) { s = tolower(s); return s ~ /(^|[^a-z])synced( on)?[ :,]*([0-9]|(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.? *[0-9])|read by claude code|\(nothing yet/ }
    function flush(  i) {
      if (n > 0 && !marked(item[1]) && !(n > 1 && marked(item[n])) && shown < 8) {
        for (i = 1; i <= n && i <= 5; i++) print item[i]
        if (n > 5) print "  (more lines under this one in the notes file)"
        shown++
      }
      n = 0
    }
    /^## From chat/ { p = 1; next }
    /^## / { if (p) flush(); p = 0; next }
    !p { next }
    /^- / { flush(); n = 1; item[1] = $0; next }
    /^[ \t]+[^ \t]/ { if (n > 0) item[++n] = $0; next }
    { flush() }
    END { if (p) flush() }' "$1" | cut -c1-260
}

echo "Claude bridge briefing for this session (automatic; made by $HERE/session-brief.sh)"
echo "Project: $proj. Shared notes: $BRIDGE/notes/$proj.md and notes/$SHARED_NOTES.md"

u=$(unsynced "$BRIDGE/notes/$proj.md"; unsynced "$BRIDGE/notes/$SHARED_NOTES.md")
if [ -n "$u" ]; then
  echo "Chat decisions not yet marked as synced (indented lines are replies to the line above; check each against your own rules, add what is missing, then mark the line \"synced <date>\"; if one contradicts your rules, change neither and ask $WHO):"
  printf '%s\n' "$u"
else
  echo "Chat decisions: none waiting to be synced."
fi

found=0
for t in "$BRIDGE"/tasks/*.md; do
  [ -f "$t" ] || continue
  case "$(basename "$t")" in _*) continue ;; esac
  p=$(sed -n 's/^Project:[ \t]*//p' "$t" | head -1 | tr -d '\r')
  [ "$p" = "$proj" ] || continue
  s=$(sed -n 's/^Status:[ \t]*//p' "$t" | head -1 | tr -d '\r')
  case "$(printf '%s' "$s" | tr '[:upper:]' '[:lower:]')" in done|dropped) continue ;; esac
  r=$(sed -n 's/^Run:[ \t]*//p' "$t" | head -1 | tr -d '\r')
  title=$(sed -n '1s/^# *//p' "$t")
  [ "$found" = "0" ] && echo "Tasks filed for this project (tell $WHO in one line; start one only when asked; \"Run: auto\" ones belong to the runner):"
  found=1
  echo "- $s (Run: $r): tasks/$(basename "$t") · $title"
done
[ "$found" = "0" ] && echo "Tasks filed for this project: none open."

# ---------- what needs the owner, for the whole bridge ----------

now=$(date +%s)

# RUNNER.md (written by the runner on the runner Mac): its Mac, state, sign-in end
# and problems, read in one pass.
info=""
[ -f "$BRIDGE/RUNNER.md" ] && info=$(awk '/^(## *)?[Pp]roblems:?[ \t]*$/ { p = 1; next }
    p && /^- / { if (tolower($0) !~ /^- *none *$/) print "P\t" substr($0, 3); next }
    /^[^- \t]/ { p = 0 }
    { v = $0; sub(/^[^:]*:[ \t]*/, "", v) }
    /^State:/ { print "S\t" v }
    /^Runner Mac:/ { print "M\t" v }
    /^Runner Mac id:/ { print "I\t" v }
    /^Claude Code sign-in expires:/ { print "E\t" v }' "$BRIDGE/RUNNER.md" | tr -d '\r')
field() { printf '%s\n' "$info" | sed -n "s/^$1$TAB//p" | head -1; }
state=$(field S)
rmac=$(field M)
rid=$(field I)

# This Mac's id, worked out as runner.sh does (RUNNER_MAC_ID stands in for it in tests).
this_mac_id() {
  if [ -n "${RUNNER_MAC_ID:-}" ]; then printf '%s\n' "$RUNNER_MAC_ID"; return 0; fi
  u=$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '/"IOPlatformUUID"/ { print $4; exit }')
  [ -n "$u" ] && printf '%s' "$u" | shasum -a 256 | cut -c1-10
}

# This Mac runs the service when the briefing itself runs from the installed copy.
if [ -f "$HERE/installed.txt" ]; then
  if [ -f "$SYS/STOPPED" ]; then
    echo "The bridge runner was stopped on purpose (service.sh stop), so no \"Run: auto\" task starts. To start it again: bash $SYS/service.sh start"
  else
    pid=$(cat "$SYS/.runner.lock/pid" 2>/dev/null)
    if ! { [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && ps -p "$pid" -o command= 2>/dev/null | grep -q 'runner\.sh'; }; then
      boot=$(sysctl -n kern.boottime 2>/dev/null | sed -n 's/.*sec = \([0-9]*\).*/\1/p')
      # Not after a fresh start of the Mac, and not when RUNNER.md names another Mac.
      if [ -n "$boot" ] && [ $((now - boot)) -gt 300 ] && { [ -z "$rid" ] || [ "$rid" = "$(this_mac_id)" ]; }; then
        echo "The bridge runner is not running on this Mac, so no task starts and the GitHub copy is not updated. Tell $WHO once and offer to start it: bash $SYS/service.sh start (bash $SYS/service.sh status shows more)."
      fi
    fi
  fi
fi

if [ -f "$SYS/NEEDS-LOGIN" ]; then
  echo "The bridge runner cannot start tasks: Claude Code's command-line sign-in has expired. Tell $WHO once and offer to start it: in Terminal, run \"claude auth login\". The runner carries on by itself after that."
fi

# RUNNER.md: the runner's state and problems, and when its sign-in ends.
if [ -n "$info" ]; then
  ends=$(field E)
  case "$(printf '%s' "$state" | tr '[:upper:]' '[:lower:]')" in
    ""|running*|paused*) ;;
    stopped*) [ -f "$SYS/STOPPED" ] || echo "Bridge runner (RUNNER.md${rmac:+, on $rmac}): $state." ;;
    "signed out"*) [ -f "$SYS/NEEDS-LOGIN" ] || echo "Bridge runner (RUNNER.md${rmac:+, on $rmac}): $state. Tell $WHO once: in Terminal on that Mac, run \"claude auth login\"." ;;
    *) echo "Bridge runner (RUNNER.md${rmac:+, on $rmac}): $state." ;;
  esac
  probs=$(printf '%s\n' "$info" | sed -n 's/^P	/- /p' | head -5 | cut -c1-260)
  if [ -n "$probs" ]; then
    echo "Problems the runner reports in RUNNER.md (tell $WHO once; do not try to fix the runner unless asked):"
    printf '%s\n' "$probs"
  fi
  # Warn in the 7 days before Claude Code's sign-in for unattended runs ends. The
  # line reads like "31 Dec 2026 11:37 CET (2026-12-31T10:37:13Z)": the runner Mac's
  # own date comes first; the UTC date in brackets is only used when it is missing.
  # The days left go by the date; "ended" goes by the exact time when it is known
  # (the UTC time in brackets, else the time after the date), so an end earlier
  # today reads as ended, not as "ends today".
  if [ -n "$ends" ]; then
    when=""
    day=$(printf '%s' "$ends" | sed -n 's/^[^0-9]*\([0-9]\{1,2\} [A-Z][a-z][a-z] [0-9]\{4\}\).*/\1/p')
    if [ -n "$day" ]; then
      when=$(LC_ALL=C date -j -f '%d %b %Y %H:%M:%S' "$day 23:59:59" '+%s' 2>/dev/null)
    else
      day=$(printf '%s' "$ends" | sed -n 's/.*\([0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}\).*/\1/p')
      [ -n "$day" ] && when=$(LC_ALL=C date -j -f '%Y-%m-%d %H:%M:%S' "$day 23:59:59" '+%s' 2>/dev/null)
    fi
    exact=""
    iso=$(printf '%s' "$ends" | sed -n 's/.*\([0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}T[0-9]\{2\}:[0-9]\{2\}:[0-9]\{2\}\)Z.*/\1/p')
    [ -n "$iso" ] && exact=$(LC_ALL=C date -j -u -f '%Y-%m-%dT%H:%M:%S' "$iso" '+%s' 2>/dev/null)
    if [ -z "$exact" ]; then
      hm=$(printf '%s' "$ends" | sed -n 's/^[^0-9]*\([0-9]\{1,2\} [A-Z][a-z][a-z] [0-9]\{4\} [0-9]\{1,2\}:[0-9]\{2\}\).*/\1/p')
      [ -n "$hm" ] && exact=$(LC_ALL=C date -j -f '%d %b %Y %H:%M:%S' "$hm:00" '+%s' 2>/dev/null)
    fi
    [ -n "$exact" ] || exact="$when"
    if [ -n "$when" ]; then
      left=$(( (when - now) / 86400 ))
      if [ "$exact" -lt "$now" ]; then
        [ -f "$SYS/NEEDS-LOGIN" ] || echo "Claude Code's sign-in for unattended runs ended (${ends%% (*}), so the runner cannot start tasks. Tell $WHO once and offer the fix: in Terminal${rmac:+ on $rmac}, run \"claude auth login\"."
      elif [ "$left" -le 7 ]; then
        case "$left" in 0) in_days="today" ;; 1) in_days="tomorrow" ;; *) in_days="in $left days" ;; esac
        echo "Claude Code's sign-in for unattended runs ends $in_days (${ends%% (*}). Tell $WHO once and offer to renew it before then: in Terminal${rmac:+ on $rmac}, run \"claude auth login\". If nobody does, unattended tasks stop on that date."
      fi
    fi
  fi
fi

if [ -s "$SYS/runs/housekeeping-warnings.txt" ]; then
  echo "Bridge housekeeping needs a look (tell $WHO once; the list is in _system/runs/housekeeping-warnings.txt):"
  grep -v '^[ \t]*$' "$SYS/runs/housekeeping-warnings.txt" | head -5 | cut -c1-260 | sed 's/^/- /'
fi

if [ -f "$BRIDGE/WAITING.md" ]; then
  echo "Everything waiting on $WHO, across all projects: $BRIDGE/WAITING.md ($(sed -n 's/^Updated:[ \t]*//p' "$BRIDGE/WAITING.md" | head -1))"
fi
exit 0
