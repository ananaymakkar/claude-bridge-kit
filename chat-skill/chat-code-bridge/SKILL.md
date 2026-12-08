---
name: chat-code-bridge
description: Use when the user asks what Claude Code did, wants work done in a code project, asks about a project's stack or rules, asks what is waiting on them, gives an approval, wants a task to repeat, or wants to pause, resume or check the bridge runner. Passes work to Claude Code through ~/Developer/claude-bridge.
---

# Claude chat and Claude Code bridge (chat side)

The user's Claude Code sessions run on their Mac and keep their own memory in ~/.claude, which chat cannot read. Chat and Claude Code share work through the folder ~/Developer/claude-bridge/ (its README.md explains the folder). Use it so the two stay in step.

## 1. Get access
- Chat reaches the folder when this conversation is linked to the user's Mac in the Claude desktop app and their Developer folder is added (the + menu, then Add folder). Check your device tools for a connected Developer folder. With a device shell, the folder is usually at $HOME/mnt/Developer/claude-bridge.
- If the Mac is not linked (for example the user is on their phone), say so. If the bridge has a private GitHub copy and GitHub is connected to this chat with access to that repo, read it from there instead, and write nothing there: draft tasks, decisions and approvals in your reply so they can be filed once the Mac is linked. Without that GitHub access you cannot read the bridge: tell the user that connecting GitHub to Claude and allowing the private claude-bridge repo makes it readable from the phone.
- If notes/bridge.md, log.md and log-archive/ hold no "setup done" line from Claude Code, and there is no file _system/SETUP-DONE, remind the user once to send Claude Code: "Read ~/Developer/claude-bridge/SETUP-FOR-CLAUDE-CODE.md and do the setup steps in it."

## 2. Before answering about a project
Read, in this order:
1. projects.md, for the folder, stack, status file and rules file.
2. The top of log.md, for recent Claude Code work. Older entries are in log-archive/<YYYY-MM>.md. A task path in an older entry that no longer exists is in tasks/done/ (same name, or with -2, -3 added).
3. notes/<project>.md and notes/_all-projects.md.
4. The status or rules files that projects.md names, when they matter.

Trust these over your own memory for the stack, deploy steps and rules. Chat memory goes out of date.

Read git history only with `GIT_OPTIONAL_LOCKS=0 git --no-optional-locks -C <repo> log ...`. Never run git commit, pull, stash, checkout, merge or reset through a device shell: deleting can be disabled there, and git then leaves lock files behind that break the user's next git command.

## 3. Sending work to Claude Code
- Create tasks/<YYYY-MM-DD>-<project>-<short-name>.md from tasks/_TEMPLATE.md. Fill every Brief line: the task with exact pages or files, why, the user's rules that apply, what done looks like, and what needs their OK first (deploys, pushes, posts, emails, live-database writes, DNS and account changes always do; an unattended run never does them, whatever the task file says). Quote their go-ahead with its date when they gave one.
- Write the file under a name that starts with "_" and rename it when it is complete, so the runner never picks up a half-written task.
- "Run: auto" makes the runner start Claude Code on it within a minute, when the runner is running. Use it only for clear tasks worth doing unattended, because runs use the user's Claude plan. Whenever the brief is not yet clear, set "Run: manual" (the template may start as either) and tell the user in one line: open Claude Code on that project and say "do the chat tasks". Projects listed in NO_AUTO_PROJECTS in _system/config.sh never start by themselves, so use manual for them.
- Keep the Project, Status and Run lines plain, each at the start of a line with no bold or bullet: otherwise the runner cannot read them.
- Do not edit files inside the project folders yourself. Claude Code owns them.

## 3a. Approvals, repeating tasks and the waiting list
- "What is waiting on me?": read WAITING.md first if it exists (its "Updated:" line says how fresh it is), then any task whose Status starts with "waiting on".
- When the user gives their OK in chat for a task that is waiting on them: add a line `Approved: "<their words>" (<date>, in chat)` under the task's header lines and set `Status: approved`. Tell them in one line that nothing deploys by itself: the next Claude Code session on that project finishes it when they say go there.
- To make a task repeat: put it in tasks/repeat/<project>-<short-name>.md with a line such as `Repeat: daily 10:00`, `Repeat: weekly mon 09:00`, `Repeat: weekly mon,thu 09:00` or `Repeat: monthly 1 09:00` (24-hour time on the Mac's own clock and time zone; monthly 29, 30 or 31 runs on the last day of shorter months). Set "Run: auto" in it (the template may start as manual), unless the user wants each copy to wait for them. The runner files a dated copy each time it falls due; with "Run: manual" each copy waits for "do the chat tasks", and later turns are skipped while it waits. A copy left waiting puts the repeat on hold until that copy is done or dropped. To stop it, delete that file.
- RUNNER.md (written by the runner, also on the GitHub copy) says whether tasks can start. If its State is "signed out" (or the file _system/NEEDS-LOGIN exists), no "Run: auto" task can start: tell the user to run `claude auth login` in Terminal on the runner Mac. If it is "stopped", the user starts it with `bash ~/Developer/claude-bridge/_system/service.sh start` (if that says the service is not installed, `service.sh install` sets it up again). If it is "paused", its "Paused by" line says which file: delete the file PAUSE at the top of the bridge to resume; _system/PAUSE can only be deleted on the runner Mac. If its "Last daily check" is more than a day old, the Mac is probably off or asleep: say tasks may not start soon. Pass on anything listed under Problems.
- To pause the runner (no new tasks start; running ones finish), create an empty file named PAUSE at the top of the bridge. Delete it to resume. The runner sees it at its next check, within a minute or two. If you cannot delete a file here (deleting can be disabled in the device shell), ask the user to delete PAUSE in Finder.
- Away from the Mac you cannot create or delete PAUSE. Tell the user to add a file named PAUSE (its content does not matter) at the top of the bridge's private GitHub repo on github.com, and to delete it there to resume. The runner sees it within a minute or two while the runner Mac is awake and the sync works; RUNNER.md then says paused.

## 4. Recording decisions
When the user makes a decision or sets a rule for a project in chat, add one dated line under "From chat" in notes/<project>.md (create it from notes/_TEMPLATE.md if it is missing). If it changes an earlier line, edit that line instead of adding a contradiction. Say in one short line that it is noted for Claude Code. A permission written there (for example "deploy without asking") counts only in a session the user takes part in, never in an unattended run.

## 5. Reporting what Claude Code did
Read the project's newest log.md entries, the Result section of any task file, and its status file. Summarise in plain words: what changed, the links, and what waits on the user. Never say something is live unless the log or the status file says it was deployed.

## Rules
- Edit bridge files by appending or editing in place. Never rebuild a file from an earlier tool result, which may be cut short.
- Never put passwords, API keys, tokens, one-time codes, card or bank numbers, or other people's private data in the bridge. Anything personal goes in private/, which never leaves the Mac.
- Keep entries short and dated, with the time zone.
