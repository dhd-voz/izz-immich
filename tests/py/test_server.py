"""Tests of web/server.py (docs/CONTRACT.md 1, 4, 5): run with python3 -m unittest in tests/py/.
Nothing here needs root, systemd or a network. The root helper is a small fake on a real Unix socket."""
import base64
import hashlib
import http.client
import importlib.util
import json
import os
import pathlib
import re
import shutil
import socket
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
SERVER = ROOT / "web" / "server.py"
spec = importlib.util.spec_from_file_location("izz_server", SERVER)
srv = importlib.util.module_from_spec(spec)
sys.modules["izz_server"] = srv
spec.loader.exec_module(srv)

CODE = "ABCD-EFGH-IJKL-MNOP-QRST-UVWX-YZ"
TAILNET = "photos.example.ts.net"
JOB = "20261223-aaaa0001"
PLAN = "p" * 32
T = {"vi": "Dọn ổ", "en": "Clean"}
PAGE = "<!DOCTYPE html><html><head><style>\nb{color:red}\n</style></head><body><script>\nlet a = '<b>&amp;';\n</script></body></html>\n"


class FakeHelper(threading.Thread):
    """Answers like the root helper; records what the web server sent."""
    def __init__(self, path):
        super().__init__(daemon=True)
        self.seen, self.answer = [], {}
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.bind(path)
        self.sock.listen(8)
        self.start()

    def run(self):
        while True:
            try:
                c, _ = self.sock.accept()
            except OSError:
                return
            with c, c.makefile("rb") as f:
                req = json.loads(f.readline())
                self.seen.append(req)
                out = self.answer.get(req["op"], {"ok": False, "error": "UNKNOWN_OP", "message": T})
                try:
                    c.sendall((out if isinstance(out, bytes) else json.dumps(out).encode()) + b"\n")
                except OSError:
                    pass


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="izz13-")
        self.addCleanup(shutil.rmtree, self.dir)
        p = lambda *a: os.path.join(self.dir, *a)
        for d in ("run", "jobs", "db"):
            os.mkdir(p(d))
        with open(p("index.html"), "w") as f:
            f.write(PAGE)
        self.clock = time.time()
        self.cfg = srv.Config(port=0, tailnet=TAILNET, status=p("run", "status.json"), pair=p("run", "pair.json"),
                              helper=p("run", "helper.sock"), jobs=p("jobs"), history=p("history.db"),
                              history_module=p("history.py"), db=p("db", "web.db"), index=p("index.html"), now=lambda: self.clock)
        self.helper = FakeHelper(self.cfg.helper)
        self.addCleanup(self.helper.sock.close)
        self.helper.answer = {
            "pin.status": {"ok": True, "set": True, "locked_until": 0},
            "plan": {"ok": True, "plan_id": PLAN, "expires_at": int(self.clock) + 300,
                     "plan": {"action": "disk.clean", "risk": "medium", "title": T, "changes": [], "warnings": [], "minutes": 1}},
            "run": {"ok": True, "job_id": JOB}, "pin.set": {"ok": True}}
        self.good_plan = self.helper.answer["plan"]
        self.serve()

    def serve(self):
        self.server = srv.make_server(self.cfg)
        self.port = self.server.server_address[1]
        t = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        t.start()
        self.addCleanup(self.stop, self.server, t)

    @staticmethod
    def stop(server, thread):
        server.shutdown()
        server.server_close()
        thread.join()

    def restart(self):
        self.server.shutdown()
        self.server.server_close()
        self.serve()

    # ---- helpers of the tests ----
    def rq(self, method, path, body=None, who=None, raw=None, **headers):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        h = {"Host": f"127.0.0.1:{self.port}"}
        if method == "POST":
            h |= {"Origin": f"http://127.0.0.1:{self.port}", "Content-Type": "application/json"}
        h |= who or {}
        h |= {k.replace("_", "-"): v for k, v in headers.items()}
        h = {k: v.encode() if isinstance(v, str) else v for k, v in h.items() if v is not None}
        data = raw if raw is not None else json.dumps(body if body is not None else {}) if method == "POST" else None
        try:
            c.request(method, path, data, h)
            r = c.getresponse()
            text = r.read()
        finally:
            c.close()
        self.headers = r.headers
        try:
            return r.status, json.loads(text)
        except ValueError:
            return r.status, text

    def offer(self, code=CODE, ttl=600):
        """What `izz-immich web pair` writes as root."""
        raw = re.sub(r"[\s-]", "", code).upper()
        with open(self.cfg.pair, "w") as f:
            json.dump({"code_sha256": hashlib.sha256(raw.encode()).hexdigest(), "expires_at": self.clock + ttl}, f)

    def pair(self, name="Laptop", code=CODE, **headers):
        self.offer(code)
        s, j = self.rq("POST", "/api/pair", {"code": code, "device": name}, **headers)
        self.assertEqual(s, 200, j)
        cookie = self.headers["Set-Cookie"].split(";")[0]
        return {"Cookie": cookie, "X-Izz-Key": j["key"], "X-Izz-Csrf": j["csrf"]}, j

    def job(self, jid=JOB, events=(), **kw):
        d = os.path.join(self.cfg.jobs, jid)
        os.makedirs(d, exist_ok=True)
        j = {"id": jid, "action": "disk.clean", "args": {}, "device": "", "title": T, "risk": "medium",
             "state": "running", "started_at": int(self.clock), "ended_at": None} | kw
        with open(os.path.join(d, "job.json"), "w") as f:
            json.dump(j, f)
        with open(os.path.join(d, "events.jsonl"), "ab") as f:
            for e in events:
                f.write(e if isinstance(e, bytes) else json.dumps(e).encode() + b"\n")
        return j

    def status(self, **kw):
        with open(self.cfg.status, "w") as f:
            json.dump({"schema": 1, "measured_at": int(self.clock), "overall": "ok", "issues": []} | kw, f)


class Boundary(Base):
    def test_unknown_host_is_refused_before_anything_else(self):
        for host in ("evil.example", f"evil.example:{self.port}", "127.0.0.1", f"127.0.0.1:{self.port}.evil.example",
                     TAILNET, TAILNET + ":443", f"user@127.0.0.1:{self.port}", ""):
            for method, path in (("GET", "/"), ("GET", "/api/session"), ("POST", "/api/pair")):
                with self.subTest(host=host, path=path):
                    self.assertEqual(self.rq(method, path, Host=host)[0], 421)

    def test_known_hosts(self):
        for host in (f"127.0.0.1:{self.port}", f"localhost:{self.port}", TAILNET + ":10443"):
            self.assertEqual(self.rq("GET", "/api/session", Host=host), (200, {"paired": False}))

    def test_no_or_two_host_headers_are_refused(self):
        for hosts in ("", f"Host: 127.0.0.1:{self.port}\r\nHost: evil.example\r\n", f"Host: 127.0.0.1:{self.port}\r\nHost: 127.0.0.1:{self.port}\r\n"):
            with socket.create_connection(("127.0.0.1", self.port)) as s, s.makefile("rb") as f:
                s.sendall(f"GET / HTTP/1.1\r\n{hosts}\r\n".encode())
                self.assertIn(b" 421 ", f.readline())

    def test_origin_must_match_exactly(self):
        who, _ = self.pair()
        for origin in (None, "null", "http://evil.example", f"https://127.0.0.1:{self.port}", f"http://localhost:{self.port}",
                       f"http://127.0.0.1:{self.port}/", "http://127.0.0.1", f"http://127.0.0.1:{self.port}.evil.example"):
            with self.subTest(origin=origin):
                s, j = self.rq("POST", "/api/plan", {"action": "disk.clean", "args": {}}, who, Origin=origin)
                self.assertEqual((s, j["error"]), (403, "ORIGIN"))
        self.assertEqual([r for r in self.helper.seen if r["op"] == "plan"], [])

    def test_get_from_another_site_is_refused(self):
        who, _ = self.pair()
        self.status()
        self.assertEqual(self.rq("GET", "/api/status", who=who, Origin="http://127.0.0.1:2283")[0], 403)
        self.assertEqual(self.rq("GET", "/api/status", who=who, Sec_Fetch_Site="same-site")[0], 403)
        self.assertEqual(self.rq("GET", "/api/status", who=who, Sec_Fetch_Site="same-origin")[0], 200)
        self.assertIsNone(self.headers["Access-Control-Allow-Origin"])

    def test_funnel_traffic_is_refused(self):
        s, j = self.rq("GET", "/", Host=TAILNET + ":10443", Tailscale_Funnel_Request="?1")
        self.assertEqual((s, j["error"]), (403, "FUNNEL"))

    def test_listens_on_loopback_only(self):
        self.assertEqual(self.server.server_address[0], "127.0.0.1")
        self.assertFalse({"bind", "host", "listen"} & set(srv.Config.__dataclass_fields__))

    def test_path_traversal_and_unknown_paths(self):
        who, _ = self.pair()
        with open(os.path.join(self.dir, "job.json"), "w") as f:
            f.write('{"secret": 1}')
        for path in ("/../../etc/passwd", "/%2e%2e/%2e%2e/etc/passwd", "/server.py", "/api/jobs/..", "/api/jobs/../run/pair.json",
                     "/api/jobs/%2e%2e", "/api/jobs/..%2f..", "/api/jobs/a%00b", "//evil.example/", "/api", "/api/jobs/" + "a" * 200):
            with self.subTest(path=path):
                s, j = self.rq("GET", path, who=who)
                self.assertEqual(s, 404, j)
                self.assertNotIn("secret", str(j))

    def test_a_job_folder_that_is_a_link_is_not_followed(self):
        who, _ = self.pair()
        self.job()
        os.unlink(os.path.join(self.cfg.jobs, JOB, "job.json"))
        os.symlink(self.cfg.pair, os.path.join(self.cfg.jobs, JOB, "job.json"))
        self.assertEqual(self.rq("GET", f"/api/jobs/{JOB}?offset=0", who=who)[0], 404)

    def test_other_methods_are_refused(self):
        for m in ("PUT", "DELETE", "OPTIONS", "HEAD", "TRACE"):
            self.assertEqual(self.rq(m, "/")[0], 501)
            self.assertIsNone(self.headers["Access-Control-Allow-Origin"])


class Limits(Base):
    def test_oversized_requests(self):
        self.assertEqual(self.rq("POST", "/api/pair", raw="x" * 9000)[0], 413)
        self.assertEqual(self.rq("GET", "/", X_Big="x" * 20000)[0], 431)
        self.assertEqual(self.rq("GET", "/" + "x" * 20000)[0], 431)

    def test_malformed_bodies(self):
        for raw in ("", "[]", "null", "{", '"x"', "[" * 5000, '{"a": NaN}', b"\xff\xfe"):
            with self.subTest(raw=raw[:5]):
                self.assertEqual(self.rq("POST", "/api/pair", raw=raw)[0], 400)
        self.assertEqual(self.rq("POST", "/api/pair", Content_Type="text/plain")[0], 400)
        self.assertEqual(self.rq("POST", "/api/pair", raw="{}", Content_Length="-1")[0], 400)

    def test_chunked_bodies_are_refused(self):
        self.assertEqual(self.rq("POST", "/api/pair", raw="{}", Transfer_Encoding="chunked")[0], 400)

    def test_slow_client_is_cut_off_and_others_are_served(self):
        self.server.read_seconds = 0.5
        with socket.create_connection(("127.0.0.1", self.port), timeout=5) as s:
            s.sendall(b"GET / HTTP/1.1\r\n")
            t0, cut = time.time(), False
            while time.time() - t0 < 4 and not cut:     # one byte at a time keeps a plain socket timeout alive for ever
                try:
                    s.sendall(b"X")
                    time.sleep(0.1)
                    s.settimeout(0.01)
                    cut = s.recv(1) == b""
                except TimeoutError:
                    pass
                except OSError:
                    cut = True
            self.assertTrue(cut, "slow connection was never closed")
        self.assertEqual(self.rq("GET", "/api/session")[0], 200)

    def test_number_of_connections_is_limited(self):
        idle = [socket.create_connection(("127.0.0.1", self.port)) for _ in range(srv.MAX_THREADS)]
        time.sleep(0.5)
        with socket.create_connection(("127.0.0.1", self.port), timeout=5) as s, s.makefile("rb") as f:
            self.assertIn(b" 503 ", f.readline())
        for s in idle:
            s.close()
        time.sleep(0.5)
        self.assertEqual(self.rq("GET", "/api/session")[0], 200)

    def test_request_rate_per_device(self):
        who, _ = self.pair()
        ask = lambda: self.rq("POST", "/api/plan", {"action": "disk.clean", "args": {}}, who)[0]
        got = [ask() for _ in range(srv.POSTS_PER_MINUTE + 1)]
        self.assertEqual((set(got[:-1]), got[-1]), ({200}, 429))
        self.clock += 61
        self.assertEqual(ask(), 200)


class Pairing(Base):
    def test_nothing_is_served_before_pairing(self):
        self.status()
        self.job()
        for path in ("/api/status", "/api/history?days=30", "/api/jobs/current", f"/api/jobs/{JOB}?offset=0", "/api/devices", "/api/activity"):
            s, j = self.rq("GET", path)
            self.assertEqual((s, j["error"]), (401, "NOT_PAIRED"), path)
        for path in ("/api/plan", "/api/run", "/api/pin", "/api/devices/revoke", "/api/logout"):
            self.assertEqual(self.rq("POST", path)[0], 401, path)
        self.assertEqual(self.helper.seen, [])

    def test_pair_and_session(self):
        who, j = self.pair("  Máy của Đạt\n<b>  ")
        self.assertTrue(j["paired"])
        s, j = self.rq("GET", "/api/session", who=who)
        self.assertEqual((s, j["paired"], j["pin_set"], j["device"]["name"]), (200, True, True, "Máy của Đạt <b>"))
        self.assertEqual(j["csrf"], who["X-Izz-Csrf"])

    def test_code_may_be_typed_loosely(self):
        self.offer()
        self.assertEqual(self.rq("POST", "/api/pair", {"code": " " + CODE.lower().replace("-", " "), "device": "x"})[0], 200)

    def test_code_works_once_even_after_a_restart(self):
        self.pair()
        self.assertEqual(self.rq("POST", "/api/pair", {"code": CODE, "device": "x"})[0], 403)
        self.restart()
        self.assertEqual(self.rq("POST", "/api/pair", {"code": CODE, "device": "x"})[0], 403)

    def test_two_requests_at_once_pair_one_device(self):
        self.offer()
        out = []
        port = self.port

        def go():
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
            c.request("POST", "/api/pair", json.dumps({"code": CODE, "device": "x"}), {"Origin": f"http://127.0.0.1:{port}", "Content-Type": "application/json"})
            out.append(c.getresponse().status)
            c.close()
        ts = [threading.Thread(target=go) for _ in range(8)]
        for t in ts:
            t.start()
        for t in ts:
            t.join()
        self.assertEqual(sorted(out), [200] + [403] * 7)

    def test_expired_missing_or_too_long_lived_code(self):
        ask = lambda: self.rq("POST", "/api/pair", {"code": CODE, "device": "x"})[0]
        self.assertEqual(ask(), 403)
        self.offer(ttl=-1)
        self.assertEqual(self.rq("POST", "/api/pair", {"code": CODE})[1]["error"], "CODE_EXPIRED")
        self.assertEqual(self.rq("POST", "/api/pair", {"code": "GUESS"})[1]["error"], "CODE_WRONG")   # a guesser learns nothing
        self.offer(ttl=86400)
        self.assertEqual(ask(), 403)
        for broken in ("", "[]", '{"code_sha256": 5, "expires_at": "x"}', '{"code_sha256": "", "expires_at": 9e99}'):
            with open(self.cfg.pair, "w") as f:
                f.write(broken)
            self.assertEqual(ask(), 403)

    def test_five_wrong_codes_cancel_the_code(self):
        self.offer()
        for i in range(5):
            s, j = self.rq("POST", "/api/pair", {"code": f"WRONG{i}", "device": "x"})
            self.assertEqual((s, j["error"]), (403, "CODE_WRONG"))
        s, j = self.rq("POST", "/api/pair", {"code": CODE, "device": "x"})
        self.assertEqual((s, j["error"]), (429, "TOO_MANY_TRIES"))
        self.restart()
        self.assertEqual(self.rq("POST", "/api/pair", {"code": CODE, "device": "x"})[0], 429)
        self.pair(code="A-NEW-CODE-FROM-ROOT")

    def test_cookie_flags(self):
        self.pair()
        c = self.headers["Set-Cookie"]
        self.assertRegex(c, r"^izz=[\w-]{43}; ")
        self.assertIn("HttpOnly", c)
        self.assertIn("SameSite=Strict", c)
        self.assertNotIn("Secure", c)
        self.pair(code="SECOND", Host=TAILNET + ":10443", Origin=f"https://{TAILNET}:10443")
        c = self.headers["Set-Cookie"]
        self.assertRegex(c, r"^__Host-izz=[\w-]{43}; ")
        for flag in ("HttpOnly", "SameSite=Strict", "Secure", "Path=/"):
            self.assertIn(flag, c)
        self.assertNotIn("Domain", c)

    def test_secrets_are_stored_hashed_and_never_logged(self):
        with self.assertLogs("izz-web", "INFO") as log:
            who, j = self.pair()
            self.rq("POST", "/api/pin", {"pin": "428193"}, who)
            self.rq("POST", "/api/plan", {"action": "disk.clean", "args": {}}, who)
            self.rq("POST", "/api/run", {"plan_id": PLAN, "pin": "428193"}, who)
        raw = pathlib.Path(self.cfg.db).read_bytes() + "\n".join(log.output).encode()
        for secret in (who["Cookie"].split("=")[1], j["key"], j["csrf"], CODE, "428193"):
            self.assertNotIn(secret.encode(), raw)
        self.assertEqual(os.stat(self.cfg.db).st_mode & 0o077, 0)


class Sessions(Base):
    def test_cookie_alone_is_not_enough(self):
        # Cookies ignore the port, so Immich on the same name receives this one (W4).
        who, _ = self.pair()
        self.status()
        only = {"Cookie": who["Cookie"]}
        self.assertEqual(self.rq("GET", "/api/session", who=only), (200, {"paired": False}))
        self.assertEqual(self.rq("GET", "/api/status", who=only)[0], 403)
        self.assertEqual(self.rq("GET", "/api/session", who={"X-Izz-Key": who["X-Izz-Key"]}), (200, {"paired": False}))

    def test_another_cookie_of_the_same_name_does_not_get_in_the_way(self):
        who, _ = self.pair()
        who["Cookie"] = "a=b; izz=planted; " + who["Cookie"]
        self.assertTrue(self.rq("GET", "/api/session", who=who)[1]["paired"])

    def test_csrf_is_required_and_belongs_to_the_device(self):
        a, _ = self.pair("a", "CODE-A")
        b, _ = self.pair("b", "CODE-B")
        for token in (None, "", "x", b["X-Izz-Csrf"], "é"):
            s, j = self.rq("POST", "/api/plan", {"action": "disk.clean", "args": {}}, a | {"X-Izz-Csrf": token})
            self.assertEqual((s, j["error"]), (403, "CSRF"), token)

    def test_session_expires_when_idle_and_the_paired_device_renews_it(self):
        who, _ = self.pair()
        self.status()
        for _ in range(3):
            self.clock += srv.SESSION_IDLE - 5
            self.assertEqual(self.rq("GET", "/api/status", who=who)[0], 200)
        self.clock += srv.SESSION_IDLE + 1
        self.assertEqual(self.rq("GET", "/api/status", who=who)[1]["error"], "CSRF")
        s, j = self.rq("GET", "/api/session", who=who)
        self.assertNotEqual(j["csrf"], who["X-Izz-Csrf"])
        self.assertEqual(self.rq("GET", "/api/status", who=who | {"X-Izz-Csrf": j["csrf"]})[0], 200)

    def test_unused_device_is_forgotten(self):
        who, _ = self.pair()
        self.clock += srv.DEVICE_IDLE + 1
        self.assertEqual(self.rq("GET", "/api/session", who=who), (200, {"paired": False}))

    def test_device_survives_a_restart_of_the_web_server(self):
        who, _ = self.pair()
        self.restart()
        self.assertTrue(self.rq("GET", "/api/session", who=who)[1]["paired"])

    def test_revoke(self):
        a, ja = self.pair("a", "CODE-A")
        b, jb = self.pair("b", "CODE-B")
        s, j = self.rq("GET", "/api/devices", who=a)
        self.assertEqual([(d["name"], d["current"]) for d in j["devices"]], [("a", True), ("b", False)])
        self.assertEqual(set(j["devices"][0]), {"id", "name", "last_seen", "current"})
        self.assertEqual(self.rq("POST", "/api/devices/revoke", {"id": "nope"}, a)[0], 400)
        self.assertEqual(self.rq("POST", "/api/devices/revoke", {"id": jb["device"]["id"]}, a)[0], 200)
        self.assertEqual(self.rq("GET", "/api/devices", who=b)[0], 401)
        self.restart()
        self.assertEqual(self.rq("GET", "/api/session", who=b), (200, {"paired": False}))
        self.assertTrue(self.rq("GET", "/api/session", who=a)[1]["paired"])

    def test_damaged_database_is_set_aside(self):
        self.pair()
        self.server.shutdown()
        self.server.server_close()
        with open(self.cfg.db, "wb") as f:
            f.write(b"x" * 4096)
        with self.assertLogs("izz-web", "ERROR"):
            self.serve()
        self.assertTrue(os.path.exists(self.cfg.db + ".damaged"))
        self.pair(code="AFTER")

    def test_logout_clears_the_cookie(self):
        who, _ = self.pair()
        self.assertEqual(self.rq("POST", "/api/logout", {}, who)[0], 200)
        self.assertIn("Max-Age=0", self.headers["Set-Cookie"])
        self.assertEqual(self.rq("GET", "/api/session", who=who), (200, {"paired": False}))

    def test_full_disk_does_not_lock_people_out(self):
        who, _ = self.pair()
        shutil.rmtree(os.path.dirname(self.cfg.db))         # nothing can be written any more
        self.status()
        with self.assertLogs("izz-web", "ERROR"):
            other, _ = self.pair("b", "CODE-B")
            self.assertEqual(self.rq("GET", "/api/status", who=other)[0], 200)
            # Revoking works now, but would come back after a restart: that must be said.
            s, j = self.rq("POST", "/api/logout", {}, who)
        self.assertEqual((s, j["error"]), (503, "NOT_SAVED"))
        self.assertEqual(self.rq("GET", "/api/status", who=who)[0], 401)


class Data(Base):
    def test_page_and_security_headers(self):
        s, body = self.rq("GET", "/")
        self.assertEqual((s, body.decode()), (200, PAGE))
        h = self.headers
        self.assertEqual((h["Cache-Control"], h["X-Content-Type-Options"]), ("no-store", "nosniff"))
        csp = dict(d.strip().split(" ", 1) for d in h["Content-Security-Policy"].split(";"))
        self.assertEqual((csp["default-src"], csp["frame-ancestors"]), ("'self'", "'none'"))
        digest = lambda t: "'sha256-" + base64.b64encode(hashlib.sha256(t.encode()).digest()).decode() + "'"
        self.assertEqual(csp["script-src"], digest("\nlet a = '<b>&amp;';\n"))
        self.assertEqual(csp["style-src"], digest("\nb{color:red}\n"))
        self.assertEqual((csp["img-src"], csp["font-src"]), ("'self' data:", "data:"))
        self.rq("GET", "/api/session")
        self.assertIn("frame-ancestors 'none'", self.headers["Content-Security-Policy"])
        self.assertEqual(self.headers["Cache-Control"], "no-store")
        self.assertNotIn("Python", self.headers["Server"] or "")

    def test_missing_page(self):
        os.unlink(self.cfg.index)
        self.assertEqual(self.rq("GET", "/")[0], 503)

    def test_status_age(self):
        who, _ = self.pair()
        self.status()
        s, j = self.rq("GET", "/api/status", who=who)
        self.assertEqual((s, j["overall"]), (200, "ok")); self.assertIn(j["age_s"], (0, 1, 2))
        self.status(measured_at=int(self.clock) - 500)
        self.assertGreaterEqual(self.rq("GET", "/api/status", who=who)[1]["age_s"], 500)
        self.status(measured_at=int(self.clock) + 5000)     # the clock was moved: must not look fresh
        self.assertGreater(self.rq("GET", "/api/status", who=who)[1]["age_s"], 4000)

    def test_missing_or_broken_status_is_never_ok(self):
        who, _ = self.pair()
        self.assertEqual(self.rq("GET", "/api/status", who=who)[1]["error"], "NO_MEASUREMENT")
        for text in ("", "{", "[]", '{"schema": 2, "measured_at": 1}', '{"schema": 1}', '{"schema": 1, "measured_at": null}', '{"schema":1,"measured_at":true}'):
            with open(self.cfg.status, "w") as f:
                f.write(text)
            self.assertEqual(self.rq("GET", "/api/status", who=who)[0], 503, text)

    def test_jobs(self):
        who, _ = self.pair()
        get = lambda q: self.rq("GET", "/api/jobs/" + q, who=who)
        self.assertEqual(get("current"), (200, {"job": None}))
        self.job("20261222-old00001", state="succeeded", ended_at=int(self.clock) - 3600)
        self.assertEqual(get("current"), (200, {"job": None}))
        self.job("20261222-new00001", state="failed", ended_at=int(self.clock) - 60)
        self.assertEqual(get("current")[1]["job"]["state"], "failed")   # just ended: a reopened page shows the outcome
        self.job(events=[{"t": 1, "type": "steps", "steps": []}, b'{"t": 2, "type": "lo'])
        self.assertEqual(get("current")[1]["job"]["id"], JOB)
        s, j = get(JOB + "?offset=0")
        self.assertEqual([e["t"] for e in j["events"]], [1])            # half a line waits
        self.job(events=[b'g", "line": "x"}\n'])
        s, k = get(f"{JOB}?offset={j['next']}")
        self.assertEqual([(e["t"], e["line"]) for e in k["events"]], [(2, "x")])
        self.assertEqual(get(JOB + "?offset=999999")[0], 400)
        self.assertEqual(get(JOB + "?offset=-1")[0], 400)
        self.assertEqual(get("20261223-none0000?offset=0")[0], 404)

    def test_a_long_log_of_an_ended_job_is_read_to_its_end(self):
        # The page stops asking when a job has ended and an answer brings no more events.
        who, _ = self.pair()
        line = {"t": 1, "type": "log", "line": "x" * 1000}
        self.job(events=[line] * (srv.CHUNK // 1000 + 20) + [{"t": 2, "type": "result", "state": "succeeded"}], state="succeeded")
        s, j = self.rq("GET", f"/api/jobs/{JOB}?offset=0", who=who)
        self.assertNotEqual(j["events"][-1]["t"], 2)
        s, k = self.rq("GET", f"/api/jobs/{JOB}?offset={j['next']}", who=who)
        self.assertEqual(k["events"][-1]["t"], 2)
        s, end = self.rq("GET", f"/api/jobs/{JOB}?offset={k['next']}", who=who)
        self.assertEqual((end["events"], end["next"]), ([], k["next"]))

    def test_long_and_broken_event_lines_never_block_the_log(self):
        who, _ = self.pair()
        self.job(events=[b"x" * (srv.CHUNK + 10) + b"\n", b"not json\n", b"[1]\n", {"t": 9, "type": "result", "state": "failed"}])
        events, at = [], 0
        for _ in range(6):
            j = self.rq("GET", f"/api/jobs/{JOB}?offset={at}", who=who)[1]
            events += j["events"]
            at = j["next"]
        self.assertEqual(events[-1]["t"], 9)
        self.assertTrue(all(isinstance(e, dict) for e in events))
        self.assertGreaterEqual(len(events), 4)                         # what was dropped is mentioned, not hidden

    def test_html_and_secrets_in_the_log(self):
        who, _ = self.pair()
        html = "<img src=x onerror=alert(1)></script>"
        self.job(events=[{"t": 1, "type": "log", "line": html},
                         {"t": 1, "type": "log", "line": 'DB_PASSWORD=hunter2 "apiKey": "abc123" tskey-auth-kXYZ x-api-key: abc123 http://u:hunter2@h/'},
                         {"t": 1, "type": "link", "url": "https://login.tailscale.com/a/123", "title": T}])
        c = http.client.HTTPConnection("127.0.0.1", self.port)
        c.request("GET", f"/api/jobs/{JOB}?offset=0", headers={"Host": f"127.0.0.1:{self.port}"} | who)
        r = c.getresponse()
        raw = r.read()
        c.close()
        self.assertEqual(r.headers["Content-Type"], "application/json; charset=utf-8")
        self.assertNotIn(b"<", raw)
        ev = json.loads(raw)["events"]
        self.assertEqual(ev[0]["line"], html)
        for secret in ("hunter2", "abc123", "tskey-auth"):
            self.assertNotIn(secret, ev[1]["line"])
        self.assertEqual(ev[2]["url"], "https://login.tailscale.com/a/123")

    def test_history(self):
        who, _ = self.pair()
        get = lambda days: self.rq("GET", "/api/history?days=" + days, who=who)
        self.assertEqual(get("30")[0], 503)
        with open(self.cfg.history_module, "w") as f:
            f.write("def history_payload(db, days=30):\n    return {'disk': [], 'nights': [], 'cpu': []}\n")
        empty = {"disk": [], "nights": [], "cpu": []}
        # "cannot be read" and "nothing recorded yet" are different answers.
        self.assertEqual(get("7"), (200, empty | {"readable": False}))
        with open(self.cfg.history, "w") as f:
            f.write("not a database, not a database, not a database")
        self.assertEqual(get("7"), (200, empty | {"readable": False}))
        os.unlink(self.cfg.history)
        con = sqlite3.connect(self.cfg.history)
        for table in srv.HISTORY_TABLES:
            con.execute(f"CREATE TABLE {table}(date, state)")
        con.commit()
        con.close()
        self.assertEqual(get("7"), (200, empty | {"readable": True}))
        for bad in ("0", "x", "99999", "-3"):
            self.assertEqual(get(bad)[0], 400, bad)

    @unittest.skipUnless((ROOT / "web" / "history.py").exists(), "web/history.py is on another branch")
    def test_history_with_the_real_reader(self):
        self.cfg.history_module = str(ROOT / "web" / "history.py")
        who, _ = self.pair()
        s, j = self.rq("GET", "/api/history?days=30", who=who)
        self.assertEqual((s, j["readable"]), (200, False))


class Work(Base):
    def plan(self, who):
        return self.rq("POST", "/api/plan", {"action": "disk.clean", "args": {"items": "images"}}, who)

    def run_it(self, who, **kw):
        return self.rq("POST", "/api/run", {"plan_id": PLAN} | kw, who)

    def test_plan_and_run_go_through_the_helper(self):
        who, me = self.pair("Laptop")
        s, j = self.plan(who)
        self.assertEqual((s, set(j)), (200, {"plan_id", "expires_at", "plan"}))
        self.assertEqual(self.helper.seen[-1], {"op": "plan", "action": "disk.clean", "args": {"items": "images"}, "device": me["device"]["id"]})
        self.assertEqual(self.run_it(who, pin="428193"), (200, {"job_id": JOB}))
        self.assertEqual(self.helper.seen[-1], {"op": "run", "plan_id": PLAN, "pin": "428193", "device": me["device"]["id"]})
        self.job(device=me["device"]["id"])
        self.assertEqual(self.rq("GET", "/api/jobs/current", who=who)[1]["job"]["device"], "Laptop")

    def test_activity_shows_the_verified_outcome(self):
        who, _ = self.pair("Laptop")
        self.plan(who)
        self.run_it(who)
        self.job()
        items = lambda: self.rq("GET", "/api/activity", who=who)[1]["items"]
        self.assertEqual((items()[0]["device"], items()[0]["title"], items()[0]["state"]), ("Laptop", T, "running"))
        self.job(state="verify_failed")
        self.assertEqual(items()[0]["state"], "verify_failed")
        shutil.rmtree(os.path.join(self.cfg.jobs, JOB))                  # old jobs are cleaned up; the outcome stays
        self.restart()
        who["X-Izz-Csrf"] = self.rq("GET", "/api/session", who=who)[1]["csrf"]
        self.assertEqual(items()[0]["state"], "verify_failed")
        self.assertEqual(set(items()[0]), {"at", "device", "title", "state"})
        self.assertIn("Laptop", [i["device"] for i in items()[1:]])      # the pairing itself is on record

    def test_a_vanished_job_is_unknown_not_running(self):
        who, _ = self.pair()
        self.plan(who)
        self.run_it(who)
        self.clock += 120
        self.assertEqual(self.rq("GET", "/api/activity", who=who)[1]["items"][0]["state"], "unknown")

    def test_a_plan_belongs_to_the_device_that_asked_for_it(self):
        a, _ = self.pair("a", "CODE-A")
        b, _ = self.pair("b", "CODE-B")
        self.plan(a)
        s, j = self.run_it(b)
        self.assertEqual((s, j["error"]), (409, "PLAN_EXPIRED"))
        self.assertEqual(self.run_it(a)[0], 200)

    def test_a_wrong_pin_does_not_lose_the_plan(self):
        # Whether the plan is still good is the helper's decision, not ours.
        who, _ = self.pair()
        self.plan(who)
        self.helper.answer["run"] = {"ok": False, "error": "PIN_WRONG", "message": T}
        self.assertEqual(self.run_it(who, pin="428193")[0], 403)
        self.helper.answer["run"] = {"ok": True, "job_id": JOB}
        self.assertEqual(self.run_it(who, pin="428194")[0], 200)

    def test_wrong_types_never_reach_the_helper(self):
        who, _ = self.pair()
        self.helper.seen.clear()
        for path, body in (("/api/plan", {"action": ["disk.clean"], "args": {}}), ("/api/plan", {"action": "sh -c id", "args": {}}),
                           ("/api/plan", {"action": "disk.clean", "args": "x"}), ("/api/plan", {"action": "disk.clean", "args": {"a": {"b": 1}}}),
                           ("/api/plan", {"action": "disk.clean", "args": {}, "cmd": "id"}), ("/api/plan", {"action": "disk.clean\n", "args": {}}),
                           ("/api/run", {"plan_id": 5}), ("/api/run", {}), ("/api/pin", {"pin": "12345"}), ("/api/pin", {"pin": 428193}), ("/api/pin", {"pin": "42819३"})):
            with self.subTest(body=body):
                self.assertEqual(self.rq("POST", path, body, who)[0], 400)
        self.assertEqual(self.helper.seen, [])

    def test_helper_errors_keep_their_meaning(self):
        who, _ = self.pair()
        for code, status in (("BUSY", 409), ("PIN_WRONG", 403), ("PIN_REQUIRED", 403), ("PIN_LOCKED", 429), ("BAD_ARGS", 400), ("PLAN_EXPIRED", 409)):
            self.helper.answer["plan"] = {"ok": False, "error": code, "message": T}
            self.assertEqual(self.plan(who), (status, {"error": code, "message": T}))

    def test_helper_away_or_talking_nonsense(self):
        who, _ = self.pair()
        for answer in (b"", b"nonsense", b"[]", b'{"ok": true}', b"x" * (srv.HELPER_MAX + 10)):
            self.helper.answer["plan"] = answer
            s, j = self.plan(who)
            self.assertEqual((s, j["error"]), (503, "HELPER_DOWN"), answer[:20])
        # Once a run was sent, "nothing happened" would be a guess.
        self.helper.answer["plan"] = self.good_plan
        self.assertEqual(self.plan(who)[0], 200)
        self.helper.answer["run"] = b"nonsense"
        self.assertEqual(self.run_it(who)[1]["error"], "HELPER_TIMEOUT")
        self.helper.answer["pin.status"] = {"ok": False, "error": "X", "message": T}
        self.assertIsNone(self.rq("GET", "/api/session", who=who)[1]["pin_set"])    # not known is not "false"
        self.server.cfg.helper += ".gone"
        self.assertEqual(self.plan(who)[0], 503)


class Process(unittest.TestCase):
    def test_refuses_to_run_as_root_or_in_powerful_groups(self):
        self.assertTrue(srv.too_powerful([0, 1000], []))
        self.assertTrue(srv.too_powerful([1000, 0], []))
        self.assertTrue(srv.too_powerful([1000, 1000], ["docker"]))
        self.assertTrue(srv.too_powerful([1000, 1000], ["sudo"]))
        self.assertFalse(srv.too_powerful([1000, 1000], ["izz-web"]))

    @unittest.skipUnless(os.getuid() == 0, "needs root")
    def test_root_process_exits(self):
        r = subprocess.run([sys.executable, "-I", str(SERVER)], capture_output=True, text=True, timeout=20)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("root", r.stderr)

    def test_it_cannot_run_commands(self):
        text = SERVER.read_text()
        for word in ("subprocess", "os.system", "popen", "os.exec", "eval(", "shell=", "pty."):
            self.assertNotIn(word, text)

    def test_port_from_the_unit_is_checked(self):
        self.assertEqual(srv.port_number("8687"), 8687)
        for bad in ("", "80", "99999", "8687 ", "0.0.0.0:8687", "٨٦٨٧"):
            with self.assertRaises(ValueError):
                srv.port_number(bad)

    def test_tailnet_name_from_the_unit_is_checked(self):
        self.assertEqual(srv.tailnet_name("Photos.Example.ts.net."), "photos.example.ts.net")
        self.assertEqual(srv.tailnet_name(""), "")
        for bad in ("evil.example", "a.ts.net:443", "*.ts.net", "x y.ts.net", "a.ts.net\nb"):
            with self.assertRaises(ValueError):
                srv.tailnet_name(bad)


if __name__ == "__main__":
    unittest.main()
