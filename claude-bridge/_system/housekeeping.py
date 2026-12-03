#!/usr/bin/env python3
"""Housekeeping for the Claude bridge. The runner calls this on every check.

  1. log.md: when it grows past LOG_MAX_LINES, the oldest entries move to
     log-archive/<YYYY-MM>.md, so chat always reads a short log.
  2. tasks/: done or dropped tasks older than DONE_KEEP_DAYS move to tasks/done/
     (copies made from a repeating task move after REPEAT_KEEP_DAYS).
  3. tasks/repeat/: a file there with a "Repeat:" line is a repeating task. When
     it falls due, a dated copy with "Status: open" appears in tasks/ and the
     runner picks it up like any other task.
  4. Run logs: sync.log and the service log are kept to their last lines.

Usage: housekeeping.py <bridge folder>
Prints one line for each thing it did; prints nothing when there was nothing to do.
Only the Python standard library is used.
"""
import datetime as dt
import json
import os
import re
import sys
import tempfile

LOG_MAX_LINES = 300      # archive when log.md is longer than this
LOG_KEEP_LINES = 220     # ... and bring it down to about this
DONE_KEEP_DAYS = 30
REPEAT_KEEP_DAYS = 3
RUNLOG_KEEP_LINES = 400

MONTHS = {m: i + 1 for i, m in enumerate(
    ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"])}
DAYS = {d: i for i, d in enumerate(["mon", "tue", "wed", "thu", "fri", "sat", "sun"])}


def write_atomic(path, text):
    folder = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(dir=folder, prefix=".tmp-")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, path)


def read(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def field(text, name):
    m = re.search(r"^%s:[ \t]*(.*?)[ \t\r]*$" % re.escape(name), text, re.M)
    return m.group(1) if m else ""


# ---------------------------------------------------------------- 1. log archive

def entry_month(header):
    m = re.search(r"(\d{1,2}) ([A-Za-z]{3})[a-z]* (\d{4})", header)
    if m and m.group(2).lower() in MONTHS:
        return "%s-%02d" % (m.group(3), MONTHS[m.group(2).lower()])
    return "undated"


def archive_log(bridge):
    path = os.path.join(bridge, "log.md")
    if not os.path.isfile(path):
        return
    before = os.stat(path)
    text = read(path)
    lines = text.split("\n")
    if len(lines) <= LOG_MAX_LINES:
        return
    starts = [i for i, l in enumerate(lines) if l.startswith("## ")]
    if len(starts) < 2:
        return
    head = lines[:starts[0]]
    entries = [lines[a:b] for a, b in zip(starts, starts[1:] + [len(lines)])]
    keep, used = [], len(head)
    for e in entries:
        if keep and used + len(e) > LOG_KEEP_LINES:
            break
        keep.append(e)
        used += len(e)
    moved = entries[len(keep):]
    if not moved:
        return
    by_month = {}
    for e in moved:
        by_month.setdefault(entry_month(e[0]), []).append(e)
    arch = os.path.join(bridge, "log-archive")
    os.makedirs(arch, exist_ok=True)
    for month, es in by_month.items():
        ap = os.path.join(arch, month + ".md")
        title = "# Claude Code log archive: %s (newest first)\n\nOlder entries moved here from log.md by the runner.\n\n" % month
        old_body = ""
        if os.path.isfile(ap):
            old = read(ap)
            cut = old.find("\n## ")
            old_body = old[cut + 1:] if cut >= 0 else ""
        # Leave out entries the archive already holds, so a repeated run never doubles them.
        fresh = [e for e in es if "\n".join(e).rstrip("\n") not in old_body]
        if not fresh:
            continue
        new_body = "\n".join("\n".join(e).rstrip("\n") + "\n" for e in fresh)
        write_atomic(ap, title + new_body + ("\n" + old_body if old_body else ""))
    # A session may have written to log.md in the meantime: if so, leave log.md
    # alone now and trim it on the next check (the archive already has the copies).
    after = os.stat(path)
    if (after.st_mtime_ns, after.st_size) != (before.st_mtime_ns, before.st_size):
        return
    kept = "\n".join(head + [l for e in keep for l in e]).rstrip("\n") + "\n"
    write_atomic(path, kept)
    print("Housekeeping: moved %d older log entries to log-archive/ (log.md is now %d lines)."
          % (len(moved), kept.count("\n")))


# ---------------------------------------------------------------- 2. old tasks

def archive_done_tasks(bridge):
    tasks = os.path.join(bridge, "tasks")
    if not os.path.isdir(tasks):
        return
    now = dt.datetime.now().timestamp()
    moved = 0
    for name in sorted(os.listdir(tasks)):
        p = os.path.join(tasks, name)
        if not name.endswith(".md") or name.startswith("_") or not os.path.isfile(p):
            continue
        text = read(p)
        if field(text, "Status").lower() not in ("done", "dropped"):
            continue
        days = REPEAT_KEEP_DAYS if field(text, "Repeat of") else DONE_KEEP_DAYS
        if now - os.stat(p).st_mtime < days * 86400:
            continue
        os.makedirs(os.path.join(tasks, "done"), exist_ok=True)
        os.replace(p, os.path.join(tasks, "done", name))
        moved += 1
    if moved:
        print("Housekeeping: moved %d finished task file(s) to tasks/done/." % moved)


# ---------------------------------------------------------------- 3. repeating tasks

def last_due(spec, now):
    """Most recent time the schedule fell due, at or before `now`. None if unreadable.

    Forms:  daily 10:00   |   weekly mon 10:00   |   monthly 1 10:00
    """
    parts = spec.lower().split()
    try:
        hh, mm = [int(x) for x in parts[-1].split(":")]
        at = dt.time(hh, mm)
        if parts[0] == "daily" and len(parts) == 2:
            d = dt.datetime.combine(now.date(), at)
            return d if d <= now else d - dt.timedelta(days=1)
        if parts[0] == "weekly" and len(parts) == 3:
            wd = DAYS[parts[1][:3]]
            d = dt.datetime.combine(now.date(), at) - dt.timedelta(days=(now.weekday() - wd) % 7)
            return d if d <= now else d - dt.timedelta(days=7)
        if parts[0] == "monthly" and len(parts) == 3:
            day = int(parts[1])
            y, m = now.year, now.month
            for _ in range(3):
                try:
                    d = dt.datetime.combine(dt.date(y, m, day), at)
                    if d <= now:
                        return d
                except ValueError:
                    pass
                m -= 1
                if m == 0:
                    y, m = y - 1, 12
    except (ValueError, KeyError, IndexError):
        pass
    return None


def repeating_tasks(bridge):
    rep = os.path.join(bridge, "tasks", "repeat")
    if not os.path.isdir(rep):
        return
    tasks = os.path.join(bridge, "tasks")
    state_path = os.path.join(bridge, "_system", "runs", "repeat-state.json")
    try:
        state = json.loads(read(state_path))
    except (OSError, ValueError):
        state = {}
    now = dt.datetime.now()
    changed = False
    for name in sorted(os.listdir(rep)):
        p = os.path.join(rep, name)
        if not name.endswith(".md") or name.startswith("_") or not os.path.isfile(p):
            continue
        text = read(p)
        spec = field(text, "Repeat")
        due = last_due(spec, now) if spec else None
        if due is None:
            continue
        stamp = due.strftime("%Y-%m-%d %H:%M")
        if name not in state:
            # First sighting: start from the next time it falls due, not at once.
            state[name] = stamp
            changed = True
            continue
        if state[name] >= stamp:
            continue
        state[name] = stamp
        changed = True
        short = name[:-3]
        # Skip this turn if the last copy has not finished yet.
        busy = False
        for other in os.listdir(tasks):
            if other.endswith("-" + short + ".md") and os.path.isfile(os.path.join(tasks, other)):
                if field(read(os.path.join(tasks, other)), "Status").lower() in ("open", "in progress"):
                    busy = True
        if busy:
            print("Repeating task %s: skipped this turn, the last copy is still open." % short)
            continue
        target = os.path.join(tasks, "%s-%s.md" % (now.strftime("%Y-%m-%d"), short))
        if os.path.exists(target):
            continue
        body = re.sub(r"^Repeat:.*$", "Repeat of: tasks/repeat/%s (%s)" % (name, spec), text, count=1, flags=re.M)
        body = re.sub(r"^Status:.*$", "Status: open", body, count=1, flags=re.M)
        write_atomic(target, body)
        print("Repeating task %s: filed today's copy." % short)
    if changed:
        os.makedirs(os.path.dirname(state_path), exist_ok=True)
        write_atomic(state_path, json.dumps(state, indent=1) + "\n")


# ---------------------------------------------------------------- 4. run logs

def trim_runlogs(bridge):
    runs = os.path.join(bridge, "_system", "runs")
    for name in ("sync.log", "runner-service.log", "housekeeping.err"):
        p = os.path.join(runs, name)
        try:
            if os.path.getsize(p) < 200_000:
                continue
            lines = read(p).split("\n")
            with open(p, "w", encoding="utf-8") as f:   # in place: the runner holds it open
                f.write("\n".join(lines[-RUNLOG_KEEP_LINES:]))
        except OSError:
            pass


def main():
    if len(sys.argv) != 2 or not os.path.isdir(sys.argv[1]):
        sys.exit("usage: housekeeping.py <bridge folder>")
    bridge = sys.argv[1]
    for job in (archive_log, archive_done_tasks, repeating_tasks, trim_runlogs):
        try:
            job(bridge)
        except Exception as e:   # one job failing must not stop the others
            print("Housekeeping: %s could not finish (%s)." % (job.__name__, e))


if __name__ == "__main__":
    main()
