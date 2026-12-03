# <short title>

Project: <name from projects.md>
Status: open
Run: manual
Workspace: separate
From: Claude chat, <date>
Owner's go-ahead: <their words and date, or "not needed">

(Run: auto means the runner starts Claude Code on it by itself. Run: manual means it waits until the owner opens Claude Code and says "do the chat tasks". Workspace: separate means a new git worktree, so the project's main folder stays untouched. Workspace: main means the project folder itself. Optional: a "Model:" line, such as opus or sonnet. When the owner gives their OK in chat for a task that is waiting on them, chat adds a line 'Approved: "<their words>" (<date>, in chat)' here and sets Status to approved. Repeating tasks live in tasks/repeat/ with a "Repeat:" line; see README.md.)

## Brief
- **What to do:** <the task, with files, pages or URLs>
- **Why:** <the reason, so choices can be made well>
- **Rules that apply:** <the owner's rules for this, for example "never change the logo">
- **Done looks like:** <how to know it is finished>
- **Needs the owner's OK before:** deploying, pushing to the live site, posting, emailing, or changing any account (always, unless the owner says otherwise here)

## Result (Claude Code fills this in)
- Date:
- What changed (files, commit):
- Preview or live link:
- Checks run:
- Questions for the owner:
