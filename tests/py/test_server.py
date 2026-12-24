"""Tests of web/server.py (docs/CONTRACT.md 1, 4, 5): run with python3 -m unittest in tests/py/.
Nothing here needs root, systemd or a network. The root helper is a small fake on a real Unix socket."""
import base64
import contextlib
import hashlib
import http.client
import importlib.util
import json
import os
import pathlib
import re
import secrets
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


def b64(raw):
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


class Key:
    """A browser: makes a key pair and signs like WebCrypto (r and s, 32 bytes each)."""
    def __init__(self):
        self.d = secrets.randbelow(srv.EC_N - 1) + 1
        x, y = srv.ec_mul_add(self.d, srv.EC_G, 0, None)
        self.public = b64(b"\x04" + x.to_bytes(32) + y.to_bytes(32))

    def sign(self, text):
        k = secrets.randbelow(srv.EC_N - 1) + 1
        x = srv.ec_mul_add(k, srv.EC_G, 0, None)[0] % srv.EC_N
        z = int.from_bytes(hashlib.sha256(text.encode()).digest())
        return b64(x.to_bytes(32) + (pow(k, -1, srv.EC_N) * (z + x * self.d) % srv.EC_N).to_bytes(32))


KEY = Key()                             # making one takes a moment; most tests need only one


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
            "run": {"ok": True, "job_id": JOB}, "pin.check": {"ok": True}}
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
        self.cfg.port = self.port       # a device belongs to an address, and the port is part of it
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

    def try_pair(self, code=CODE, **headers):
        return self.rq("POST", "/api/pair", {"code": code, "device": "x", "key": KEY.public}, **headers)

    def pair(self, name="Laptop", code=CODE, key=KEY, **headers):
        self.offer(code)
        s, j = self.rq("POST", "/api/pair", {"code": code, "device": name, "key": key.public}, **headers)
        self.assertEqual(s, 200, j)
        cookie = self.headers["Set-Cookie"].split(";")[0]
        return {"Cookie": cookie, "X-Izz-Csrf": j["csrf"]}, j

    def answer(self, challenge, id_, key=KEY, origin=None):
        return {"challenge": challenge, "signature": key.sign(srv.session_message(origin or f"http://127.0.0.1:{self.port}", id_, challenge))}

    def session(self, who, key=KEY, **headers):
        """What the page does when it opens: ask, sign, get a token."""
        s, j = self.rq("GET", "/api/session", who=who, **headers)
        if "challenge" not in j:
            return s, j
        return self.rq("POST", "/api/session", self.answer(j["challenge"], j["device"]["id"], key), who, **headers)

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
        self.assertEqual(self.rq("POST", "/api/pair", {"code": CODE, "device": "x"})[0], 400)       # no key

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

    def test_silent_connections_do_not_keep_others_out(self):
        idle = [socket.create_connection(("127.0.0.1", self.port)) for _ in range(srv.MAX_THREADS + 8)]
        time.sleep(0.3)
        for _ in range(5):
            t0 = time.time()
            self.assertEqual(self.rq("GET", "/api/session")[0], 200)
            self.assertLess(time.time() - t0, 1)
        for s in idle:
            s.close()

    def test_one_caller_cannot_take_every_thread(self):
        who, _ = self.pair()
        self.status()
        # Complete heads, then a body that never comes: these are not silent any more.
        head = (f"POST /api/pair HTTP/1.1\r\nHost: 127.0.0.1:{self.port}\r\nOrigin: http://127.0.0.1:{self.port}\r\n"
                "Content-Type: application/json\r\nContent-Length: 100\r\n\r\n").encode()
        slow = []
        for _ in range(srv.MAX_THREADS):
            c = socket.create_connection(("127.0.0.1", self.port))
            c.sendall(head)
            slow.append(c)
        time.sleep(0.3)
        self.assertEqual(self.rq("GET", "/api/session")[1]["error"], "SERVER_BUSY")
        self.assertEqual(self.rq("GET", "/api/status", who=who)[0], 200)            # a paired device still gets in
        for c in slow:
            c.close()
        time.sleep(0.3)
        self.assertEqual(self.rq("GET", "/api/session")[0], 200)
        time.sleep(0.2)
        self.assertEqual(self.server.places, {})

    def test_strangers_with_invented_addresses_share_one_limit(self):
        tail = {"Host": TAILNET + ":10443", "Origin": f"https://{TAILNET}:10443"}
        with contextlib.ExitStack() as held:
            for i in range(srv.UNPAIRED):
                held.enter_context(self.server.place(f"tailnet 100.64.0.{i}", False))
            self.assertEqual(self.rq("GET", "/api/session", **tail, X_Forwarded_For="100.64.9.9")[0], 503)
        self.assertEqual(self.rq("GET", "/api/session", **tail, X_Forwarded_For="100.64.9.9")[0], 200)

    def test_invented_addresses_do_not_fill_the_memory(self):
        for i in range(srv.MAX_CALLERS + 50):
            with contextlib.suppress(srv.Refuse):
                self.server.allow(("wrong code", i), 5)
        self.server.allow(("device", True), 1)              # those who are paired keep a count of their own
        self.assertLessEqual(len(self.server.hits), srv.MAX_CALLERS + 2)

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
        for path in ("/api/plan", "/api/run", "/api/session", "/api/devices/revoke", "/api/logout"):
            self.assertEqual(self.rq("POST", path)[0], 401, path)
        self.assertEqual(self.helper.seen, [])

    def test_pair_and_session(self):
        who, j = self.pair("  Máy của\\Đạt\n<b>  ")
        self.assertTrue(j["paired"])
        s, j = self.rq("GET", "/api/session", who=who)
        self.assertEqual((s, j["paired"], j["pin_set"], j["device"]["name"]), (200, True, True, "Máy của Đạt <b>"))
        self.assertEqual(j["csrf"], who["X-Izz-Csrf"])

    def test_code_may_be_typed_loosely(self):
        self.offer()
        self.assertEqual(self.try_pair(" " + CODE.lower().replace("-", " "))[0], 200)

    def test_code_works_once_even_after_a_restart(self):
        self.pair()
        self.assertEqual(self.try_pair()[0], 403)
        self.restart()
        self.assertEqual(self.try_pair()[0], 403)

    def test_two_requests_at_once_pair_one_device(self):
        self.offer()
        out = []
        port = self.port

        def go():
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
            c.request("POST", "/api/pair", json.dumps({"code": CODE, "device": "x", "key": KEY.public}), {"Origin": f"http://127.0.0.1:{port}", "Content-Type": "application/json"})
            out.append(c.getresponse().status)
            c.close()
        ts = [threading.Thread(target=go) for _ in range(8)]
        for t in ts:
            t.start()
        for t in ts:
            t.join()
        self.assertEqual(sorted(out), [200] + [403] * 7)

    def test_expired_missing_or_too_long_lived_code(self):
        ask = lambda: self.try_pair()[0]
        self.assertEqual(ask(), 403)
        self.offer(ttl=-1)
        self.assertEqual(self.try_pair()[1]["error"], "CODE_EXPIRED")
        self.assertEqual(self.try_pair("GUESS")[1]["error"], "CODE_WRONG")   # a guesser learns nothing
        self.offer(ttl=86400)
        self.assertEqual(ask(), 403)
        for broken in ("", "[]", '{"code_sha256": 5, "expires_at": "x"}', '{"code_sha256": "", "expires_at": 9e99}'):
            with open(self.cfg.pair, "w") as f:
                f.write(broken)
            self.assertEqual(ask(), 403)

    def test_wrong_codes_never_lock_out_the_owner(self):
        self.offer()
        got = [self.try_pair(f"WRONG{i}")[1]["error"] for i in range(srv.WRONG_PER_MINUTE + 3)]
        self.assertEqual(got, ["CODE_WRONG"] * srv.WRONG_PER_MINUTE + ["SLOW_DOWN"] * 3)
        # Somebody else is not held back, and the right code passes even from the busy address.
        tail = {"Host": TAILNET + ":10443", "Origin": f"https://{TAILNET}:10443"}
        self.assertEqual(self.try_pair("WRONG", **tail, X_Forwarded_For="100.64.0.7")[1]["error"], "CODE_WRONG")
        self.assertEqual(self.try_pair()[0], 200)

    def test_only_a_real_public_key_is_accepted(self):
        self.offer()
        raw = base64.urlsafe_b64decode(KEY.public + "=")
        for key in ("", None, 5, "x" * 87, b64(b"\x04" + b"\0" * 64), b64(raw[:-1] + bytes([raw[-1] ^ 1])), b64(b"\x02" + raw[1:]), KEY.public + "=",
                    b64(b"\x04" + (int.from_bytes(raw[1:33]) + srv.EC_P).to_bytes(33)[-32:] + raw[33:])):
            with self.subTest(key=key):
                self.assertEqual(self.rq("POST", "/api/pair", {"code": CODE, "device": "x", "key": key})[0], 400)
        self.assertEqual(self.try_pair()[0], 200)       # and the code was not used up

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
            _, other = self.pair("b", "CODE-B")
            who, j = self.pair()
            self.rq("POST", "/api/devices/revoke", {"id": other["device"]["id"], "pin": "428193"}, who)
            self.rq("POST", "/api/plan", {"action": "disk.clean", "args": {}}, who)
            self.rq("POST", "/api/run", {"plan_id": PLAN, "pin": "428193"}, who)
        raw = pathlib.Path(self.cfg.db).read_bytes() + "\n".join(log.output).encode()
        for secret in (who["Cookie"].split("=")[1], j["csrf"], CODE, "428193"):
            self.assertNotIn(secret.encode(), raw)
        self.assertEqual(os.stat(self.cfg.db).st_mode & 0o077, 0)


class Sessions(Base):
    def test_cookie_alone_is_not_enough(self):
        # Cookies ignore the port, so Immich on the same name receives this one (W4), and so does
        # whatever answers on our port while we are off (C1).
        who, me = self.pair()
        self.status()
        only = {"Cookie": who["Cookie"]}
        s, j = self.rq("GET", "/api/session", who=only)
        self.assertEqual((s, set(j), j["paired"]), (200, {"paired", "challenge", "device"}, False))
        self.assertIsNone(self.headers["Set-Cookie"])
        self.assertEqual(self.rq("GET", "/api/status", who=only)[0], 403)
        for signature in ("", None, "A" * 86, b64(b"\0" * 64), Key().sign(srv.session_message(f"http://127.0.0.1:{self.port}", me["device"]["id"], j["challenge"]))):
            c = self.rq("GET", "/api/session", who=only)[1]["challenge"]
            self.assertEqual(self.rq("POST", "/api/session", {"challenge": c, "signature": signature}, only)[0], 401)

    def test_an_answer_is_good_once_for_one_challenge_device_and_address(self):
        who, me = self.pair()
        b, other = self.pair("b", "CODE-B")
        id_, ask = me["device"]["id"], lambda: self.rq("GET", "/api/session", who={"Cookie": who["Cookie"]})[1]["challenge"]
        post = lambda body, cookie=who: self.rq("POST", "/api/session", body, {"Cookie": cookie["Cookie"]})[0]
        good = self.answer(ask(), id_)
        self.assertEqual((post(good), post(good)), (200, 401))
        self.assertEqual(post(self.answer(ask(), id_, origin=f"http://localhost:{self.port}")), 401)
        self.assertEqual(post(self.answer(ask(), other["device"]["id"])), 401)
        self.assertEqual(post(self.answer(ask(), other["device"]["id"]), b), 401)   # asked for one device, used for another
        self.assertEqual(post(self.answer("made-up", id_)), 401)
        late = self.answer(ask(), id_)
        self.clock += srv.CHALLENGE_LIFE + 1
        self.assertEqual(post(late), 401)
        early = self.answer(ask(), id_)
        self.restart()                                                              # what was collected while we ran is worthless later
        self.assertEqual(post(early), 401)

    def test_a_device_belongs_to_the_address_where_it_was_paired(self):
        who, _ = self.pair()
        there = {"Host": f"localhost:{self.port}", "Origin": f"http://localhost:{self.port}"}
        self.assertEqual(self.rq("GET", "/api/session", who=who, Host=there["Host"]), (200, {"paired": False}))
        self.assertEqual(self.rq("POST", "/api/plan", {"action": "disk.clean", "args": {}}, who | there)[0], 401)

    def test_a_restart_ends_every_token(self):
        # The page keeps sending its token while something else answers on our port.
        who, _ = self.pair()
        self.restart()
        self.assertEqual(self.rq("GET", "/api/status", who=who)[1]["error"], "CSRF")

    def test_another_cookie_of_the_same_name_does_not_get_in_the_way(self):
        who, _ = self.pair()
        who["Cookie"] = "a=b; izz=planted; " + who["Cookie"]
        self.assertTrue(self.session(who)[1]["paired"])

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
        s, j = self.session(who)
        self.assertNotEqual(j["csrf"], who["X-Izz-Csrf"])
        self.assertEqual(self.rq("GET", "/api/status", who=who | {"X-Izz-Csrf": j["csrf"]})[0], 200)

    def test_unused_device_is_forgotten(self):
        who, _ = self.pair()
        self.clock += srv.DEVICE_IDLE + 1
        self.assertEqual(self.rq("GET", "/api/session", who=who), (200, {"paired": False}))

    def test_device_survives_a_restart_of_the_web_server(self):
        who, _ = self.pair()
        self.restart()
        self.assertTrue(self.session(who)[1]["paired"])

    def test_revoke(self):
        a, ja = self.pair("a", "CODE-A")
        b, jb = self.pair("b", "CODE-B")
        s, j = self.rq("GET", "/api/devices", who=a)
        self.assertEqual([(d["name"], d["current"]) for d in j["devices"]], [("a", True), ("b", False)])
        self.assertEqual(set(j["devices"][0]), {"id", "name", "last_seen", "current"})
        self.assertEqual(self.rq("POST", "/api/devices/revoke", {"id": "nope"}, a)[0], 400)
        # Removing another device needs the PIN, checked by the root helper; without it nothing changes.
        self.helper.answer["pin.check"] = {"ok": False, "error": "PIN_WRONG", "message": T}
        self.assertEqual(self.rq("POST", "/api/devices/revoke", {"id": jb["device"]["id"], "pin": "111222"}, a)[0], 403)
        self.helper.answer["pin.check"] = b"nonsense"
        self.assertEqual(self.rq("POST", "/api/devices/revoke", {"id": jb["device"]["id"]}, a)[0], 503)
        self.assertEqual(self.helper.seen[-1], {"op": "pin.check"})
        self.assertEqual(self.rq("GET", "/api/devices", who=b)[0], 200)
        self.helper.answer["pin.check"] = {"ok": True}
        self.assertEqual(self.rq("POST", "/api/devices/revoke", {"id": jb["device"]["id"], "pin": "428193"}, a)[0], 200)
        self.assertEqual(self.helper.seen[-1], {"op": "pin.check", "pin": "428193"})
        self.assertEqual(self.rq("GET", "/api/devices", who=b)[0], 401)
        self.restart()
        self.assertEqual(self.rq("GET", "/api/session", who=b), (200, {"paired": False}))
        self.assertTrue(self.session(a)[1]["paired"])
        self.helper.answer["pin.check"] = {"ok": False, "error": "PIN_WRONG", "message": T}
        a["X-Izz-Csrf"] = self.session(a)[1]["csrf"]
        self.assertEqual(self.rq("POST", "/api/devices/revoke", {"id": ja["device"]["id"]}, a)[0], 200)     # itself: no PIN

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

    def test_secrets_are_hidden_in_every_text(self):
        who, _ = self.pair()
        hid = {"vi": "DB_PASSWORD=hunter2 với dấu cách", "en": "postgres://immich:hunter2@db/x"}
        self.job(state="failed", ended_at=int(self.clock), title=hid, events=[
            {"t": 1, "type": "result", "state": "failed", "title": hid, "detail": hid},
            {"t": 1, "type": "measure", "label": T, "before": "Authorization: Bearer hunter2", "after": "ok"},
            {"t": 1, "type": "steps", "steps": [{"id": "a", "title": hid, "check": T}]}])
        self.status(issues=[{"code": "X", "title": T, "evidence": [{"label": T, "value": "token: hunter2"}], "tech": "a\nsecret = 'hunter2'\nb",
                             "guide": {"text": hid, "command": "x --password hunter2"}}], links=[{"id": "immich", "url": "https://u:hunter2@h/"}])
        self.helper.answer["plan"]["plan"] |= {"title": hid, "warnings": [hid]}
        for method, path, body in (("GET", f"/api/jobs/{JOB}?offset=0", None), ("GET", "/api/jobs/current", None), ("GET", "/api/status", None),
                                   ("POST", "/api/plan", {"action": "disk.clean", "args": {}}), ("GET", "/api/activity", None)):
            s, j = self.rq(method, path, body, who)
            self.assertEqual(s, 200, path)
            self.assertNotIn("hunter2", json.dumps(j), path)
        self.helper.answer["plan"] = {"ok": False, "error": "FAILED", "message": hid}
        self.assertNotIn("hunter2", json.dumps(self.rq("POST", "/api/plan", {"action": "disk.clean", "args": {}}, who)[1]))
        self.assertIn("\nb", self.rq("GET", "/api/status", who=who)[1]["issues"][0]["tech"])

    def test_the_same_secrets_as_the_report_and_no_more(self):
        for text, secret in (("password: a b c", "b c"), ("password='a b' next", "a b"), ('{"client_secret":"q\\"w"}', "w"), ("x?key=abc&y=1", "abc"), ("/share/AbCd123", "AbCd"),
                             ("rediss://:p@ss@h:1", "p@ss"), ("Cookie: a=1; b=2", "b=2"), ("X-API-KEY abc", "abc"), ("tskey-auth-k1", "k1"), ("secret=" + "x" * 5000, "xx"),
                             ('password="a ' + "b " * 3000, "b b")):
            self.assertNotIn(secret, srv.redact(text), text[:60])
        for text in ("Đặt mã PIN bằng: sudo izz-immich web pin-reset", "https://login.tailscale.com/a/123", "/usr/share/doc/x", "http://192.168.1.5:2283",
                     "me@example.com", "Khoá Tailscale sắp hết hạn", "https://photos.example.ts.net", "a\n\nb"):
            self.assertEqual(srv.redact(text), text)
        self.assertEqual(srv.redact_all({"db_password": "a", "n": 5, "x": [None, True, {"token": 7}]}), {"db_password": "***", "n": 5, "x": [None, True, {"token": 7}]})

    def test_no_text_keeps_the_patterns_busy(self):
        for text in ("password" * 500, "key=" * 1000, 'key="' * 800, "a" * 4000, "http://" + "a" * 4000, "http://" * 570, "key \\" * 800, "postgres://" * 360, "a@" * 2000, "token " * 660):
            t0 = time.process_time()
            srv.redact(text)
            self.assertLess(time.process_time() - t0, 0.3, text[:20])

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
        who["X-Izz-Csrf"] = self.session(who)[1]["csrf"]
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
                           ("/api/run", {"plan_id": 5}), ("/api/run", {}), ("/api/devices/revoke", {"id": 5})):
            with self.subTest(body=body):
                self.assertEqual(self.rq("POST", path, body, who)[0], 400)
        self.assertEqual(self.helper.seen, [])

    def test_the_page_cannot_set_a_pin(self):
        who, _ = self.pair()
        self.helper.seen.clear()
        self.assertEqual(self.rq("POST", "/api/pin", {"pin": "428193"}, who)[0], 404)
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


class Port(Base):
    """N1: the port must never be free, and if it was, nobody stays paired."""
    def test_off_answers_with_a_notice_and_nothing_else(self):
        who, _ = self.pair()
        self.status()
        self.cfg.off = True
        self.restart()
        s, body = self.rq("GET", "/", who=who)
        self.assertEqual((s, "sudo izz-immich web on" in body.decode()), (200, True))
        self.assertNotIn(b"<script", body)
        self.assertIsNone(self.headers["Set-Cookie"])
        self.assertIn("script-src 'none'", self.headers["Content-Security-Policy"])
        for method, path in (("GET", "/api/session"), ("GET", "/api/status"), ("POST", "/api/session"), ("POST", "/api/pair"), ("POST", "/api/plan"), ("GET", "/api/x")):
            s, j = self.rq(method, path, who=who)
            self.assertEqual((s, j["error"]), (503, "OFF"), path)
            self.assertIsNone(self.headers["Set-Cookie"])
        self.assertEqual(self.rq("GET", "/", Host="evil.example")[0], 421)
        self.assertIn(b"unregister", self.rq("GET", "/sw.js", Service_Worker="script")[1])
        self.cfg.off = False
        self.restart()
        self.assertTrue(self.session(who)[1]["paired"])

    def test_a_port_that_was_taken_ends_every_device_once(self):
        a, _ = self.pair("a", "CODE-A")
        b, _ = self.pair("b", "CODE-B")
        srv.mark_taken(self.cfg)
        with self.assertLogs("izz-web", "WARNING"):
            self.restart()
        for who in (a, b):
            self.assertEqual(self.rq("GET", "/api/session", who=who), (200, {"paired": False}))
        self.assertFalse(os.path.exists(srv.taken_file(self.cfg)))
        c, _ = self.pair("c", "CODE-C")
        self.restart()
        self.assertTrue(self.session(c)[1]["paired"])
        c["X-Izz-Csrf"] = self.session(c)[1]["csrf"]
        self.assertIn("the port of this page was not ours", json.dumps(self.rq("GET", "/api/activity", who=c)[1]))

    def test_the_note_stays_until_the_devices_are_gone_on_disk(self):
        self.pair()
        srv.mark_taken(self.cfg)
        real, srv.Store.flush = srv.Store.flush, lambda store: False
        try:
            self.restart()
        finally:
            srv.Store.flush = real
        self.assertTrue(os.path.exists(srv.taken_file(self.cfg)))
        self.assertEqual(self.server.store.devices, {})

    def test_the_note_also_ends_devices_that_could_not_be_read(self):
        a, _ = self.pair()
        srv.mark_taken(self.cfg)
        real = srv.Store.load
        def broken(store):
            raise srv.sqlite3.OperationalError("database is locked")
        srv.Store.load = broken
        try:
            self.restart()
        finally:
            srv.Store.load = real
        self.restart()
        self.assertEqual(self.rq("GET", "/api/session", who=a), (200, {"paired": False}))

    def test_devices_of_an_old_port_are_removed_those_of_the_tailnet_stay(self):
        self.pair("a", "CODE-A")
        self.pair("phone", "CODE-B", Host=TAILNET + ":10443", Origin=f"https://{TAILNET}:10443")
        old, self.port = self.port, 0
        self.restart()
        self.assertNotEqual(self.port, old)
        self.assertEqual([d["name"] for d in self.server.store.devices.values()], ["phone"])


class Signatures(unittest.TestCase):
    PUBLIC = ("60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6", "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299")
    SIGNED = ("EFD48B2AACB6A8FD1140DD9CD45E81D69D2C877B56AAF991C34D0EA84EAF3716", "F7CB1C942D657C41D436C7A1B6E29F65F3E900DBB9AFF4064DC4AB2F843ACDA8")

    def test_known_answer(self):        # RFC 6979, A.2.5, SHA-256, "sample"
        key, sig = b64(bytes.fromhex("04" + "".join(self.PUBLIC))), bytes.fromhex("".join(self.SIGNED))
        self.assertTrue(srv.signed(key, "sample", b64(sig)))
        self.assertFalse(srv.signed(key, "Sample", b64(sig)))
        for i in (0, 31, 32, 63):
            self.assertFalse(srv.signed(key, "sample", b64(sig[:i] + bytes([sig[i] ^ 1]) + sig[i + 1:])))
        zero, n = b"\0" * 32, srv.EC_N.to_bytes(32)
        for bad in (zero + sig[32:], sig[:32] + zero, n + sig[32:], sig[:32] + n, zero * 2, sig[:-1], sig + b"x"):
            self.assertFalse(srv.signed(key, "sample", b64(bad)))

    @unittest.skipUnless(shutil.which("openssl"), "needs openssl")
    def test_against_openssl(self):
        with tempfile.TemporaryDirectory() as t:
            run = lambda *a, **k: subprocess.run(["openssl", *a], cwd=t, check=True, capture_output=True, **k).stdout
            run("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", "k")
            key = b64(run("ec", "-in", "k", "-pubout", "-outform", "DER")[-65:])
            for i in range(12):
                der = run("dgst", "-sha256", "-sign", "k", input=f"text {i}".encode())
                size = der[3]
                r, s = der[4:4 + size], der[6 + size:]
                raw = b64(int.from_bytes(r).to_bytes(32) + int.from_bytes(s).to_bytes(32))
                self.assertTrue(srv.signed(key, f"text {i}", raw))
                self.assertFalse(srv.signed(key, f"text {i + 1}", raw))


class Activation(unittest.TestCase):
    """The port is held by systemd, so that nobody can take it while the page restarts."""
    MAIN = ("import importlib.util, sys; s = importlib.util.spec_from_file_location('m', sys.argv[1]); m = importlib.util.module_from_spec(s); sys.modules['m'] = m; "
            "s.loader.exec_module(m); x = m.make_server(m.Config(port=int(sys.argv[2]), db=sys.argv[3])); x.handle_request(); __import__('time').sleep(1)")

    def start(self, listener, port, **env):
        """Like systemd: the socket is descriptor 3."""
        d = tempfile.mkdtemp(prefix="izz13-")
        self.addCleanup(shutil.rmtree, d)
        pid = os.fork()
        if not pid:
            try:
                os.dup2(listener.fileno(), 3)
                os.set_inheritable(3, True)
                os.dup2(os.open(d + "/err", os.O_WRONLY | os.O_CREAT), 2)
                os.execve(sys.executable, [sys.executable, "-I", "-c", self.MAIN, str(SERVER), str(port), d + "/web.db"],
                          {"LISTEN_PID": str(os.getpid()), "LISTEN_FDS": "1"} | env)
            finally:
                os._exit(99)
        return pid, d + "/err"

    def listener(self, address="127.0.0.1"):
        s = socket.create_server((address, 0))
        self.addCleanup(s.close)
        return s

    def test_uses_the_socket_of_systemd_and_leaves_it_open(self):
        s = self.listener()
        port = s.getsockname()[1]
        for _ in range(2):              # the second round is the restart: a request in between waits, it is not refused
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
            c.request("GET", "/api/session")
            pid, err = self.start(s, port)
            self.assertEqual(json.loads(c.getresponse().read()), {"paired": False})
            self.assertEqual(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]), 0, open(err).read())
            c.close()

    def test_another_kind_of_socket_is_refused(self):
        s = self.listener()
        port = s.getsockname()[1]
        for listener, want, env in ((s, port + 1, {}), (self.listener("0.0.0.0"), None, {}), (s, port, {"LISTEN_FDS": "2"})):
            pid, err = self.start(listener, want or listener.getsockname()[1], **env)
            self.assertEqual(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]), 1)
            self.assertIn("OSError", open(err).read())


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
