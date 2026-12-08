# Settings for the Claude bridge runner. The background service runs an installed
# copy of this file, so after a change run this in Terminal (it copies the change
# and restarts the runner):
#   bash ~/Developer/claude-bridge/_system/service.sh update
# A runner in a Terminal window reads this file when it starts again.
POLL_SECONDS=60     # how often it looks for new tasks
MAX_MINUTES=120     # longest a single unattended task may run before it is stopped
MAX_PARALLEL=3      # how many tasks may run at the same time (never two in the same project)
GITHUB_SYNC=1       # 1 keeps the bridge in step with its private GitHub copy; 0 turns that off
NOTIFICATIONS=1     # 1 shows a Mac notification when a task starts, finishes or needs you; 0 turns them off

# Your first name, if you want task statuses to read "waiting on <name>" instead of
# "waiting on owner". Leave empty to keep "owner".
OWNER_NAME=""
SHARED_NOTES="_all-projects"   # the notes file every project shares (notes/_all-projects.md)

# Projects the runner never starts by itself, separated by spaces (their bridge
# names), e.g. ones whose scripts can change a live site, DNS or a live database.
# A "Run: auto" task for one of them waits for you instead. Leave empty for none.
NO_AUTO_PROJECTS=""

# Extra commands that unattended runs may never use, comma-separated, in Claude
# Code's permission-rule format. Add your own deploy or publish commands, e.g.:
# DENY_EXTRA="Bash(./deploy.sh *),Bash(make deploy *)"
DENY_EXTRA=""

# The deny-list check: one short real Claude Code session in a scratch folder that
# tries a git push, to make sure unattended runs still cannot push. The runner
# starts it by itself after each Claude Code update and at least every
# DENY_CHECK_DAYS days (0: only by hand, with runner.sh --check-deny-list), but
# never in its first DENY_CHECK_WAIT seconds after it starts.
DENY_CHECK_DAYS=30
DENY_CHECK_WAIT=600

# The runner only syncs to a GitHub repo that gh confirms is private. Set this to
# 1 only for a remote that is not on GitHub and that you know is private.
ALLOW_UNVERIFIED_REMOTE=0
