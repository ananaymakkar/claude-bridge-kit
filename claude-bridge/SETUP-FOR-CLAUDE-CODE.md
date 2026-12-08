# One-time setup for Claude Code

**You:** open Claude Code in any project and send this one line:

> Read ~/Developer/claude-bridge/SETUP-FOR-CLAUDE-CODE.md and do the setup steps in it.

**Claude Code:** do these steps in order. Ask the owner before doing anything not listed here. After each step, tell the owner in one short line what changed.

1. **Load the bridge rules in every session.** Add these two lines at the end of ~/.claude/CLAUDE.md (create the file if it is missing, and skip this if the import line is already there):
   ```
   # Claude chat bridge
   @~/Developer/claude-bridge/RULES.md
   ```
   If Claude Code asks for approval of the external import, the owner approves it. If this bridge folder is not ~/Developer/claude-bridge (it was installed with BRIDGE_DIR), use its real path in the import line, and put that path in place of ~/Developer/claude-bridge in RULES.md.

2. **List the projects.** Ask the owner which projects they work on with you. For each one that is not there yet, add a row to projects.md (folder, GitHub repo, live site, where its status and its rules are kept), a line to _system/projects.txt (bridge name and folder), and a notes/<name>.md made from notes/_TEMPLATE.md. Use short lowercase names with hyphens. A project may have more than one line in projects.txt: its tasks run in the first folder listed, and the other lines only give sessions there its briefing. Never list the home folder or a folder that holds other projects: the runner refuses to start a task there. If the background service is installed (`bash ~/Developer/claude-bridge/_system/service.sh status` says so), ask the owner to run `bash ~/Developer/claude-bridge/_system/service.sh update` afterwards, because the runner reads an installed copy of projects.txt.

3. **Copy the rules chat needs.** Chat cannot read ~/.claude. From ~/.claude/CLAUDE.md, your memory (MEMORY.md and the topic files under ~/.claude/projects/*/memory/) and each project's own rules docs, add the owner's standing rules to the "From Claude Code" section of (add only rules not already listed there):
   - notes/_all-projects.md, for rules that apply everywhere
   - notes/<project>.md, for each project
   One dated line each, in plain words, most important first, at most about 40 lines per file. Point to the source file instead of copying long passages. No secrets and no other people's private data.

4. **Sync the other way.** Read every "From chat" section. Add each item that is missing from your rules to the right place (the project's rules doc or your memory) and mark it "synced <date>". If a chat item contradicts your rules, change neither and list it for the owner.

5. **GitHub copy, runner and session briefing.** These are optional and set up by the owner running `bash ~/Developer/claude-bridge/_system/install.sh` in Terminal (or `bash install.sh` in the kit folder, which does everything). It asks about the GitHub copy and the background service, which also adds the session briefing (without the service, it asks about the briefing on its own). It needs Terminal for those questions: run from a Claude Code session, it skips them. If ~/Developer/claude-bridge has no git remote yet, or `bash ~/Developer/claude-bridge/_system/service.sh status` does not say the runner is running, mention it once. Do not push the bridge yourself: the runner syncs it. Do not add the guard for unattended runs (unattended-guard.sh) to ~/.claude/settings.json either: the runner gives it to its own sessions only.

6. **Write the first log entry** at the top of log.md: "setup done", plus anything from step 4 that needs the owner's decision. Also add one dated line "One-time setup done (SETUP-FOR-CLAUDE-CODE.md)" under "From Claude Code" in notes/bridge.md (make the file from notes/_TEMPLATE.md if it is missing). The log entry moves to log-archive/ after a while; the line in notes/bridge.md stays, so install.sh and chat know the setup is done.

7. **Check the rule loads.** Ask the owner to start a new Claude Code session and ask: "What does the Claude chat bridge rule say?" If the new session does not know, copy the text of RULES.md into ~/.claude/CLAUDE.md directly instead of the import line.
