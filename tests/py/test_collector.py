"""Tests for web/collector.py and web/history.py. A fake `izz-immich` and a fake
alert server stand in for the machine; nothing leaves this host."""
import io
import json
import os
import sqlite3
import stat
import sys
import tempfile
import threading
import time
import unittest
from contextlib import redirect_stderr, redirect_stdout
from http.server import BaseHTTPRequestHandler, HTTPServer
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "web"))
import collector  # noqa: E402
import history    # noqa: E402

NOW = 1798000000


def T(s):
    return {"vi": s, "en": s}


def issue(code, severity="critical", part="disk"):
    return {"code": code, "severity": severity, "part": part, "title": T("secret-host 192.168.1.9 /srv/family.jpg")}


def status(at=NOW, issues=(), **over):
    d = {"schema": 1, "measured_at": at, "tool_version": "4.0.0", "installed": True, "overall": "ok",
         "host": {"name": "secret-host"},
         "parts": {p: {"state": "ok", "fact": T("x")} for p in ("phone", "net", "immich", "disk", "backup")},
         "metrics": {"cpu_pct": 7, "ram_used_gb": 5.1, "temp_c": None, "disk_free_gb": 214, "backup_free_gb": 900},
         "immich": None,
         "backup": {"enabled": True, "sets": []},
         "updates": [], "issues": list(issues), "links": [], "disks": [], "pending": None}
    d.update(over)
    return d


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="t12-")
        self.addCleanup(self.tmp.cleanup)
        d = self.tmp.name
        self.status_path = f"{d}/run/status.json"
        self.db = f"{d}/hist/history.db"
        self.cfg = f"{d}/lib/alerts.json"
        self.state = f"{d}/lib/alert-state.json"
        self.answer = f"{d}/answer"
        self.fake = f"{d}/fake.sh"
        with open(self.fake, "w") as f:
            f.write(f'#!/bin/sh\n[ "$1 $2" = "api status" ] || exit 9\ncat {self.answer}\n'
                    f'[ -f {d}/rc ] && exit "$(cat {d}/rc)"\nexit 0\n')
        os.chmod(self.fake, 0o755)
        self.sent = []
        self.send_ok = True
        self.clock = NOW
        err = redirect_stderr(io.StringIO())
        self.log = err.__enter__()
        self.addCleanup(err.__exit__, None, None, None)

    def say(self, doc):
        with open(self.answer, "w") as f:
            f.write(doc if isinstance(doc, str) else json.dumps(doc))

    def make(self, **kw):
        def send(cfg, text):
            self.sent.append(text)
            return self.send_ok
        kw.setdefault("command", [self.fake, "api", "status"])
        return collector.Collector(status_path=self.status_path, db_path=self.db, alerts_path=self.cfg,
                                   state_path=self.state, send=send, now=lambda: self.clock, **kw)

    def enable(self, **over):
        cfg = {"enabled": True, "ntfy": {"server": "https://ntfy.sh", "topic": "t" * 32}}
        cfg.update(over)
        collector.save_json(self.cfg, cfg)

    def cycle(self, c, issues=(), step=30, **over):
        self.clock += step
        self.say(status(self.clock, issues, **over))
        return c.cycle()


class StatusFile(Base):
    def test_written_0640_atomically(self):
        c = self.make()
        self.assertTrue(self.cycle(c))
        self.assertEqual(json.load(open(self.status_path))["measured_at"], self.clock)
        self.assertEqual(stat.S_IMODE(os.stat(self.status_path).st_mode), 0o640)
        self.assertEqual(os.listdir(os.path.dirname(self.status_path)), ["status.json"])

    def test_failure_keeps_old_file_untouched(self):
        c = self.make()
        self.cycle(c)
        before = (open(self.status_path, "rb").read(), os.stat(self.status_path).st_mtime_ns)
        bad = [("not json", None), ("{}", None), (json.dumps(status(schema=2)), None),
               (json.dumps(status(overall="fine")), None), (json.dumps(status()), "1")]
        for text, rc in bad:
            self.say(text)
            if rc:
                open(f"{self.tmp.name}/rc", "w").write(rc)
            self.assertFalse(c.cycle(), text[:40])
        after = (open(self.status_path, "rb").read(), os.stat(self.status_path).st_mtime_ns)
        self.assertEqual(before, after)
        self.assertIn("measurement failed", self.log.getvalue())

    def test_timeout_kills_the_whole_group(self):
        slow = f"{self.tmp.name}/slow.sh"
        open(slow, "w").write("#!/bin/sh\nsleep 30 &\nwait\n")
        os.chmod(slow, 0o755)
        c = self.make(command=[slow], timeout=0.5)
        t0 = time.monotonic()
        self.assertFalse(c.cycle())
        self.assertLess(time.monotonic() - t0, 5)
        self.assertFalse(os.path.exists(self.status_path))

    def test_schema(self):
        self.assertIsNone(collector.check_status(status()))
        self.assertIsNone(collector.check_status(status(host=None, backup=None, installed=False)))
        for bad in (status(measured_at=None), status(measured_at=True), status(issues=[{"code": "x"}]),
                    status(parts={}), status(metrics={"cpu_pct": "7"}), [1], status(installed="yes")):
            self.assertIsNotNone(collector.check_status(bad))


class History(Base):
    def rows(self, table):
        con = sqlite3.connect(self.db)
        try:
            return con.execute(f"select * from {table} order by 1").fetchall()
        finally:
            con.close()

    def test_three_resolutions_and_retention(self):
        c = self.make()
        self.clock = NOW - 100 * 86400
        self.cycle(c)
        self.clock = NOW
        self.cycle(c)
        self.cycle(c, step=1)
        self.assertEqual(len(self.rows("samples_1m")), 1)
        self.assertEqual(len(self.rows("samples_15m")), 1)
        self.assertEqual(len(self.rows("samples_1d")), 2)
        self.clock = NOW + 800 * 86400
        self.cycle(c)
        self.assertEqual(len(self.rows("samples_1d")), 1)
        self.assertEqual(stat.S_IMODE(os.stat(self.db).st_mode), 0o640)
        con = sqlite3.connect(self.db)
        self.assertEqual(con.execute("pragma journal_mode").fetchone()[0], "delete")
        con.close()

    def test_average_ignores_missing_values(self):
        c = self.make()
        self.clock = NOW - NOW % 900
        for cpu in (10, None, 30):
            self.cycle(c, step=60, metrics={"cpu_pct": cpu, "disk_free_gb": None})
        row = self.rows("samples_15m")[0]
        self.assertEqual(row[1], 20)
        self.assertIsNone(row[4])

    def test_payload(self):
        c = self.make()
        night = time.strftime("%Y%m%d", time.localtime(NOW))
        sets = [{"id": night + "-031700", "at": NOW, "state": "failed"},
                {"id": night + "-100000", "at": NOW, "state": "partial"},
                {"id": "../bad", "at": "x", "state": "ok"}]
        self.cycle(c, backup={"sets": sets})
        p = history.history_payload(self.db, 30, now=self.clock)
        self.assertEqual(sorted(p), ["cpu", "disk", "nights"])
        self.assertEqual(p["disk"], [[p["disk"][0][0], 214]])
        self.assertEqual(p["cpu"][0][1], 7)
        self.assertEqual(len(p["nights"]), 30)
        self.assertEqual(p["nights"][-1], {"date": time.strftime("%Y-%m-%d", time.localtime(self.clock)), "state": "partial"})
        self.assertEqual(p["nights"][0]["state"], "none")
        # pruned sets must not erase the night
        self.cycle(c)
        self.assertEqual(history.history_payload(self.db, 1, now=self.clock)["nights"][0]["state"], "partial")
        for days in (1, 90, 730, 0, "x"):
            history.history_payload(self.db, days, now=self.clock)

    def test_payload_unknown_is_empty_and_read_only(self):
        empty = {"disk": [], "nights": [], "cpu": []}
        self.assertEqual(history.history_payload(self.db, 30), empty)
        self.assertFalse(os.path.exists(self.db))
        os.makedirs(os.path.dirname(self.db))
        open(self.db, "w").write("garbage" * 200)
        self.assertEqual(history.history_payload(self.db, 30), empty)

    def test_full_disk_goes_to_ram_then_back(self):
        c = self.make()
        self.enable()
        self.cycle(c)
        real = collector.HistoryStore._write

        def full(store, con, doc):
            if store.in_ram:
                return real(store, con, doc)
            raise sqlite3.OperationalError("database or disk is full")

        with mock.patch.object(collector.HistoryStore, "_write", full):
            for _ in range(3):
                self.assertTrue(self.cycle(c, step=60))
        self.assertTrue(c.history.in_ram)
        self.assertIn("HISTORY_NOT_SAVED", self.sent[-1])
        self.assertIn("RAM", self.log.getvalue())
        self.cycle(c, step=collector.RAM_RETRY_S)
        self.assertFalse(c.history.in_ram)
        self.assertEqual(len(self.rows("samples_1m")), 5)

    def test_corrupt_database_is_kept_aside(self):
        os.makedirs(os.path.dirname(self.db))
        open(self.db, "w").write("garbage" * 200)
        c = self.make()
        self.cycle(c)
        self.cycle(c, step=collector.RAM_RETRY_S)
        self.assertFalse(c.history.in_ram)
        self.assertTrue([n for n in os.listdir(os.path.dirname(self.db)) if ".corrupt-" in n])


class Alerts(Base):
    def test_off_by_default(self):
        c = self.make()
        for _ in range(4):
            self.cycle(c, [issue("DISK_FULL")])
        self.assertEqual(self.sent, [])
        self.enable(enabled=False)
        self.cycle(c, [issue("DISK_FULL")])
        self.assertEqual(self.sent, [])

    def test_third_bad_then_daily_then_recovery(self):
        self.enable()
        c = self.make()
        bad = [issue("DISK_FULL")]
        self.cycle(c, bad), self.cycle(c, bad)
        self.assertEqual(self.sent, [])
        self.cycle(c, bad)
        self.assertEqual(len(self.sent), 1)
        self.cycle(c, bad)
        self.cycle(c, bad, step=86000)
        self.assertEqual(len(self.sent), 1)
        self.cycle(c, bad, step=400)
        self.assertEqual(len(self.sent), 2)
        self.cycle(c), self.cycle(c)
        self.assertEqual(len(self.sent), 2)
        self.cycle(c)
        self.assertEqual(len(self.sent), 3)
        self.assertIn("Đã ổn", self.sent[-1])
        self.cycle(c)
        self.assertEqual(len(self.sent), 3)

    def test_restart_does_not_resend(self):
        self.enable()
        c = self.make()
        for _ in range(3):
            self.cycle(c, [issue("DISK_FULL")])
        c2 = self.make()
        for _ in range(3):
            self.cycle(c2, [issue("DISK_FULL")])
        self.assertEqual(len(self.sent), 1)

    def test_message_holds_codes_and_fixed_sentences_only(self):
        self.enable()
        c = self.make()
        for _ in range(3):
            self.cycle(c, [issue("DISK_FULL"), issue("NEW_secret-host"), issue("LAN_EXPOSED", "info")])
        text = self.sent[0]
        self.assertIn("DISK_FULL", text)
        self.assertIn("OTHER_ISSUE", text)
        for leak in ("secret", "192.168", "family", "LAN_EXPOSED", "\u2014"):
            self.assertNotIn(leak, text)

    def test_unmeasured_is_not_recovered(self):
        self.enable()
        c = self.make()
        for _ in range(3):
            self.cycle(c, [issue("IMMICH_DOWN", part="immich")])
        for _ in range(5):
            self.cycle(c, [issue("IMMICH_UNKNOWN", "info", "immich")])
        self.assertEqual(len(self.sent), 1)

    def alerted(self, code, then, evidence=()):
        """Is `code` reported as recovered while the issues `then` are present?"""
        self.sent.clear()
        c = self.make()
        for _ in range(3):
            self.cycle(c, [issue(code, part="backup")])
        self.assertIn(code, self.sent[-1])
        for _ in range(5):
            self.cycle(c, [{**issue(i, sev, "backup"), "evidence": list(evidence)} for i, sev in then])
        back = any("Đã ổn" in m and code in m.split("Đã ổn")[1] for m in self.sent)
        if os.path.exists(self.state):
            os.unlink(self.state)
        return back

    def test_old_backup_check_does_not_hold_back_other_recoveries(self):
        self.enable()
        old = [{"label": T("Last check"), "value": "2026-01-01"}]
        stale = [("BACKUP_CORRUPT_UNKNOWN", "info")]
        for code in ("BACKUP_FAILED", "BACKUP_PARTIAL", "BACKUP_STALE", "BACKUP_DISK_OFFLINE", "BACKUP_SUSPECT"):
            self.assertTrue(self.alerted(code, stale, old), code)
        self.assertFalse(self.alerted("BACKUP_CORRUPT", stale, old))
        self.assertTrue(self.alerted("BACKUP_FAILED", [("BACKUP_OFFLINE_OLD_UNKNOWN", "info")]))

    def test_backup_that_cannot_be_read_is_not_recovered(self):
        self.enable()
        away = [("BACKUP_DISK_OFFLINE", "warning"), ("BACKUP_CORRUPT_UNKNOWN", "info")]
        for code in ("BACKUP_FAILED", "BACKUP_PARTIAL", "BACKUP_STALE", "BACKUP_DISK_LOW", "BACKUP_SUSPECT", "BACKUP_CORRUPT"):
            self.assertFalse(self.alerted(code, away), code)
        self.assertTrue(self.alerted("BACKUP_TIMER_OFF", away))
        # The part that reads the backup disk failed as a whole: nothing was looked at.
        self.assertFalse(self.alerted("BACKUP_SUSPECT", [("BACKUP_CORRUPT_UNKNOWN", "info")]))
        # With the schedule off nobody asks how the last run went.
        self.assertFalse(self.alerted("BACKUP_FAILED", [("BACKUP_TIMER_OFF", "warning")]))
        # Any other unknown still covers its whole part.
        self.assertFalse(self.alerted("BACKUP_STALE", [("BACKUP_FAILED_UNKNOWN", "info")]))

    def test_three_failed_measurements(self):
        self.enable()
        c = self.make()
        self.say("broken")
        c.cycle(), c.cycle()
        self.assertEqual(self.sent, [])
        c.cycle()
        self.assertIn("NO_MEASUREMENT", self.sent[0])
        for _ in range(3):
            self.cycle(c)
        self.assertIn("Đã ổn", self.sent[-1])

    def test_failed_send_is_retried_and_mute(self):
        self.enable()
        self.send_ok = False
        c = self.make()
        bad = [issue("DISK_FULL")]
        for _ in range(3):
            self.cycle(c, bad)
        self.cycle(c, bad)
        self.assertEqual(len(self.sent), 1)          # backoff
        self.send_ok = True
        self.cycle(c, bad, step=collector.SEND_RETRY_S)
        self.assertEqual(len(self.sent), 2)
        self.enable(mute_until=self.clock + 100000)
        self.cycle(c, bad, step=90000)
        self.assertEqual(len(self.sent), 2)
        self.enable(mute_until=0)
        self.cycle(c, bad)
        self.assertEqual(len(self.sent), 3)


class FakeApi(BaseHTTPRequestHandler):
    answers = []
    got = []

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        FakeApi.got.append((self.path, body))
        code, reply = FakeApi.answers.pop(0)
        self.send_response(code)
        if code in (301, 302):
            self.send_header("Location", "/elsewhere")
        self.end_headers()
        self.wfile.write(reply.encode())

    def do_GET(self):
        FakeApi.got.append(("GET", None))
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"id":"x","ok":true}')

    def log_message(self, *a):
        pass


class Channels(Base):
    def setUp(self):
        super().setUp()
        FakeApi.got, FakeApi.answers = [], []
        self.srv = HTTPServer(("127.0.0.1", 0), FakeApi)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.addCleanup(self.srv.server_close)
        self.addCleanup(self.srv.shutdown)
        self.url = f"http://127.0.0.1:{self.srv.server_port}"
        env = mock.patch.dict(os.environ, {"no_proxy": "127.0.0.1", "NO_PROXY": "127.0.0.1"})
        env.start()
        self.addCleanup(env.stop)

    def test_ntfy_needs_a_real_receipt(self):
        cfg = {"ntfy": {"server": self.url, "topic": "a" * 32}}
        FakeApi.answers = [(200, '{"id":"abc"}'), (200, "<html>portal</html>"), (302, ""), (500, "")]
        self.assertTrue(collector.send_all(cfg, "hi"))
        for _ in range(3):
            self.assertFalse(collector.send_all(cfg, "hi"))
        self.assertNotIn(("GET", None), FakeApi.got)
        self.assertEqual(FakeApi.got[0][1]["topic"], "a" * 32)
        self.assertNotIn("a" * 32, self.log.getvalue())

    def test_telegram_and_secret_not_logged(self):
        tg = {"telegram": {"token": "123:SECRETTOKEN", "chat_id": "-100"}}
        FakeApi.answers = [(200, '{"ok":true}'), (401, '{"ok":false}')]
        with mock.patch.object(collector, "TELEGRAM_API", self.url):
            self.assertTrue(collector.send_all(tg, "hi"))
            self.assertFalse(collector.send_all(tg, "hi"))
        self.assertEqual(FakeApi.got[0], ("/bot123:SECRETTOKEN/sendMessage", {"chat_id": "-100", "text": "hi"}))
        self.assertNotIn("SECRETTOKEN", self.log.getvalue())

    def test_bad_config_sends_nothing(self):
        for cfg in ({}, {"ntfy": {"server": self.url, "topic": "short"}},
                    {"ntfy": {"server": "file:///etc", "topic": "a" * 32}},
                    {"telegram": {"token": "x/../y", "chat_id": "1"}}, {"ntfy": "x"}):
            self.assertFalse(collector.send_all(cfg, "hi"))
        self.assertEqual(FakeApi.got, [])

    def test_cli(self):
        argv = ["--alerts", self.cfg]
        out = io.StringIO()
        with redirect_stdout(out):
            self.assertEqual(collector.main(argv + ["--test-alert"]), 1)
            self.assertEqual(collector.main(argv + ["--setup-ntfy", self.url]), 0)
            cfg = json.load(open(self.cfg))
            self.assertTrue(cfg["enabled"])
            self.assertGreaterEqual(len(cfg["ntfy"]["topic"]), 24)
            self.assertEqual(stat.S_IMODE(os.stat(self.cfg).st_mode), 0o600)
            FakeApi.answers = [(200, '{"id":"abc"}'), (500, "")]
            self.assertEqual(collector.main(argv + ["--test-alert"]), 0)
            self.assertEqual(collector.main(argv + ["--test-alert"]), 1)
            self.assertEqual(collector.main(argv + ["--mute", "2"]), 0)
            self.assertGreater(json.load(open(self.cfg))["mute_until"], time.time() + 7000)
            with mock.patch.object(sys, "stdin", io.StringIO("123:abc\n42\n")):
                self.assertEqual(collector.main(argv + ["--setup-telegram"]), 0)
            self.assertEqual(json.load(open(self.cfg))["telegram"], {"token": "123:abc", "chat_id": "42"})
            self.assertEqual(collector.main(argv + ["--alerts-off"]), 0)
            self.assertFalse(json.load(open(self.cfg))["enabled"])
            open(self.cfg, "w").write("{broken")
            self.assertEqual(collector.main(argv + ["--mute", "1"]), 1)
            self.assertEqual(open(self.cfg).read(), "{broken")


if __name__ == "__main__":
    unittest.main()
