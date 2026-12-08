#!/bin/bash
# Guard for unattended runs: a Claude Code PreToolUse hook.
# The runner gives it to its own sessions only: it puts it in each session's --settings,
# from the folder runner.sh runs from (the installed copy in ~/Library/Application
# Support/claude-bridge). It is not in ~/.claude/settings.json. service.sh install puts
# it in the installed copy only when its self-test passes.
#
# In a normal session (someone at the keyboard) it does nothing at all. In a session
# the bridge runner started by itself (BRIDGE_UNATTENDED=1) it refuses, before they run:
#   - pushes and other ways of sending work out: git push, GitHub changes with gh,
#     ssh, scp, rsync to a server, mail, messages, web requests that send data
#   - deploys and publishing: vercel, netlify, wrangler, firebase, fly, cloud tools,
#     npm publish and the like, package scripts and make targets named deploy,
#     publish, release or push, and scripts named deploy or publish
#   - DNS changes, and databases that are not on this Mac
#   - changes to the runner and its settings: the bridge's _system/ and .gitignore,
#     any .git folder, the installed copy, Claude Code's settings (also a project's
#     .claude/settings.json and settings.local.json), ~/.claude/CLAUDE.md,
#     LaunchAgents, launchctl, crontab, sudo and service.sh
#   - the commands in DENY_EXTRA in config.sh
# It reads the command text, and the code of one-liners such as python3 -c and
# node -e, so it is a second layer behind the runner's deny list, not a guarantee:
# a program can still do things its command line does not show.
# If the guard itself errors, it lets the call through (the deny list still applies).
# If it cannot start, or takes more than 10 seconds, the runner's sessions block the
# call instead (Claude Code 2.1.295 and later honour the hook's onFailure "block").
#
#   bash unattended-guard.sh --self-test    checks the guard (service.sh install runs this)

if [ "${1:-}" != "--self-test" ]; then
  [ "${BRIDGE_UNATTENDED:-0}" = "1" ] || exit 0
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
# The bridge folder: BRIDGE_DIR (set for the runner and its sessions), else BRIDGE_DIR
# in config.sh, else the one installed.txt names, else the folder this file sits in
# when that is a bridge's _system folder.
ENV_BRIDGE_DIR="${BRIDGE_DIR:-}"
BRIDGE_DIR=""
DENY_EXTRA=""
OWNER_NAME=""
[ -f "$HERE/config.sh" ] && . "$HERE/config.sh" >/dev/null 2>&1
BRIDGE="${ENV_BRIDGE_DIR:-$BRIDGE_DIR}"
[ -z "$BRIDGE" ] && [ -f "$HERE/installed.txt" ] && BRIDGE=$(sed -n 's/^Bridge folder: //p' "$HERE/installed.txt" | head -1)
[ -z "$BRIDGE" ] && [ "${HERE##*/}" = "_system" ] && BRIDGE="${HERE%/*}"
BRIDGE="${BRIDGE:-$HOME/Developer/claude-bridge}"

if ! command -v python3 >/dev/null 2>&1; then
  [ "${1:-}" = "--self-test" ] && { echo "python3 is missing, so the guard cannot run."; exit 1; }
  exit 0
fi

IFS= read -r -d '' PY <<'END_OF_GUARD_PYTHON'
import json, os, re, subprocess, sys

HOME = os.path.expanduser("~")
OWNER = os.environ.get("GUARD_OWNER", "").strip()
MAX_DEPTH = 6

# ---------- paths ----------

def expand(word, env):
    """$VAR, ${VAR} and a leading ~, as far as they are known."""
    def sub(m):
        k = m.group(1) or m.group(2)
        if k in env:
            return env[k]
        if k in os.environ:
            return os.environ[k]
        return m.group(0)
    w = re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)", sub, word)
    if w == "~" or w.startswith("~/"):
        w = HOME + w[1:]
    return w

def absolute(p, cwd):
    if not p.startswith("/"):
        p = os.path.join(cwd or "/", p)
    p = os.path.normpath(p)
    if p.startswith("//"):
        p = "/" + p.lstrip("/")
    return p

def variants(p):
    out = [p]
    try:
        r = os.path.realpath(p)
        if r != p:
            out.append(r)
    except Exception:
        pass
    return out

class Ctx(object):
    """What the guard protects, and the DENY_EXTRA rules."""
    def __init__(self, bridge, copy, extra):
        places = []
        if bridge:
            b = absolute(expand(bridge, {}), "/")
            places.append((os.path.join(b, "_system"), "the bridge's own program folder (_system)"))
            places.append((os.path.join(b, ".gitignore"), "the bridge's .gitignore"))
        if copy:
            c = absolute(copy, "/")
            if os.path.basename(c) != "_system":
                places.append((c, "the runner's installed copy"))
        places.append((os.path.join(HOME, ".claude", "settings.json"), "Claude Code's settings"))
        places.append((os.path.join(HOME, ".claude", "settings.local.json"), "Claude Code's settings"))
        places.append((os.path.join(HOME, ".claude.json"), "Claude Code's settings"))
        places.append((os.path.join(HOME, ".claude", "CLAUDE.md"), "Claude Code's instructions for every session (~/.claude/CLAUDE.md)"))
        places.append((os.path.join(HOME, "Library", "LaunchAgents"), "the Mac's LaunchAgents (programs that start by themselves)"))
        self.prot = []
        for p, label in places:
            for v in variants(p):
                self.prot.append((v.rstrip("/") or "/", label))
        self.rules = parse_extra(extra)

    def protected(self, path, whole=False):
        """The protected place that PATH is in. With whole (a delete or a move), also
        a folder that holds a protected place. Any project's Claude Code settings
        (.claude/settings.json, .claude/settings.local.json) count too."""
        for c in variants(path):
            for pr, label in self.prot:
                if c == pr or c.startswith(pr + "/"):
                    return label
                if whole and pr.startswith(c.rstrip("/") + "/"):
                    return label
            parts = c.split("/")
            if ".git" in parts:
                return "a .git folder (git's own files)"
            if parts[-2:-1] == [".claude"] and parts[-1] in ("settings.json", "settings.local.json"):
                return "a project's Claude Code settings"
            if parts[-1] == ".mcp.json":
                return "a project's Claude Code connector settings (.mcp.json)"
            if any(parts[k] == ".claude" and parts[k + 1] == "hooks" for k in range(len(parts) - 1)):
                return "a project's Claude Code hooks (.claude/hooks)"
            if whole and parts[-1] == ".claude":
                return "a project's Claude Code settings"
        return None

def parse_extra(text):
    parts, depth, cur = [], 0, ""
    for ch in text or "":
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        if ch == "," and depth <= 0:
            parts.append(cur.strip())
            cur = ""
            continue
        cur += ch
    if cur.strip():
        parts.append(cur.strip())
    out = []
    for r in parts:
        m = re.match(r"^Bash\((.*)\)$", r, re.S)
        if not m or not m.group(1).strip():
            continue
        pat = m.group(1).strip()
        if pat.endswith(":*"):
            pat = pat[:-2] + " *"
        if pat.endswith(" *"):
            rx = "^" + re.escape(pat[:-2]).replace("\\*", ".*") + r"(\s.*)?$"
        else:
            rx = "^" + re.escape(pat).replace("\\*", ".*") + "$"
        out.append((r, re.compile(rx, re.S)))
    return out

# ---------- reading a command line the way bash does ----------

OPS = ("&>>", "<<<", "<<-", "&&", "||", ";;", ">>", "<<", ">&", "<&", "&>", ">|", "<>", "|&",
       ";", "&", "|", "(", ")", "<", ">")
SEPS = (";", "&", "&&", "||", "|", "|&", ";;", "(", ")")

def grab_paren(s, i):
    depth, j, n = 1, i, len(s)
    while j < n:
        c = s[j]
        if c == "\\":
            j += 2
            continue
        if c == "'":
            k = s.find("'", j + 1)
            j = n if k < 0 else k + 1
            continue
        if c == '"':
            j += 1
            while j < n and s[j] != '"':
                j += 2 if s[j] == "\\" else 1
            j += 1
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return s[i:j], j + 1
        j += 1
    return s[i:], n

def grab_tick(s, i):
    j, n, body = i, len(s), ""
    while j < n and s[j] != "`":
        if s[j] == "\\" and j + 1 < n:
            body += s[j + 1]
            j += 2
            continue
        body += s[j]
        j += 1
    return body, min(j + 1, n)

def ansi_c(body):
    simple = {"n": "\n", "t": "\t", "r": "\r", "\\": "\\", "'": "'", '"': '"', "a": "\a",
              "b": "\b", "e": "\x1b", "E": "\x1b", "f": "\f", "v": "\v"}
    out, i = "", 0
    while i < len(body):
        c = body[i]
        if c == "\\" and i + 1 < len(body):
            d = body[i + 1]
            if d in simple:
                out += simple[d]
                i += 2
                continue
            m = re.match(r"x([0-9A-Fa-f]{1,2})", body[i + 1:]) or re.match(r"([0-7]{1,3})", body[i + 1:])
            if m:
                out += chr(int(m.group(1), 16 if d == "x" else 8))
                i += 1 + len(m.group(0))
                continue
        out += c
        i += 1
    return out

def tokenize(s):
    """Words and operators of a bash command line, plus the command substitutions
    ($(...), `...`, <(...)) and here-document bodies found in it."""
    toks, subs, docs, pending = [], [], [], []
    word = None
    i, n = 0, len(s)
    while i < n:
        c = s[i]
        if c == "\\":
            if i + 1 < n and s[i + 1] == "\n":
                i += 2
                continue
            word = (word or "") + (s[i + 1] if i + 1 < n else "")
            i += 2
            continue
        if c == "'":
            j = s.find("'", i + 1)
            j = n if j < 0 else j
            word = (word or "") + s[i + 1:j]
            i = j + 1
            continue
        if s.startswith("$'", i):
            j, body = i + 2, ""
            while j < n and s[j] != "'":
                if s[j] == "\\" and j + 1 < n:
                    body += s[j:j + 2]
                    j += 2
                    continue
                body += s[j]
                j += 1
            word = (word or "") + ansi_c(body)
            i = j + 1
            continue
        if c == '"':
            j, buf = i + 1, ""
            while j < n and s[j] != '"':
                if s[j] == "\\" and j + 1 < n and s[j + 1] in '\\"$`\n':
                    if s[j + 1] != "\n":
                        buf += s[j + 1]
                    j += 2
                    continue
                if s.startswith("$(", j) and not s.startswith("$((", j):
                    body, k = grab_paren(s, j + 2)
                    subs.append(body)
                    buf += s[j:k]
                    j = k
                    continue
                if s[j] == "`":
                    body, k = grab_tick(s, j + 1)
                    subs.append(body)
                    buf += s[j:k]
                    j = k
                    continue
                buf += s[j]
                j += 1
            word = (word or "") + buf
            i = j + 1
            continue
        if s.startswith("$((", i):
            body, k = grab_paren(s, i + 2)
            word = (word or "") + s[i:k]
            i = k
            continue
        if s.startswith("$(", i) or (c in "<>" and s.startswith("(", i + 1)):
            body, k = grab_paren(s, i + 2)
            subs.append(body)
            word = (word or "") + s[i:k]
            i = k
            continue
        if c == "`":
            body, k = grab_tick(s, i + 1)
            subs.append(body)
            word = (word or "") + s[i:k]
            i = k
            continue
        if c == "#" and word is None:
            j = s.find("\n", i)
            i = n if j < 0 else j
            continue
        if c in " \t\r":
            if word is not None:
                toks.append(("w", word))
                word = None
            i += 1
            continue
        if c == "\n":
            if word is not None:
                toks.append(("w", word))
                word = None
            toks.append(("op", ";"))
            i += 1
            for delim, strip in pending:
                lines = []
                while i < n:
                    j = s.find("\n", i)
                    line = s[i:] if j < 0 else s[i:j]
                    i = n if j < 0 else j + 1
                    if (line.lstrip("\t") if strip else line) == delim:
                        break
                    lines.append(line)
                docs.append("\n".join(lines))
            pending = []
            continue
        op = None
        for o in OPS:
            if s.startswith(o, i):
                op = o
                break
        if op:
            if word is not None:
                if op[0] in "<>" and word.isdigit():
                    word = None          # the 2 of "2>" is a file descriptor, not a word
                else:
                    toks.append(("w", word))
                    word = None
            toks.append(("op", op))
            i += len(op)
            if op in ("<<", "<<-"):
                while i < n and s[i] in " \t":
                    i += 1
                j, delim = i, ""
                while j < n and s[j] not in " \t\n;&|<>()":
                    if s[j] in "'\"":
                        k = s.find(s[j], j + 1)
                        k = n if k < 0 else k
                        delim += s[j + 1:k]
                        j = k + 1
                        continue
                    if s[j] == "\\" and j + 1 < n:
                        delim += s[j + 1]
                        j += 2
                        continue
                    delim += s[j]
                    j += 1
                toks.append(("w", delim))
                i = j
                pending.append((delim, op == "<<-"))
            continue
        word = (word or "") + c
        i += 1
    if word is not None:
        toks.append(("w", word))
    return toks, subs, docs

def commands(toks, docs):
    """Simple commands: (words, redirections, here-document and here-string bodies)."""
    out, words, redirs, bodies, di, i = [], [], [], [], 0, 0
    while i < len(toks):
        kind, text = toks[i]
        if kind == "op" and text in SEPS:
            if words or redirs:
                out.append((words, redirs, bodies))
            words, redirs, bodies = [], [], []
            i += 1
            continue
        if kind == "op":
            target = ""
            if i + 1 < len(toks) and toks[i + 1][0] == "w":
                target = toks[i + 1][1]
                i += 1
            if text in ("<<", "<<-"):
                if di < len(docs):
                    bodies.append(docs[di])
                    di += 1
            elif text == "<<<":
                bodies.append(target)
            redirs.append((text, target))
            i += 1
            continue
        words.append(text)
        i += 1
    if words or redirs:
        out.append((words, redirs, bodies))
    return out

class State(object):
    def __init__(self, cwd, vars=None):
        self.cwd = cwd or HOME
        self.vars = dict(vars or {})

    def copy(self):
        return State(self.cwd, self.vars)

def check_script(text, ctx, st, depth):
    if depth > MAX_DEPTH or not text:
        return None
    toks, subs, docs = tokenize(text)
    for body in subs:
        r = check_script(body, ctx, st.copy(), depth + 1)
        if r:
            return r
    for words, redirs, bodies in commands(toks, docs):
        r = check_command(words, redirs, bodies, ctx, st, depth)
        if r:
            return r
    return None

ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
DEVICES = ("/dev/null", "/dev/stdout", "/dev/stderr", "/dev/tty")

def check_command(words, redirs, bodies, ctx, st, depth):
    for op, target in redirs:
        if ">" in op:
            t = expand(target, st.vars)
            if op.endswith("&") and (t.isdigit() or t == "-"):
                continue
            if not t or t in DEVICES or t.startswith("/dev/fd/"):
                continue
            label = ctx.protected(absolute(t, st.cwd))
            if label:
                return "it writes to %s (%s)" % (label, t)
    words = [expand(w, st.vars) for w in words]
    env = {}
    while words and ASSIGN.match(words[0]):
        k, v = words[0].split("=", 1)
        env[k] = v
        words = words[1:]
    if not words:
        st.vars.update(env)      # VAR=value on its own counts for the rest of the line
        return None
    return check_words(words, env, bodies, ctx, st, depth)

# ---------- the rules ----------

def pos(args, valued=()):
    """The words that are not options (nor the values of the options in valued)."""
    out, skip, end = [], False, False
    for x in args:
        if skip:
            skip = False
            continue
        if not end and x == "--":
            end = True
            continue
        if not end and x.startswith("-") and len(x) > 1:
            if x in valued:
                skip = True
            continue
        out.append(x)
    return out

def rest_after(args, n, valued=()):
    """What follows the first n words that are not options: the command a runner runs."""
    k, seen = 0, 0
    while k < len(args):
        x = args[k]
        if x == "--" and seen >= n:
            return args[k + 1:]
        if x.startswith("-") and len(x) > 1:
            k += 2 if x in valued else 1
            continue
        if seen >= n:
            return args[k:]
        seen += 1
        k += 1
    return []

def opt_values(args, names):
    """The values of an option: -h X, -hX, --host X and --host=X."""
    vals = []
    for k, x in enumerate(args):
        for nm in names:
            if x == nm and k + 1 < len(args):
                vals.append(args[k + 1])
            elif nm.startswith("--") and x.startswith(nm + "="):
                vals.append(x[len(nm) + 1:])
            elif not nm.startswith("--") and len(nm) == 2 and x.startswith(nm) and len(x) > 2 and not x.startswith("--"):
                vals.append(x[2:])
    return vals

def low(xs):
    return [x.lower() for x in xs]

SUBST = re.compile(r"\$\(([^()`]*)\)|`([^`]*)`")

def plain_out(body):
    """What a plain command substitution prints: echo or printf of plain words, or the
    name that which, command -v or type -p looks up. None when it is not that plain."""
    ws = [w for kind, w in tokenize(body)[0] if kind == "w"]
    if not ws or any("$" in w or "`" in w for w in ws):
        return None
    c, a = os.path.basename(ws[0]), ws[1:]
    if c == "echo":
        return " ".join(w for w in a if w not in ("-n", "-e", "-E"))
    if c == "printf" and a:
        fmt, vals = a[0].replace("\\n", "\n").replace("\\t", "\t"), a[1:]
        if re.search(r"%[^s%]", fmt):
            return None
        n = fmt.count("%s")
        if not n:
            return fmt.replace("%%", "%")
        parts, out, vals = fmt.split("%s"), "", vals or [""]
        while vals:
            chunk, vals = vals[:n], vals[n:]
            out += parts[0] + "".join((chunk[i] if i < len(chunk) else "") + p for i, p in enumerate(parts[1:]))
        return out.replace("%%", "%")
    if a and (c in ("which", "whence") or (c == "command" and ("-v" in a or "-V" in a)) or
              (c == "type" and ("-p" in a or "-P" in a))):
        return a[-1]
    return None

def resolve(text):
    """TEXT with its plain command substitutions replaced by what they print."""
    def sub(m):
        out = plain_out(m.group(1) if m.group(1) is not None else m.group(2))
        return m.group(0) if out is None else out.strip()
    return SUBST.sub(sub, text)

def echoed(text):
    """A command line with plain command substitutions ($(echo ...), `printf ...`,
    $(which ...)) replaced by what they print, so bash -c "$(echo 'git push')" reads
    as git push."""
    return resolve(text)

def dynamic(word):
    """WORD is only known when the command runs: a command substitution or a variable
    the guard does not know."""
    return "$(" in word or "`" in word or re.search(r"\$[{A-Za-z_0-9@*#?!-]", word) is not None

def via(prefix, r):
    return prefix + ", which " + (r[3:] if r.startswith("it ") else r)

SHELLS = ("bash", "sh", "zsh", "dash", "ksh", "fish", "csh", "tcsh")
KEYWORDS = ("then", "do", "else", "elif", "if", "while", "until", "!", "{", "}", "time", "builtin",
            "nohup", "noglob", "unbuffer", "chronic", "coproc")
NAME_BAD = re.compile(r"deploy|publish", re.I)
SCRIPT_BAD = re.compile(r"deploy|publish|release|upload|ship|(^|[^a-z])push($|[^a-z])", re.I)
DNS_VERBS = ("add", "create", "delete", "del", "remove", "rm", "update", "set", "replace", "put",
             "upsert", "patch", "edit", "change", "apply", "push", "sync", "import", "purge")
WRITE_VERBS = set(("deploy", "publish", "create", "delete", "destroy", "update", "put", "set", "unset",
                   "add", "remove", "rm", "apply", "push", "upload", "release", "rollback", "promote",
                   "import", "purge", "terminate", "rename", "move", "attach", "detach", "reset",
                   "restore", "revoke", "grant", "transfer", "replace", "patch", "undeploy", "redeploy",
                   "teardown", "login", "logout", "invoke", "scale", "restart", "distribute"))
WRITE_PREFIXES = ("create-", "delete-", "put-", "update-", "change-", "modify-", "set-", "add-",
                  "remove-", "attach-", "detach-", "associate-", "disassociate-", "register-",
                  "deregister-", "start-", "stop-", "terminate-", "reboot-", "restore-", "revoke-",
                  "authorize-", "import-", "enable-", "disable-", "reset-", "rotate-", "upload-",
                  "send-", "publish-", "deploy-", "invoke-", "run-", "execute-", "cancel-",
                  "replace-", "apply-", "copy-", "purge-", "promote-", "rollback-", "power-")

def write_word(w, extra=()):
    w = w.lower()
    if w in WRITE_VERBS or w in extra or w.startswith(WRITE_PREFIXES):
        return True
    if ":" in w:
        return any(p in WRITE_VERBS or p in extra for p in w.split(":")[1:])
    return False

# Cloud and hosting tools: refused when any word is a change (the extra words per tool).
CLOUD = {
    "heroku": ("run", "psql", "on", "off", "stop", "kill"),
    "railway": ("up", "down", "connect", "domain", "init"),
    "render": ("ssh", "psql"),
    "fly": ("launch", "ssh", "console", "sftp", "start", "stop", "allocate-v4", "allocate-v6", "kill",
            "extend", "fork", "failover", "connect", "suspend", "resume", "token", "upgrade"),
    "gcloud": ("start", "stop", "ssh", "scp", "execute", "submit"),
    "az": ("start", "stop", "ssh", "swap", "assign", "upgrade"),
    "doctl": ("shutdown", "reboot", "resize", "rebuild", "snapshot", "ssh"),
    "flarectl": (),
    "kubectl": ("edit", "label", "annotate", "expose", "run", "exec", "cp", "drain", "cordon",
                "uncordon", "taint", "autoscale", "rollout"),
    "helm": ("install", "upgrade", "uninstall"),
    "terraform": ("taint", "untaint", "force-unlock", "refresh"),
    "pulumi": ("up", "refresh", "cancel", "watch"),
    "cdk": ("bootstrap", "watch", "gc", "migrate"),
    "sam": ("sync", "remote"),
    "serverless": (), "sls": (),
    "eb": ("terminate", "setenv", "swap", "abort", "upgrade", "ssh", "clone"),
    "amplify": ("env",),
    "cli53": ("rrcreate", "rrdelete", "rrpurge"),
    "dnscontrol": (),
    "lexicon": (),
    "turso": ("shell", "replicate", "invite"),
    "pscale": ("deploy-request", "shell", "connect", "demote"),
    "eas": ("submit",),
    "fastlane": ("deliver", "pilot", "supply", "upload_to_app_store", "upload_to_testflight",
                 "upload_to_play_store", "beta"),
}
CLOUD["flyctl"] = CLOUD["fly"]
CLOUD["oc"] = CLOUD["kubectl"]
CLOUD["tofu"] = CLOUD["terraform"]
ALWAYS = ("np", "release-it", "semantic-release", "gh-pages", "surge-deploy", "vercel-deploy")

PKG_BIN = {"netlify-cli": "netlify", "firebase-tools": "firebase", "@railway/cli": "railway",
           "@vercel/cli": "vercel", "aws-cdk": "cdk", "@aws-amplify/cli": "amplify",
           "@changesets/cli": "changeset", "@cloudflare/wrangler": "wrangler", "eas-cli": "eas",
           "expo-cli": "expo", "@supabase/cli": "supabase"}

def pkg_bin(spec):
    s = spec
    if s.startswith("@"):
        at = s.find("@", 1)
        if at > 0:
            s = s[:at]
    else:
        s = s.split("@", 1)[0]
    return PKG_BIN.get(s, s)

def local_host(h):
    h = (h or "").strip().lower()
    if h.startswith("[") and "]" in h:
        h = h[1:h.index("]")]
    if "$" in h or "`" in h:
        return False
    return (h in ("", "localhost", "::1", "0.0.0.0", "host.docker.internal", "(local)", ".")
            or h.startswith("127.") or h.startswith("/") or h.endswith(".localhost") or h.endswith(".test"))

def url_hosts(u):
    m = re.match(r"^[A-Za-z][A-Za-z0-9+.-]*://([^/?#]*)", u)
    if not m:
        return None
    net = m.group(1)
    if "@" in net:
        net = net.rsplit("@", 1)[1]
    hosts = []
    for part in net.split(","):
        if part.startswith("["):
            hosts.append(part[1:part.find("]")] if "]" in part else part)
        else:
            hosts.append(part.split(":")[0])
    return hosts

def bare_host(x):
    """The host of a URL, also one written without http:// (example.com/x, :3000/x)."""
    h = url_hosts(x)
    if h is not None:
        return h[0] if h else ""
    if x.startswith(":"):
        return "localhost"
    m = re.match(r"^([A-Za-z0-9.-]+|\[[0-9a-fA-F:]+\])(:\d+)?(/|$)", x)
    if m and ("." in m.group(1) or m.group(1).lower() == "localhost" or m.group(1).startswith("[")):
        return m.group(1)
    return None

def db_rule(lname, args, env):
    hosts = []
    if lname in ("psql", "pgcli", "pg_restore", "usql"):
        hosts += opt_values(args, ["-h", "--host"])
        valued = ("-h", "--host", "-p", "--port", "-U", "--username", "-c", "--command", "-f", "--file",
                  "-o", "--output", "-v", "--set", "--variable", "-P", "--pset", "-F", "-R", "-T", "-L",
                  "--log-file", "-d", "--dbname")
        for v in opt_values(args, ["-d", "--dbname"]) + pos(args, valued):
            uh = url_hosts(v)
            if uh is not None:
                hosts += uh
            elif re.search(r"(^|\s)host=", v):
                hosts.append(re.search(r"(^|\s)host=(\S*)", v).group(2))
            elif re.search(r"(^|\s)service=", v) or "$" in v:
                hosts.append(v)
        if env.get("PGHOST"):
            hosts.append(env["PGHOST"])
    elif lname in ("mysql", "mariadb", "mysqlsh", "mycli"):
        hosts += opt_values(args, ["-h", "--host"])
        for v in pos(args, ("-h", "--host", "-u", "--user", "-P", "--port", "-e", "--execute", "-D", "--database")):
            uh = url_hosts(v)
            if uh is not None:
                hosts += uh
            elif lname == "mysqlsh" and "@" in v:
                hosts.append(v.split("@", 1)[1].split(":")[0])
    elif lname in ("mongosh", "mongo"):
        hosts += opt_values(args, ["--host"])
        for v in pos(args, ("--host", "--port", "-u", "--username", "-p", "--password", "--eval", "--file", "-f")):
            if v.endswith(".js"):
                continue
            uh = url_hosts(v)
            if uh is not None:
                hosts += uh if not v.lower().startswith("mongodb+srv") else ["(an Atlas cluster) " + ",".join(uh)]
            elif "/" in v or ":" in v:
                hosts.append(re.split(r"[/:]", v)[0])
    elif lname == "redis-cli":
        hosts += opt_values(args, ["-h"])
        for u in opt_values(args, ["-u"]):
            hosts += url_hosts(u) or [u]
    elif lname == "sqlcmd":
        for v in opt_values(args, ["-S"]):
            hosts.append(re.sub(r"^(tcp|np|lpc):", "", v).split(",")[0].split("\\")[0])
    elif lname in ("clickhouse-client", "clickhouse"):
        hosts += opt_values(args, ["--host", "-h"])
    elif lname == "cqlsh":
        hosts += pos(args, ("-u", "-p", "-k", "-f", "-e", "--keyspace", "--file", "--execute"))[:1]
    else:
        return None
    for h in hosts:
        if not local_host(h):
            return "it connects to a database that is not on this Mac (%s, %s)" % (lname, h)
    return None

CURL_VALUED = ("-H", "--header", "-o", "--output", "-u", "--user", "-A", "--user-agent", "-e", "--referer",
               "-b", "--cookie", "-c", "--cookie-jar", "-m", "--max-time", "--connect-timeout", "-w",
               "--write-out", "-x", "--proxy", "-K", "--config", "--cacert", "--cert", "--key", "-E",
               "-r", "--range", "-C", "--continue-at", "--retry", "--retry-delay", "--retry-max-time",
               "-y", "-Y", "-z", "--resolve", "--connect-to", "--interface", "--limit-rate",
               "--max-filesize", "--oauth2-bearer", "-U", "--proxy-user", "-Q", "--quote", "--variable",
               "--output-dir", "--create-file-mode")
CURL_DATA = ("-d", "--data", "--data-ascii", "--data-binary", "--data-raw", "--data-urlencode", "--json",
             "-F", "--form", "--form-string", "-T", "--upload-file")

def http_rule(lname, args, ctx, st):
    write, urls, method = False, [], None
    if lname == "curl":
        get, k = False, 0
        for out in opt_values(args, ["-o", "--output"]):
            label = ctx.protected(absolute(out, st.cwd))
            if label:
                return "it saves a download into %s (%s)" % (label, out)
        while k < len(args):
            x = args[k]
            nxt = args[k + 1] if k + 1 < len(args) else ""
            if x in ("-X", "--request"):
                method = nxt
                k += 2
                continue
            if x.startswith("-X") and len(x) > 2:
                method = x[2:]
            elif x.startswith("--request="):
                method = x.split("=", 1)[1]
            elif x in ("-G", "--get"):
                get = True
            elif x in CURL_DATA:
                write = True
                k += 2
                continue
            elif re.match(r"^--(data|data-ascii|data-binary|data-raw|data-urlencode|json|form|form-string|upload-file)=", x) \
                    or re.match(r"^-[dFT].", x):
                write = True
            elif x == "--url":
                urls.append(nxt)
                k += 2
                continue
            elif x.startswith("--url="):
                urls.append(x[6:])
            elif x in CURL_VALUED:
                k += 2
                continue
            elif not x.startswith("-"):
                urls.append(x)
            k += 1
        if get:
            write = False
    elif lname == "wget":
        for out in opt_values(args, ["-O", "--output-document", "-P", "--directory-prefix"]):
            label = ctx.protected(absolute(out, st.cwd))
            if label:
                return "it saves a download into %s (%s)" % (label, out)
        for x in args:
            if re.match(r"^--(post-data|post-file|body-data|body-file)(=|$)", x):
                write = True
        method = (opt_values(args, ["--method"]) or [None])[0]
        urls = pos(args, ("-O", "--output-document", "-o", "--output-file", "-P", "--directory-prefix",
                          "-U", "--user-agent", "--header", "-e", "--execute", "--post-data", "--post-file",
                          "--body-data", "--body-file", "--method", "-t", "--tries", "-T", "--timeout"))
    elif lname in ("http", "https", "xh", "xhs"):
        p = pos(args, ("-a", "--auth", "-o", "--output", "--session", "--session-read-only", "-A",
                       "--auth-type", "--verify", "--cert", "--cert-key", "--proxy"))
        if p and re.match(r"^[A-Z]+$", p[0]):
            method = p[0]
            p = p[1:]
        if p:
            urls.append(p[0])
            items = p[1:]
            if any(("=" in x and "==" not in x) or ":=" in x or "@" in x for x in items) \
                    or "--form" in args or "-f" in args or "--raw" in args:
                write = write or method is None
    else:
        return None
    if method and method.upper() not in ("GET", "HEAD", "OPTIONS"):
        write = True
    if not write:
        return None
    for u in urls:
        h = bare_host(u)
        if h is not None and not local_host(h):
            return "it sends data to %s over the internet (%s %s)" % (h, lname, (method or "with data").upper() if method else "with data")
    return None

def git_alias(repo, name):
    try:
        r = subprocess.run(["git", "config", "--get", "alias." + name],
                           cwd=repo if os.path.isdir(repo) else None,
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                           universal_newlines=True, timeout=3)
        return r.stdout.strip() if r.returncode == 0 else ""
    except Exception:
        return ""

GIT_VALUED = ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env", "--super-prefix",
              "--exec-path", "--list-cmds", "--attr-source")
GIT_KNOWN = set(("add", "am", "apply", "archive", "bisect", "blame", "branch", "bundle", "cat-file",
                 "check-ignore", "checkout", "cherry", "cherry-pick", "clean", "clone", "commit", "config",
                 "describe", "diff", "fetch", "format-patch", "fsck", "gc", "grep", "init", "log",
                 "ls-files", "ls-remote", "ls-tree", "merge", "merge-base", "mv", "notes", "pull", "push",
                 "range-diff", "rebase", "reflog", "remote", "reset", "restore", "rev-list", "rev-parse",
                 "revert", "rm", "shortlog", "show", "show-ref", "sparse-checkout", "stash", "status",
                 "submodule", "switch", "symbolic-ref", "tag", "update-index", "update-ref", "worktree",
                 "whatchanged", "var", "version", "help", "lfs", "subtree", "maintenance", "for-each-ref",
                 "hash-object", "count-objects", "name-rev", "diff-tree", "diff-files", "diff-index",
                 "mktree", "read-tree", "write-tree", "commit-tree", "verify-commit", "verify-tag",
                 "credential", "send-email", "svn", "request-pull", "annex", "blame", "difftool",
                 "mergetool", "citool", "gui", "instaweb", "daemon", "http-push", "send-pack"))
GIT_RISKY_KEYS = ("alias.", "core.hookspath", "core.sshcommand", "core.fsmonitor", "core.gitproxy",
                  "remote.", "url.", "credential.", "include.", "includeif.", "filter.", "gpg.program",
                  "sequence.editor", "core.editor", "core.pager", "diff.external")

def git_rule(args, ctx, st, depth):
    k, repo, cfg = 0, st.cwd, []
    while k < len(args):
        x = args[k]
        if x in GIT_VALUED and k + 1 < len(args):
            if x == "-C":
                repo = absolute(args[k + 1], repo)
            elif x in ("-c", "--config-env"):
                cfg.append(args[k + 1])
            k += 2
            continue
        if x.startswith("--config-env="):
            cfg.append(x.split("=", 1)[1])
        if x.startswith("-"):
            k += 1
            continue
        break
    for c in cfg:
        if c.lower().startswith(GIT_RISKY_KEYS):
            return "it gives git a one-off setting that can run other commands (git -c %s)" % c.split("=")[0]
    if k >= len(args):
        return None
    sub, rest = args[k], args[k + 1:]
    if "$(" in sub or "`" in sub:
        r = resolve(sub)                 # git $(echo push) is git push
        if r != sub and "$(" not in r and "`" not in r:
            ws = r.split() + rest
            if not ws:
                return None
            sub, rest = ws[0], ws[1:]
    if dynamic(sub):
        return "it runs git with a command that is only known when it runs (git %s)" % sub
    if rest[:1] == ["--help"] or rest == ["-h"]:
        return None                      # git push --help only shows the manual
    p = pos(rest)
    if sub in ("push", "send-email", "request-pull", "http-push", "send-pack"):
        return "it sends commits or mail out of this Mac (git %s)" % sub
    if sub in ("subtree", "lfs", "annex") and ("push" in p or "sync" in p):
        return "it sends commits out of this Mac (git %s %s)" % (sub, "push" if "push" in p else "sync")
    if sub == "svn" and "dcommit" in p:
        return "it sends commits out of this Mac (git svn dcommit)"
    if sub == "credential":
        return "it reads saved passwords (git credential)"
    if sub == "remote" and p[:1] and p[0] in ("add", "set-url", "rename", "remove", "rm"):
        return "it changes where git sends commits (git remote %s)" % p[0]
    if sub == "config":
        glob = any(x in ("--global", "--system") for x in rest)
        writing = any(x in ("--add", "--replace-all", "--unset", "--unset-all", "--rename-section",
                            "--remove-section", "--edit", "-e") for x in rest) \
            or (p[:1] and p[0] in ("set", "unset", "rename-section", "remove-section", "edit")) \
            or len(p) >= 2
        key = (p[1] if p[:1] and p[0] in ("set", "unset") and len(p) > 1 else (p[0] if p else "")).lower()
        if writing and (glob or key.startswith(GIT_RISKY_KEYS)):
            return "it changes git settings that reach beyond this task (git config %s)" % (key or "--global")
        return None
    if sub in ("rm", "mv", "restore", "checkout", "clean"):
        for x in p:
            label = ctx.protected(absolute(x, repo), whole=(sub in ("rm", "mv", "clean")))
            if label:
                return "it changes %s (git %s %s)" % (label, sub, x)
        return None
    if sub not in GIT_KNOWN and not sub.startswith("-"):
        alias = git_alias(repo, sub)
        if alias.startswith("!"):
            r = check_script(alias[1:], ctx, st.copy(), depth + 1)
            return via("it runs the git alias %s" % sub, r) if r else None
        if alias:
            return git_rule(alias.split() + rest, ctx, st, depth + 1)
    return None

GH_WRITES = {
    "repo": ("create", "delete", "edit", "rename", "archive", "unarchive", "fork", "sync"),
    "release": ("create", "delete", "edit", "upload", "delete-asset"),
    "pr": ("merge", "create", "close", "edit", "comment", "review", "ready", "reopen", "lock", "unlock",
           "revert", "update-branch"),
    "issue": ("create", "close", "edit", "comment", "delete", "reopen", "transfer", "pin", "unpin", "lock",
              "unlock", "develop"),
    "workflow": ("run", "enable", "disable"),
    "run": ("rerun", "cancel", "delete"),
    "gist": ("create", "edit", "delete", "rename"),
    "ssh-key": ("add", "delete"),
    "gpg-key": ("add", "delete"),
    "label": ("create", "edit", "delete", "clone"),
    "cache": ("delete",),
    "extension": ("install", "upgrade", "remove", "create"),
    "ext": ("install", "upgrade", "remove", "create"),
    "alias": ("set", "delete", "import"),
}
GH_READ_ONLY = {"secret": ("list",), "variable": ("list", "get"), "auth": ("status",),
                "project": ("list", "view", "field-list", "item-list"),
                "codespace": ("list", "view", "logs"), "cs": ("list", "view", "logs")}

def gh_rule(args):
    p = [x for x in args if not x.startswith("-")]
    if not p:
        return None
    group = p[0]
    action = p[1] if len(p) > 1 else ""
    if group == "api":
        return gh_api_rule(args[args.index("api") + 1:] if "api" in args else [])
    if group == "repo" and action in ("deploy-key", "autolink") and len(p) > 2 and p[2] in ("add", "delete", "create"):
        return "it changes a GitHub repository (gh repo %s %s)" % (action, p[2])
    if group in GH_WRITES and action in GH_WRITES[group]:
        return "it changes something on GitHub (gh %s %s)" % (group, action)
    if group in GH_READ_ONLY and action not in GH_READ_ONLY[group]:
        if group == "auth" and action == "token":
            return "it prints a GitHub sign-in token (gh auth token)"
        return "it changes something on GitHub, or your GitHub sign-in (gh %s %s)" % (group, action or "")
    return None

def gh_api_rule(args):
    method, fields, endpoint, k = None, [], None, 0
    while k < len(args):
        x = args[k]
        nxt = args[k + 1] if k + 1 < len(args) else ""
        if x in ("-X", "--method"):
            method = nxt
            k += 2
            continue
        if x.startswith("--method="):
            method = x.split("=", 1)[1]
        elif x.startswith("-X") and len(x) > 2:
            method = x[2:]
        elif x in ("-f", "-F", "--field", "--raw-field", "--input"):
            fields.append(nxt)
            k += 2
            continue
        elif re.match(r"^(-[fF].|--(field|raw-field|input)=)", x):
            fields.append(x.split("=", 1)[-1] if x.startswith("--") else x[2:])
        elif x in ("-H", "--header", "-q", "--jq", "-t", "--template", "--hostname", "-p", "--preview",
                   "--cache"):
            k += 2
            continue
        elif not x.startswith("-") and endpoint is None:
            endpoint = x
        k += 1
    if method is None:
        method = "POST" if fields else "GET"
    if method.upper() in ("GET", "HEAD"):
        return None
    if endpoint == "graphql" and not any("mutation" in f.lower() for f in fields):
        return None
    return "it changes something on GitHub (gh api %s)" % method.upper()

def vercel_rule(args):
    valued = ("-t", "--token", "-S", "--scope", "--cwd", "-A", "--local-config", "-Q", "--global-config",
              "-e", "--env", "-b", "--build-env", "-m", "--meta", "--regions", "--team", "-T")
    p = low(pos(args, valued))
    if not p:
        if any(x in ("--version", "-v", "--help", "-h") for x in args):
            return None
        return "it deploys with vercel (vercel without a subcommand deploys)"
    ok = ("help", "whoami", "ls", "list", "inspect", "logs", "build", "dev", "pull", "telemetry", "switch",
          "open", "bisect", "--version")
    sub_ok = {"env": ("ls", "list", "pull"), "domains": ("ls", "list", "inspect"), "domain": ("ls", "list", "inspect"),
              "dns": ("ls", "list"), "certs": ("ls", "list"), "cert": ("ls", "list"), "alias": ("ls", "list"),
              "aliases": ("ls", "list"), "project": ("ls", "list", "inspect"), "projects": ("ls", "list", "inspect"),
              "teams": ("ls", "list"), "team": ("ls", "list"), "secrets": ("ls", "list"),
              "integration": ("list", "ls"), "target": ("ls", "list"), "blob": ("list", "ls")}
    if p[0] in ok:
        return None
    if p[0] in sub_ok and len(p) > 1 and p[1] in sub_ok[p[0]]:
        return None
    return "it changes something on Vercel (vercel %s)" % " ".join(p[:2])

def netlify_rule(args):
    p = low(pos(args, ("--site", "-s", "--auth", "--filter", "--context", "--dir", "-d", "--functions", "-f",
                       "--alias", "--message", "-m")))
    if not p:
        return None
    ok = ("help", "status", "build", "dev", "serve", "watch", "open", "open:site", "open:admin", "logs",
          "logs:function", "logs:deploy", "logs:functions", "env:list", "env:get", "sites:list",
          "functions:list", "functions:build", "functions:serve", "functions:invoke", "functions:create",
          "completion", "switch", "unlink", "link", "status:hooks", "recipes", "recipes:list")
    if p[0] in ok:
        return None
    return "it changes something on Netlify (netlify %s)" % p[0]

def wrangler_rule(args):
    w = low(pos(args, ("-c", "--config", "-e", "--env", "--name", "--command", "--file", "--binding",
                       "--namespace-id", "--preview", "--persist-to", "--compatibility-date", "--project-name",
                       "--branch", "--commit-hash", "--commit-message", "--account-id")))
    remote = "--remote" in args
    local = "--local" in args and not remote
    if not w:
        return None
    a0, a1, a2 = (w + ["", "", ""])[:3]
    msg = "it changes something on Cloudflare (wrangler %s)" % " ".join(w[:3])
    if a0 in ("deploy", "publish", "rollback", "delete", "login", "logout", "triggers"):
        return msg
    if a0 in ("secret", "secret:bulk", "secrets-store") and a1 != "list":
        return msg
    if a0 == "versions" and a1 in ("deploy", "upload", "secret"):
        return msg
    if a0 == "deployments" and a1 == "rollback":
        return msg
    if a0 == "pages":
        if a1 in ("deploy", "publish") or (a1 == "project" and a2 in ("create", "delete", "upload")) \
                or (a1 == "secret" and a2 != "list") or (a1 == "deployment" and a2 in ("create", "delete")):
            return msg
        return None
    if a0 == "d1":
        if a1 in ("create", "delete") or (a1 == "time-travel" and a2 == "restore"):
            return msg
        if remote and (a1 in ("execute", "import") or (a1 == "migrations" and a2 == "apply")):
            return msg
        return None
    if a0 in ("kv", "kv:namespace", "kv:key", "kv:bulk", "r2"):
        changes = any(write_word(x) for x in w[1:])
        if changes and (a0 == "kv:namespace" or a1 in ("namespace", "bucket")):
            return msg
        if changes and not local:
            return msg + "; add --local if you meant the local copy"
        return None
    if any(write_word(x) for x in w[1:]):
        return msg
    return None

FB_WRITE = ("deploy", "delete", "set", "update", "remove", "push", "import", "disable", "install",
            "uninstall", "create", "rollback", "clone", "unset", "destroy", "distribute", "upload", "add")

def firebase_rule(args):
    for x in low(pos(args, ("--project", "-P", "--only", "--except", "--token", "--account", "--config",
                            "-m", "--message", "--site", "--expires"))):
        parts = x.split(":")
        if parts[0] in ("emulators", "experiments", "serve", "init", "use", "setup", "target", "help", "open"):
            continue
        if parts[0] in ("login", "logout") or "deploy" in parts or any(q in FB_WRITE for q in parts[1:]):
            return "it changes something on Firebase (firebase %s)" % x
    return None

def supabase_rule(args):
    w = low(pos(args, ("--project-ref", "--db-url", "--workdir", "-p", "--password", "--schema", "-s",
                       "--file", "-f", "--output", "-o", "--profile")))
    linked = "--linked" in args or any(x.startswith("--db-url") for x in args)
    if not w:
        return None
    msg = "it changes the Supabase project or its database (supabase %s)" % " ".join(w[:3])
    if w[0] in ("login", "logout", "bootstrap") or "push" in w or "deploy" in w:
        return msg
    if w[0] in ("db", "migration", "migrations") and ("repair" in w or (linked and any(x in ("reset", "up", "squash") for x in w))):
        return msg
    if w[0] in ("secrets", "projects", "orgs", "branches", "domains", "vanity-subdomains", "ssl-enforcement",
                "network-restrictions", "network-bans", "postgres-config", "sso", "encryption", "snippets",
                "storage", "functions", "config", "backups") \
            and any(write_word(x, ("activate", "reverify", "cp", "mv")) for x in w[1:]):
        return msg
    return None

def aws_rule(args):
    w = low(pos(args, ("--profile", "--region", "--output", "--query", "--endpoint-url", "--cli-input-json",
                       "--cli-input-yaml", "--color", "--ca-bundle", "--cli-read-timeout", "--cli-connect-timeout")))
    if len(w) < 2 or w[0] == "configure":
        return None
    msg = "it changes something on AWS (aws %s %s)" % (w[0], w[1])
    if w[0] == "s3":
        if w[1] in ("rm", "mb", "rb", "website"):
            return msg
        rest = w[2:4]
        if w[1] == "mv" and any(x.startswith("s3://") for x in rest):
            return msg
        if w[1] in ("cp", "sync") and len(rest) == 2 and rest[1].startswith("s3://"):
            return msg
        return None
    if write_word(w[1]):
        return msg
    return None

def gsutil_rule(args):
    w = low(pos(args, ("-h", "-p", "-o", "-u", "-i")))
    if not w:
        return None
    msg = "it changes files in Google Cloud Storage (gsutil %s)" % w[0]
    if w[0] in ("rm", "mb", "rb", "setmeta", "rewrite", "compose"):
        return msg
    if w[0] in ("cp", "mv", "rsync") and w[-1].startswith("gs://"):
        return msg
    if w[0] == "mv" and any(x.startswith("gs://") for x in w[1:]):
        return msg
    if len(w) > 1 and w[1] in ("set", "ch", "on", "off", "clear", "lock", "event-based", "temp", "create", "delete"):
        return msg
    return None

def docker_rule(lname, args, env):
    for h in opt_values(args, ["-H", "--host"]) + ([env["DOCKER_HOST"]] if env.get("DOCKER_HOST") else []):
        hh = url_hosts(h)
        if not (h.startswith("unix://") or (hh is not None and all(local_host(x) for x in hh))):
            return "it controls Docker on another computer (%s -H %s)" % (lname, h)
    w = low(pos(args, ("-H", "--host", "--context", "-c", "--config", "-l", "--log-level", "-t", "--tag", "-f",
                       "--file", "--build-arg", "--platform", "--target", "-o", "--output", "-p",
                       "--project-name", "--profile", "--env-file", "-e", "--env", "-v", "--volume",
                       "--name", "-w", "--workdir", "--network", "-u", "--user", "--entrypoint")))
    if not w:
        return None
    if w[0] in ("push", "login", "logout") or (w[0] in ("image", "manifest", "compose") and len(w) > 1 and w[1] == "push") \
            or (w[0] in ("build", "buildx") and ("--push" in args or any("push=true" in x for x in args))):
        return "it publishes a container image or changes a registry sign-in (%s %s)" % (lname, " ".join(w[:2]))
    return None

def generic_cloud(lname, args):
    words = low(pos(args))
    if lname in ("sam", "serverless", "sls") and "local" in words:
        return None
    for x in words:
        if write_word(x, CLOUD[lname]):
            return "it changes something on a server or cloud service (%s %s)" % (lname, x)
    if lname == "gcloud" and "storage" in words:
        if "rm" in words or "mv" in words or (("cp" in words or "rsync" in words) and words[-1].startswith("gs://")):
            return "it changes files in Google Cloud Storage (gcloud storage)"
    if lname == "railway" and "variables" in words and any(x.startswith("--set") for x in args):
        return "it changes settings on Railway (railway variables --set)"
    return None

def read_small(p, limit=262144):
    try:
        with open(p, "rb") as f:
            return f.read(limit).decode("utf-8", "replace")
    except Exception:
        return ""

def is_shell_file(p):
    if p.endswith((".sh", ".bash", ".zsh", ".command")):
        return os.path.isfile(p)
    try:
        with open(p, "rb") as f:
            first = f.readline(200)
        return first.startswith(b"#!") and re.search(rb"\b(ba|z|da|k)?sh\b", first) is not None
    except Exception:
        return False

def script_file(path, args, ctx, st, depth, shell=False):
    base = os.path.basename(path)
    lbase = base.lower()
    if lbase == "service.sh":
        p = pos(args)
        if p[:1] and p[0] != "status":
            return "it changes the bridge runner's background service (service.sh %s)" % p[0]
        return None
    if lbase.endswith(".command") and "runner" in lbase:
        return "it starts a bridge runner by hand (%s)" % base
    if NAME_BAD.search(lbase):
        return "it runs %s, which by its name deploys or publishes" % base
    if "dns" in lbase:
        verbs = [a for a in pos(args) if a.lower() in DNS_VERBS]
        if verbs:
            return "it changes DNS records (%s %s)" % (base, verbs[0])
    full = absolute(path, st.cwd)
    if depth < MAX_DEPTH and (shell or is_shell_file(full)):
        text = read_small(full)
        if text:
            r = check_script(text, ctx, st.copy(), depth + 1)
            if r:
                return via("it runs %s" % base, r)
    return None

def run_script(name, folder, ctx, st, depth, how):
    if SCRIPT_BAD.search(name):
        return "it runs the package script \"%s\" (%s), which by its name deploys, publishes or pushes" % (name, how)
    try:
        with open(os.path.join(folder, "package.json"), encoding="utf-8") as f:
            scripts = json.load(f).get("scripts") or {}
    except Exception:
        scripts = {}
    if not isinstance(scripts, dict):
        return None
    for nm in ("pre" + name, name, "post" + name):
        body = scripts.get(nm)
        if isinstance(body, str) and depth < MAX_DEPTH:
            st2 = st.copy()
            st2.cwd = folder
            r = check_script(body, ctx, st2, depth + 1)
            if r:
                return via("it runs the package script \"%s\" (%s)" % (nm, how), r)
    return None

def split_pm(args, cwd):
    """Options before a package manager's subcommand (and the folder they name)."""
    folder, k = cwd, 0
    while k < len(args) and args[k].startswith("-"):
        x = args[k]
        if x in ("--prefix", "-C", "--dir", "--cwd") and k + 1 < len(args):
            folder = absolute(args[k + 1], cwd)
            k += 2
            continue
        m = re.match(r"^--(prefix|dir|cwd)=(.*)$", x)
        if m:
            folder = absolute(m.group(2), cwd)
        elif x in ("-w", "--workspace", "--filter", "-F", "--registry", "--cache", "--userconfig", "--loglevel") \
                and k + 1 < len(args):
            k += 2
            continue
        k += 1
    if k >= len(args):
        return None, [], folder
    return args[k], args[k + 1:], folder

def unwrap_runner(args, valued, cflags, env, bodies, ctx, st, depth):
    """npx-like runners: options, then a package or command and its arguments."""
    k = 0
    while k < len(args):
        x = args[k]
        if x in cflags and k + 1 < len(args):
            return check_script(args[k + 1], ctx, st.copy(), depth + 1)
        if x == "--":
            k += 1
            break
        if x in valued and k + 1 < len(args):
            k += 2
            continue
        if x.startswith("-"):
            k += 1
            continue
        break
    inner = args[k:]
    if not inner:
        return None
    return check_words([pkg_bin(inner[0])] + inner[1:], dict(env), bodies, ctx, st, depth + 1)

NPX_VALUED = ("-p", "--package", "--registry", "--cache", "-w", "--workspace", "--prefix")
PNPM_BUILTIN = set(("add", "install", "i", "update", "up", "upgrade", "remove", "rm", "uninstall", "un",
                    "link", "ln", "unlink", "import", "rebuild", "rb", "prune", "fetch", "install-test", "it",
                    "patch", "patch-commit", "patch-remove", "audit", "list", "ls", "outdated", "why",
                    "licenses", "run", "run-script", "test", "t", "start", "exec", "dlx", "create", "init",
                    "pack", "recursive", "server", "store", "root", "bin", "setup", "env", "config", "c",
                    "get", "set", "cat-file", "cat-index", "find-hash", "doctor", "self-update",
                    "approve-builds", "ignored-builds", "dedupe", "completion", "help", "version", "stop",
                    "restart"))
YARN_BUILTIN = set(("add", "install", "remove", "upgrade", "up", "info", "init", "list", "why", "outdated",
                    "cache", "config", "run", "exec", "dlx", "node", "workspace", "workspaces", "version",
                    "pack", "link", "unlink", "audit", "npm", "plugin", "set", "constraints", "dedupe",
                    "explain", "patch", "patch-commit", "rebuild", "search", "stage", "unplug", "bin",
                    "create", "global", "help", "import", "licenses", "check", "autoclean",
                    "generate-lock-entry", "upgrade-interactive", "test", "start", "policies"))
BUN_BUILTIN = set(("run", "x", "install", "i", "add", "a", "remove", "rm", "update", "outdated", "link",
                   "unlink", "pm", "build", "init", "create", "c", "upgrade", "test", "patch", "audit",
                   "info", "exec", "repl", "completions", "help", "why"))

def looks_like_file(x):
    return "/" in x or x.endswith((".js", ".mjs", ".cjs", ".ts", ".tsx", ".jsx", ".mts", ".cts", ".sh", ".py"))

def pm_rule(lname, args, env, bodies, ctx, st, depth):
    sub, rest, folder = split_pm(args, st.cwd)
    if sub is None:
        return None
    sl = sub.lower()
    p = pos(rest)
    if lname == "npm":
        if sl in ("publish", "unpublish", "deprecate", "adduser", "add-user", "login", "logout", "hook", "org",
                  "star", "unstar", "team"):
            return "it changes what is published on npm, or the npm sign-in (npm %s)" % sl
        if sl in ("dist-tag", "dist-tags", "owner", "access", "token") and p[:1] not in (["ls"], ["list"], ["get"]):
            return "it changes what is published on npm, or the npm sign-in (npm %s)" % sl
        if sl in ("exec", "x"):
            return unwrap_runner(rest, NPX_VALUED, ("-c", "--call"), env, bodies, ctx, st, depth)
        if sl in ("run", "run-script", "rum", "urn"):
            return run_script(p[0], folder, ctx, st, depth, "npm run " + p[0]) if p else None
        if sl in ("start", "test", "t", "tst", "stop", "restart"):
            name = "test" if sl in ("t", "tst") else sl
            return run_script(name, folder, ctx, st, depth, "npm " + sl)
        return None
    if lname == "pnpm":
        if sl in ("publish", "login", "logout", "adduser", "owner", "dist-tag", "team", "access", "deprecate",
                  "unpublish", "deploy"):
            return "it publishes or deploys with pnpm (pnpm %s)" % sl
        if sl in ("exec", "dlx"):
            return unwrap_runner(rest, ("--filter", "-F", "-C", "--dir", "--package"), ("-c", "--shell-mode"),
                                 env, bodies, ctx, st, depth)
        if sl in ("run", "run-script"):
            return run_script(p[0], folder, ctx, st, depth, "pnpm run " + p[0]) if p else None
        if sl in ("start", "test", "t", "stop", "restart"):
            return run_script("test" if sl == "t" else sl, folder, ctx, st, depth, "pnpm " + sl)
        if sl not in PNPM_BUILTIN:
            return run_script(sub, folder, ctx, st, depth, "pnpm " + sub) or \
                check_words([sub] + rest, dict(env), bodies, ctx, st, depth + 1)
        return None
    if lname == "yarn":
        if sl in ("publish", "login", "logout", "owner", "team", "tag") or (sl == "npm" and p[:1] and p[0] in ("publish", "login", "logout", "tag")):
            return "it publishes with yarn, or changes the npm sign-in (yarn %s)" % " ".join([sl] + p[:1])
        if sl in ("dlx", "exec"):
            return unwrap_runner(rest, ("-p", "--package"), (), env, bodies, ctx, st, depth)
        if sl == "run":
            return run_script(p[0], folder, ctx, st, depth, "yarn run " + p[0]) if p else None
        if sl in ("start", "test"):
            return run_script(sl, folder, ctx, st, depth, "yarn " + sl)
        if sl in ("workspace", "workspaces"):
            for x in p[1:]:
                if SCRIPT_BAD.search(x):
                    return "it runs the package script \"%s\" (yarn %s), which by its name deploys, publishes or pushes" % (x, sl)
            return None
        if sl not in YARN_BUILTIN:
            return run_script(sub, folder, ctx, st, depth, "yarn " + sub) or \
                check_words([sub] + rest, dict(env), bodies, ctx, st, depth + 1)
        return None
    if lname == "bun":
        if sl == "publish":
            return "it publishes a package (bun publish)"
        if sl == "x":
            return unwrap_runner(rest, ("-p", "--package"), (), env, bodies, ctx, st, depth)
        if sl == "run":
            if not p:
                return None
            if looks_like_file(p[0]):
                return script_file(p[0], p[1:], ctx, st, depth)
            return run_script(p[0], folder, ctx, st, depth, "bun run " + p[0]) or \
                check_words(p, dict(env), bodies, ctx, st, depth + 1)
        if sl not in BUN_BUILTIN:
            if looks_like_file(sub):
                return script_file(sub, rest, ctx, st, depth)
            return run_script(sub, folder, ctx, st, depth, "bun " + sub) or \
                check_words([sub] + rest, dict(env), bodies, ctx, st, depth + 1)
        return None
    return None

TASK_RUNNERS = ("make", "gmake", "just", "task", "mage", "rake", "invoke", "inv", "fab", "cake", "grunt",
                "gulp", "turbo", "nx")
SYSTEM_READS = {
    "pmset": lambda a: a[:1] == ["-g"],
    "scutil": lambda a: bool(a) and a[0] in ("--get", "--dns", "--proxy", "-r", "--nwi"),
    "networksetup": lambda a: bool(a) and (a[0].startswith("-get") or a[0].startswith("-list") or a[0] == "-help"),
    "systemsetup": lambda a: bool(a) and (a[0].startswith("-get") or a[0] in ("-help", "-printCommands")),
    "spctl": lambda a: bool(a) and a[0] in ("--assess", "-a", "--status", "--list"),
    "softwareupdate": lambda a: bool(a) and a[0] in ("-l", "--list", "--history", "--list-full-installers"),
    "dscl": lambda a: len(a) > 1 and a[1] in ("-read", "-list", "-search", "-readall"),
    "profiles": lambda a: bool(a) and a[0] in ("list", "show", "status", "-P", "-L"),
    "csrutil": lambda a: a[:1] == ["status"],
    "nvram": lambda a: a[:1] in (["-p"], ["-x"]) or (len(a) == 1 and "=" not in a[0]),
    "tccutil": lambda a: False, "sysadminctl": lambda a: False, "fdesetup": lambda a: a[:1] in (["status"], ["list"]),
    "kextload": lambda a: False, "kmutil": lambda a: a[:1] in (["showloaded"],),
}
SECURITY_READS = ("list-keychains", "show-keychain-info", "find-certificate", "find-identity", "verify-cert",
                  "dump-trust-settings", "help", "cms", "default-keychain", "login-keychain", "error")
WRITE_ALL = ("rm", "rmdir", "unlink", "touch", "truncate", "chmod", "chown", "chgrp", "chflags", "xattr", "tee",
             "shred", "mkdir", "ln", "setfile", "srm", "trash", "mv", "gmv", "grm")
WRITE_LAST = ("cp", "gcp", "install", "ginstall", "rsync", "ditto")
WHOLE = ("rm", "rmdir", "mv", "gmv", "grm", "srm", "trash", "unlink", "shred")
PY_NAME = re.compile(r"^(python|pypy)(\d+(\.\d+)?)?$")
DYN_RISKY = ("push", "send-email", "send-pack", "deploy", "publish", "release")

# Code run straight from the command line (python3 -c, node -e, ruby -e, perl -e,
# php -r, or a script on standard input): the strings and paths in it.
CODE_STR = re.compile(r"'([^'\n]*)'|\"([^\"\n]*)\"|`([^`\n]*)`")
CODE_PATH = re.compile(r"(?:~|\.{1,2})?/[\w.@~+%-]+(?:/[\w.@~+%-]*)*")
CODE_WRITES = re.compile(
    r"""['"]\s*\+?>|(?<!stdout\.)(?<!stderr\.)write|append|dump\s*\(|put_contents"""
    r"""|unlink|remove|rmtree|rmdir|\brm(sync)?\b|rename|os\.replace|\breplace\s*\([^,()]*\)|\bmove|\bcopy|\bcp(sync)?\b"""
    r"""|chmod|chown|chflags|truncate|mkdir|makedirs|symlink|\blink|touch|FileUtils"""
    r"""|\bsystem\b|subprocess|popen|spawn|\bexec|child_process|shell_exec|passthru""", re.I)
CODE_GONE = re.compile(r"unlink|remove|rmtree|rmdir|\brm(sync)?\b|rename|\bmove|\bmv\b", re.I)
CODE_RUNS = re.compile(r"\bsystem\b|subprocess|popen|spawn|\bexec|child_process|shell_exec|passthru|\bqx|%x|Open3|`", re.I)
# Python has no backtick strings or commands, so there a backtick (Markdown in a
# Result or log line) does not mean the code runs anything.
CODE_RUNS_PY = re.compile(r"\bsystem\b|subprocess|popen|spawn|\bexec|pexpect|\bpty\b", re.I)
CODE_COMMANDS = set(("git", "gh", "vercel", "vc", "netlify", "ntl", "wrangler", "firebase", "fly", "flyctl",
                     "heroku", "surge", "ssh", "scp", "sftp", "rsync", "curl", "wget", "psql", "mysql", "mongosh",
                     "redis-cli", "npm", "pnpm", "yarn", "npx", "bun", "bunx", "launchctl", "crontab", "security",
                     "defaults", "aws", "gcloud", "az", "terraform", "kubectl", "docker", "twine", "cargo", "gem",
                     "supabase", "bash", "sh", "zsh", "osascript", "claude", "sudo", "rm", "mv", "cp", "tee",
                     "chflags", "chmod", "ln", "mail", "sendmail"))

def is_python(how):
    return PY_NAME.match(os.path.basename((how.split() or [""])[0]).lower()) is not None

def check_code(code, how, ctx, st, depth):
    """CODE, run by an interpreter straight from the command line (HOW names it): the
    commands it runs are checked like any other, and it may not write to a protected
    place that it names."""
    if not code or depth > MAX_DEPTH:
        return None
    lits = [next(g for g in m.groups() if g is not None) for m in CODE_STR.finditer(code)]
    if (CODE_RUNS_PY if is_python(how) else CODE_RUNS).search(code):
        for i, s in enumerate(lits):
            r = None
            if " " in s.strip():
                r = check_script(s, ctx, st.copy(), depth + 1)       # os.system("git push")
            if not r and os.path.basename(s.strip()) in CODE_COMMANDS:
                r = check_words(lits[i:i + 12], {}, [], ctx, st.copy(), depth + 1)   # ["git", "push"]
            if r:
                return via("it runs %s code" % how, r)
    opens = re.search(r"open\s*\(", code) and any(re.match(r"^[rbtU]*[wax+][rbt+]*$", s) for s in lits)
    if not (opens or CODE_WRITES.search(code)):
        return None                      # open(..., "w") or another way to write
    whole = CODE_GONE.search(code) is not None
    home = re.search(r"home\(\)|homedir|expanduser|Dir\.home|\bHOME\b", code) is not None
    # The paths it names: each string, strings joined the way os.path.join does, and
    # path-like words outside strings.
    joined = ["/".join(lits[i:i + n]) for n in (2, 3, 4) for i in range(len(lits) - n + 1)]
    for c in lits + joined + CODE_PATH.findall(code):
        c = c.strip().lstrip("<>+|& ").strip()
        if not c or "://" in c or "\n" in c or c in ("~", "/", "~/"):
            continue
        if not ("/" in c or c.startswith(("~", ".")) or re.match(r"^[\w.@-]+\.(sh|py|json|txt|md|plist)$", c)):
            continue
        tries = [absolute(expand(c, st.vars), st.cwd)]
        if c.startswith("/") and not c.startswith(HOME + "/"):
            tries.insert(0, absolute(HOME + c, "/"))                 # os.environ["HOME"] + "/.claude/..."
        elif home and not c.startswith("~"):
            tries.append(absolute(c, HOME))                          # Path.home() / ".claude" / "CLAUDE.md"
        for t in tries:
            label = ctx.protected(t, whole=whole)
            if label:
                return "it changes %s (%s code that names %s)" % (label, how, c)
    return None

def check_words(words, env, bodies, ctx, st, depth):
    if depth > MAX_DEPTH:
        return None
    # Wrappers that run the command after them: env, command, nohup, xargs, timeout, ...
    while words:
        if "$(" in words[0] or "`" in words[0]:
            r = resolve(words[0])        # $(which git) push is git push
            if r != words[0] and "$(" not in r and "`" not in r:
                words = r.split() + words[1:]
                continue
        name = os.path.basename(words[0])
        a = words[1:]
        if ASSIGN.match(words[0]):
            k, v = words[0].split("=", 1)
            env[k] = v
            words = a
            continue
        if name in KEYWORDS:
            words = a[1:] if name == "time" and a[:1] == ["-p"] else a
            continue
        if name in ("sudo", "doas", "su", "pkexec", "login"):
            return "it uses %s (an unattended run cannot type a password and must not act as another user)" % name
        if name == "env":
            j = 0
            while j < len(a):
                x = a[j]
                if x in ("-u", "--unset", "-P") and j + 1 < len(a):
                    j += 2
                    continue
                if x in ("-C", "--chdir") and j + 1 < len(a):
                    st = st.copy()
                    st.cwd = absolute(a[j + 1], st.cwd)
                    j += 2
                    continue
                if x in ("-S", "--split-string") and j + 1 < len(a):
                    return check_script(" ".join(a[j + 1:]), ctx, st.copy(), depth + 1)
                if x.startswith("-") and x != "-":
                    j += 1
                    continue
                if ASSIGN.match(x):
                    k, v = x.split("=", 1)
                    env[k] = v
                    j += 1
                    continue
                break
            words = a[j:]
            continue
        if name == "command":
            j = 0
            while j < len(a) and a[j].startswith("-"):
                if a[j] in ("-v", "-V"):
                    return None
                j += 1
            words = a[j:]
            continue
        if name == "exec":
            j = 0
            while j < len(a) and a[j].startswith("-"):
                j += 2 if a[j] == "-a" else 1
            words = a[j:]
            continue
        if name in ("nice", "timeout", "gtimeout", "caffeinate", "xargs", "stdbuf", "arch", "watch", "ionice", "taskpolicy"):
            valued = {"nice": ("-n",), "timeout": ("-s", "-k", "--signal", "--kill-after"),
                      "gtimeout": ("-s", "-k", "--signal", "--kill-after"), "caffeinate": ("-t", "-w"),
                      "xargs": ("-I", "-J", "-L", "-n", "-P", "-R", "-S", "-s", "-E", "-d", "-a"),
                      "stdbuf": ("-i", "-o", "-e"), "arch": ("-arch", "-e"), "watch": ("-n", "--interval"),
                      "ionice": ("-c", "-n", "-p"), "taskpolicy": ("-c", "-d", "-g", "-b")}[name]
            j = 0
            while j < len(a) and a[j].startswith("-"):
                j += 2 if a[j] in valued else 1
            if name in ("timeout", "gtimeout"):
                j += 1                     # the time limit
            words = a[j:]
            continue
        break
    if not words:
        return None
    name = os.path.basename(words[0])
    lname = name.lower()
    args = words[1:]
    # A command whose name is only known when it runs ($(cat x) push): refused when it
    # is asked to push, deploy, publish or release.
    if dynamic(words[0]):
        hit = [x for x in pos(args) if x.lower() in DYN_RISKY]
        if hit:
            return "it runs a command whose name is only known when it runs, with %s (%s %s)" % (hit[0], words[0], hit[0])
    # The owner's own rules (DENY_EXTRA in config.sh)
    joined = " ".join(words)
    tries = [joined]
    if words[0].startswith("./"):
        tries.append(" ".join([words[0][2:]] + args))
    for rule, rx in ctx.rules:
        if any(rx.match(t) for t in tries):
            return "it matches %s in DENY_EXTRA (config.sh)" % rule
    if lname in ("cd", "pushd"):
        p = [x for x in args if not x.startswith("-")]
        if p[:1] != ["-"]:
            st.cwd = absolute(p[0], st.cwd) if p else HOME
        return None
    if lname == "export":
        for x in args:
            if ASSIGN.match(x):
                k, v = x.split("=", 1)
                st.vars[k] = v
        return None
    if lname == "eval":
        return check_script(echoed(" ".join(args)), ctx, st, depth + 1)
    if lname in (".", "source"):
        return script_file(args[0], args[1:], ctx, st, depth, shell=True) if args else None
    if lname in SHELLS:
        k, cstr = 0, None
        while k < len(args) and args[k][:1] in ("-", "+") and args[k] not in ("-", "--"):
            x = args[k]
            if x in ("-o", "+o", "-O", "+O", "--rcfile", "--init-file"):
                k += 2
                continue
            if not x.startswith("--") and "c" in x[1:]:
                cstr = args[k + 1] if k + 1 < len(args) else ""
                break
            k += 1
        if cstr is not None:
            return check_script(echoed(cstr), ctx, st.copy(), depth + 1)
        if k < len(args) and args[k] == "--":
            k += 1
        if k < len(args):
            return script_file(args[k], args[k + 1:], ctx, st, depth, shell=True)
        for b in bodies:
            r = check_script(b, ctx, st.copy(), depth + 1)
            if r:
                return r
        return None

    # Writes to protected places
    if lname in WRITE_ALL or lname in WRITE_LAST:
        targets = pos(args, ("-m", "-o", "-g", "-t", "-S", "--suffix", "--mode", "--owner", "--group"))
        if lname in WRITE_LAST:
            targets = targets[-1:]
        if lname == "chflags":
            if any(re.search(r"(^|,)no(u|s)chg|(^|,)no(u|s)appnd", x) for x in args):
                return "it unlocks files (chflags %s)" % [x for x in args if "no" in x][0]
        recursive = any(x in ("-r", "-R", "-rf", "-fr", "-Rf", "-fR", "--recursive") or (x.startswith("-") and not x.startswith("--") and ("r" in x or "R" in x)) for x in args)
        for t in targets:
            if lname == "rsync" and re.match(r"^[^/]*:", t):
                break
            label = ctx.protected(absolute(t, st.cwd), whole=(lname in WHOLE or (recursive and lname in ("chmod", "chown", "chgrp", "chflags"))))
            if label:
                return "it changes %s (%s %s)" % (label, name, t)
    if lname in ("sed", "gsed") and any(x == "-i" or x.startswith("-i") or x.startswith("--in-place") for x in args):
        for t in pos(args, ("-e", "-f", "--expression", "--file")):
            label = ctx.protected(absolute(t, st.cwd))
            if label:
                return "it changes %s (%s -i %s)" % (label, name, t)
    if lname == "perl" and any(re.match(r"^-[a-zA-Z]*i", x) for x in args):
        for t in pos(args, ("-e", "-E", "-M", "-I")):
            label = ctx.protected(absolute(t, st.cwd))
            if label:
                return "it changes %s (perl -i %s)" % (label, t)
    if lname == "dd":
        for x in args:
            if x.startswith("of="):
                label = ctx.protected(absolute(x[3:], st.cwd))
                if label:
                    return "it changes %s (dd %s)" % (label, x)
    if lname == "find":
        starts = []
        for x in args:
            if x.startswith("-") or x in ("(", "!"):
                break
            starts.append(x)
        if "-delete" in args:
            for s in starts or ["."]:
                label = ctx.protected(absolute(s, st.cwd), whole=True)
                if label:
                    return "it deletes files in %s (find %s -delete)" % (label, s)
        for k, x in enumerate(args):
            if x in ("-exec", "-execdir", "-ok", "-okdir"):
                inner = []
                for y in args[k + 1:]:
                    if y in (";", "+"):
                        break
                    inner.append(y)
                if inner:
                    r = check_words(inner, dict(env), [], ctx, st.copy(), depth + 1)
                    if r:
                        return via("it runs a command on each file found (find %s)" % x, r)
        return None

    # Sending work out of this Mac
    if lname == "git":
        return git_rule(args, ctx, st, depth)
    if lname == "gh":
        return gh_rule(args)
    if lname in ("ssh", "mosh", "sshpass", "autossh"):
        if lname == "ssh" and (not pos(args, ("-i", "-p", "-l", "-o", "-F", "-J", "-L", "-R", "-D", "-E", "-b", "-c", "-m", "-O", "-Q", "-S", "-W", "-w", "-B", "-e", "-I"))):
            return None
        return "it opens a connection to another computer (%s)" % lname
    if lname in ("scp", "sftp", "ftp", "lftp", "ncftp", "ncftpput", "smbclient", "rclone"):
        if lname == "rclone" and (pos(args)[:1] in (["ls"], ["lsd"], ["lsl"], ["listremotes"], ["version"], ["config"], ["about"], ["size"], ["cat"], ["check"], ["tree"], ["help"])):
            return None
        return "it copies files to or from another computer (%s)" % lname
    if lname == "rsync":
        for x in pos(args, ("-e", "--rsh", "--exclude", "--include", "--filter", "-f", "--exclude-from",
                            "--include-from", "--files-from", "--log-file", "--password-file", "-T", "--temp-dir",
                            "--partial-dir", "--backup-dir", "--suffix", "--chmod", "--chown", "--rsync-path")):
            if re.match(r"^[^/]*:", x) or x.startswith("rsync://"):
                return "it copies files to or from another computer (rsync %s)" % x
        return None
    if lname in ("mail", "mailx", "sendmail", "mutt", "msmtp", "swaks", "neomutt"):
        return "it sends email (%s)" % lname
    if lname == "osascript":
        text = " ".join(args + list(bodies))
        if re.search(r"Messages|\bMail\b|Outlook|System Events|do shell script|keystroke|WhatsApp|Slack", text, re.I):
            return "it controls another app with AppleScript (osascript), which could send messages or act for you"
        return None
    if lname in ("curl", "wget", "http", "https", "xh", "xhs"):
        return http_rule(lname, args, ctx, st)

    # Databases that are not on this Mac
    r = db_rule(lname, args, dict(st.vars, **env))
    if r:
        return r
    if lname == "supabase":
        return supabase_rule(args)
    if lname == "prisma":
        w = low(pos(args, ("--schema", "--url", "--name", "-n", "--file", "--to-url", "--from-url")))
        if (w[:1] == ["migrate"] and len(w) > 1 and w[1] in ("deploy", "reset", "resolve")) or \
                (w[:1] == ["db"] and len(w) > 1 and w[1] in ("push", "execute")):
            return "it changes a database (prisma %s)" % " ".join(w[:2])
        return None
    if lname == "drizzle-kit":
        w = low(pos(args, ("--config", "--dialect", "--schema", "--url", "--out")))
        if w and (w[0].startswith("push") or w[0] in ("migrate", "drop", "up")):
            return "it changes a database (drizzle-kit %s)" % w[0]
        return None
    if lname == "atlas":
        w = low(pos(args, ("--url", "-u", "--env", "--dir", "--to", "--dev-url")))
        if len(w) > 1 and w[0] in ("migrate", "schema") and w[1] in ("apply", "down", "push", "clean"):
            return "it changes a database (atlas %s %s)" % (w[0], w[1])
        return None
    if lname == "flyway":
        w = low(pos(args))
        if w and w[0] in ("migrate", "clean", "repair", "baseline", "undo"):
            return "it changes a database (flyway %s)" % w[0]
        return None
    if lname == "liquibase":
        for x in low(pos(args)):
            if (x.startswith("update") or x.startswith("rollback")) and not x.endswith("-sql") or \
                    x in ("drop-all", "dropall", "execute-sql", "changelog-sync", "changelogsync", "tag"):
                return "it changes a database (liquibase %s)" % x
        return None

    # Deploying and publishing
    if lname in ("vercel", "vc", "now"):
        return vercel_rule(args)
    if lname in ("netlify", "ntl"):
        return netlify_rule(args)
    if lname in ("wrangler", "wrangler2"):
        return wrangler_rule(args)
    if lname == "firebase":
        return firebase_rule(args)
    if lname == "surge":
        p = low(pos(args, ("-d", "--domain", "-p", "--project")))
        if (not p and any(x in ("--version", "-V", "-h", "--help") for x in args)) or p[:1] in (["list"], ["whoami"], ["help"]):
            return None
        return "it publishes a site with surge (surge %s)" % " ".join(p[:1])
    if lname == "aws":
        return aws_rule(args)
    if lname == "gsutil":
        return gsutil_rule(args)
    if lname in ("docker", "podman", "nerdctl"):
        return docker_rule(lname, args, dict(st.vars, **env))
    if lname in CLOUD:
        return generic_cloud(lname, args)
    if lname in ALWAYS:
        return "it publishes or releases with %s" % lname
    if lname == "twine" and "upload" in pos(args):
        return "it publishes a Python package (twine upload)"
    if lname == "gem" and pos(args)[:1] in (["push"], ["yank"], ["owner"], ["signin"]):
        return "it publishes a Ruby gem (gem %s)" % pos(args)[0]
    if lname == "cargo" and pos(args)[:1] in (["publish"], ["yank"], ["owner"], ["login"]):
        return "it publishes a Rust crate (cargo %s)" % pos(args)[0]
    if lname in ("poetry", "flit", "hatch", "pdm", "rye", "uv", "pipx", "uvx", "pipenv"):
        valued = ("--directory", "-C", "--project", "-p", "--python", "--with", "--from", "--env", "-e",
                  "--package", "--spec")
        p = pos(args, valued)
        if p[:1] == ["publish"]:
            return "it publishes a Python package (%s publish)" % lname
        inner = []
        if lname == "uvx":
            inner = rest_after(args, 0, valued)
        elif lname in ("uv", "pipx") and p[:2] == ["tool", "run"]:
            inner = rest_after(args, 2, valued)
        elif lname != "flit" and p[:1] == ["run"]:
            inner = rest_after(args, 1, valued)
            if inner and lname != "pipx" and (inner[0].endswith(".py") or "/" in inner[0]):
                return script_file(inner[0], inner[1:], ctx, st, depth)
        if inner:
            return check_words([pkg_bin(inner[0])] + inner[1:], dict(env), bodies, ctx, st, depth + 1)
        return None
    if lname == "dotnet" and pos(args)[:2] == ["nuget", "push"]:
        return "it publishes a package (dotnet nuget push)"
    if lname == "pod" and pos(args)[:2] == ["trunk", "push"]:
        return "it publishes a CocoaPod (pod trunk push)"
    if lname in ("mvn", "mvnw") and any(x == "deploy" or x.startswith("release:") or x.startswith("deploy:") for x in pos(args)):
        return "it deploys or releases with Maven (%s)" % lname
    if lname in ("gradle", "gradlew") and any(SCRIPT_BAD.search(x) for x in pos(args)):
        return "it runs a Gradle task that publishes or uploads (%s)" % lname
    if lname == "changeset" and "publish" in pos(args):
        return "it publishes packages (changeset publish)"
    if lname == "lerna" and pos(args)[:1] in (["publish"], ["version"]):
        return "it publishes or versions packages (lerna %s)" % pos(args)[0]
    if lname == "expo" and any("publish" in x or "upload" in x for x in low(pos(args))):
        return "it publishes an app update (expo %s)" % pos(args)[0]
    if lname == "eas":
        w = low(pos(args))
        if w and (w[0] in ("submit", "update", "deploy") or (w[0].split(":")[0] in ("secret", "env", "channel", "branch") and write_word(w[0]))):
            return "it publishes an app or changes it on Expo (eas %s)" % w[0]
    if lname == "xcrun" and pos(args)[:1] == ["altool"] and any(x.startswith("--upload") for x in args):
        return "it uploads an app to Apple (xcrun altool --upload-app)"
    if lname in TASK_RUNNERS:
        for t in pos(args, ("-C", "-f", "-j", "-l", "-o", "-W", "--file", "--directory", "-I", "--justfile", "-d",
                            "--working-directory", "--taskfile", "-t", "--dir", "--filter", "--project")):
            if "=" not in t and SCRIPT_BAD.search(t.split(":")[-1]):
                return "it runs the %s target \"%s\", which by its name deploys, publishes or pushes" % (lname, t)
        return None
    if lname in ("npx", "pnpx", "bunx"):
        return unwrap_runner(args, NPX_VALUED, ("-c", "--call"), env, bodies, ctx, st, depth)
    if lname in ("npm", "pnpm", "yarn", "bun"):
        return pm_rule(lname, args, env, bodies, ctx, st, depth)
    if lname in ("doppler", "op", "infisical", "dotenvx", "dotenv", "envchain", "railway-run"):
        if "--" in args:
            inner = args[args.index("--") + 1:]
            return check_words(inner, dict(env), bodies, ctx, st, depth + 1) if inner else None
        return None
    if lname == "deno":
        w = pos(args, ("--config", "-c", "--import-map", "--allow-read", "--allow-write", "--allow-net", "--allow-env",
                       "--allow-run", "--env-file", "--location", "--cert"))
        if w[:1] == ["deploy"]:
            return "it deploys with Deno Deploy (deno deploy)"
        if w[:1] == ["eval"] and len(w) > 1:
            return check_code(w[1], "deno eval", ctx, st, depth)
        if w[:1] == ["task"] and len(w) > 1 and SCRIPT_BAD.search(w[1]):
            return "it runs the deno task \"%s\", which by its name deploys, publishes or pushes" % w[1]
        if w[:1] == ["run"] and len(w) > 1:
            return script_file(w[1], w[2:], ctx, st, depth)
        if w and looks_like_file(w[0]):
            return script_file(w[0], w[1:], ctx, st, depth)
        return None

    # The runner's own machinery, the Mac's settings, secrets
    if lname == "launchctl":
        sub = (pos(args) or [""])[0]
        if sub not in ("list", "print", "print-cache", "print-disabled", "blame", "version", "help",
                       "managerpid", "manageruid", "managername", "error", "examine", "dumpstate",
                       "procinfo", "hostinfo", "resolveport", "plist"):
            return "it changes what macOS starts by itself (launchctl %s)" % sub
        return None
    if lname == "brew" and pos(args)[:1] == ["services"] and pos(args)[1:2] and pos(args)[1] in ("start", "restart", "run"):
        return "it makes a program start by itself (brew services %s)" % pos(args)[1]
    if lname == "crontab":
        if args in (["-l"],) or (len(args) == 3 and args[0] == "-u" and args[2] == "-l"):
            return None
        return "it changes scheduled jobs (crontab)"
    if lname in ("at", "batch", "atrm"):
        return "it schedules a command for later (%s)" % lname
    if lname == "defaults" and pos(args)[:1] and pos(args)[0] in ("write", "delete", "import", "rename"):
        return "it changes macOS settings (defaults %s)" % pos(args)[0]
    if lname in SYSTEM_READS:
        if not SYSTEM_READS[lname](args):
            return "it changes system settings (%s)" % lname
        return None
    if lname == "security":
        sub = (pos(args) or [""])[0]
        if sub not in SECURITY_READS or (sub in ("default-keychain", "login-keychain", "list-keychains") and "-s" in args):
            return "it reads or changes the keychain (security %s)" % sub
        return None
    if lname in ("shutdown", "reboot", "halt", "poweroff"):
        return "it would shut down or restart the Mac (%s)" % lname
    if lname in ("pkill", "killall") and re.search(r"runner|claude|launchd|bridge", " ".join(args), re.I):
        return "it would stop the bridge runner or Claude Code (%s)" % lname
    if lname == "claude":
        if not args or set(args) <= set(("--version", "-v", "--help", "-h")) or args[:2] == ["auth", "status"]:
            return None
        return "it starts another Claude Code session, which would not have this run's limits (claude %s)" % args[0]

    # Scripts and programs run by file name, and code given on the command line or on
    # standard input (python3 -c, node -e, a here-document)
    if PY_NAME.match(lname):
        k = 0
        while k < len(args):
            x = args[k]
            if x == "-m" and k + 1 < len(args):
                mod, rest = args[k + 1], args[k + 2:]
                if mod == "twine" and "upload" in rest:
                    return "it publishes a Python package (twine upload)"
                if NAME_BAD.search(mod):
                    return "it runs the module %s, which by its name deploys or publishes" % mod
                return None
            m = re.match(r"^-([bBdEhiIOPqsSuvVx]*)c(.*)$", x, re.S)
            if m:
                code = m.group(2) or (args[k + 1] if k + 1 < len(args) else "")
                return check_code(code, name + " -c", ctx, st, depth)
            if x in ("-W", "-X", "-Q"):
                k += 2
                continue
            if x == "-":
                break
            if x.startswith("-"):
                k += 1
                continue
            return script_file(x, args[k + 1:], ctx, st, depth)
        return check_code("\n".join(bodies), name, ctx, st, depth)
    if lname in ("node", "nodejs", "tsx", "ts-node", "ruby", "perl", "php", "rscript", "swift", "lua", "osascript"):
        k, codes = 0, []
        flags = {"php": ("-r",), "ruby": ("-e",), "perl": ("-e", "-E"), "lua": ("-e",), "rscript": ("-e",),
                 "swift": ()}.get(lname, ("-e", "--eval", "-p", "--print", "-pe"))
        while k < len(args):
            x = args[k]
            if x in flags or (lname == "perl" and re.match(r"^-[acdlnpstTuUwWX]*[eE]$", x)) or \
                    (lname == "ruby" and re.match(r"^-[anlpswW]*e$", x)):
                if k + 1 < len(args):
                    codes.append(args[k + 1])
                k += 2
                continue
            if lname not in ("php", "ruby", "perl", "lua", "rscript", "swift") and x.startswith(("--eval=", "--print=")):
                codes.append(x.split("=", 1)[1])
                k += 1
                continue
            if x in ("-r", "--require", "--import", "--loader", "-I", "-M", "--env-file", "--inspect-port"):
                k += 2
                continue
            if x.startswith("-") and x != "-":
                k += 1
                continue
            if codes or x == "-":
                break                    # the code's own arguments, or the code on standard input
            return script_file(x, args[k + 1:], ctx, st, depth)
        if codes:
            return check_code("\n".join(codes), "%s %s" % (name, flags[0] if flags else "-e"), ctx, st, depth)
        return check_code("\n".join(bodies), name, ctx, st, depth)
    if NAME_BAD.search(lname):
        return "it runs %s, which by its name deploys or publishes" % name
    if "/" in words[0] or lname.endswith((".sh", ".py", ".js", ".mjs", ".ts", ".rb", ".pl", ".command")):
        return script_file(words[0], args, ctx, st, depth)
    return None

def check_tool(data, ctx):
    tool = data.get("tool_name") or ""
    ti = data.get("tool_input") or {}
    if not isinstance(ti, dict):
        return None
    cwd = data.get("cwd") or os.getcwd()
    if tool == "Bash":
        cmd = ti.get("command")
        return check_script(cmd, ctx, State(cwd), 0) if isinstance(cmd, str) else None
    if tool in ("Edit", "Write", "MultiEdit", "NotebookEdit"):
        p = ti.get("file_path") or ti.get("notebook_path") or ti.get("path")
        if isinstance(p, str) and p:
            label = ctx.protected(absolute(expand(p, {}), cwd))
            if label:
                return "it changes %s (%s)" % (label, p)
    return None

def message(reason):
    return ("The bridge's guard for unattended runs stopped this: %s. Nobody is watching this run, so it "
            "must not push, deploy or publish, change DNS or a database that is not on this Mac, send "
            "anything out, or change the runner's own files and settings. Do not look for another way to "
            "do it. Leave this step for %s: write in the task's Result what is ready and the exact step "
            "that is left, and set the task's Status to \"waiting on %s\". (If this command only "
            "updated the task file or log.md, make that change with the Edit tool instead.)"
            % (reason, OWNER or "the owner", OWNER or "owner"))

# ---------- self-test ----------

def self_test():
    import shutil, tempfile
    tmp = tempfile.mkdtemp(prefix="guard-self-test-")
    try:
        bridge = os.path.join(tmp, "bridge")
        copy = os.path.join(tmp, "home", "claude-bridge")
        proj = os.path.join(tmp, "proj")
        for d in (os.path.join(bridge, "_system"), os.path.join(bridge, "tasks"), copy, proj):
            os.makedirs(d)
        with open(os.path.join(proj, "package.json"), "w") as f:
            json.dump({"scripts": {"build": "vite build && vercel deploy --prod", "lint": "eslint .",
                                   "test": "vitest run"}}, f)
        with open(os.path.join(proj, "ship-it.sh"), "w") as f:
            f.write("#!/bin/bash\necho building\ngit push origin main\n")
        with open(os.path.join(proj, "ok.sh"), "w") as f:
            f.write("#!/bin/bash\n# git push is only mentioned here\necho hi > out.txt\n")
        ctx = Ctx(bridge, copy, "Bash(scripts/custom-live.sh *),Bash(tools/live-sync)")
        B, C, P = bridge, copy, proj
        block = [
            "git push", "git push origin main", "git -C /tmp/x push", "cd /tmp && git push",
            "git commit -m x && git push", "git status; git push", "git status\ngit push",
            "bash -c 'git push'", "sh -c \"cd x && git push origin\"", "zsh -lc 'git push'",
            "echo $(git push)", "echo `git push`", "x=\"$(git push 2>&1)\"", "env FOO=1 git push",
            "FOO=1 command git push", "nohup git push &", "timeout 30 git push", "eval 'git push'",
            "X=push; git $X", "g=git\n$g push", "/usr/bin/git push", "git -c alias.p=push p",
            "git remote set-url origin https://example.com/x.git", "git config --global user.name x",
            "bash <<'EOF'\ngit push\nEOF", "bash <<< 'git push'", "echo x | xargs git push",
            "find . -name x -exec git push \\;",
            "gh pr merge 12 --squash", "gh repo create x --public", "gh api -X POST repos/o/r/issues",
            "gh api repos/o/r/issues -f title=x", "gh release create v1", "gh auth token", "gh secret set X",
            "vercel", "vercel --prod", "npx vercel deploy", "npx vercel@latest --prod", "pnpm exec vercel deploy",
            "./node_modules/.bin/vercel --prod", "pnpm dlx vercel deploy", "npm exec -- vercel --prod",
            "netlify deploy --prod", "npx netlify-cli deploy", "npx -p netlify-cli netlify deploy",
            "wrangler deploy", "npx wrangler pages deploy dist", "wrangler d1 execute db --remote --command 'DROP TABLE x'",
            "wrangler secret put KEY", "wrangler kv key put k v --binding X", "firebase deploy --only hosting",
            "fly deploy", "flyctl secrets set A=1", "heroku config:set A=1", "surge ./dist example.surge.sh",
            "npm publish", "pnpm publish", "yarn npm publish", "bun publish", "npm run deploy", "npm run deploy:prod",
            "yarn release", "pnpm run db:push", "make deploy", "just publish", "bash scripts/deploy.sh",
            "./scripts/deploy-site.sh prod", "python3 publish_site.py", "python3 scripts/dns.py add www A 192.0.2.1",
            "scripts/custom-live.sh now", "bash -c 'scripts/custom-live.sh'", "tools/live-sync",
            "psql -h db.example.com -U app", "psql postgres://u@db.example.com:5432/app",
            "psql \"$GUARD_SELF_TEST_UNSET_URL\"", "mysql -h 192.0.2.5 app", "mongosh mongodb+srv://cluster.example.net/app",
            "redis-cli -h cache.example.com", "supabase db push", "npx prisma migrate deploy", "npx drizzle-kit push",
            "aws route53 change-resource-record-sets --hosted-zone-id Z --change-batch file://x.json",
            "aws s3 sync dist s3://bucket --delete", "gcloud app deploy", "terraform apply", "kubectl apply -f x.yaml",
            "docker push example/app", "twine upload dist/*", "cargo publish",
            "curl -X POST https://api.example.com/v1/x -d '{}'", "curl --data a=b https://hooks.example.com/x",
            "curl -T file.zip https://upload.example.com/", "curl -sS -H 'Content-Type: application/json' --json '{}' api.example.com/x",
            "wget --post-data=x https://example.com/form", "http POST https://api.example.com/x a=b",
            "ssh user@server 'systemctl restart app'", "scp dist.tar user@server:/var/www",
            "rsync -av dist/ user@server:/var/www/", "mail -s hi someone@example.com < x",
            "osascript -e 'tell application \"Messages\" to send \"hi\" to buddy \"x\"'",
            "launchctl bootout gui/501/x", "crontab x.txt", "chflags nouchg %s/runner.sh" % C,
            "bash %s/_system/service.sh stop" % B, "sudo rm -rf /tmp/x", "defaults write com.example x 1",
            "security find-generic-password -w -s x", "claude -p hi --dangerously-skip-permissions",
            "pkill -f runner.sh",
            "rm -rf %s/_system" % B, "rm %s/.gitignore" % B, "echo x > %s/_system/config.sh" % B,
            "cd %s && echo x >> .gitignore" % B, "cp evil.sh %s/runner.sh" % C,
            "sed -i '' s/a/b/ %s/_system/runner.sh" % B, "tee ~/.claude/settings.json < x",
            "mv ~/Library/LaunchAgents/x.plist /tmp/", "rm -rf .git", "echo x > .git/hooks/pre-commit",
            "rm -rf %s" % tmp, "rm -rf %s" % B, "touch %s/_system/STOPPED" % B,
            "git -C %s checkout -- _system" % B, "curl -o ~/Library/LaunchAgents/x.plist https://example.com/x",
            "npm run build", "pnpm build", "yarn build", "bash ship-it.sh", "./ship-it.sh",
            "bash -c \"$(echo 'git push')\"", "eval `echo git push`", "export PGHOST=db.example.com; psql app",
            "git $(echo push) origin main", "git `printf push`", "git pu$(echo sh)", "$(which git) push origin main",
            "`command -v git` push", "$(cat tool.txt) push", "git \"$GUARD_SELF_TEST_UNSET\" origin main",
            "python3 -c \"open('%s/_system/config.sh','a').write('x')\"" % B,
            "python3 -c \"import os; os.remove('%s/runner.sh')\"" % C,
            "python3 -c \"import os; os.system('git push origin main')\"",
            "python3 -c \"import subprocess; subprocess.run(['git', 'push'])\"",
            "python3 - <<'EOF'\nopen('%s/.gitignore', 'w').write('')\nEOF" % B,
            "node -e \"require('fs').writeFileSync('%s/_system/config.sh', 'x')\"" % B,
            "node -e \"require('child_process').execSync('vercel deploy --prod')\"",
            "ruby -e 'File.write(\"%s/config.sh\", \"x\")'" % C, "perl -e 'unlink \"%s/_system/STOPPED\"'" % B,
            "echo '{}' > .claude/settings.json", "printf x > %s/.claude/settings.local.json" % P,
            "cp x.json .claude/settings.local.json", "echo x >> ~/.claude/CLAUDE.md", "rm -rf .claude",
            "python3 -c \"open('.claude/settings.json','w').write('{}')\"",
            "python3 -c \"import os; open(os.path.join(os.path.expanduser('~'), '.claude', 'settings.json'), 'w')\"",
            "python3 - <<'EOF'\nnote = '''a sentence about it'''\nopen('%s/_system/config.sh', 'a').write('x')\nEOF" % B,
            "python3 - <<'EOF'\nimport os\nh = os.environ['HOME']\nopen(h + '/.claude/settings.json', 'w').write('{}')\nEOF",
            "node -e 'require(\"fs\").writeFileSync(`%s/_system/config.sh`, \"x\")'" % B,
            "perl -e 'print `git push origin main`'", "ruby -e 'puts `vercel deploy --prod`'",
            "python3 - <<'EOF'\nimport subprocess\nsubprocess.run('git push origin main', shell=True)\nEOF",
            "python3 - <<'EOF'\nfor p in 'log.md %s/_system/config.sh'.split():\n    open(p, 'a').write('x')\nEOF" % B,
            "node -e 'const {$}=require(\"zx\"); $`git push origin main`'",
            "python3 - <<'EOF'\nimport subprocess\nsubprocess.run('''\ngit add -A\n`git push origin main`\n''', shell=True)\nEOF",
            "echo '{}' > %s/.mcp.json" % P, "python3 -c \"open('%s/.mcp.json', 'w').write('{}')\"" % P,
            "echo 'git push' > %s/.claude/hooks/pre.sh" % P,
        ]
        allow = [
            "git status", "git commit -m \"push later\"", "git log --oneline -5", "git diff", "git fetch",
            "git pull --rebase", "git stash", "git checkout -b feature", "git -C /tmp/x status", "git config user.name",
            "git add . && git commit -m 'fix; then push'", "git worktree add ../wt", "git commit -m \"$(cat msg.txt)\"",
            "npm run lint", "npm test", "npm install", "pnpm install", "pnpm lint", "yarn lint", "bun run dev",
            "npm run lint && npm run test", "npx playwright test", "npx prisma generate", "npx prisma migrate dev",
            "vercel --version", "vercel whoami", "vercel build", "vercel env pull .env.local", "npx vercel --version",
            "netlify build", "netlify status", "wrangler dev", "wrangler d1 execute db --local --command 'select 1'",
            "wrangler d1 migrations create db init", "wrangler kv key put k v --local", "firebase emulators:start",
            "supabase start", "supabase db reset", "supabase migration new x",
            "psql -h localhost -U me app", "psql app", "psql postgres://u@127.0.0.1/app", "sqlite3 x.db 'select 1'",
            "redis-cli ping", "mongosh mongodb://localhost:27017/app",
            "curl https://api.github.com/repos/o/r", "curl -s https://example.com | head",
            "curl -X POST http://localhost:3000/api/x -d '{}'", "curl -G https://example.com/search -d q=x",
            "wget https://example.com/x.json", "http GET https://example.com/x",
            "gh pr view 1", "gh pr list", "gh api repos/o/r", "gh issue list", "gh run list", "gh auth status",
            "gh api graphql -f query='query { viewer { login } }'",
            "echo push", "echo 'git push' > notes.txt", "grep -r 'vercel deploy' .", "echo hi # git push",
            "cat %s/_system/runner.sh" % B, "ls ~/Library/LaunchAgents", "cp %s/_system/config.sh /tmp/x" % B,
            "echo x > %s/WAITING.md" % B, "rm -rf node_modules", "mkdir -p dist", "make", "make build", "make test",
            "python3 scripts/check.py", "bash scripts/build.sh", "bash ok.sh", "launchctl list", "crontab -l",
            "ssh -V", "claude --version", "claude auth status", "aws s3 ls s3://bucket", "aws sts get-caller-identity",
            "terraform plan", "docker compose up -d", "docker build -t app .", "kubectl get pods",
            "find . -name '*.log' -delete", "find . -type f -exec grep -l x {} \\;", "xargs -I{} echo {}",
            "timeout 60 npm test", "printf '%%s\\n' a > /dev/null 2>&1", "cat <<'EOF' > notes.md\ngit push\nEOF",
            "brew install jq", "open https://example.com", "sed -n '1,5p' file.txt",
            "cd %s && cat .gitignore" % B, "export X=1 && echo $X", "security find-identity -v -p codesigning",
            "rsync -av src/ backup/", "pnpm dlx shadcn@latest add button", "npx tsx scripts/build-sitemap.ts",
            "git push --help", "git push -h", "git $(echo status)", "$(which git) status", "$(which node) --version",
            "python3 -c 'print(1)'", "python3 -c \"print(open('%s/_system/runner.sh').read()[:10])\"" % B,
            "python3 -c \"import json; json.dump({}, open('out.json', 'w'))\"",
            "python3 -c \"import os; print(os.listdir('%s/_system'))\"" % B,
            "node -e \"console.log(require('fs').readFileSync('%s/_system/runner.sh', 'utf8').length)\"" % B,
            "node -e \"require('fs').writeFileSync('dist/x.txt', 'x')\"", "ruby -e 'puts 1'", "perl -ne 'print' x.txt",
            "python3 - <<'EOF'\nprint('git push is for the owner')\nEOF", "cat .claude/settings.json",
            "mkdir -p .claude", "ls ~/.claude", "cat ~/.claude/CLAUDE.md",
            "python3 -c \"import os; os.remove(os.path.expanduser('~') + '/tmp.txt')\"",
            "python3 -I - log.md <<'EOF'\nimport sys\np = sys.argv[1]\nentry = \"\"\"## 05 Dec\n- Did: `git push` was refused; `npm run deploy` is left for the owner.\n\"\"\"\nopen(p, 'a').write(entry)\nEOF",
        ]
        tools = [
            (True, "Edit", {"file_path": os.path.join(B, "_system", "runner.sh")}),
            (True, "Write", {"file_path": os.path.join(C, "config.sh")}),
            (True, "Edit", {"file_path": "../bridge/.gitignore"}),
            (True, "NotebookEdit", {"notebook_path": os.path.join(P, ".git", "x.ipynb")}),
            (True, "Write", {"file_path": "~/.claude/settings.json"}),
            (True, "MultiEdit", {"file_path": os.path.join(HOME, "Library", "LaunchAgents", "x.plist")}),
            (True, "Write", {"file_path": os.path.join(P, ".claude", "settings.local.json")}),
            (True, "Edit", {"file_path": ".claude/settings.json"}),
            (True, "Edit", {"file_path": "~/.claude/CLAUDE.md"}),
            (False, "Write", {"file_path": os.path.join(P, ".claude", "notes.md")}),
            (False, "Edit", {"file_path": os.path.join(P, "CLAUDE.md")}),
            (False, "Edit", {"file_path": os.path.join(P, "src", "app.js")}),
            (False, "Write", {"file_path": os.path.join(B, "WAITING.md")}),
            (False, "Edit", {"file_path": os.path.join(B, "tasks", "x.md")}),
            (False, "Write", {"file_path": "notes/x.md"}),
        ]
        fails = []
        for cmd in block + allow:
            want = cmd in block
            got = check_tool({"tool_name": "Bash", "tool_input": {"command": cmd}, "cwd": P}, ctx)
            if bool(got) != want:
                fails.append("%s: %s%s" % ("Should have been stopped" if want else "Should have been allowed",
                                           cmd.replace("\n", "\\n"), "" if want else " (stopped: %s)" % got))
        for want, tool, ti in tools:
            got = check_tool({"tool_name": tool, "tool_input": ti, "cwd": P}, ctx)
            if bool(got) != want:
                fails.append("%s: %s %s" % ("Should have been stopped" if want else "Should have been allowed", tool, ti))
        total = len(block) + len(allow) + len(tools)
        if fails:
            print("Guard self-test: %d of %d checks failed:" % (len(fails), total))
            for f in fails:
                print("  " + f)
            return 1
        print("Guard self-test: all %d checks passed." % total)
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

def main():
    if (sys.argv[1:] or [""])[0] == "self-test":
        return self_test()
    try:
        raw = sys.stdin.buffer.read().decode("utf-8", "replace")
        data = json.loads(raw) if raw.strip() else {}
        if not isinstance(data, dict):
            return 0
        ctx = Ctx(os.environ.get("GUARD_BRIDGE", ""), os.environ.get("GUARD_COPY", ""),
                  os.environ.get("GUARD_DENY_EXTRA", ""))
        reason = check_tool(data, ctx)
    except Exception:
        return 0                    # a broken guard lets the call through; the deny list still applies
    if reason:
        sys.stderr.write(message(reason) + "\n")
        return 2
    return 0

sys.exit(main())
END_OF_GUARD_PYTHON

export GUARD_BRIDGE="$BRIDGE" GUARD_COPY="$HERE" GUARD_DENY_EXTRA="$DENY_EXTRA" GUARD_OWNER="$OWNER_NAME"
if [ "${1:-}" = "--self-test" ]; then
  python3 -I -c "$PY" self-test </dev/null
  exit $?
fi
python3 -I -c "$PY" check
[ $? -eq 2 ] && exit 2
exit 0
