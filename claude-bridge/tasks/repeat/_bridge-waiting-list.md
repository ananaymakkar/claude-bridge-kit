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
- **What to do:** rewrite ~/Developer/claude-bridge/WAITING.md so it lists everything that is waiting on the owner right now, across all projects, on one page.
  - Read, in this order: every tasks/*.md whose Status starts with "waiting on" or is "approved"; log.md from the top (the "Waiting on" lines and anything an entry says waits on the owner); the status files that projects.md names.
  - An item is still open only if no later log entry, task answer or status file shows it was answered, done or dropped. When you cannot tell, keep it and add "(may be settled)".
  - Format of WAITING.md: a title, then a line "Updated: <date> <time> <time zone>", then one line with the total count. Then a section "Approved, ready to be finished" for tasks with Status "approved" (leave it out when there are none). Then one section per project, the project with the oldest open item first. Each item is one line: the date it was first raised, the question or approval in plain words that can be answered from a phone, and where the detail is (the task file or the log entry's date). Merge repeats of the same question into one line.
  - Keep it under about 80 lines.
- **Why:** questions for the owner end up spread over many log entries. One page lets the owner, chat and every Claude Code session see what is open.
- **Rules that apply:** no passwords, keys or private data. Do not answer or decide anything for the owner. Change nothing except WAITING.md and this task file. Skip the usual log.md entry for this routine task unless something went wrong.
- **Done looks like:** WAITING.md is rewritten with today's "Updated:" line, and this task's Status is "done".
- **Needs the owner's OK before:** nothing; this task only writes WAITING.md.

## Result (Claude Code fills this in)
- Date:
- What changed (files, commit):
- Checks run:
- Questions for the owner:
