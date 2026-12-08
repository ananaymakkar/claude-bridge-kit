# Refresh the "waiting on you" page

Project: bridge
Status: open
Run: auto
Repeat: daily 10:00
Workspace: main
Model: sonnet
From: the kit (switched off until you remove the "_" from this file's name)
Owner's go-ahead: renaming this file is the go-ahead

## Brief
- **What to do:** rewrite WAITING.md in the bridge folder (next to log.md) so it lists everything that is waiting on the owner right now, across all projects, on one page.
  - Start from the current WAITING.md, if there is one, and carry every item on it forward, unless a log entry, a task file (its Status or Result), a status file or a note shows it was answered, done or dropped. When you cannot tell, keep it and add "(may be settled)". An item never drops off just because its log entry has moved to log-archive/.
  - Then look for new items and for answers. Read: every tasks/*.md whose Status starts with "waiting on" or is "approved", and the Results of tasks changed since the last "Updated:" time; log.md from the top down to and including its last entry; log-archive/<this month>.md and log-archive/<last month>.md (for example 2026-12.md and 2026-11.md in December 2026; search them for "Waiting on" and "Waits on" lines and for the later entries that answer them, rather than reading them whole); notes/*.md (the "From chat" and "From Claude Code" lines); the status files that projects.md names; and _system/runs/housekeeping-warnings.txt if it exists (each line is a bridge problem the runner found, such as a repeating task it cannot read; list it under Bridge).
  - Every "Waiting on" or "Waits on" line counts, in every entry. An item stays open until a later log entry, task answer, status file or note settles it.
  - Format of WAITING.md: a title, then a line "Updated: <date> <time> <time zone>" on the Mac's own clock, then one line with the total count. Then a section "Approved, ready to be finished" for tasks with Status "approved" (leave it out when there are none). Then one section per project, the project with the oldest open item first. Each item is one line: the date it was first raised, the question or approval in plain words that can be answered from a phone, and where the detail is (the task file or the log entry's date). Merge repeats of the same question into one line.
  - Keep it to about 80 lines: shorten the wording and merge repeats, but never drop an open item to save space.
- **Why:** questions for the owner end up spread over many log entries. One page lets the owner, chat and every Claude Code session see what is open.
- **Rules that apply:** no passwords, keys or private data. Do not answer or decide anything for the owner. Change nothing except WAITING.md and this task file. Skip the usual log.md entry for this routine task unless something went wrong.
- **Done looks like:** WAITING.md is rewritten with today's "Updated:" line, and this task's Status is "done". Set it to "waiting on" the owner only if WAITING.md could not be written: a copy left waiting holds back the next day's copy until the owner settles it.
- **Needs the owner's OK before:** nothing; this task only writes WAITING.md.

## Result (Claude Code fills this in)
- Date:
- What changed (files, commit):
- Checks run:
- Questions for the owner:
