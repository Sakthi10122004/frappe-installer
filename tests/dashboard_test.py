"""Unit tests for lib/dashboard/server.py — fake benches, no database, no root."""
import http.client
import json
import os
import sys
import tempfile
import threading
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
TMP = tempfile.mkdtemp()
os.environ.update(HOME=TMP, INSTALLER_HOME=os.path.join(TMP, ".fi"), FIM_TOKEN="link-secret-0123456789abcdef",
                  FIM_PORT="0", FIM_INSTALLER="/bin/true")
sys.path.insert(0, os.path.join(HERE, "..", "lib", "dashboard"))
import server  # noqa: E402
server.print = lambda *a, **k: None   # keep "Signed in…" out of the test report


def make_bench(name, sites=(), apps=("frappe",), password="s3cret-db-pass"):
    b = os.path.join(TMP, name, "frappe-bench")
    for a in apps:
        os.makedirs(os.path.join(b, "apps", a, a), exist_ok=True)
        os.makedirs(os.path.join(b, "apps", a, ".git"), exist_ok=True)
        with open(os.path.join(b, "apps", a, a, "__init__.py"), "w") as f:
            f.write('__version__ = "16.1.0"\n')
        with open(os.path.join(b, "apps", a, ".git", "HEAD"), "w") as f:
            f.write("ref: refs/heads/version-16\n")
    os.makedirs(os.path.join(b, "sites"), exist_ok=True)
    with open(os.path.join(b, "sites", "apps.txt"), "w") as f:
        f.write("\n".join(apps) + "\n")
    with open(os.path.join(b, "sites", "common_site_config.json"), "w") as f:
        json.dump({"webserver_port": 8011, "db_host": "127.0.0.1", "db_port": 3307}, f)
    for s in sites:
        os.makedirs(os.path.join(b, "sites", s), exist_ok=True)
        with open(os.path.join(b, "sites", s, "site_config.json"), "w") as f:
            json.dump({"db_name": "_abc", "db_password": password}, f)
    return os.path.realpath(b)


B1 = make_bench("frappe16", sites=("a.local", "b.local"), apps=("frappe", "erpnext"))
NOTBENCH = os.path.join(TMP, "junk", "frappe-bench")
os.makedirs(NOTBENCH)


class Discovery(unittest.TestCase):
    def test_finds_benches_only(self):
        self.assertIn(B1, server.discover_benches())
        self.assertNotIn(os.path.realpath(NOTBENCH), server.discover_benches())

    def test_summary(self):
        s = server.bench_summary(B1, {})
        self.assertEqual(s["name"], "frappe16")
        self.assertEqual(s["frappe_version"], "16.1.0")
        self.assertEqual(s["frappe_branch"], "version-16")
        self.assertEqual([x["name"] for x in s["sites"]], ["a.local", "b.local"])
        self.assertEqual([x["name"] for x in s["apps"]], ["frappe", "erpnext"])
        self.assertEqual(s["ports"]["web"], 8011)
        self.assertFalse(s["running"])

    def test_never_sends_passwords(self):
        dump = json.dumps(server.bench_summary(B1, {}))
        self.assertNotIn("s3cret-db-pass", dump)

    def test_db_conf_uses_common_host(self):
        c = server.site_db_conf(B1, "a.local")
        self.assertEqual((c["host"], c["port"], c["user"]), ("127.0.0.1", "3307", "_abc"))

    def test_git_remote_hides_tokens(self):
        cfg = os.path.join(B1, "apps", "erpnext", ".git", "config")
        with open(cfg, "w") as f:
            f.write('[remote "upstream"]\n\turl = https://ghp_x@github.com/frappe/erpnext\n')
        self.assertEqual(server.git_remote(os.path.join(B1, "apps", "erpnext")), "https://***@github.com/frappe/erpnext")


class Validation(unittest.TestCase):
    def act(self, **body):
        return server.handle_action(body)

    def test_unknown_bench(self):
        with self.assertRaises(ValueError):
            self.act(action="backup", bench="/etc", site="a.local")

    def test_site_must_exist_and_be_a_name(self):
        for bad in ("../../etc", "x.local", "a.local;rm -rf /", ""):
            with self.assertRaises(ValueError):
                server.validate_site(B1, bad)
        self.assertEqual(server.validate_site(B1, "a.local"), "a.local")

    def test_new_site_name(self):
        for bad in ("nodot", "-x.local", "a b.local", "a.local"):   # a.local exists
            with self.assertRaises(ValueError):
                self.act(action="new_site", bench=B1, name=bad)

    def test_app_specs(self):
        for bad in ("--upload-pack=x", "erp next", "https://x.com/a/b;rm", "$(id)"):
            with self.assertRaises(ValueError):
                self.act(action="install_app", bench=B1, site="a.local", app=bad)
        with self.assertRaises(ValueError):
            self.act(action="install_app", bench=B1, site="a.local", app="hrms", branch="--evil")

    def test_unknown_action(self):
        with self.assertRaises(ValueError):
            self.act(action="drop_site", bench=B1)

    def test_sql_literal(self):
        self.assertEqual(server.sql_literal("a'b\\c"), "'a\\'b\\\\c'")

    def test_jobs_keep_the_terminal_session(self):
        # sudo remembers the password per session: a job must stay in ours.
        server.JOBS.clear()
        j = server.start_job("sid", os.path.realpath(TMP), [sys.executable, "-c", "import os; print(os.getsid(0), os.getpgrp() == os.getpid())"])
        for _ in range(50):
            if j["status"] != "running":
                break
            import time; time.sleep(0.1)
        sid, own_group = j["lines"][0].split()
        self.assertEqual(int(sid), os.getsid(0))
        self.assertEqual(own_group, "True")

    def test_sudo_checked_before_sudo_jobs(self):
        old = server.sudo_ready
        server.sudo_ready = lambda: False
        try:
            if os.geteuid() != 0:
                with self.assertRaises(RuntimeError):
                    self.act(action="repair", bench=B1)
        finally:
            server.sudo_ready = old

    def test_one_action_per_bench(self):
        server.JOBS.clear()
        j = server.start_job("sleep", B1, ["sleep", "2"])
        with self.assertRaises(RuntimeError):
            server.start_job("again", B1, ["true"])
        self.assertEqual(j["status"], "running")


class Http(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.httpd = server.Server(("127.0.0.1", 0), server.Handler)
        server.PORT = cls.httpd.server_address[1]
        threading.Thread(target=cls.httpd.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()

    def req(self, method, path, headers=None, body=None):
        c = http.client.HTTPConnection("127.0.0.1", server.PORT, timeout=5)
        h = {"Host": "127.0.0.1:%d" % server.PORT}
        h.update(headers or {})
        c.request(method, path, body=body, headers=h)
        r = c.getresponse()
        return r.status, dict(r.getheaders()), r.read()

    def signin(self):
        st, h, _ = self.req("GET", "/?token=" + server.TOKEN)
        self.assertEqual(st, 303)
        return h["Set-Cookie"].split(";")[0]

    def test_needs_session(self):
        self.assertEqual(self.req("GET", "/api/state")[0], 401)

    def test_wrong_host_refused(self):
        self.assertEqual(self.req("GET", "/", {"Host": "evil.example:80"})[0], 403)

    def test_link_works_once(self):
        link = server.TOKEN
        cookie = self.signin()
        self.assertNotEqual(server.TOKEN, link)
        self.assertEqual(self.req("GET", "/?token=" + link)[0], 403)
        st, _, body = self.req("GET", "/api/state", {"Cookie": cookie})
        self.assertEqual(st, 200)
        self.assertIn(B1, [b["path"] for b in json.loads(body)["benches"]])

    def test_security_headers(self):
        cookie = self.signin()
        _, h, _ = self.req("GET", "/", {"Cookie": cookie})
        self.assertIn("script-src 'self'", h["Content-Security-Policy"])
        self.assertEqual(h["X-Frame-Options"], "DENY")

    def test_cookie_is_httponly_strict(self):
        st, h, _ = self.req("GET", "/?token=" + server.TOKEN)
        self.assertIn("HttpOnly", h["Set-Cookie"])
        self.assertIn("SameSite=Strict", h["Set-Cookie"])

    def test_post_needs_same_origin_json(self):
        cookie = self.signin()
        body = json.dumps({"action": "backup", "bench": "/etc"})
        self.assertEqual(self.req("POST", "/api/action", {"Cookie": cookie, "Content-Type": "application/json"}, body)[0], 403)
        self.assertEqual(self.req("POST", "/api/action", {"Cookie": cookie, "Content-Type": "application/json",
                                                         "Origin": "http://evil.example"}, body)[0], 403)
        origin = "http://127.0.0.1:%d" % server.PORT
        self.assertEqual(self.req("POST", "/api/action", {"Cookie": cookie, "Content-Type": "text/plain",
                                                         "Origin": origin}, body)[0], 415)
        st, _, out = self.req("POST", "/api/action", {"Cookie": cookie, "Content-Type": "application/json",
                                                     "Origin": origin}, body)
        self.assertEqual((st, json.loads(out)["error"]), (400, "unknown bench"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
