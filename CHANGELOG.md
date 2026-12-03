# Changes

## 1.1 (4 Dec 2026)

- **One-step install and update.** `bash install.sh` in the kit folder sets everything up. Run it again after `git pull` to update the scripts. Your notes, tasks and settings are left alone.
- **The runner is a background service.** It starts at login and restarts after a crash. There is no Terminal window to keep open. `_system/service.sh status | restart | stop | uninstall`.
- **Several tasks at once.** Up to 3 unattended tasks run side by side, never two in the same project (`MAX_PARALLEL`).
- **Repeating tasks.** A file in `tasks/repeat/` with `Repeat: daily 10:00`, `weekly mon 09:00` or `monthly 1 09:00` is filed again each time it falls due.
- **A "waiting on you" page.** An optional daily run rewrites `WAITING.md` with every open question and approval across projects. It is switched off until you rename `tasks/repeat/_bridge-waiting-list.md`.
- **Approving from chat.** The new task status `approved` records your OK from chat. Nothing deploys unattended: the next Claude Code session on that project finishes the step when you say go.
- **Session briefing.** A SessionStart hook tells every new Claude Code session its project's unsynced chat decisions and filed tasks.
- **Housekeeping.** Old log entries move to `log-archive/` and old finished tasks to `tasks/done/` by themselves.
- **Fixed: false "could not merge" alarms.** A lost internet connection was reported as a merge clash, with a notification each hour. It is now noted once, quietly, and retried.
- **Fixed: finished tasks lost their closing lines.** A variable clash meant the "finished" line and the "continue this session" command were never written to the task file, and the closing notification could be wrong.
- **Signed out is handled.** When Claude Code's command-line sign-in expires, the task stays open and starts by itself after `claude auth login`. The "signed out" notice clears as soon as the sign-in is seen, not only after the next finished task.
- The private-repo check is repeated every hour. A check that could not reach GitHub at start-up is asked again later instead of switching the backup off for the whole session.
- Settings added to `_system/config.sh`: `MAX_PARALLEL`, `NOTIFICATIONS`, `OWNER_NAME`, `SHARED_NOTES`.

## 1.0 (22 Nov 2026)

- First public version: shared folder, chat skill, runner, private GitHub backup.
