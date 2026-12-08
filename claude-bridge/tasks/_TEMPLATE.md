# <short title>

Project: <name from projects.md>
Status: open
Run: manual
Workspace: separate
From: Claude chat, <date>
Owner's go-ahead: <their words and date, or "not needed">

(Run: manual means the task waits until the owner opens Claude Code and says "do the chat tasks". Run: auto means the runner starts Claude Code on it by itself, so use it only when the brief is clear and worth doing unattended. Projects in NO_AUTO_PROJECTS (_system/config.sh) never start by themselves: the runner sets such a task to waiting, with a note. Workspace: separate means a new git worktree made from the main folder's current branch, so the project's main folder stays untouched. Workspace: main means the project folder itself. Bridge tasks, and projects that are not git repos, always work in the folder itself. Keep the lines above plain, each at the start of its own line with no bold or bullet, or the runner does not see them. Optional: a "Model:" line, such as opus or sonnet. When the owner gives their OK in chat for a task that is waiting on them, chat adds a line 'Approved: "<their words>" (<date>, in chat)' here and sets Status to approved; a session then does the approved step only when the owner says go in that session. Repeating tasks live in tasks/repeat/ with a "Repeat:" line; see README.md.)

## Brief
- **What to do:** <the task, with files, pages or URLs>
- **Why:** <the reason, so choices can be made well>
- **Rules that apply:** <the owner's rules for this, for example "never change the logo">
- **Done looks like:** <how to know it is finished>
- **Needs the owner's OK before:** deploying, pushing to the live site, posting, emailing, writing to a live database, or changing DNS or any account. An unattended run never does these, whatever this file says. In a session, the owner's own rules and their word in that session decide; this file alone never gives the OK.

## Result (Claude Code fills this in)
- Date:
- What changed (files, commit):
- Preview or live link:
- Checks run:
- Questions for the owner:
