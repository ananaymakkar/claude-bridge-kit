# Claude bridge kit

Claude chat (the Claude app) and Claude Code don't share conversations or memory. You decide something in chat and Claude Code never hears about it. Claude Code finishes a job and chat can't see what it did.

This kit fixes that with one shared folder on your Mac, `~/Developer/claude-bridge`:

- Chat writes tasks for Claude Code and records the decisions you make in chat.
- Claude Code reads them in every session, does the work, and writes back what it did.
- An optional runner starts Claude Code by itself on tasks that chat marks "Run: auto", so you can hand work over from chat and come back to the result. It runs quietly in the background, several tasks at a time, and can repeat tasks on a schedule.

It is all plain text files on your Mac. The only thing that leaves your Mac is the optional private GitHub backup.

## How it works

| | Claude chat | Claude Code |
|---|---|---|
| Handing over work | writes a task file in `tasks/` | writes the result into the same file |
| Remembering decisions | adds them to `notes/<project>.md` under "From chat" | adds its own standing rules under "From Claude Code" |
| Knowing what happened | reads `log.md` | adds an entry to `log.md` after each piece of work |

## What you need

- A Mac. The runner and the installer are written for macOS.
- Claude Code, installed and signed in.
- The Claude desktop app, so chat can reach the folder. In a chat, use the + menu, then Add folder, and pick your Developer folder.
- Optional: git and the GitHub command-line tool (`gh`), signed in, for a private backup that chat can also read from your phone.

## Set it up (about 10 minutes)

1. **Install.** In Terminal:
   ```
   git clone https://github.com/ananaymakkar/claude-bridge-kit.git ~/claude-bridge-kit
   bash ~/claude-bridge-kit/install.sh
   ```
   This copies the folder to `~/Developer/claude-bridge`, checks that Claude Code is signed in, and then asks about a private GitHub repo for the bridge and the runner as a background service. The service also gives every new Claude Code session a short briefing; without the service, it asks about the briefing separately. Run it in Terminal: anywhere else nobody can answer, so it skips the optional parts and lists them at the end. To keep the bridge somewhere else, start the install line with `BRIDGE_DIR=~/claude-bridge` (any folder in your home folder outside Desktop, Documents and Downloads).

   To update later, run `git -C ~/claude-bridge-kit pull` and the same install line again. Then upload `chat-skill/chat-code-bridge.zip` to your Claude account again (Customize, Skills), in place of the old chat-code-bridge skill, so chat knows what changed. The update finds your bridge by itself and replaces only the runner's program files; your notes, tasks, log, projects and settings stay as they are. It adds lines your .gitignore lacks and template files you do not have yet, and lists the docs and settings where the kit has something newer. If a task is running, it stops without changing anything; run it again when the task has finished. `bash ~/claude-bridge-kit/install.sh --copy-only` copies the files and installs or restarts nothing.

   To remove the background service: `bash ~/Developer/claude-bridge/_system/service.sh uninstall`. It stops the runner (a task that is running is cut off) and removes the service, the session briefing and the installed copy. Your bridge folder, its GitHub copy and the import line in `~/.claude/CLAUDE.md` stay; the bridge's README.md says more.

   Don't clone this repo straight into `~/Developer/claude-bridge`. Your bridge will hold your own notes, so it should never be linked to a public repo.

2. **Set up Claude Code.** Open Claude Code in any project and send:
   > Read ~/Developer/claude-bridge/SETUP-FOR-CLAUDE-CODE.md and do the setup steps in it.

   It adds one import line to `~/.claude/CLAUDE.md` so every session follows the bridge rules, asks which projects you work on, and copies its standing rules into `notes/` so chat can see them.

3. **Set up chat.** Add the skill in `chat-skill/` to your Claude account. Upload `chat-skill/chat-code-bridge.zip` under Customize, Skills, the + button, Create skill, Upload a skill. Skills need "Code execution and file creation" turned on in Settings, Capabilities ([Anthropic's guide to skills](https://support.claude.com/en/articles/12512180)). Then add your Developer folder to the chat (+ menu, Add folder). To use chat on your phone too, also connect GitHub to Claude and allow it to read your private claude-bridge repo.

4. **Optional: the "waiting on you" page.** Rename `~/Developer/claude-bridge/tasks/repeat/_bridge-waiting-list.md` to `bridge-waiting-list.md`. Once a day an unattended run then rewrites `WAITING.md` with every question and approval that is open across your projects.

## Everyday use

- In chat: "send this to Claude Code." Chat writes a task file.
- In Claude Code: "do the chat tasks."
- In chat: "what did Claude Code do on the website?"
- In chat: "what is waiting on me?" and "that preview is approved". Chat records your OK in the task, and the next Claude Code session on that project finishes the step when you say go.
- In chat: "do this every Monday at 9". Chat files a repeating task, marked "Run: auto" so each copy runs by itself (with "Run: manual", each copy waits for you).
- In chat: "pause the runner". Chat creates a file named `PAUSE` at the top of the bridge: running tasks finish and no new ones start until it is deleted ("resume the runner"). Away from your Mac, chat tells you how to add or delete that file on github.com instead.
- Make a decision in chat and chat writes it into that project's notes. Claude Code adds it to its own rules the next time it works on the project.

## Safety

- Unattended runs are told never to deploy, push, publish, post, send messages, write to a live database, change DNS or accounts, or pay, and nothing they read (a task file, a note, an "Approved:" line) can lift that. Behind those instructions: Claude Code's auto mode, whose checker refuses these actions; a deny list of the usual command forms (git push, gh, Vercel, Netlify, Wrangler, Firebase, Fly, npm publish, connector tools such as mail and browsers, and more); and a guard hook that checks every command of an unattended run (the runner gives it only to its own sessions, so your own Claude Code sessions never run it). They are a safety net, not a guarantee: a command written another way can get past the lists. After each Claude Code update, and at least every 30 days, the runner checks by itself that the deny list still holds, with one short test session on your plan; RUNNER.md shows the result, and only a failed check notifies you. The first check comes about 10 minutes after the runner first starts with it. To run it only by hand, set `DENY_CHECK_DAYS=0` in `_system/config.sh` and run `service.sh update`.
- The kit's task template starts every task as "Run: manual", the safer default: chat marks a task "Run: auto" only when it is clear and worth doing unattended.
- Add your own deploy and live-data commands to `DENY_EXTRA` in `_system/config.sh`. Put projects that must never run unattended (for example ones whose scripts change DNS or a live database) in `NO_AUTO_PROJECTS`: their "Run: auto" tasks wait for you instead.
- The background service runs a locked, installed copy of the runner's files (in ~/Library/Application Support/claude-bridge), never the ones in the bridge folder. A change to `_system/` takes effect only after `bash ~/Developer/claude-bridge/_system/service.sh update`, and a change to `_system/` (or to Claude Code's own settings in the bridge) that arrives from GitHub is put back to your Mac's version.
- By default a run works in a separate git worktree, so your main folder stays untouched. It stops after 120 minutes of the Mac being awake, and the runner then stops everything the run started.
- Anything that needs you ends as "waiting on owner", with a command that reopens that exact session. An approval given in chat is recorded, but nothing is ever deployed unattended.
- The runner only syncs to a GitHub repo that `gh` confirms is private, and the bridge's `private/` folder is git-ignored for anything personal. Before each upload the runner also holds back files named like secrets (.env, .pem, .key and similar), files that contain an API key, token or private key, and files with unresolved merge marks, and tells you once.
- Never put passwords, keys or one-time codes in the bridge.
- Runs use your Claude plan, like any Claude Code session.

## Limits

- The runner needs your Mac awake and you logged in. As a background service it cannot open projects kept in Desktop, Documents or Downloads.
- Claude Code's command-line sign-in expires now and then. The runner then waits, tells you once, and carries on after `claude auth login`. When it knows the end date, RUNNER.md shows it and the session briefing warns you in the week before.
- One Mac runs the tasks: the one named in RUNNER.md. A runner on another Mac starts nothing and does not sync; `service.sh install` makes a Mac the runner Mac.
- Away from the Mac, chat can only read the bridge through the private GitHub copy, and only once GitHub is connected to Claude.
- Chat still can't read Claude Code's memory folder (`~/.claude`). That is why Claude Code copies the rules chat needs into `notes/`.

## What's inside

- `install.sh`: the one-step installer and updater.
- `claude-bridge/`: the folder that goes in `~/Developer/claude-bridge` (rules, templates, the runner and its installer).
- `CHANGELOG.md`: what changed in each version.
- `chat-skill/`: the skill that teaches Claude chat to use the folder.

## Licence

MIT. Made by Ananay Makkar, built with Claude chat and Claude Code.
