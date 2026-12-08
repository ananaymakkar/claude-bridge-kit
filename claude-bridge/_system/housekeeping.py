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
Problems that need a person (a "Repeat:" line it cannot read, a repeating task on
hold, a log.md it cannot shorten, a job that fails) are kept, one line each, in
_system/runs/housekeeping-warnings.txt for as long as they last (the session
briefing shows that file); each is printed once, when it first appears.
Only the Python standard library is used.
"""
import sys
sys.dont_write_bytecode = True   # never leave a __pycache__ folder in the bridge (git would upload it)

import calendar
import datetime as dt
import json
import os
import re
import stat
import tempfile
import time

LOG_MAX_LINES = 300      # archive when log.md is longer than this
LOG_KEEP_LINES = 220     # ... and bring it down to about this
DONE_KEEP_DAYS = 30
REPEAT_KEEP_DAYS = 3
RUNLOG_KEEP_LINES = 400
LOG_LOCK_WAIT = 10       # seconds to wait for the runner's log.md lock; after that, trim on the next check
BAD_STATE_NOTE_DAYS = 7  # how long a damaged repeat-state.json stays in the warnings

MONTH_NAMES = ["january", "february", "march", "april", "may", "june", "july",
               "august", "september", "october", "november", "december"]
DAY_NAMES = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
WARNINGS = []            # problems found on this check (see warn and note_warnings)


def write_atomic(path, text, unchanged=None):
    """Write through a temporary file and a rename, so no reader sees half a file.
    unchanged: a check run straight before the rename; if it says False, the file
    is left as it is and False is returned."""
    folder = os.path.dirname(path)
    # The "~" ending keeps a temporary file that a crash leaves behind out of git.
    fd, tmp = tempfile.mkstemp(dir=folder, prefix=".tmp-", suffix="~")
    done = False
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        try:
            os.chmod(tmp, stat.S_IMODE(os.stat(path).st_mode))
        except OSError:
            os.chmod(tmp, 0o644)
        if unchanged is None or unchanged():
            os.replace(tmp, path)
            done = True
        return done
    finally:
        if not done:
            try:
                os.remove(tmp)
            except OSError:
                pass


def read(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def field(text, name):
    m = re.search(r"^%s:[ \t]*(.*?)[ \t\r]*$" % re.escape(name), text, re.M)
    return m.group(1) if m else ""


def free_name(folder, base):
    """folder/base.md, or base-2.md, base-3.md ... when that name is taken."""
    path, n = os.path.join(folder, base + ".md"), 2
    while os.path.exists(path):
        path, n = os.path.join(folder, "%s-%d.md" % (base, n)), n + 1
    return path


def warn(message):
    """Note a problem that needs a person. note_warnings() keeps the list."""
    message = " ".join(message.split())   # always one line
    if message not in WARNINGS:
        WARNINGS.append(message)


def note_warnings(bridge, keep_old=False):
    """Make _system/runs/housekeeping-warnings.txt list the problems found on this
    check, one line each, and remove the file when there are none. A problem is
    printed once, when it first appears. keep_old (a job could not finish): nothing
    is taken off the list on this check, except earlier "could not finish" lines."""
    path = os.path.join(bridge, "_system", "runs", "housekeeping-warnings.txt")
    try:
        old = [l for l in read(path).split("\n") if l.strip()]
    except OSError:
        old = []
    new = set(WARNINGS)
    if keep_old:
        new |= set(l for l in old if not l.startswith("Housekeeping could not finish"))
    new = sorted(new)
    for w in new:
        if w not in old:
            print("Housekeeping warning: " + w)
    if new == old:
        return
    if new:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        write_atomic(path, "\n".join(new) + "\n")
    elif os.path.exists(path):
        os.remove(path)


# ---------------------------------------------------------------- 1. log archive

def month_number(word):
    """1-12 for a month name or its start ("Dec", "December", "Sept"), else None."""
    w = word.lower().rstrip(".")
    if len(w) >= 3:
        for i, name in enumerate(MONTH_NAMES):
            if name.startswith(w):
                return i + 1
    return None


# Dates a log heading may start with: "5 Dec 2026", "Dec 5, 2026", "2026-12-05"
# (a weekday may come first). Dates such as 05/12/2026 are not read: the order of
# day and month is not clear.
_WEEKDAY = r"(?:(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*\.?,?\s+)?"
_DATE_FORMS = [
    (r"(\d{1,2})(?:st|nd|rd|th)?\s+([a-z]{3,9}\.?),?\s+(\d{4})\b", "dmy"),
    (r"([a-z]{3,9}\.?)\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})\b", "mdy"),
    (r"(\d{4})-(\d{1,2})-(\d{1,2})\b", "ymd"),
]
_DATE_AT_START = [(re.compile(r"[\s*_(\[]*" + _WEEKDAY + p, re.I), o) for p, o in _DATE_FORMS]
_DATE_ANYWHERE = [(re.compile(r"\b" + p, re.I), o) for p, o in _DATE_FORMS]


def parse_entry_date(text, anywhere=False):
    """'YYYY-MM' for a date at the start of text (or anywhere in it), else None."""
    for rx, order in (_DATE_ANYWHERE if anywhere else _DATE_AT_START):
        for m in (rx.finditer(text) if anywhere else [rx.match(text)]):
            if not m:
                continue
            a, b, c = m.groups()
            if order == "dmy":
                day, month, year = int(a), month_number(b), int(c)
            elif order == "mdy":
                day, month, year = int(b), month_number(a), int(c)
            else:
                day, month, year = int(c), int(b), int(a)
            if month and 1 <= month <= 12 and 1 <= day <= 31:
                return "%04d-%02d" % (year, month)
    return None


def entry_month(header):
    text = header[3:] if header.startswith("## ") else header
    return parse_entry_date(text) or parse_entry_date(text, anywhere=True) or "undated"


def split_entries(lines):
    """(top of the file, entries). An entry starts at a "## " heading that begins
    with a date; any other "## " line (a sub-heading, a heading without a date)
    stays with the entry above it. The first "## " line always starts an entry."""
    first = next((i for i, l in enumerate(lines) if l.startswith("## ")), None)
    if first is None:
        return lines, []
    starts = [first] + [i for i in range(first + 1, len(lines))
                        if lines[i].startswith("## ") and parse_entry_date(lines[i][3:])]
    return lines[:first], [lines[a:b] for a, b in zip(starts, starts[1:] + [len(lines)])]


def entry_text(entry):
    return "\n".join(entry).rstrip("\n")


def archived_entries(text):
    """An archive file as (its top part, its entries, the set of whole entries it holds)."""
    if text.startswith("## "):
        top, body = "", text
    else:
        cut = text.find("\n## ")
        top, body = (text[:cut + 1], text[cut + 1:]) if cut >= 0 else (text, "")
    return top, body, set(entry_text(e) for e in split_entries(body.split("\n"))[1])


def take_log_lock(bridge):
    """Take the lock the runner uses for its own log.md writes (log_entry in
    runner.sh: the folder _system/.runner.lock/log.lock). Returns the lock's path;
    None when no runner is running (then nobody else uses it); False when it
    stays busy for LOG_LOCK_WAIT seconds."""
    held = os.path.join(bridge, "_system", ".runner.lock")
    lock = os.path.join(held, "log.lock")
    give_up = time.time() + LOG_LOCK_WAIT
    while True:
        if not os.path.isdir(held):
            return None
        try:
            os.mkdir(lock)
            return lock
        except FileNotFoundError:
            return None          # the runner stopped in the meantime
        except FileExistsError:
            pass
        try:
            # A log write takes well under a second: a lock this old was left by a crash.
            if time.time() - os.stat(lock).st_mtime > 300:
                os.rmdir(lock)
                continue
        except OSError:
            pass
        if time.time() >= give_up:
            return False
        time.sleep(0.25)


def archive_log(bridge):
    path = os.path.join(bridge, "log.md")
    if not os.path.isfile(path):
        return
    lines = read(path).split("\n")
    if len(lines) <= LOG_MAX_LINES:
        return
    if len(split_entries(lines)[1]) < 2:
        warn("log.md is %d lines long but cannot be shortened: it needs separate entries, "
             "each starting with a heading such as \"## 5 Dec 2026 14:30 · project\". "
             "Ask Claude Code to split it into dated entries." % len(lines))
        return
    # The runner writes its own entries under this lock; Claude sessions do not take
    # it, so trim_log also checks that log.md did not change while it worked.
    lock = take_log_lock(bridge)
    if lock is False:
        return                   # a log.md write is under way: trim on the next check
    try:
        trim_log(bridge, path)
    finally:
        if lock:
            try:
                os.rmdir(lock)
            except OSError:
                pass


def trim_log(bridge, path):
    text = read(path)
    lines = text.split("\n")
    if len(lines) <= LOG_MAX_LINES:
        return
    # Newest first by position: entries at the bottom leave first, in their order.
    head, entries = split_entries(lines)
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
    for month, es in sorted(by_month.items()):
        ap = os.path.join(arch, month + ".md")
        top, body, have = "", "", set()
        if os.path.isfile(ap):
            top, body, have = archived_entries(read(ap))
        if not top.strip():
            top = "# Claude Code log archive: %s (newest first)\n\nOlder entries moved here from log.md by the runner.\n" % month
        # Leave out entries the archive already holds whole, so a repeated run never doubles them.
        fresh = [e for e in es if entry_text(e) not in have]
        if not fresh:
            continue
        new_body = "\n".join(entry_text(e) + "\n" for e in fresh)
        write_atomic(ap, top.rstrip("\n") + "\n\n" + new_body + ("\n" + body if body else ""))
    # Nothing leaves log.md unless its month file now holds it whole.
    for month, es in sorted(by_month.items()):
        have = archived_entries(read(os.path.join(arch, month + ".md")))[2]
        if any(entry_text(e) not in have for e in es):
            warn("log.md was not shortened: some of its older entries could not be copied "
                 "to log-archive/%s.md, so they stay in log.md." % month)
            return
    kept = "\n".join(head + [l for e in keep for l in e]).rstrip("\n") + "\n"
    # A session may have written to log.md in the meantime: if so, leave log.md
    # alone now and trim it on the next check (the archive already has the copies).
    # Checked once more straight before the rename.
    if not write_atomic(path, kept, unchanged=lambda: read(path) == text):
        return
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
        # Never overwrite a finished task already in done/ under the same name.
        dest = free_name(os.path.join(tasks, "done"), name[:-3])
        os.replace(p, dest)
        moved += 1
        if os.path.basename(dest) != name:
            print("Housekeeping: tasks/done/%s already exists, so tasks/%s is now tasks/done/%s."
                  % (name, name, os.path.basename(dest)))
    if moved:
        print("Housekeeping: moved %d finished task file(s) to tasks/done/." % moved)


# ---------------------------------------------------------------- 3. repeating tasks

FORMS = "\"daily 10:00\", \"weekly mon,thu 09:00\" or \"monthly 1 09:00\""
STAMP = re.compile(r"\d{4}-\d{2}-\d{2} \d{2}:\d{2}$")


class RepeatError(ValueError):
    """A "Repeat:" value that cannot be read; the message says why."""


def day_number(word):
    """0 (Monday) to 6 for a day name or its start ("thu", "thurs", "Thursday"), else None."""
    w = word.lower().rstrip(".")
    if len(w) >= 3:
        for i, name in enumerate(DAY_NAMES):
            if name.startswith(w):
                return i
    return None


def mac_zone_names():
    """This Mac's own time zone, in lower case: its short names (such as gmt or bst)
    and its full name (such as europe/london)."""
    names = set(n.lower() for n in list(time.tzname) + [time.strftime("%Z")] if n)
    if os.environ.get("TZ", "").lstrip(":"):
        names.add(os.environ["TZ"].lstrip(":").lower())
    try:
        real = os.path.realpath("/etc/localtime")
        if "zoneinfo/" in real:
            names.add(real.split("zoneinfo/", 1)[1].lower())
    except OSError:
        pass
    return names


def parse_repeat(spec):
    """Read a "Repeat:" value: ("daily", None, time), ("weekly", [days, Monday = 0],
    time) or ("monthly", day of the month, time). Times follow this Mac's clock; a
    time zone word is allowed only when it names this Mac's own zone. Anything else
    raises RepeatError with the reason."""
    words = spec.split()
    if not words or words[0].lower() not in ("daily", "weekly", "monthly"):
        raise RepeatError("it must start with daily, weekly or monthly, as in %s" % FORMS)
    kind = words[0].lower()
    times = [i for i, w in enumerate(words) if re.fullmatch(r"\d{1,2}:\d{2}", w)]
    if not times:
        raise RepeatError("it needs a 24-hour time written as HH:MM, as in \"daily 10:00\" or \"daily 17:30\"")
    i = times[-1]
    hh, mm = [int(x) for x in words[i].split(":")]
    if hh > 23 or mm > 59:
        raise RepeatError("%s is not a time of day (use 00:00 to 23:59)" % words[i])
    at = dt.time(hh, mm)
    after = words[i + 1:]
    if len(after) > 1 or (after and (after[0].isdigit() or day_number(after[0].strip(",")) is not None)):
        raise RepeatError("the time must come last, as in \"weekly mon 09:00\"")
    if after and after[0].strip("().,").lower() not in mac_zone_names():
        raise RepeatError("the time zone %s is not this Mac's (%s); times follow this Mac's clock, "
                          "so leave it out" % (after[0], time.strftime("%Z")))
    middle = words[1:i]
    if middle and middle[-1].lower() == "at":
        middle = middle[:-1]
    if kind == "daily":
        if middle:
            raise RepeatError("\"daily\" takes only a time, as in \"daily 10:00\"")
        return kind, None, at
    if kind == "weekly":
        days = [d for d in re.split(r"[,\s]+", " ".join(middle)) if d]
        if not days:
            raise RepeatError("\"weekly\" needs a day, as in \"weekly mon 09:00\" or \"weekly mon,thu 09:00\"")
        for d in days:
            if day_number(d) is None:
                raise RepeatError("\"%s\" is not a day of the week (use mon, tue, wed, thu, fri, sat or sun, "
                                  "with commas between days)" % d)
        return kind, sorted(set(day_number(d) for d in days)), at
    if len(middle) != 1 or not middle[0].isdigit() or not 1 <= int(middle[0]) <= 31:
        raise RepeatError("\"monthly\" needs one day from 1 to 31, as in \"monthly 1 09:00\"")
    return kind, int(middle[0]), at


def last_due(spec, now):
    """Most recent time the schedule fell due, at or before `now`. None if unreadable.

    Forms:  daily 10:00   |   weekly mon 10:00 (or mon,thu 10:00)   |   monthly 1 10:00
    A monthly day that a shorter month lacks (29, 30, 31) falls on its last day.
    """
    try:
        kind, arg, at = parse_repeat(spec)
    except RepeatError:
        return None
    today = dt.datetime.combine(now.date(), at)
    if kind == "daily":
        return today if today <= now else today - dt.timedelta(days=1)
    if kind == "weekly":
        best = None
        for wd in arg:
            d = today - dt.timedelta(days=(now.weekday() - wd) % 7)
            if d > now:
                d -= dt.timedelta(days=7)
            if best is None or d > best:
                best = d
        return best
    y, m = now.year, now.month
    while True:   # this month, or else last month (always in the past)
        d = dt.datetime.combine(dt.date(y, m, min(arg, calendar.monthrange(y, m)[1])), at)
        if d <= now:
            return d
        y, m = (y, m - 1) if m > 1 else (y - 1, 12)


def task_files(folder):
    """(path, text) of each task file in a folder, in name order (older names first)."""
    try:
        names = sorted(os.listdir(folder))
    except OSError:
        return []
    out = []
    for n in names:
        p = os.path.join(folder, n)
        if n.endswith(".md") and not n.startswith(("_", ".")) and os.path.isfile(p):
            out.append((p, read(p)))
    return out


def copies_of(files, name):
    """The task files that were filed from tasks/repeat/<name>, by their "Repeat of:" line."""
    ref = "tasks/repeat/" + name
    return [(p, t) for p, t in files
            if field(t, "Repeat of") == ref or field(t, "Repeat of").startswith(ref + " ")]


def due_of(text):
    """The due time a copy was filed for ("Repeat of: ... due 2026-12-05 10:00"), or ""."""
    m = re.search(r"\bdue (\d{4}-\d{2}-\d{2} \d{2}:\d{2})$", field(text, "Repeat of"))
    return m.group(1) if m else ""


def newest(copies):
    """The copy with the latest due time (then the latest name), as (path, status), or None."""
    return max((due_of(t), p, field(t, "Status") or "no status") for p, t in copies)[1:] if copies else None


def holding_copy(copies):
    """The newest copy that is not finished and not waiting for the runner
    (waiting on someone, approved, or any other status), as (path, status), or None."""
    return newest([(p, t) for p, t in copies
                   if field(t, "Status").lower() not in ("open", "in progress", "done", "dropped")])


def load_state(state_path, now):
    """repeat-state.json: for each repeating task, the due time last handled.
    Returns (state, damaged). A damaged file is kept as repeat-state.bad-<time>.json,
    and the entries that can still be used are kept."""
    try:
        raw = read(state_path)
    except FileNotFoundError:
        return {}, False
    try:
        data = json.loads(raw)
    except ValueError:
        data = None
    good = {}
    if isinstance(data, dict):
        good = {k: v for k, v in data.items() if isinstance(v, str) and STAMP.match(v)}
        if len(good) == len(data):
            return good, False
    os.replace(state_path, os.path.join(os.path.dirname(state_path),
                                        "repeat-state.bad-%s.json" % now.strftime("%Y%m%d-%H%M%S")))
    return good, True


def repeat_line_problem(name, text):
    """Why tasks/repeat/<name> has no "Repeat:" line the runner can use."""
    near = re.search(r"^[ \t>*_-]*[*_]*repeat[*_ \t]*:.*$", text, re.I | re.M)
    if near:
        return ("Repeating task tasks/repeat/%s never runs: its line \"%s\" must be written exactly "
                "like \"Repeat: daily 10:00\", at the start of a line, with no bold or bullet."
                % (name, near.group(0).strip()[:60]))
    return ("Repeating task tasks/repeat/%s never runs: it has no \"Repeat:\" line. Add one, such as "
            "\"Repeat: daily 10:00\", or put \"_\" in front of the file name to switch it off." % name)


def repeating_tasks(bridge, now=None):
    rep = os.path.join(bridge, "tasks", "repeat")
    if not os.path.isdir(rep):
        return
    tasks = os.path.join(bridge, "tasks")
    runs = os.path.join(bridge, "_system", "runs")
    state_path = os.path.join(runs, "repeat-state.json")
    now = now or dt.datetime.now()
    now_stamp = now.strftime("%Y-%m-%d %H:%M")
    state, changed = load_state(state_path, now)
    for n in (os.listdir(runs) if os.path.isdir(runs) else []):
        m = re.fullmatch(r"repeat-state\.bad-(\d{8}-\d{6})\.json", n)
        when = dt.datetime.strptime(m.group(1), "%Y%m%d-%H%M%S") if m else None
        if when and now - when < dt.timedelta(days=BAD_STATE_NOTE_DAYS):
            warn("On %s _system/runs/repeat-state.json (the repeating-task schedule) was damaged. "
                 "It was rebuilt from the copies already filed; the old file is kept as %s. "
                 "Nothing to do; this note goes after %d days."
                 % (when.strftime("%d %b %Y %H:%M"), n, BAD_STATE_NOTE_DAYS))
    current = task_files(tasks)
    filed = None                 # copies in tasks/ and tasks/done/, read only when needed
    for name in sorted(os.listdir(rep)):
        p = os.path.join(rep, name)
        if (not name.endswith(".md") or name.startswith(("_", ".")) or name.lower() == "readme.md"
                or not os.path.isfile(p)):
            continue
        text = read(p)
        spec = field(text, "Repeat")
        if not spec:
            warn(repeat_line_problem(name, text))
            continue
        try:
            parse_repeat(spec)
        except RepeatError as e:
            warn("Repeating task tasks/repeat/%s never runs: \"Repeat: %s\" cannot be read: %s."
                 % (name, spec, e))
            continue
        short = name[:-3]
        mine = copies_of(current, name)
        hold = holding_copy(mine)
        if hold:
            warn("Repeating task tasks/repeat/%s is on hold: its last copy, tasks/%s, is \"%s\". "
                 "No new copy until that one is done or dropped (set its Status to done, or to open "
                 "to run it again)." % (name, os.path.basename(hold[0]), hold[1]))
        due = last_due(spec, now)
        stamp = due.strftime("%Y-%m-%d %H:%M")
        last = state.get(name)
        if last is not None and last > now_stamp:
            last = None          # noted at a later time than now: the clock was changed
        if last is not None and last >= stamp:
            continue
        if filed is None:
            filed = current + task_files(os.path.join(tasks, "done"))
        if last is None:
            # First sighting, or the schedule was lost: carry on from the newest copy
            # already filed. A new repeating task starts at its next due time, not at once.
            dues = [d for d in (due_of(t) for _, t in copies_of(filed, name)) if d and d <= now_stamp]
            last = max(dues) if dues else stamp
            state[name] = last
            changed = True
            if not dues:
                print("Repeating task %s: new; its first copy is filed when it next falls due "
                      "(Repeat: %s)." % (short, spec))
        if last >= stamp:
            continue
        # A missed due time (the Mac was asleep or off) files one copy, for the latest one.
        state[name] = stamp
        changed = True
        busy = newest([(cp, t) for cp, t in mine if field(t, "Status").lower() in ("open", "in progress")])
        if busy:
            print("Repeating task %s: skipped the turn due %s, because the last copy (tasks/%s) "
                  "is still %s." % (short, stamp, os.path.basename(busy[0]), busy[1].lower()))
            continue
        if hold:
            # Do not pile new copies on one that waits for a person; say so in that copy, once.
            print("Repeating task %s: skipped the turn due %s, because the last copy (tasks/%s) "
                  "is \"%s\"." % (short, stamp, os.path.basename(hold[0]), hold[1]))
            held_text = read(hold[0])
            if not re.search(r"^- Housekeeping \(.*was not filed, because this copy", held_text, re.M):
                with open(hold[0], "a", encoding="utf-8") as f:
                    f.write(("" if held_text.endswith("\n") else "\n") +
                            "- Housekeeping (%s %s): the turn due %s was not filed, because this copy is "
                            "still \"%s\". No new copy of this repeating task is filed until this one is "
                            "done or dropped. Set Status to done (or dropped) when it is settled, or to "
                            "open to run it again.\n"
                            % (now.strftime("%d %b %Y %H:%M"), time.strftime("%Z"), stamp, hold[1]))
            continue
        if any(due_of(t) == stamp for _, t in copies_of(filed, name)):
            print("Repeating task %s: the copy due %s was filed already." % (short, stamp))
            continue
        # Named after the day it fell due. If that name is taken (a copy filed by hand,
        # or an earlier turn the same day), the time goes into the name: a later turn
        # is never lost to an earlier copy.
        target = os.path.join(tasks, "%s-%s.md" % (due.strftime("%Y-%m-%d"), short))
        if os.path.exists(target):
            target = free_name(tasks, "%s-%s-%s" % (due.strftime("%Y-%m-%d"), short, due.strftime("%H%M")))
        line = "Repeat of: tasks/repeat/%s (%s), due %s" % (name, spec, stamp)
        body = re.sub(r"^Repeat:.*$", lambda m: line, text, count=1, flags=re.M)
        if re.search(r"^Status:", body, re.M):
            body = re.sub(r"^Status:.*$", "Status: open", body, count=1, flags=re.M)
        else:
            title, _, rest = body.partition("\n")
            body = title + "\nStatus: open\n" + rest
        write_atomic(target, body)
        print("Repeating task %s: filed tasks/%s (due %s)." % (short, os.path.basename(target), stamp))
    if changed:
        os.makedirs(runs, exist_ok=True)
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


def sweep_temp_files(bridge):
    """Remove temporary files that an interrupted write left behind (".tmp-" and 8
    letters or digits, with or without "~"), once they are an hour old. Housekeeping's
    own end in "~"; the runner's (made by macOS mktemp) mix capital and small letters.
    In _system/runs/ the runner's usual ones ("edit." or "runner-md." and 6 letters or
    digits) go too."""
    removed = 0
    runs = os.path.join("_system", "runs")
    for sub in ("", "log-archive", "tasks", os.path.join("tasks", "done"), runs):
        folder = os.path.join(bridge, sub)
        pattern = r"\.tmp-[A-Za-z0-9_]{8}~?"
        if sub == runs:
            pattern += r"|(?:edit|runner-md)\.[A-Za-z0-9]{6}"
        try:
            names = os.listdir(folder)
        except OSError:
            continue
        for n in names:
            p = os.path.join(folder, n)
            try:
                if (re.fullmatch(pattern, n) and os.path.isfile(p)
                        and time.time() - os.stat(p).st_mtime > 3600):
                    os.remove(p)
                    removed += 1
            except OSError:
                pass
    if removed:
        print("Housekeeping: removed %d temporary file(s) left by an interrupted write." % removed)


def main():
    if len(sys.argv) != 2 or not os.path.isdir(sys.argv[1]):
        sys.exit("usage: housekeeping.py <bridge folder>")
    bridge = sys.argv[1]
    del WARNINGS[:]
    failed = False
    for job, what in ((archive_log, "moving older log.md entries to log-archive/"),
                      (archive_done_tasks, "moving finished tasks to tasks/done/"),
                      (repeating_tasks, "filing repeating tasks"),
                      (trim_runlogs, "trimming the run logs"),
                      (sweep_temp_files, "removing leftover temporary files")):
        try:
            job(bridge)
        except Exception as e:   # one job failing must not stop the others
            failed = True
            warn("Housekeeping could not finish %s; it tries again on every check. If this stays, "
                 "ask Claude Code to look at _system/housekeeping.py (%s: %s)." % (what, type(e).__name__, e))
    try:
        note_warnings(bridge, keep_old=failed)
    except Exception as e:
        print("Housekeeping: could not update _system/runs/housekeeping-warnings.txt (%s)." % e)


if __name__ == "__main__":
    main()
