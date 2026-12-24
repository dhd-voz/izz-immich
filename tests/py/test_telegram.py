"""Tests for web/telegram_bot.py. A fake Telegram on 127.0.0.1 stands in for the
real one; nothing leaves this host."""
import io
import json
import os
import pathlib
import re
import sqlite3
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from contextlib import redirect_stderr, redirect_stdout
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock

WEB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "web")
sys.path.insert(0, WEB)
import collector          # noqa: E402
import telegram_bot as B  # noqa: E402

TOKEN = "123456789:AAsecretSECRETsecretSECRET_-12345678"
ME, WIFE, STRANGER = 1001, 1002, 6666
SECRETS = ("secret-host", "192.168.1.9", "/srv/family", "family.jpg", "me@example.com", "hunter2", "raw log")
VIETNAMESE = re.compile(r"[ăâđêôơưĂÂĐÊÔƠƯ\u1ea0-\u1ef9áàãéèíìóòõúùýÁÀÉÈÍÌÓÒÚÙÝ]")


def T(s):
    return {"vi": s, "en": s}


def issue(code, severity="critical", part="immich"):
    poison = "secret-host 192.168.1.9 /srv/family.jpg me@example.com password=hunter2"
    return {"code": code, "severity": severity, "part": part, "title": T(poison), "summary": T(poison), "why": T(poison),
            "evidence": [{"label": T(poison), "value": poison}], "action": None, "guide": {"text": T(poison), "command": poison}, "tech": "raw log"}


def status(at, issues=(), **over):
    d = {"schema": 1, "measured_at": int(at), "tool_version": "4.0.0", "installed": True, "overall": "ok",
         "host": {"name": "secret-host"},
         "parts": {p: {"state": "ok", "fact": T("secret-host 192.168.1.9")} for p in ("phone", "net", "immich", "disk", "backup")},
         "metrics": {"cpu_pct": 7, "ram_used_gb": 5.1, "ram_total_gb": 32, "temp_c": 48, "disk_free_gb": 214, "disk_total_gb": 480, "backup_free_gb": 900},
         "immich": {"version": "v3.4.3", "assets": 48212, "running": 4, "required": 4},
         "backup": {"enabled": True, "last_ok_at": int(at) - 3600, "next_at": int(at) + 3600, "disk_label": "secret-host", "sets": []},
         "updates": [{"id": "immich", "current": "v3.4.3", "available": "v3.4.4", "checked": True, "security": False},
                     {"id": "ubuntu", "current": "24.04", "available": "4 bản vá", "checked": True, "security": True},
                     {"id": "docker", "current": "29.1.0", "available": None, "checked": False, "security": False},
                     {"id": "tailscale", "current": None, "available": None, "checked": True, "security": False},
                     {"id": "tool", "current": "4.0.0", "available": None, "checked": True, "security": False}],
         "issues": list(issues), "links": [{"id": "immich", "url": "http://192.168.1.9:2283"}], "disks": [], "pending": None}
    d.update(over)
    return d


class Fake(ThreadingHTTPServer):
    """What the bot needs of api.telegram.org."""
    daemon_threads = True

    def __init__(self):
        super().__init__(("127.0.0.1", 0), FakeHandler)
        self.updates, self.sent, self.calls, self.fail, self.uid = [], [], [], {}, 100
        self.url = f"http://127.0.0.1:{self.server_port}"
        threading.Thread(target=self.serve_forever, args=(0.02,), daemon=True).start()

    def push(self, **update):
        self.uid += 1
        self.updates.append({"update_id": self.uid, **update})

    def text(self, text, who=ME, chat=None, date=None, lang="vi"):
        sender = {"id": who, "is_bot": False, "first_name": "Nguoi \x1b[31m\\n" + str(who), "language_code": lang}
        self.push(message={"message_id": 1, "from": sender, "chat": chat or {"id": who, "type": "private"},
                           "date": int(time.time() if date is None else date), "text": text})

    def press(self, data, who=ME, chat=None):
        self.push(callback_query={"id": "q1", "from": {"id": who, "is_bot": False}, "data": data,
                                  "message": {"message_id": 1, "date": 1, "chat": chat or {"id": who, "type": "private"}}})


class FakeHandler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, value):
        data = value if isinstance(value, bytes) else json.dumps(value).encode()
        self.send_response(code)
        if code == 302:
            self.send_header("Location", "/elsewhere")
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        s = self.server
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        token, method = self.path.removeprefix("/bot").split("/", 1)
        s.calls.append((method, body))
        if s.fail.get(method):
            f = s.fail[method].pop(0)
            return self.reply(*f)
        if token != TOKEN:
            return self.reply(401, {"ok": False, "error_code": 401, "description": "Unauthorized"})
        result = True
        if method == "getUpdates":
            if body.get("offset") is not None:
                s.updates = [u for u in s.updates if u["update_id"] >= body["offset"]]
            result = s.updates[:body.get("limit", 100)]
        elif method == "getMe":
            result = {"id": 123456789, "is_bot": True, "username": "nha_minh_bot"}
        elif method == "getWebhookInfo":
            result = {"url": ""}
        elif method == "sendMessage":
            s.sent.append(body)
        self.reply(200, {"ok": True, "result": result})


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="tele-")
        self.addCleanup(self.tmp.cleanup)
        d = self.dir = self.tmp.name
        os.makedirs(f"{d}/state"), os.makedirs(f"{d}/jobs")
        self.tg = Fake()
        self.addCleanup(self.tg.server_close)
        self.addCleanup(self.tg.shutdown)
        self.shift = 0
        self.log = io.StringIO()
        r = redirect_stderr(self.log)
        r.__enter__()
        self.addCleanup(r.__exit__, None, None, None)
        env = mock.patch.dict(os.environ, {"no_proxy": "127.0.0.1", "NO_PROXY": "127.0.0.1"})
        env.start()
        self.addCleanup(env.stop)

    def now(self):
        return time.time() + self.shift

    def later(self, s):
        self.shift += s

    def make(self, token=TOKEN, api=None):
        d = self.dir
        return B.Bot(token, B.Paths(state=f"{d}/state", status=f"{d}/status.json", history=f"{d}/history.db",
                                    jobs=f"{d}/jobs", page=f"{d}/page.conf"), api=api or self.tg.url, now=self.now, sleep=lambda s: None, poll_s=0)

    def put(self, issues=(), at=None, **over):
        with open(f"{self.dir}/status.json", "w") as f:
            json.dump(status(self.now() if at is None else at, issues, **over), f)

    def store(self):
        return B.Store(f"{self.dir}/state", self.now)

    def people(self, *ids, lang="vi"):
        self.store().save("people.json", {"people": [{"id": i, "name": str(i), "at": 1, "lang": lang} for i in ids]})

    def paired(self, *ids, lang="vi"):
        self.put()
        self.people(*(ids or (ME,)), lang=lang)
        b = self.make()
        b.step()
        self.tg.sent.clear(), self.tg.calls.clear()
        return b

    def ask(self, b, text, **k):
        """The answers to one message."""
        n = len(self.tg.sent)
        self.tg.text(text, **{"date": time.time(), **k})
        b.step(), b.step()
        return [m["text"] for m in self.tg.sent[n:]]

    def health(self):
        with open(f"{self.dir}/state/health.json") as f:
            return json.load(f)


class WhoMayAsk(Base):
    def test_a_paired_person_gets_an_answer(self):
        b = self.paired()
        out = self.ask(b, "/tinhtrang")
        self.assertEqual(len(out), 1)
        self.assertRegex(out[0], r"[Đđ]o lúc \d\d:\d\d")
        self.assertEqual(self.tg.sent[-1]["chat_id"], ME)
        self.assertTrue(self.tg.sent[-1]["reply_markup"]["inline_keyboard"])

    def test_a_stranger_hears_nothing(self):
        b = self.paired()
        for text in ("/tinhtrang", "/start", "/start WRONG-CODE1", "hello", "AAAAA-AAAAA"):
            self.assertEqual(self.ask(b, text, who=STRANGER), [])
        self.tg.press("status", who=STRANGER)
        b.step()
        self.assertEqual({m for m, _ in self.tg.calls}, {"getUpdates"})

    def test_groups_and_channels_are_refused(self):
        b = self.paired()
        for kind in ("group", "supergroup", "channel"):
            chat = {"id": -100123, "type": kind}
            self.assertEqual(self.ask(b, "/tinhtrang", chat=chat), [])
            self.tg.press("status", chat=chat)
            b.step()
        self.assertEqual(self.tg.sent, [])
        code = B.new_code(self.store())
        self.assertEqual(self.ask(b, code, who=WIFE, chat={"id": -100123, "type": "group"}), [])
        self.assertEqual([p["id"] for p in self.store().people()], [ME])

    def test_forged_buttons(self):
        b = self.paired()
        # A stranger presses a button that claims to sit in the chat of the owner, and the reverse.
        self.tg.press("status", who=STRANGER, chat={"id": ME, "type": "private"})
        self.tg.press("status", who=ME, chat={"id": STRANGER, "type": "private"})
        self.tg.press("immich.update", who=ME)
        self.tg.press({"x": 1}, who=ME)
        self.tg.push(callback_query={"id": "q", "from": {"id": ME}, "data": "status"})
        self.tg.push(callback_query="x"), self.tg.push(message=[1]), self.tg.push(message={"from": None, "chat": 5})
        b.step(), b.step()
        self.assertEqual(self.tg.sent, [])
        self.tg.press("status")
        b.step()
        self.assertEqual(len(self.tg.sent), 1)
        self.assertIn("answerCallbackQuery", [m for m, _ in self.tg.calls])

    def test_someone_removed_gets_nothing_more(self):
        b = self.paired(ME, WIFE)
        b.enqueue(WIFE, "x", 600)
        self.store().unpair(2)
        b.step()
        self.assertEqual(self.tg.sent, [])
        self.assertEqual(self.ask(b, "/status", who=WIFE), [])

    def test_a_damaged_list_lets_nobody_in(self):
        b = self.paired()
        with open(f"{self.dir}/state/people.json", "w") as f:
            f.write("{broken")
        self.assertEqual(self.ask(b, "/status"), [])
        self.assertEqual(self.ask(b, B.new_code(self.store()), who=WIFE), [])
        with open(f"{self.dir}/state/people.json") as f:
            self.assertEqual(f.read(), "{broken")

    def test_rate_limit(self):
        b = self.paired()
        for _ in range(60):
            self.tg.text("/status")
        for _ in range(8):
            b.step()
        self.assertLessEqual(len(self.tg.sent), B.RATE_MAX + 1)
        self.later(61)
        self.put()
        self.assertEqual(len(self.ask(b, "/status")), 1)

    def test_no_command_changes_anything(self):
        b = self.paired()
        for text in ("/restart", "/update", "/capnhat v9.9.9", "/run rm -rf", "/sua", "$(id)"):
            for a in self.ask(b, text):
                self.assertNotRegex(a, r"uid=|v9\.9\.9")
        with open(os.path.join(WEB, "telegram_bot.py")) as f:
            src = f.read()
        for word in ("subprocess", "os.system", "Popen", "helper.sock", "AF_UNIX", "os.exec", "eval("):
            self.assertNotIn(word, src)


class Pairing(Base):
    def test_right_code_once(self):
        self.put()
        b = self.make()
        b.step()
        code = B.new_code(self.store())
        self.assertRegex(code, r"^[A-Z2-7]{5}-[A-Z2-7]{5}$")
        with open(f"{self.dir}/state/pair.json") as f:
            self.assertNotIn(code.replace("-", ""), f.read().replace("-", ""))
        out = self.ask(b, code.lower())
        self.assertIn("Đã ghép", out[0])
        self.assertEqual([p["id"] for p in self.store().people()], [ME])
        self.assertNotIn("\x1b", self.store().people()[0]["name"])
        self.assertNotIn("\\", self.store().people()[0]["name"])
        self.assertEqual(self.ask(b, code, who=STRANGER), [])      # used
        self.assertEqual(len(self.store().people()), 1)

    def test_start_link(self):
        self.put()
        b = self.make()
        self.assertTrue(self.ask(b, "/start " + B.new_code(self.store()).replace("-", "")))
        self.assertEqual(len(self.store().people()), 1)

    def test_wrong_and_expired(self):
        b = self.paired()
        code = B.new_code(self.store())
        self.assertEqual(self.ask(b, "AAAAA-AAAAA", who=WIFE), [])
        self.assertEqual(self.ask(b, code, who=WIFE, date=time.time() - 500), [])  # an old message
        self.later(601)
        self.put()
        self.assertEqual(self.ask(b, code, who=WIFE), [])
        self.assertEqual(len(self.store().people()), 1)
        code = B.new_code(self.store())                              # wrong tries do not use it up
        for _ in range(30):
            self.ask(b, "BBBBB-BBBBB", who=STRANGER)
        self.assertTrue(self.ask(b, code, who=WIFE))

    def test_the_others_are_told(self):
        b = self.paired()
        self.ask(b, B.new_code(self.store()), who=WIFE)
        self.assertEqual({m["chat_id"] for m in self.tg.sent}, {ME, WIFE})

    def test_a_code_that_cannot_be_used_up_pairs_nobody(self):
        b = self.paired()
        code = B.new_code(self.store())
        with mock.patch.object(B.Store, "drop", side_effect=OSError(30, "ro")):
            self.assertEqual(self.ask(b, code, who=WIFE), [])
        self.assertEqual(len(self.store().people()), 1)

    def test_another_bot_starts_empty(self):
        self.paired()
        self.make("987654321:" + "B" * 35)
        self.assertEqual(self.store().people(), [])


class Language(Base):
    """Every person has a language of their own; English is complete."""

    def test_taken_from_telegram_when_pairing(self):
        self.put()
        b = self.make()
        for who, code, want in ((1, "vi", "vi"), (2, "en-GB", "en"), (3, "ja", "en"), (4, None, "vi")):
            out = self.ask(b, B.new_code(self.store()), who=who, lang=code)
            self.assertTrue(out)
            self.assertEqual([p["lang"] for p in self.store().people() if p["id"] == who], [want])
        self.store().set("lang", "en")
        self.ask(b, B.new_code(self.store()), who=5, lang=None)
        self.assertEqual(self.store().people()[-1]["lang"], "en")

    def test_no_vietnamese_in_english(self):
        b = self.paired(lang="en")
        codes = [issue(c) for c in collector.SENTENCES] + [issue("OTHER"), issue("DISK_LOW_UNKNOWN", "info", "disk")]
        os.makedirs(f"{self.dir}/jobs/a")
        said = []
        for issues, over in (((), {}), (codes, {"overall": "bad"}), ((), {"overall": "unknown", "metrics": {}, "backup": None, "immich": None, "updates": []}),
                             ((), {"at": self.now() - 999}), ((), {"installed": False})):
            self.put(issues, **over)
            for c in ("/status", "/backup", "/disk", "/updates", "/issues", "/help", "/mute", "/mute x", "/unmute", "/language", "what?"):
                out = self.ask(b, c)
                self.assertEqual(len(out), 1, c)
                said += out
                self.later(4)
        for code in collector.SENTENCES:                        # /issues is cut at the length limit
            said.append(b.issue_text("en", code))
        for n, state in enumerate(("succeeded", "failed", "verify_failed", "interrupted", "needs_reboot")):
            self.later(31)
            with open(f"{self.dir}/jobs/a/job.json", "w") as f:
                json.dump({"id": "a", "action": list(B.JOBS)[n], "state": state, "ended_at": self.now()}, f)
            self.put(codes)
            b.step()
        self.ask(b, B.new_code(self.store()), who=WIFE, lang="en")
        said += [m["text"] for m in self.tg.sent]
        said += [k["text"] for m in self.tg.sent for row in m["reply_markup"]["inline_keyboard"] for k in row if k["callback_data"] != "lang:vi"]
        for text in said:
            self.assertIsNone(VIETNAMESE.search(text), text)

    def test_both_names_work_in_both_languages(self):
        for lang in ("vi", "en"):
            b = self.paired(lang=lang)
            for en, vi in (("/status", "/tinhtrang"), ("/backup", "/saoluu"), ("/disk", "/odia"), ("/updates", "/capnhat"),
                           ("/issues", "/loi"), ("/help", "/trogiup"), ("/unmute", "/batthongbao"), ("/language", "/ngonngu")):
                self.assertEqual(self.ask(b, en)[0].splitlines()[0], self.ask(b, vi)[0].splitlines()[0])

    def test_everyone_is_told_in_their_own(self):
        self.put()
        self.store().save("people.json", {"people": [{"id": ME, "name": "a", "at": 1, "lang": "vi"}, {"id": WIFE, "name": "b", "at": 1, "lang": "en"}]})
        b = self.make()
        for _ in range(4):
            self.later(31)
            self.put([issue("IMMICH_DOWN")])
            b.step()
        said = {m["chat_id"]: m["text"] for m in self.tg.sent}
        self.assertIn("Immich không chạy", said[ME])
        self.assertIn("Immich is down", said[WIFE])

    def test_change(self):
        b = self.paired(ME, WIFE)
        self.assertRegex(self.ask(b, "/language en")[0], "English")
        self.assertRegex(self.ask(b, "/status")[0], r"[Mm]easured at \d\d:\d\d")
        self.assertRegex(self.ask(b, "/status", who=WIFE)[0], r"[Đđ]o lúc")
        self.tg.press("lang:vi")
        b.step(), b.step()
        self.assertRegex(self.ask(b, "/status")[0], r"[Đđ]o lúc")
        self.ask(b, "/language xx")
        self.assertEqual([p["lang"] for p in self.store().people()], ["vi", "vi"])

    def test_command_list(self):
        b = self.paired(lang="en")
        self.assertRegex(json.dumps(self.make_list(b, "/language en")), '"status"')
        listed = self.make_list(b, "/language vi")
        self.assertIn("tinhtrang", [c["command"] for c in listed["commands"]])
        self.assertEqual(listed["scope"], {"type": "chat", "chat_id": ME})   # strangers do not see the list
        for c in listed["commands"]:
            self.assertRegex(c["command"], r"^[a-z0-9_]{1,32}$")
            self.assertIn(c["command"], B.COMMANDS)

    def make_list(self, b, text):
        self.tg.calls.clear()
        self.ask(b, text)
        return [body for m, body in self.tg.calls if m == "setMyCommands"][-1]


class Honest(Base):
    ALL = ("/tinhtrang", "/saoluu", "/odia", "/capnhat", "/loi")

    def test_old_numbers_are_unknown(self):
        b = self.paired()
        self.put(at=self.now() - 181)
        for c in self.ALL:
            out = self.ask(b, c)[0]
            self.assertIn("KHÔNG RÕ", out, c)
            self.assertNotIn("✅", out, c)
            self.assertNotIn("214", out, c)

    def test_missing_broken_future(self):
        b = self.paired()
        b.state["muted"][str(ME)] = 9e12                         # only the answers matter here

        def broken():
            with open(f"{self.dir}/status.json", "w") as f:
                f.write("{")
        for make in (lambda: os.unlink(f"{self.dir}/status.json"), broken,
                     lambda: self.put(at=self.now() + 900), lambda: self.put(overall="great")):
            make()
            for c in self.ALL:
                self.assertIn("KHÔNG RÕ", self.ask(b, c)[0], c)
            self.later(61)

    def test_nothing_unmeasured_is_called_good(self):
        b = self.paired()
        self.put(overall="unknown")
        self.assertNotIn("✅", self.ask(b, "/status")[0])
        self.put([issue("BACKUP_CORRUPT_UNKNOWN", "info", "backup")])
        self.assertNotIn("✅", self.ask(b, "/issues")[0])
        self.put([issue("IMMICH_DOWN")])                         # says ok, but has a problem
        self.assertNotIn("✅", self.ask(b, "/status")[0])
        self.put(metrics={}, backup=None, immich=None, updates=[])
        for c in self.ALL[1:4]:
            out = self.ask(b, c)[0]
            self.assertIn("không rõ", out.lower(), c)
            self.assertNotIn("✅", out, c)

    def test_answers(self):
        b = self.paired()
        self.assertIn("214", self.ask(b, "/disk")[0])
        out = self.ask(b, "/updates")[0]
        for x in ("v3.4.4", "4 bản vá", "không rõ"):
            self.assertIn(x, out)
        self.assertIn("✅", self.ask(b, "/issues")[0])
        self.put([issue("IMMICH_DOWN"), issue("SOMETHING_NEW")], overall="bad")
        out = self.ask(b, "/loi")[0]
        for x in ("Immich không chạy", "Vì sao", "Làm gì", "Có vấn đề khác"):
            self.assertIn(x, out)

    def test_every_problem_has_an_explanation(self):
        self.assertEqual(set(collector.SENTENCES) - set(B.EXPLAIN), set())
        for code, words in B.EXPLAIN.items():
            self.assertEqual(len(words), 4, code)
            for w in words:
                self.assertEqual(B.scrub(w), w, code)

    def test_page_address(self):
        b = self.paired()
        self.put([issue("IMMICH_DOWN")])
        self.assertNotIn("https://", self.ask(b, "/loi")[0])
        with open(f"{self.dir}/page.conf", "w") as f:
            f.write("[Service]\nEnvironment=IZZ_WEB_TAILNET=box.tail1.ts.net\n")
        self.assertIn("https://box.tail1.ts.net:10443", self.ask(b, "/loi")[0])
        with open(f"{self.dir}/page.conf", "w") as f:
            f.write("Environment=IZZ_WEB_TAILNET=evil.com/x?box\n")
        self.assertNotIn("evil", self.ask(b, "/loi")[0])


class Private(Base):
    def test_nothing_forbidden_leaves(self):
        b = self.paired()
        codes = [issue(c) for c in collector.SENTENCES] + [issue("/srv/family.jpg", part="secret-host"), issue("X_UNKNOWN", "info", "192.168.1.9")]
        up = [{"id": "immich", "current": "secret-host", "available": "me@example.com /srv/family.jpg", "checked": True, "security": True},
              {"id": "ubuntu", "current": "1", "available": "192.168.1.9 raw log", "checked": True, "security": True}]
        self.put(codes, overall="bad", updates=up, immich={"version": "192.168.1.9", "assets": "secret-host"},
                 backup={"enabled": True, "last_ok_at": "secret-host", "sets": [{"id": "/srv/family", "state": "ok"}]})
        os.makedirs(f"{self.dir}/jobs/a")
        with open(f"{self.dir}/jobs/a/job.json", "w") as f:
            json.dump({"id": "a", "action": "/srv/family.jpg", "title": T("secret-host"), "state": "failed", "ended_at": self.now()}, f)
        for c in Honest.ALL + ("/trogiup",):
            self.assertTrue(self.ask(b, c))
        for _ in range(4):
            self.later(31)
            self.put(codes, overall="bad", updates=up)
            b.step()
        said = json.dumps(self.tg.sent, ensure_ascii=False)
        self.assertGreater(len(self.tg.sent), 7)
        for x in SECRETS:
            self.assertNotIn(x, said)
        for m in self.tg.sent:
            self.assertLessEqual(len(m["text"]), 4096)
            self.assertNotIn("parse_mode", m)

    def test_scrub_is_a_second_layer(self):
        for bad in ("a 192.168.1.9 b", "x me@example.com", "see /var/lib/immich/a.jpg", "fd7a:115c:a1e0::1"):
            self.assertIn("[…]", B.scrub(bad))
        for good in ("v3.4.3 14:05 24/12", "https://box.tail1.ts.net:10443", "/tinhtrang /status", "5,1/32 GB", "5:29.1.3-1~ubuntu.24.04~noble"):
            self.assertEqual(B.scrub(good), good)

    def test_token_is_nowhere(self):
        self.put()
        d = self.dir
        with open(f"{d}/token", "w") as f:
            f.write(TOKEN + "\n")
        env = {"PATH": os.environ["PATH"], "IZZ_TELEGRAM_TEST_API": self.tg.url, "no_proxy": "127.0.0.1"}
        self.tg.fail["getUpdates"] = [(302, {}), (200, b"not json"), (409, {"ok": False, "description": TOKEN})]
        p = subprocess.Popen([sys.executable, "-I", f"{WEB}/telegram_bot.py", "run", "--state", f"{d}/state", "--status", f"{d}/status.json",
                              "--history", f"{d}/h", "--jobs", f"{d}/jobs", "--page", f"{d}/p", "--token-file", f"{d}/token"],
                             env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        try:
            end = time.time() + 30
            while time.time() < end and self.tg.fail["getUpdates"]:
                time.sleep(0.05)
            time.sleep(0.5)
            seen = ""
            for name in ("cmdline", "environ"):
                with open(f"/proc/{p.pid}/{name}") as f:
                    seen += f.read()
        finally:
            p.terminate()
            out = p.communicate(timeout=10)[0].decode()
        self.assertEqual(self.tg.fail["getUpdates"], [], out)
        files = {}
        for n in os.listdir(f"{d}/state"):
            with open(f"{d}/state/{n}") as f:
                files[n] = f.read()
            self.assertEqual(stat.S_IMODE(os.stat(f"{d}/state/{n}").st_mode) & 0o077, 0, n)
        self.assertIn("health.json", files)
        for text in [seen, out, *files.values()]:
            self.assertNotIn(TOKEN.split(":")[1], text)

    def test_bad_token_text_never_reaches_an_error(self):
        # http.client quotes the whole address when it holds a control character.
        with self.assertRaises(B.ApiError) as c:
            B.call(self.tg.url, TOKEN + "\x01", "getMe", {})
        self.assertNotIn("secret", str(c.exception) + repr(c.exception.__cause__))
        self.assertFalse(B.token_ok(TOKEN + "\x01"))

    def test_the_address_is_fixed_in_the_unit(self):
        name, real = "IZZ_TELEGRAM_TEST_API", "https://api.telegram.org"
        self.assertEqual(B.api_base({}), real)
        self.assertEqual(B.api_base({name: "http://127.0.0.1:99"}), "http://127.0.0.1:99")
        for extra in ({"INVOCATION_ID": "x"}, {"CREDENTIALS_DIRECTORY": "/run/x"}):
            self.assertEqual(B.api_base({name: "http://127.0.0.1:99", **extra}), real)
        for url in ("http://evil.com", "http://127.0.0.1.evil.com:9", "http://127.0.0.1:9@evil.com", "http://127.0.0.1:9/x"):
            self.assertEqual(B.api_base({name: url}), real)


class Network(Base):
    def test_offline_backs_off_and_recovers(self):
        b = self.paired()
        self.tg.fail["getUpdates"] = [(502, b"")] * 3
        waits = []
        for _ in range(3):
            b.step()
            waits.append(b.poll_at - b.mono())
            n = len(self.tg.calls)
            b.step()
            self.assertEqual([c for c in self.tg.calls[n:] if c[0] == "getUpdates"], [])      # it really waits
            b.poll_at = 0
        self.assertLess(waits[0], waits[2])
        self.assertEqual(self.health()["state"], "offline")
        self.tg.fail["sendMessage"] = [(500, b"")]
        b.enqueue(ME, "hello", 9999)
        b.step(), b.step()
        self.assertEqual(self.health()["state"], "ok")
        self.assertEqual([m["text"] for m in self.tg.sent], ["hello"])

    def test_nothing_listens(self):
        self.put()
        self.make(api="http://127.0.0.1:1").step()
        self.assertEqual(self.health()["state"], "offline")

    def test_revoked_and_conflict_are_told(self):
        b = self.paired()
        for code, state in ((401, "revoked"), (404, "revoked"), (409, "conflict")):
            self.tg.fail["getUpdates"] = [(code, {"ok": False, "error_code": code, "description": "x"})]
            b.poll_at = 0
            b.step()
            self.assertEqual(self.health()["state"], state)
            self.assertGreater(b.poll_at - b.mono(), 20)
            self.assertEqual(B.public_state(self.store())["state"], state)
        b.poll_at = 0
        b.step()
        self.assertEqual(self.health()["state"], "ok")

    def test_a_long_wait_after_a_refusal_is_not_silence(self):
        b = self.paired()
        self.tg.fail["getUpdates"] = [(401, {"ok": False, "error_code": 401, "description": "x"})]
        b.poll_at = 0
        b.step()
        old = json.loads(pathlib.Path(self.dir, "state", "health.json").read_text())
        old["updated_at"] -= 500
        pathlib.Path(self.dir, "state", "health.json").write_text(json.dumps(old))
        b.health_at -= 500
        b.sleep = lambda s: None
        b.step()
        self.assertEqual(B.public_state(self.store())["state"], "revoked")

    def test_retry_after_is_obeyed(self):
        b = self.paired()
        busy = (429, {"ok": False, "error_code": 429, "parameters": {"retry_after": 77}})
        self.tg.fail["sendMessage"] = [busy]
        b.enqueue(ME, "one", 9999)
        b.step(), b.step()
        self.assertEqual([c[0] for c in self.tg.calls].count("sendMessage"), 1)
        self.assertGreater(b.send_at - b.mono(), 70)
        b.send_at = 0
        b.step()
        self.assertEqual([m["text"] for m in self.tg.sent], ["one"])
        self.tg.fail["getUpdates"] = [busy]
        b.step()
        self.assertGreater(b.poll_at - b.mono(), 70)

    def test_one_who_blocked_the_bot_does_not_stop_the_other(self):
        b = self.paired(ME, WIFE)
        self.tg.fail["sendMessage"] = [(403, {"ok": False, "error_code": 403})]
        b.enqueue(ME, "x", 9999), b.enqueue(WIFE, "x", 9999)
        b.step(), b.step()
        self.assertEqual([m["chat_id"] for m in self.tg.sent], [WIFE])
        self.assertEqual(b.state["outbox"], [])
        self.assertEqual(B.public_state(self.store())["blocked"], 1)

    def test_old_messages_after_a_restart(self):
        self.paired()
        self.tg.text("/status", date=self.now() - 121)
        self.tg.press("status")                                 # its age is not known
        for _ in range(25):
            self.tg.text("/status", date=self.now() - 3600)
        self.tg.text("/disk", date=self.now() - 5)
        b = self.make()
        for _ in range(4):
            b.step()
        self.assertEqual(len(self.tg.sent), 1)
        self.assertIn("214", self.tg.sent[0]["text"])
        b = self.make()                                         # and nothing is answered twice
        b.step(), b.step()
        self.assertEqual(len(self.tg.sent), 1)

    def test_a_wrong_clock_does_not_make_it_deaf(self):
        b = self.paired()
        self.later(-7200)
        self.put()
        self.assertEqual(len(self.ask(b, "/status")), 1)

    def test_ids_may_start_again_after_a_quiet_week(self):
        b = self.paired()
        self.ask(b, "/status")
        b.step()
        self.tg.uid = 5
        self.assertEqual(len(self.ask(b, "/status")), 1)


class Alerts(Base):
    def rounds(self, b, issues=(), n=3, step=31, **over):
        for _ in range(n):
            self.later(step)
            self.put(issues, **over)
            b.step()

    def texts(self, who=ME):
        return [m["text"] for m in self.tg.sent if m["chat_id"] == who]

    def test_new_and_over_once_for_each(self):
        b = self.paired(ME, WIFE)
        self.rounds(b, [issue("BACKUP_FAILED", part="backup")], 6)
        for who in (ME, WIFE):
            self.assertEqual(len(self.texts(who)), 1)
            self.assertIn("Sao lưu thất bại", self.texts(who)[0])
        b = self.make()                                         # a restart does not repeat it
        self.rounds(b, [issue("BACKUP_FAILED", part="backup")], 4)
        self.assertEqual(len(self.texts()), 1)
        self.rounds(b, [], 4)
        self.assertEqual(len(self.texts()), 2)
        self.assertIn("Đã hết", self.texts()[1])

    def test_one_measurement_counts_once(self):
        b = self.paired()
        self.put([issue("IMMICH_DOWN")])
        for _ in range(6):
            b.step()
        self.assertEqual(self.tg.sent, [])

    def test_no_measurement(self):
        b = self.paired()
        for _ in range(12):
            self.later(31)
            b.step()
        self.assertEqual(len(self.texts()), 1)
        self.assertIn("Không đo được", self.texts()[0])

    def test_alert_survives_an_outage_and_a_restart(self):
        b = self.paired()
        self.tg.fail["sendMessage"] = [(500, b"")]
        self.rounds(b, [issue("IMMICH_DOWN")])
        self.assertEqual(self.tg.sent, [])
        b = self.make()
        self.later(3600)
        self.put([issue("IMMICH_DOWN")])
        b.step()
        self.assertEqual(len(self.texts()), 1)

    def test_mute_is_for_one_person(self):
        b = self.paired(ME, WIFE)
        self.assertIn("8 giờ", self.ask(b, "/tatthongbao 8")[0])
        self.tg.sent.clear()
        self.rounds(b, [issue("IMMICH_DOWN")])
        self.assertEqual((len(self.texts()), len(self.texts(WIFE))), (0, 1))
        self.assertTrue(self.ask(b, "/status"))                 # questions are still answered
        self.tg.sent.clear()
        self.rounds(b, [issue("IMMICH_DOWN")], 2, step=4 * 3600)
        self.assertIn("Immich không chạy", "".join(self.texts()))      # what was missed comes when it ends
        for bad in ("/mute 0", "/mute -1", "/mute 9999", "/mute x", "/mute nan"):
            out = self.ask(b, bad)
            self.assertNotIn(str(ME), b.state["muted"], out)
        self.ask(b, "/mute 2")
        self.assertIn(str(ME), b.state["muted"])
        self.ask(b, "/batthongbao")
        self.assertNotIn(str(ME), b.state["muted"])

    def test_summary(self):
        b = self.paired()
        self.rounds(b, n=3)
        self.assertEqual(self.tg.sent, [])                      # off unless asked for
        lt = time.localtime(self.now())
        self.store().set("summary", f"{lt.tm_hour:02}:{lt.tm_min:02}")      # a minute that has begun: tomorrow
        b.step()
        self.assertEqual(self.tg.sent, [])
        day = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday + 1, lt.tm_hour, lt.tm_min, 5, 0, 0, -1))
        self.later(day - self.now())
        for _ in range(3):
            self.put()
            b.step()
        self.assertEqual(len(self.texts()), 1)
        self.assertRegex(self.texts()[0], "[Đđ]o lúc")
        with self.assertRaises(ValueError):
            self.store().set("summary", "25:00")

    def test_backup_done_is_optional(self):
        b = self.paired()

        def sets(i):
            return {"backup": {"enabled": True, "last_ok_at": int(self.now()), "sets": [{"id": f"2026122{i}-031700", "at": 1, "state": "ok"}]}}
        self.rounds(b, n=1, **sets(1))
        self.rounds(b, n=1, **sets(2))
        self.assertEqual(self.tg.sent, [])
        self.store().set("backup", "on")
        self.rounds(b, n=1, **sets(3))
        self.rounds(b, n=2, **sets(3))
        self.assertEqual(len(self.texts()), 1)

    def test_jobs(self):
        def job(name, state, ended):
            os.makedirs(f"{self.dir}/jobs/{name}", exist_ok=True)
            with open(f"{self.dir}/jobs/{name}/job.json", "w") as f:
                json.dump({"id": name, "action": "immich.update", "state": state, "ended_at": ended}, f)
        job("old", "failed", self.now() - 50)
        b = self.paired()
        job("new", "running", None)
        self.rounds(b, n=2)
        self.assertEqual(self.tg.sent, [])
        job("new", "failed", self.now())
        self.rounds(b, n=2)
        self.assertEqual(len(self.texts()), 1)
        self.assertIn("Cập nhật Immich", self.texts()[0])
        self.store().set("jobs", "off")
        job("two", "succeeded", self.now())
        self.rounds(b, n=2)
        self.assertEqual(len(self.texts()), 1)

    def test_security_can_be_switched_off(self):
        b = self.paired()
        self.store().set("security", "off")
        self.rounds(b, [issue("UPDATE_SECURITY", "warning")], 4)
        self.assertEqual(self.tg.sent, [])

    def test_history_that_stands_still(self):
        db = sqlite3.connect(f"{self.dir}/history.db")
        db.execute("CREATE TABLE samples_1m (t INTEGER PRIMARY KEY, cpu REAL, ram REAL, temp REAL, disk REAL, backup REAL)")
        db.execute("INSERT INTO samples_1m VALUES (?,1,1,1,1,1)", (int(self.now()) - 3600,))
        db.commit(), db.close()
        b = self.paired()
        self.rounds(b, n=4)
        self.assertIn("lịch sử", "".join(self.texts()))

    def test_send_test(self):
        b = self.paired(ME, WIFE)
        self.store().save("test.json", {"id": "n1"})
        b.step(), b.step()
        self.assertEqual({m["chat_id"] for m in self.tg.sent}, {ME, WIFE})
        self.assertEqual(self.health()["test"], {"id": "n1", "sent": 2, "failed": 0})


class Commands(Base):
    def cli(self, *argv, stdin=""):
        out = io.StringIO()
        with mock.patch.dict(os.environ, {"IZZ_TELEGRAM_TEST_API": self.tg.url}), \
                mock.patch.object(sys, "stdin", io.StringIO(stdin)), redirect_stdout(out):
            os.environ.pop("INVOCATION_ID", None), os.environ.pop("CREDENTIALS_DIRECTORY", None)
            rc = B.main([*argv, "--state", f"{self.dir}/state"])
        return rc, out.getvalue()

    def test_check_token(self):
        self.assertEqual(self.cli("check-token", stdin=TOKEN + "\n"), (0, "nha_minh_bot\n"))
        self.assertEqual(self.cli("check-token", stdin="junk\n"), (1, "bad\n"))
        self.assertEqual(self.cli("check-token", stdin=TOKEN[:-1] + "x\n"), (1, "revoked\n"))
        self.tg.fail["getWebhookInfo"] = [(200, {"ok": True, "result": {"url": "https://x"}})]
        self.assertEqual(self.cli("check-token", stdin=TOKEN + "\n"), (1, "webhook\n"))
        self.tg.fail["getMe"] = [(502, b"")]
        self.assertEqual(self.cli("check-token", stdin=TOKEN + "\n"), (1, "offline\n"))
        self.assertNotIn("secret", self.log.getvalue())

    def test_people(self):
        self.people(ME, WIFE)
        self.assertEqual(self.cli("people")[1].count("\n"), 2)
        self.assertEqual(self.cli("unpair", "9")[0], 1)
        self.assertEqual(self.cli("unpair", "1")[0], 0)
        self.assertEqual([p["id"] for p in self.store().people()], [WIFE])

    def test_state_for_the_page(self):
        rc, out = self.cli("state-json")
        self.assertEqual((rc, json.loads(out)["state"]), (0, "unknown"))
        self.paired()
        d = json.loads(self.cli("state-json")[1])
        self.assertEqual((d["enabled"], d["state"], d["recipients"]), (True, "ok", 1))
        self.assertNotIn(str(ME), json.dumps(d))
        self.people()
        self.assertEqual(json.loads(self.cli("state-json")[1])["state"], "waiting")
        h = self.health()
        self.store().save("health.json", {**h, "updated_at": h["updated_at"] - 1000})
        self.assertEqual(json.loads(self.cli("state-json")[1])["state"], "unknown")


class OneSource(unittest.TestCase):
    def test_the_collector_no_longer_talks_to_telegram(self):
        with open(os.path.join(WEB, "collector.py")) as f:
            src = f.read()
        self.assertNotIn("api.telegram.org", src)
        self.assertNotIn("sendMessage", src)


if __name__ == "__main__":
    unittest.main()
