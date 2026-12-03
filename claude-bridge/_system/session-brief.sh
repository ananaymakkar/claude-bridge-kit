#!/bin/bash
# Briefing for a new Claude Code session, added to the session automatically
# (a SessionStart hook in ~/.claude/settings.json runs this file).
# It works out which bridge project the session's folder belongs to and prints:
#   - decisions made in chat that Claude Code has not yet marked as synced,
#   - the tasks filed for that project and their status,
#   - where the "waiting on you" list is.
# It only reads files. It prints nothing for folders that are not a bridge project
# and for unattended runs started by the runner (they get their own instructions).

BRIDGE="${BRIDGE_DIR:-$HOME/Developer/claude-bridge}"
SYS="$BRIDGE/_system"
[ "${BRIDGE_UNATTENDED:-0}" = "1" ] && exit 0
[ -f "$SYS/projects.txt" ] || exit 0

OWNER_NAME=""
SHARED_NOTES="_all-projects"
[ -f "$SYS/config.sh" ] && . "$SYS/config.sh" 2>/dev/null

# The hook hands over a small JSON on standard input; the folder is in "cwd".
input=$(cat 2>/dev/null)
cwd=$(printf '%s' "$input" | sed -n 's/.*"cwd"[ ]*:[ ]*"\([^"]*\)".*/\1/p' | head -1)
[ -n "$cwd" ] || cwd="$PWD"
cwd="${cwd%/}"

# Longest matching folder wins. A folder that contains other projects' folders
# (a catch-all such as ~/Developer) only matches itself, never what is inside it.
proj=""
best=""
dirs=$(awk '!/^[ \t]*#/ && NF >= 2 { n = $1; sub(/^[^ \t]+[ \t]+/, ""); sub(/[ \t\r]+$/, ""); print n "\t" $0 }' "$SYS/projects.txt")
while IFS="$(printf '\t')" read -r name dir; do
  [ -n "$name" ] || continue
  case "$dir" in "~"*) dir="$HOME${dir#\~}" ;; esac
  dir="${dir%/}"
  parent_of_others=0
  while IFS="$(printf '\t')" read -r n2 d2; do
    case "$d2" in "~"*) d2="$HOME${d2#\~}" ;; esac
    [ "$n2" != "$name" ] && case "${d2%/}/" in "$dir"/*) parent_of_others=1 ;; esac
  done <<EOF
$dirs
EOF
  hit=0
  if [ "$cwd" = "$dir" ]; then hit=1
  elif [ "$parent_of_others" = "0" ]; then case "$cwd/" in "$dir"/*) hit=1 ;; esac
  fi
  if [ "$hit" = "1" ] && [ "${#dir}" -gt "${#best}" ]; then best="$dir"; proj="$name"; fi
done <<EOF
$dirs
EOF
[ -n "$proj" ] || exit 0

# Top-level lines under "## From chat" that carry no "synced" or "read by Claude Code" mark.
unsynced() {
  [ -f "$1" ] || return 0
  awk '/^## From chat/ { p = 1; next } /^## / { p = 0 }
       p && /^- / { l = tolower($0); if (l !~ /synced|read by claude code|\(nothing yet/) print }' "$1" | cut -c1-260 | head -8
}

echo "Claude bridge briefing for this session (automatic; made by $SYS/session-brief.sh)"
echo "Project: $proj. Shared notes: $BRIDGE/notes/$proj.md and notes/$SHARED_NOTES.md"

u=$(unsynced "$BRIDGE/notes/$proj.md"; unsynced "$BRIDGE/notes/$SHARED_NOTES.md")
if [ -n "$u" ]; then
  echo "Chat decisions not yet marked as synced (check each against your own rules, add what is missing, then mark the line \"synced <date>\"; if one contradicts your rules, change neither and ask ${OWNER_NAME:-the owner}):"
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
  [ "$found" = "0" ] && echo "Tasks filed for this project (tell ${OWNER_NAME:-the owner} in one line; start one only when asked; \"Run: auto\" ones belong to the runner):"
  found=1
  echo "- $s (Run: $r): tasks/$(basename "$t") · $title"
done
[ "$found" = "0" ] && echo "Tasks filed for this project: none open."

if [ -f "$SYS/NEEDS-LOGIN" ]; then
  echo "The bridge runner cannot start tasks: Claude Code's command-line sign-in has expired. Tell ${OWNER_NAME:-the owner} once and offer to start it: in Terminal, run \"claude auth login\". The runner carries on by itself after that."
fi

if [ -f "$BRIDGE/WAITING.md" ]; then
  echo "Everything waiting on ${OWNER_NAME:-the owner}, across all projects: $BRIDGE/WAITING.md ($(sed -n 's/^Updated:[ \t]*//p' "$BRIDGE/WAITING.md" | head -1))"
fi
exit 0
