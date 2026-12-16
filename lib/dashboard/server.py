#!/usr/bin/env python3
"""Frappe bench manager — a local web dashboard (Python standard library only).

Started by `install-frappe.sh --dashboard`. Shows every bench on this machine
with its processes, ports, sites, apps and database structure, refreshed live,
and runs a few safe actions (start/stop, backup, repair, new site, install
app) through the installer itself.

Security model (this computer only):
  * listens on 127.0.0.1, never on other interfaces;
  * the start link carries a one-time secret: the first visit trades it for a
    random session cookie (HttpOnly, SameSite=Strict) and the link stops
    working — a new one is printed in the terminal for another browser;
  * the Host header must be this server (stops DNS-rebinding);
  * POST requests also need a same-origin Origin header and a JSON body;
  * bench paths, site names, app names, links and branches are validated, and
    commands run as argument lists — never through a shell;
  * database passwords are never sent to the browser; the explorer shows
    structure (tables, columns, DocTypes, sizes), not row data.
"""

import glob
import hmac
import http.server
import json
import os
import re
import secrets
import signal
import socket
import socketserver
import subprocess
import sys
import threading
import time
import urllib.parse
import uuid

HOME = os.path.expanduser("~")
INSTALLER_HOME = os.environ.get("INSTALLER_HOME", os.path.join(HOME, ".frappe-installer"))
REGISTRY = os.path.join(INSTALLER_HOME, "environments.json")
INSTALLER = os.environ.get("FIM_INSTALLER", "")
TOKEN = os.environ.get("FIM_TOKEN", "")     # the one-time sign-in link
SESSIONS = set()                             # cookies handed out for used links
PORT = int(os.environ.get("FIM_PORT", "8790"))
STATIC = os.path.dirname(os.path.abspath(__file__))
LOG_DIR = os.path.join(INSTALLER_HOME, "dashboard")
KNOWN = ["frappe/frappe-bench", "frappe15/frappe-bench", "frappe16/frappe-bench",
         "projects/frappe/frappe-bench"]

SITE_RE = re.compile(r"^[a-z0-9][a-z0-9.-]*[a-z0-9]$")
APP_RE = re.compile(r"^[a-z][a-z0-9_]*$")
LINK_RE = re.compile(r"^(https://[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]+)?/[^\s;|&$`<>\"'\\]+"
                     r"|git@[A-Za-z0-9][A-Za-z0-9.-]*:[^\s;|&$`<>\"'\\]+"
                     r"|[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)$")
BRANCH_RE = re.compile(r"^[A-Za-z0-9._/+-]+$")
ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07")


# ---------------------------------------------------------------------------
# Reading benches (all from files and /proc: fast enough to poll)
# ---------------------------------------------------------------------------

def read_json(path, default=None):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return {} if default is None else default


def is_bench(path):
    return os.path.isdir(os.path.join(path, "apps", "frappe")) and os.path.isdir(os.path.join(path, "sites"))


def registry_entries():
    data = read_json(REGISTRY)
    return {e.get("bench_path"): e for e in data.get("environments", []) if e.get("bench_path")}


def discover_benches():
    found = []
    candidates = list(registry_entries().keys())
    candidates += [os.path.join(HOME, k) for k in KNOWN]
    candidates += glob.glob(os.path.join(HOME, "*", "frappe-bench"))
    candidates += ["/opt/frappe/frappe-bench"]
    for c in candidates:
        c = os.path.realpath(c)
        if c not in found and is_bench(c):
            found.append(c)
    return sorted(found)


def app_version(bench, app):
    init = os.path.join(bench, "apps", app, app, "__init__.py")
    try:
        with open(init) as f:
            m = re.search(r"^__version__\s*=\s*['\"]([^'\"]+)['\"]", f.read(), re.M)
            if m:
                return m.group(1)
    except Exception:
        pass
    return ""


def git_branch(path):
    head = os.path.join(path, ".git", "HEAD")
    try:
        with open(head) as f:
            ref = f.read().strip()
        return ref.split("refs/heads/", 1)[1] if "refs/heads/" in ref else ref[:8]
    except Exception:
        return ""


def git_remote(path):
    try:
        with open(os.path.join(path, ".git", "config")) as f:
            m = re.search(r"\[remote \"[^\"]+\"\][^\[]*?url\s*=\s*(\S+)", f.read(), re.S)
            if m:
                return re.sub(r"(://)[^/@]+@", r"\1***@", m.group(1))
    except Exception:
        pass
    return ""


def bench_apps(bench):
    names = []
    try:
        with open(os.path.join(bench, "sites", "apps.txt")) as f:
            names = [l.strip() for l in f if l.strip()]
    except Exception:
        pass
    for d in sorted(os.listdir(os.path.join(bench, "apps"))):
        if d not in names and os.path.isdir(os.path.join(bench, "apps", d, ".git")):
            names.append(d)
    pending = set()
    try:
        with open(os.path.join(bench, ".installer-apps-pending")) as f:
            pending = {l.strip() for l in f if l.strip()}
    except Exception:
        pass
    out = []
    for a in names:
        p = os.path.join(bench, "apps", a)
        out.append({"name": a, "version": app_version(bench, a), "branch": git_branch(p),
                    "remote": git_remote(p), "half_installed": a in pending,
                    "listed": True})
    return out


def site_names(bench):
    sites = []
    for d in sorted(glob.glob(os.path.join(bench, "sites", "*", "site_config.json"))):
        sites.append(os.path.basename(os.path.dirname(d)))
    return sites


def default_site(bench, sites):
    try:
        with open(os.path.join(bench, "sites", "currentsite.txt")) as f:
            s = f.read().strip()
            if s in sites:
                return s
    except Exception:
        pass
    s = read_json(os.path.join(bench, "sites", "common_site_config.json")).get("default_site", "")
    return s if s in sites else (sites[0] if sites else "")


def bench_processes(bench):
    """Processes whose working directory is inside the bench (own user only)."""
    procs = []
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            cwd = os.readlink("/proc/%s/cwd" % pid)
            if not (cwd == bench or cwd.startswith(bench + "/")):
                continue
            with open("/proc/%s/cmdline" % pid, "rb") as f:
                cmd = f.read().replace(b"\0", b" ").decode(errors="replace").strip()
        except Exception:
            continue
        kind = None
        if "honcho" in cmd:
            kind = "supervisor (bench start)"
        elif "redis-server" in cmd:
            kind = "redis"
        elif "frappe.app" in cmd or " serve" in cmd or "gunicorn" in cmd:
            kind = "web"
        elif "socketio" in cmd:
            kind = "socketio"
        elif "worker" in cmd:
            kind = "worker"
        elif "schedule" in cmd:
            kind = "scheduler"
        elif "watch" in cmd or "esbuild" in cmd:
            kind = "watch"
        if kind:
            procs.append({"pid": int(pid), "kind": kind, "cmd": cmd[:160]})
    return procs


def port_open(port):
    try:
        with socket.create_connection(("127.0.0.1", int(port)), timeout=0.15):
            return True
    except Exception:
        return False


def is_production(bench):
    for link in glob.glob("/etc/supervisor/conf.d/*.conf"):
        try:
            if os.path.islink(link) and os.path.realpath(link) == os.path.join(bench, "config", "supervisor.conf"):
                return True
        except Exception:
            pass
    return False


def bench_summary(bench, reg):
    common = read_json(os.path.join(bench, "sites", "common_site_config.json"))
    sites = site_names(bench)
    entry = reg.get(bench, {})
    procs = bench_processes(bench)
    web_port = common.get("webserver_port", 8000)
    kinds = sorted({p["kind"] for p in procs})
    running = any(k in kinds for k in ("supervisor (bench start)", "web"))
    nvmrc = ""
    try:
        with open(os.path.join(bench, ".nvmrc")) as f:
            nvmrc = f.read().strip()
    except Exception:
        pass
    db_mode = entry.get("db_mode") or "shared"
    db = {"mode": db_mode,
          "host": common.get("db_host", "localhost"),
          "port": common.get("db_port", entry.get("ports", {}).get("db") or 3306)}
    if db_mode == "instance":
        db["service"] = "frappe-db@%s" % entry.get("id", "")
    return {
        "path": bench,
        "name": os.path.basename(os.path.dirname(bench)) if os.path.basename(bench) == "frappe-bench" else os.path.basename(bench),
        "env_id": entry.get("id", ""),
        "frappe_version": app_version(bench, "frappe"),
        "frappe_branch": git_branch(os.path.join(bench, "apps", "frappe")),
        "ports": {"web": web_port, "socketio": common.get("socketio_port", 9000),
                  "redis_cache": common.get("redis_cache", ""), "redis_queue": common.get("redis_queue", ""),
                  "watcher": common.get("file_watcher_port", 6787)},
        "node": nvmrc,
        "pinned": os.access(os.path.join(bench, "with-node"), os.X_OK),
        "has_start": os.access(os.path.join(bench, "start"), os.X_OK),
        "production": is_production(bench),
        "running": running,
        "web_port_open": port_open(web_port),
        "processes": procs,
        "process_kinds": kinds,
        "db": db,
        "apps": bench_apps(bench),
        "sites": [{"name": s, "default": s == default_site(bench, sites),
                   "url": "http://%s:%s" % (s, web_port)} for s in sites],
        "dashboard_started": bench in SERVERS and SERVERS[bench]["proc"].poll() is None,
    }


# ---------------------------------------------------------------------------
# Site databases (structure only — never row data, never passwords out)
# ---------------------------------------------------------------------------

_cache = {}
_cache_lock = threading.Lock()


def site_db_conf(bench, site):
    common = read_json(os.path.join(bench, "sites", "common_site_config.json"))
    conf = read_json(os.path.join(bench, "sites", site, "site_config.json"))
    name = conf.get("db_name", "")
    return {
        "name": name,
        "user": conf.get("db_user") or name,
        "password": conf.get("db_password", ""),
        "host": conf.get("db_host") or common.get("db_host") or "localhost",
        "port": str(conf.get("db_port") or common.get("db_port") or 3306),
    }


def sql_literal(value):
    return "'" + str(value).replace("\\", "\\\\").replace("'", "\\'") + "'"


def run_sql(bench, site, sql, timeout=15):
    c = site_db_conf(bench, site)
    if not c["name"] or not re.match(r"^[A-Za-z0-9_]+$", c["name"]):
        raise RuntimeError("site has no usable db_name in site_config.json")
    env = dict(os.environ, MYSQL_PWD=c["password"])  # password via env, not argv
    args = ["mariadb", "-B", "-N", "-u", c["user"], "-D", c["name"], "-e", sql]
    if c["host"] not in ("localhost", ""):
        args[1:1] = ["-h", c["host"], "-P", c["port"]]
    out = subprocess.run(args, env=env, capture_output=True, text=True, timeout=timeout)
    if out.returncode != 0:
        msg = out.stderr.strip().splitlines()[-1] if out.stderr.strip() else "query failed"
        raise RuntimeError(msg)
    return [line.split("\t") for line in out.stdout.splitlines() if line]


def cached(key, ttl, fn):
    now = time.time()
    with _cache_lock:
        hit = _cache.get(key)
        if hit and now - hit[0] < ttl:
            return hit[1]
    value = fn()
    with _cache_lock:
        _cache[key] = (now, value)
    return value


def site_details(bench, site):
    def load():
        info = {"site": site, "db_name": site_db_conf(bench, site)["name"], "error": ""}
        try:
            rows = run_sql(bench, site, "SELECT COUNT(*), COALESCE(SUM(data_length+index_length),0) "
                                        "FROM information_schema.TABLES WHERE table_schema=DATABASE()")
            info["tables"], info["size"] = int(rows[0][0]), int(rows[0][1])
            info["apps"] = [{"name": r[0], "version": r[1] if len(r) > 1 else ""} for r in
                            run_sql(bench, site, "SELECT app_name, app_version FROM `tabInstalled Application` ORDER BY idx")]
            info["doctypes"] = int(run_sql(bench, site, "SELECT COUNT(*) FROM tabDocType")[0][0])
            info["users"] = int(run_sql(bench, site, "SELECT COUNT(*) FROM tabUser")[0][0])
        except Exception as e:  # pylint: disable=broad-except
            info["error"] = str(e)
        return info
    return cached(("site", bench, site), 10, load)


def site_tables(bench, site):
    def load():
        modules = {}
        try:
            for r in run_sql(bench, site, "SELECT name, module, istable, issingle, custom FROM tabDocType"):
                modules["tab" + r[0]] = {"doctype": r[0], "module": r[1], "child": r[2] == "1",
                                         "single": r[3] == "1", "custom": r[4] == "1"}
        except Exception:
            pass
        tables = []
        for r in run_sql(bench, site, "SELECT TABLE_NAME, COALESCE(TABLE_ROWS,0), "
                                      "COALESCE(DATA_LENGTH+INDEX_LENGTH,0) FROM information_schema.TABLES "
                                      "WHERE table_schema=DATABASE() ORDER BY TABLE_NAME"):
            meta = modules.get(r[0], {})
            tables.append({"table": r[0], "rows": int(r[1]), "size": int(r[2]),
                           "doctype": meta.get("doctype", ""), "module": meta.get("module", ""),
                           "child": meta.get("child", False), "custom": meta.get("custom", False)})
        return tables
    return cached(("tables", bench, site), 15, load)


def table_columns(bench, site, table):
    names = {t["table"]: t for t in site_tables(bench, site)}
    if table not in names:
        raise ValueError("no such table")
    cols = [{"name": r[0], "type": r[1], "null": r[2] == "YES", "key": r[3],
             "default": r[4] if len(r) > 4 and r[4] != "NULL" else ""}
            for r in run_sql(bench, site, "SELECT COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_KEY, "
                                          "COALESCE(COLUMN_DEFAULT,'NULL') FROM information_schema.COLUMNS "
                                          "WHERE table_schema=DATABASE() AND TABLE_NAME=%s "
                                          "ORDER BY ORDINAL_POSITION" % sql_literal(table))]
    fields = {}
    dt = names[table]["doctype"]
    if dt:
        try:
            for r in run_sql(bench, site, "SELECT fieldname, label, fieldtype, COALESCE(options,''), reqd "
                                          "FROM tabDocField WHERE parent=%s ORDER BY idx" % sql_literal(dt)):
                fields[r[0]] = {"label": r[1], "fieldtype": r[2], "options": r[3], "required": r[4] == "1"}
        except Exception:
            pass
    for c in cols:
        c.update(fields.get(c["name"], {}))
    return {"table": table, "doctype": dt, "module": names[table]["module"], "columns": cols}


# ---------------------------------------------------------------------------
# Actions (background jobs through the installer; `bench start` as a server)
# ---------------------------------------------------------------------------

JOBS = {}
SERVERS = {}          # bench -> {"proc": Popen, "log": path}
_jobs_lock = threading.Lock()


def child_env():
    env = dict(os.environ)
    env.update(NO_COLOR="1", TERM="dumb", FRAPPE_INSTALLER_NO_ANIMATION="1",
               PATH=os.path.join(HOME, ".local", "bin") + ":" + env.get("PATH", ""))
    env.pop("FIM_TOKEN", None)
    return env


def own_group():
    """Child in its own process group (Stop can end all of it; Ctrl+C in the
    terminal doesn't hit it) but in the SAME session as the dashboard: sudo
    remembers the password per terminal session, so a new session (setsid)
    would lose the sudo access confirmed when the dashboard started."""
    os.setpgrp()


def sudo_ready():
    """sudo works without a password right now (the dashboard keeps it alive)."""
    try:
        return subprocess.run(["sudo", "-n", "true"], stdin=subprocess.DEVNULL, capture_output=True,
                              timeout=10).returncode == 0
    except Exception:
        return False


def need_sudo():
    if os.geteuid() != 0 and not sudo_ready():
        raise RuntimeError("sudo isn't available to the page any more (its timeout passed, or the dashboard "
                           "was started without it). Stop the dashboard (Ctrl+C) and start it again — it asks "
                           "for your password once.")


def bench_parent(bench):
    return os.path.dirname(bench) if os.path.basename(bench) == "frappe-bench" else bench


def start_job(title, bench, args, cwd=None):
    with _jobs_lock:
        for j in JOBS.values():
            if j["bench"] == bench and j["status"] == "running":
                raise RuntimeError("Another action is still running on this bench: " + j["title"])
        job = {"id": uuid.uuid4().hex[:12], "title": title, "bench": bench, "status": "running",
               "rc": None, "lines": [], "started": time.time(), "ended": None,
               "command": " ".join(a if " " not in a else repr(a) for a in args)}
        JOBS[job["id"]] = job

    def runner():
        try:
            p = subprocess.Popen(args, cwd=cwd or bench, env=child_env(), stdin=subprocess.DEVNULL,
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                                 errors="replace", preexec_fn=own_group)
            for line in p.stdout:
                for part in ANSI_RE.sub("", line.rstrip("\n")).split("\r"):
                    if part.strip():
                        job["lines"].append(part)
                if len(job["lines"]) > 4000:
                    del job["lines"][:1000]
            job["rc"] = p.wait()
            job["status"] = "ok" if job["rc"] == 0 else "failed"
        except Exception as e:  # pylint: disable=broad-except
            job["lines"].append("ERROR: %s" % e)
            job["status"] = "failed"
        job["ended"] = time.time()
        with _cache_lock:
            _cache.clear()

    threading.Thread(target=runner, daemon=True).start()
    return job


def bench_cli(bench):
    return [os.path.join(bench, "with-node"), "bench"] if os.access(os.path.join(bench, "with-node"), os.X_OK) else ["bench"]


def action_start(bench):
    if is_production(bench):
        raise RuntimeError("This is a production bench: supervisor runs it (sudo supervisorctl status).")
    if bench_summary(bench, registry_entries())["running"]:
        raise RuntimeError("This bench is already running.")
    os.makedirs(LOG_DIR, exist_ok=True)
    log = os.path.join(LOG_DIR, "%s-start.log" % re.sub(r"[^A-Za-z0-9_.-]", "_", bench.strip("/")))
    args = [os.path.join(bench, "start")] if os.access(os.path.join(bench, "start"), os.X_OK) else ["bench", "start"]
    fh = open(log, "w")
    proc = subprocess.Popen(args, cwd=bench, env=child_env(), stdin=subprocess.DEVNULL, stdout=fh,
                            stderr=subprocess.STDOUT, preexec_fn=own_group)
    SERVERS[bench] = {"proc": proc, "log": log, "started": time.time()}
    return {"message": "Starting %s — the log is below." % bench, "log": log}


def action_stop(bench):
    if is_production(bench):
        raise RuntimeError("This is a production bench: supervisor runs it (sudo supervisorctl restart all).")
    stopped = 0
    srv = SERVERS.get(bench)
    if srv and srv["proc"].poll() is None:
        os.killpg(srv["proc"].pid, signal.SIGTERM)
        stopped += 1
    # Started from a terminal: stop its `bench start` (honcho) process group.
    for p in bench_processes(bench):
        if p["kind"] == "supervisor (bench start)":
            try:
                os.killpg(os.getpgid(p["pid"]), signal.SIGTERM)
                stopped += 1
            except Exception:
                pass
    if not stopped:
        raise RuntimeError("Nothing to stop: no 'bench start' of this bench is running.")
    return {"message": "Stopping %s." % bench}


def validate_site(bench, site):
    if not SITE_RE.match(site or "") or not os.path.isfile(os.path.join(bench, "sites", site, "site_config.json")):
        raise ValueError("unknown site")
    return site


def handle_action(body):
    benches = discover_benches()
    bench = body.get("bench", "")
    if bench not in benches:
        raise ValueError("unknown bench")
    action = body.get("action", "")
    parent = bench_parent(bench)
    env_type = "prod" if is_production(bench) else "local"
    if action == "start":
        return action_start(bench)
    if action == "stop":
        return action_stop(bench)
    if action == "backup":
        site = validate_site(bench, body.get("site", ""))
        return {"job": start_job("Back up %s" % site, bench, bench_cli(bench) + ["--site", site, "backup", "--with-files"])}
    if not INSTALLER or not os.access(INSTALLER, os.X_OK):
        raise RuntimeError("installer script not found")
    base = [INSTALLER, "--non-interactive", "--no-animation"]
    # need_sudo(): checked after the inputs, before starting — a clear message
    # here instead of a failure half-way through the job.
    if action == "repair":
        need_sudo()
        return {"job": start_job("Repair %s" % bench, bench,
                                 base + ["--env", env_type, "--repair", "--path", parent], cwd=HOME)}
    if action == "new_site":
        name = (body.get("name") or "").strip().lower()
        if not SITE_RE.match(name) or "." not in name:
            raise ValueError("site name: letters, digits, dots and dashes, with a dot (mysite.local)")
        if os.path.exists(os.path.join(bench, "sites", name)):
            raise ValueError("this bench already has a site called %s" % name)
        # No sudo check: site creation uses the admin helper for its few root
        # steps (hosts entry, starting a stopped database) and still finishes
        # without it, naming the one command to run by hand.
        return {"job": start_job("New site %s" % name, bench, base + ["--new-site", name, "--path", parent], cwd=HOME)}
    if action == "install_app":
        site = validate_site(bench, body.get("site", ""))
        spec = (body.get("app") or "").strip()
        branch = (body.get("branch") or "").strip()
        if not (APP_RE.match(spec) or LINK_RE.match(spec)) or spec.startswith("-"):
            raise ValueError("app: a name from the list, a Git link, or owner/repo")
        args = base + ["--path", parent, "--site", site, "--add-app", spec]
        if branch:
            if not BRANCH_RE.match(branch) or branch.startswith("-") or ".." in branch:
                raise ValueError("invalid branch name")
            args += ["--branch", branch]
        return {"job": start_job("Install %s on %s" % (spec, site), bench, args, cwd=HOME)}
    raise ValueError("unknown action")


def catalog():
    """The installer's app list (name, title, description, needs)."""
    path = os.path.join(os.path.dirname(STATIC), "apps.sh")
    out = []
    try:
        text = open(path).read()
        block = text.split('APPS_CATALOG="\\\n', 1)[1].split('\n"', 1)[0]
        for line in block.splitlines():
            parts = line.split("|")
            if len(parts) >= 7 and parts[6] == "app":
                out.append({"name": parts[0], "title": parts[2], "desc": parts[3], "needs": parts[5]})
    except Exception:
        pass
    return out


# ---------------------------------------------------------------------------
# HTTP
# ---------------------------------------------------------------------------

STATIC_FILES = {"/": ("index.html", "text/html; charset=utf-8"),
                "/app.js": ("app.js", "application/javascript; charset=utf-8")}


class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "frappe-bench-manager"
    sys_version = ""

    def log_message(self, fmt, *args):  # quiet: no request log in the terminal
        pass

    # -- guards --------------------------------------------------------------
    def host_ok(self):
        return self.headers.get("Host", "") in ("127.0.0.1:%d" % PORT, "localhost:%d" % PORT)

    def authed(self):
        cookie = self.headers.get("Cookie", "")
        m = re.search(r"(?:^|;\s*)fim_session=([A-Za-z0-9_-]+)", cookie)
        return bool(m) and any(hmac.compare_digest(m.group(1), s) for s in list(SESSIONS))

    def send(self, code, body, ctype="application/json; charset=utf-8", extra=None):
        data = body if isinstance(body, bytes) else (json.dumps(body) if not isinstance(body, str) else body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy",
                         "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
                         "img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def guard(self):
        if not self.host_ok():
            self.send(403, {"error": "wrong host"})
            return False
        return True

    # -- GET -------------------------------------------------------------------
    def do_GET(self):
        if not self.guard():
            return
        url = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(url.query)
        # The one-time link: ?token=… → cookie, then a clean URL.
        if url.path == "/" and "token" in q:
            global TOKEN  # pylint: disable=global-statement
            if TOKEN and hmac.compare_digest(q["token"][0], TOKEN):
                session = secrets.token_urlsafe(32)
                SESSIONS.add(session)
                TOKEN = secrets.token_hex(24)          # the used link stops working
                print("Signed in. For another browser, use: http://127.0.0.1:%d/?token=%s" % (PORT, TOKEN), flush=True)
                self.send(303, b"", "text/plain", {
                    "Location": "/",
                    "Set-Cookie": "fim_session=%s; HttpOnly; SameSite=Strict; Path=/" % session})
            elif self.authed():
                self.send(303, b"", "text/plain", {"Location": "/"})
            else:
                self.send(403, "This sign-in link was already used. Use the newest link printed in the terminal.", "text/plain")
            return
        if not self.authed():
            self.send(401, "Open the link printed in the terminal (it carries a one-time secret).", "text/plain")
            return
        if url.path in STATIC_FILES:
            name, ctype = STATIC_FILES[url.path]
            with open(os.path.join(STATIC, name), "rb") as f:
                self.send(200, f.read(), ctype)
            return
        try:
            self.send(200, self.api_get(url.path, q))
        except ValueError as e:
            self.send(400, {"error": str(e)})
        except Exception as e:  # pylint: disable=broad-except
            self.send(500, {"error": str(e)})

    def api_get(self, path, q):
        get = lambda k: (q.get(k) or [""])[0]
        if path == "/api/state":
            reg = registry_entries()
            return {"time": time.time(), "benches": [bench_summary(b, reg) for b in discover_benches()],
                    "jobs": [{k: v for k, v in j.items() if k != "lines"} for j in
                             sorted(JOBS.values(), key=lambda j: -j["started"])][:20]}
        bench = get("bench")
        if path.startswith("/api/") and path not in ("/api/catalog", "/api/job", "/api/server-log"):
            if bench not in discover_benches():
                raise ValueError("unknown bench")
        if path == "/api/site":
            return site_details(bench, validate_site(bench, get("site")))
        if path == "/api/tables":
            return {"tables": site_tables(bench, validate_site(bench, get("site")))}
        if path == "/api/columns":
            return table_columns(bench, validate_site(bench, get("site")), get("table"))
        if path == "/api/credentials":
            site = validate_site(bench, get("site"))
            p = os.path.join(bench, "credentials", site + ".txt")
            if not os.path.isfile(p):
                raise ValueError("no credentials file for this site (made outside the installer?)")
            return {"text": open(p).read()}
        if path == "/api/catalog":
            return {"apps": catalog()}
        if path == "/api/job":
            job = JOBS.get(get("id"))
            if not job:
                raise ValueError("unknown job")
            start = int(get("from") or 0)
            return dict({k: v for k, v in job.items() if k != "lines"}, lines=job["lines"][start:],
                        next=len(job["lines"]))
        if path == "/api/server-log":
            if bench not in SERVERS:
                return {"lines": []}
            try:
                with open(SERVERS[bench]["log"], errors="replace") as f:
                    lines = [ANSI_RE.sub("", l.rstrip("\n")) for l in f.readlines()[-200:]]
            except Exception:
                lines = []
            return {"lines": lines, "running": SERVERS[bench]["proc"].poll() is None}
        raise ValueError("unknown endpoint")

    # -- POST ------------------------------------------------------------------
    def do_POST(self):
        if not self.guard():
            return
        if not self.authed():
            self.send(401, {"error": "not signed in"})
            return
        origin = self.headers.get("Origin", "")
        if origin not in ("http://127.0.0.1:%d" % PORT, "http://localhost:%d" % PORT):
            self.send(403, {"error": "cross-origin request refused"})
            return
        if not self.headers.get("Content-Type", "").startswith("application/json"):
            self.send(415, {"error": "JSON only"})
            return
        try:
            length = min(int(self.headers.get("Content-Length", "0")), 65536)
            body = json.loads(self.rfile.read(length) or b"{}")
            if self.path != "/api/action" or not isinstance(body, dict):
                raise ValueError("unknown endpoint")
            self.send(200, handle_action(body))
        except (ValueError, RuntimeError) as e:
            self.send(400, {"error": str(e)})
        except Exception as e:  # pylint: disable=broad-except
            self.send(500, {"error": str(e)})


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def main():
    if not TOKEN or len(TOKEN) < 16:
        sys.exit("FIM_TOKEN (at least 16 characters) is required")
    httpd = Server(("127.0.0.1", PORT), Handler)
    print("listening on http://127.0.0.1:%d" % PORT, flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        # Benches started from the page stop with it.
        for srv in SERVERS.values():
            if srv["proc"].poll() is None:
                try:
                    os.killpg(srv["proc"].pid, signal.SIGTERM)
                except Exception:
                    pass


if __name__ == "__main__":
    main()
