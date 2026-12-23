#!/usr/bin/env python3
"""izz-immich control panel: the unprivileged web server (docs/CONTRACT.md 1, 4, 5).

Runs as user izz-web on 127.0.0.1:8686 and is reached through an SSH tunnel or `tailscale serve`.
It cannot run a command. It reads the files named in the contract, and passes every change to the
root helper over a Unix socket; the helper decides again by itself whether the change is allowed.

What a request has to pass, in this order:
  Host    on the list                                      stops DNS rebinding
  Origin  exactly ours for POST, never foreign for GET     stops other web pages
  cookie  HttpOnly, one per paired device                  not readable by scripts
  token   X-Izz-Csrf, kept by our page only                cookies ignore the port, so Immich on the
                                                           same machine receives ours; alone it is useless
Started with python3 -I by systemd. The only settings are the environment variables
IZZ_WEB_TAILNET (MagicDNS name) and IZZ_WEB_PORT, both written by `izz-immich web`.
"""
import base64
import collections
import contextlib
import dataclasses
import grp
import hashlib
import hmac
import html.parser
import http.server
import importlib.util
import json
import logging
import math
import os
import pathlib
import re
import secrets
import socket
import socketserver
import sqlite3
import sys
import threading
import time
import typing
import urllib.parse

HERE = os.path.dirname(os.path.realpath(__file__))
LOG = logging.getLogger("izz-web")

PORT, TAILNET_PORT = 8686, 10443
SESSION_IDLE = 15 * 60              # the token of an open page
DEVICE_IDLE = 30 * 86400            # a paired device nobody uses
CODE_LIFE, CODE_TRIES = 600, 5
PLAN_LIFE = 300
JOB_SHOWN = 600                     # how long an ended job still counts as the current one
HEAD_MAX, BODY_MAX = 16 * 1024, 8 * 1024
FILE_MAX, PAGE_MAX = 4 << 20, 32 << 20
CHUNK, LINE_MAX = 256 * 1024, 4000  # events per answer; characters of one log line
HELPER_MAX = 256 * 1024
MAX_THREADS = 32
POSTS_PER_MINUTE, GETS_PER_MINUTE, PAIRS_PER_MINUTE = 30, 600, 20
POWERFUL = {"root", "docker", "sudo", "lxd", "disk"}

JOB_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{7,63}")
JOB_KEYS = ("id", "action", "args", "device", "title", "risk", "state", "started_at", "ended_at")
JOB_STATES = {"running", "succeeded", "verify_failed", "failed", "interrupted", "needs_reboot"}
HISTORY_TABLES = ("nights", "samples_1m", "samples_15m", "samples_1d")

ERRORS = {  # code: (HTTP status, vi, en)
    "BAD_REQUEST": (400, "Yêu cầu không hợp lệ.", "Invalid request."),
    "NOT_PAIRED": (401, "Thiết bị này chưa được ghép.", "This device is not paired."),
    "ORIGIN": (403, "Yêu cầu đến từ một trang khác.", "The request came from another page."),
    "FUNNEL": (403, "Trang này không mở ra Internet. Hãy tắt Tailscale Funnel.", "This page is not open to the Internet. Turn off Tailscale Funnel."),
    "CSRF": (403, "Phiên đã hết hạn. Tải lại trang.", "The session expired. Reload the page."),
    "CODE_EXPIRED": (403, "Mã đã hết hạn. Lấy mã mới: sudo izz-immich web pair", "The code expired. Get a new one: sudo izz-immich web pair"),
    "CODE_WRONG": (403, "Mã không đúng hoặc đã hết hạn. Lấy mã mới: sudo izz-immich web pair", "Wrong or expired code. Get a new one: sudo izz-immich web pair"),
    "TOO_MANY_TRIES": (429, "Sai 5 lần nên mã đã bị huỷ. Lấy mã mới: sudo izz-immich web pair", "Cancelled after 5 wrong tries. Get a new code: sudo izz-immich web pair"),
    "NOT_FOUND": (404, "Không có mục này.", "Not found."),
    "PLAN_EXPIRED": (409, "Kế hoạch đã hết hạn. Làm lại từ đầu.", "The plan expired. Start again."),
    "TOO_LARGE": (413, "Yêu cầu quá lớn.", "The request is too large."),
    "HOST": (421, "Địa chỉ này không được phép.", "This address is not allowed."),
    "SLOW_DOWN": (429, "Quá nhiều yêu cầu. Đợi một phút.", "Too many requests. Wait a minute."),
    "HEAD_TOO_LARGE": (431, "Yêu cầu quá lớn.", "The request is too large."),
    "INTERNAL": (500, "Trang điều khiển gặp lỗi. Xem: journalctl -u izz-immich-web", "The control panel failed. See: journalctl -u izz-immich-web"),
    "UNSUPPORTED": (501, "Không hỗ trợ.", "Not supported."),
    "SERVER_BUSY": (503, "Trang điều khiển đang bận.", "The control panel is busy."),
    "NO_PAGE": (503, "Thiếu tệp giao diện. Chạy: sudo izz-immich web install", "The page file is missing. Run: sudo izz-immich web install"),
    "NO_MEASUREMENT": (503, "Chưa có số đo.", "No measurement yet."),
    "NO_HISTORY": (503, "Không đọc được lịch sử.", "The history cannot be read."),
    "HELPER_DOWN": (503, "Không liên lạc được với trợ thủ. Chạy: sudo izz-immich web status", "The helper does not answer. Run: sudo izz-immich web status"),
    # Not the same: the request was sent, so the work may be running.
    "HELPER_TIMEOUT": (503, "Không rõ việc đã bắt đầu chưa. Xem Nhật ký trước khi thử lại.", "It is not clear whether this started. Check the log before trying again."),
    "NOT_SAVED": (503, "Đã gỡ, nhưng chưa lưu được xuống ổ. Dọn ổ rồi gỡ lại.", "Removed, but it could not be saved to disk. Free some space, then remove it again."),
}


@dataclasses.dataclass
class Config:
    """There is no setting for the listening address: it is always 127.0.0.1."""
    port: int = PORT
    tailnet: str = ""
    status: str = "/run/izz-immich/status.json"
    pair: str = "/run/izz-immich/pair.json"
    helper: str = "/run/izz-immich/helper.sock"
    jobs: str = "/var/lib/izz-immich-jobs"
    history: str = "/var/lib/izz-immich-history/history.db"
    history_module: str = os.path.join(HERE, "history.py")
    db: str = "/var/lib/izz-immich-web/web.db"
    index: str = os.path.join(HERE, "ui", "index.html")
    now: typing.Callable[[], float] = time.time


class Refuse(Exception):
    def __init__(self, code, status=None, message=None, cookie=None):
        super().__init__(code)
        known = ERRORS.get(code)
        self.code, self.cookie = code, cookie
        self.status = status or known[0]
        self.message = message or {"vi": known[1], "en": known[2]}


class TooLarge(Exception):
    pass


# ---- small helpers -----------------------------------------------------------
def digest(secret):
    # Every secret here is random with 128 bits or more, so a plain hash is enough. PINs never come here.
    return hashlib.sha256(secret.encode("utf-8", "surrogatepass")).hexdigest()


def is_number(x):
    return isinstance(x, (int, float)) and not isinstance(x, bool) and math.isfinite(x)


def is_text(x):
    return isinstance(x, dict) and all(isinstance(x.get(k), str) for k in ("vi", "en"))


def no_constant(name):
    raise ValueError(name)          # NaN and Infinity are not JSON


def parse(raw):
    try:
        return json.loads(raw, parse_constant=no_constant)
    except RecursionError:
        raise ValueError("nested too deeply") from None


def read_file(path, limit=FILE_MAX):
    """Never follows a link in the last part of the path."""
    with open(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC), "rb") as f:
        raw = f.read(limit + 1)
    if len(raw) > limit:
        raise ValueError("file too large")
    return raw


def read_object(path):
    """A JSON object, or None when the file is missing or unusable."""
    try:
        out = parse(read_file(path))
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as e:
        LOG.error("cannot read %s: %s", path, e)
        return None
    return out if isinstance(out, dict) else None


# Second layer only: the tool must not print secrets in the first place. The lengths are bounded so
# that a long line cannot keep the pattern busy.
SECRETS = [
    (re.compile(r'(?i)("?[\w-]{0,40}(?:password|passwd|secret|token|api[-_]?key)[\w-]{0,40}"?\s{0,4}[:=]\s{0,4}"?)[^\s",;]+'), r"\1***"),
    (re.compile(r"(?i)\b(bearer\s{1,4})\S+"), r"\1***"),
    (re.compile(r"\btskey-[\w-]+"), "***"),
    (re.compile(r"(?i)\b([a-z]{1,10}://)[^/@\s]{1,200}@"), r"\1***@"),
]


def redact(text):
    if not isinstance(text, str):
        return text
    if len(text) > LINE_MAX:
        text = text[:LINE_MAX] + " [...]"
    for pattern, new in SECRETS:
        text = pattern.sub(new, text)
    return text


def tailnet_name(name):
    name = name.strip(" ").rstrip(".").lower()
    if name and not re.fullmatch(r"(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+ts\.net", name):
        raise ValueError("not a MagicDNS name")
    return name


def port_number(text):
    if not re.fullmatch(r"[0-9]{4,5}", text) or not 1024 <= int(text) <= 65535:
        raise ValueError("not a usable port")
    return int(text)


def too_powerful(ids, groups):
    """Why this process must not run, or ''. A web server with these rights would be root in disguise."""
    if 0 in ids:
        return "refusing to run as root"
    bad = POWERFUL & set(groups)
    return f"refusing to run in group {', '.join(sorted(bad))}: that equals root" if bad else ""


class Inline(html.parser.HTMLParser):
    """Collects the text of inline <script> and <style>, to allow exactly these and no others."""
    def __init__(self, text):
        super().__init__(convert_charrefs=True)
        self.found, self.tag = {"script": [], "style": []}, None
        self.feed(text)
        self.close()

    def handle_starttag(self, tag, attrs):
        if tag in self.found:
            self.tag = tag
            self.found[tag].append("")

    def handle_endtag(self, tag):
        self.tag = None

    def handle_data(self, data):
        if self.tag:
            self.found[self.tag][-1] += data

    def sources(self, tag):
        return " ".join("'sha256-" + base64.b64encode(hashlib.sha256(t.encode()).digest()).decode() + "'" for t in self.found[tag]) or "'none'"


API_CSP = "default-src 'none'; frame-ancestors 'none'"


def page_csp(page):
    # Browsers normalise line ends before they hash.
    inline = Inline(page.decode("utf-8").replace("\r\n", "\n").replace("\r", "\n"))
    return "; ".join([
        "default-src 'self'", "script-src " + inline.sources("script"), "style-src " + inline.sources("style"),
        # style="..." only: it cannot run code, and it cannot load anything because of the next lines.
        "style-src-attr 'unsafe-inline'",
        "img-src 'self' data:", "font-src data:", "connect-src 'self'", "object-src 'none'",
        "base-uri 'none'", "form-action 'none'", "frame-ancestors 'none'"])


# ---- devices, sessions, activity ---------------------------------------------
class Store:
    """Memory is what counts while the server runs; web.db is its copy on disk.

    A full disk is exactly when people need this page, so a failed write is logged, kept and tried
    again, and only revoking a device treats it as an error."""

    def __init__(self, path):
        self.path, self.lock, self.queue = path, threading.RLock(), []
        self.devices, self.names, self.sessions, self.codes = {}, {}, {}, {}
        self.activity = collections.deque(maxlen=300)
        try:
            self.load()
        except sqlite3.OperationalError as e:       # disk full, no rights: the file may be fine
            LOG.error("web.db cannot be read, devices must pair again: %s", e)
        except sqlite3.DatabaseError as e:          # not a database any more
            LOG.error("web.db is damaged and was set aside, devices must pair again: %s", e)
            os.replace(path, path + ".damaged")
            self.load()
        except OSError as e:
            LOG.error("web.db cannot be opened, devices must pair again: %s", e)

    def load(self):
        os.close(os.open(self.path, os.O_RDWR | os.O_CREAT | os.O_CLOEXEC, 0o600))
        with contextlib.closing(sqlite3.connect(self.path, timeout=3)) as con, con:
            con.execute("CREATE TABLE IF NOT EXISTS devices(id TEXT PRIMARY KEY, name TEXT, token TEXT, key TEXT, created REAL, last_seen REAL, revoked INTEGER DEFAULT 0)")
            con.execute("CREATE TABLE IF NOT EXISTS codes(code TEXT PRIMARY KEY, fails INTEGER, used INTEGER, at REAL)")
            con.execute("CREATE TABLE IF NOT EXISTS activity(id TEXT PRIMARY KEY, at REAL, device TEXT, vi TEXT, en TEXT, state TEXT, job TEXT)")
            con.execute("DELETE FROM activity WHERE id NOT IN (SELECT id FROM activity ORDER BY at DESC LIMIT 2000)")
            for id_, name, token, key, seen, revoked in con.execute("SELECT id, name, token, key, last_seen, revoked FROM devices ORDER BY created"):
                self.names[id_] = name
                if not revoked:
                    self.devices[id_] = {"id": id_, "name": name, "token": token, "key": key, "last_seen": seen, "saved": seen}
            for code, fails, used in con.execute("SELECT code, fails, used FROM codes"):
                self.codes[code] = {"fails": fails, "used": bool(used)}
            rows = con.execute("SELECT id, at, device, vi, en, state, job FROM activity ORDER BY at DESC, rowid DESC LIMIT 300").fetchall()
        for id_, at, device, vi, en, state, job in rows:
            self.activity.append({"id": id_, "at": at, "device": device, "title": {"vi": vi, "en": en}, "state": state, "job": job})

    def save(self, sql, *args):
        with self.lock:
            self.queue.append((sql, args))
            return self.flush()

    def flush(self):
        """True only when everything is on disk."""
        with self.lock:
            if not self.queue:
                return True
            try:
                with contextlib.closing(sqlite3.connect(self.path, timeout=3)) as con, con:
                    for sql, args in self.queue:
                        con.execute(sql, args)
            except sqlite3.Error as e:
                LOG.error("web.db not written, %d changes waiting: %s", len(self.queue), e)
                return False
            self.queue.clear()
            return True

    # -- pairing
    def pair(self, offer, code, name, now):
        want, until = (offer or {}).get("code_sha256"), (offer or {}).get("expires_at")
        with self.lock:                 # one request at a time, or a code could work twice
            if not isinstance(want, str) or not re.fullmatch(r"[0-9a-f]{64}", want) or not is_number(until) \
                    or until > now + CODE_LIFE + 60:
                raise Refuse("CODE_WRONG")
            seen = self.codes.setdefault(want, {"fails": 0, "used": False})
            if seen["fails"] >= CODE_TRIES:
                raise Refuse("TOO_MANY_TRIES")
            good = hmac.compare_digest(digest(code), want) and not seen["used"]
            if good and now >= until:       # said only to someone who has the right code
                raise Refuse("CODE_EXPIRED")
            if good:
                seen["used"] = True
            elif not seen["used"]:
                seen["fails"] += 1
            self.save("INSERT OR REPLACE INTO codes VALUES(?,?,?,?)", want, seen["fails"], int(seen["used"]), now)
            if not good:
                raise Refuse("CODE_WRONG")
            token, key = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
            d = {"id": secrets.token_hex(8), "name": name, "token": digest(token), "key": digest(key), "last_seen": now, "saved": now}
            self.devices[d["id"]], self.names[d["id"]] = d, name
            self.save("INSERT INTO devices(id, name, token, key, created, last_seen) VALUES(?,?,?,?,?,?)", d["id"], name, d["token"], d["key"], now, now)
            self.record(name, {"vi": "Ghép thiết bị", "en": "Paired a device"}, now)
            return d, token, key

    # -- who is asking
    def device(self, tokens, now):
        """The paired device that owns one of these cookies. Another page on this machine can plant
        cookies of the same name, so each of them is tried."""
        with self.lock:
            for h in map(digest, tokens):
                for d in list(self.devices.values()):
                    if hmac.compare_digest(d["token"], h):
                        if now - d["last_seen"] > DEVICE_IDLE:
                            self.forget(d["id"])
                            return None
                        return d
        return None

    def touch(self, d, now):
        with self.lock:
            d["last_seen"] = now
            if now - d["saved"] > 300 and not self.queue:
                d["saved"] = now
                self.save("UPDATE devices SET last_seen=? WHERE id=?", now, d["id"])

    def session_open(self, d, now):
        with self.lock:
            for h in [h for h, s in self.sessions.items() if now - s["used"] > SESSION_IDLE]:
                del self.sessions[h]
            mine = [h for h, s in self.sessions.items() if s["device"] == d["id"]]
            for h in mine[:-15]:        # a device needs one per open tab, not hundreds
                del self.sessions[h]
            token = secrets.token_urlsafe(32)
            self.sessions[digest(token)] = {"device": d["id"], "used": now}
            return token

    def session_valid(self, d, token, now):
        with self.lock:
            s = self.sessions.get(digest(token))
            if not s or s["device"] != d["id"] or now - s["used"] > SESSION_IDLE:
                return False
            s["used"] = now
            return True

    def forget(self, id_):
        with self.lock:
            self.devices.pop(id_, None)
            for h in [h for h, s in self.sessions.items() if s["device"] == id_]:
                del self.sessions[h]
            return self.save("UPDATE devices SET revoked=1, token='', key='' WHERE id=?", id_)

    # -- activity
    def record(self, device, title, now, state="succeeded", job=None):
        with self.lock:
            a = {"id": secrets.token_hex(8), "at": now, "device": device, "title": title, "state": state, "job": job}
            self.activity.appendleft(a)
            self.save("INSERT INTO activity VALUES(?,?,?,?,?,?,?)", a["id"], now, device, title["vi"], title["en"], state, job)

    def settle(self, a, state, title):
        with self.lock:
            if (a["state"], a["title"]) != (state, title):
                a["state"], a["title"] = state, title
                self.save("UPDATE activity SET state=?, vi=?, en=? WHERE id=?", state, title["vi"], title["en"], a["id"])


# ---- server ------------------------------------------------------------------
class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    block_on_close = False
    request_queue_size = 32
    read_seconds, answer_seconds = 10, 180

    def __init__(self, cfg):
        self.cfg, self.store = cfg, Store(cfg.db)
        self.slots, self.deadlines = threading.BoundedSemaphore(MAX_THREADS), {}
        self.lock, self.hits, self.plans = threading.Lock(), {}, {}
        self.page, self.history_payload, self.next_flush = (None, b"", ""), None, 0
        super().__init__(("127.0.0.1", cfg.port), Handler)
        port = self.server_address[1]
        self.origins = {f"{h}:{port}": f"http://{h}:{port}" for h in ("127.0.0.1", "localhost")}
        if cfg.tailnet:
            self.origins[f"{cfg.tailnet}:{TAILNET_PORT}"] = f"https://{cfg.tailnet}:{TAILNET_PORT}"

    def server_bind(self):
        # The version in http.server asks DNS for our own name, which can hang.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "localhost", self.server_address[1]

    # -- a limited number of connections, each with a limited life
    def process_request(self, request, client_address):
        if not self.slots.acquire(blocking=False):
            with contextlib.suppress(OSError):
                request.settimeout(1)
                request.sendall(b"HTTP/1.0 503 Busy\r\nContent-Length: 0\r\nRetry-After: 2\r\nConnection: close\r\n\r\n")
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self.slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.deadlines.pop(request, None)
            self.slots.release()

    def service_actions(self):
        # A socket timeout starts again with every byte; this limit does not.
        now = time.monotonic()
        for request, until in list(self.deadlines.items()):
            if now > until:
                with contextlib.suppress(OSError):
                    request.shutdown(socket.SHUT_RDWR)
        if self.store.queue and now > self.next_flush:
            self.next_flush = now + 60
            self.store.flush()

    def handle_error(self, request, client_address):
        if not isinstance(sys.exc_info()[1], (ConnectionError, TimeoutError)):
            LOG.exception("connection failed")

    def allow(self, key, limit):
        now = self.cfg.now()
        with self.lock:
            for k in [k for k, q in self.hits.items() if not q or now - q[-1] > 60]:
                del self.hits[k]
            q = self.hits.setdefault(key, collections.deque())
            while q and now - q[0] > 60:
                q.popleft()
            if len(q) >= limit:
                raise Refuse("SLOW_DOWN")
            q.append(now)

    # -- the root helper
    def ask(self, request, seconds=90):
        sent = False
        try:
            with socket.socket(socket.AF_UNIX) as s:
                s.settimeout(seconds)
                s.connect(self.cfg.helper)
                sent = True
                s.sendall(json.dumps(request).encode() + b"\n")
                with s.makefile("rb") as f:
                    line = f.readline(HELPER_MAX + 1)
            if not line.endswith(b"\n") or len(line) > HELPER_MAX:
                raise ValueError("incomplete answer")
            out = parse(line)
            if not isinstance(out, dict) or not isinstance(out.get("ok"), bool):
                raise ValueError("unexpected answer")
        except (OSError, ValueError) as e:
            LOG.error("helper, %s: %s", request["op"], e)
            raise Refuse("HELPER_TIMEOUT" if sent and request["op"] == "run" else "HELPER_DOWN") from None
        if out["ok"]:
            return out
        code = out.get("error")
        if not isinstance(code, str) or not re.fullmatch(r"[A-Z][A-Z0-9_]{1,39}", code):
            code = "FAILED"
        status = 429 if "LOCKED" in code else 403 if code.startswith("PIN") else 409 if "BUSY" in code or code.startswith("PLAN") \
            else 503 if code in ("STATUS_STALE", "JOB_START_FAILED", "TIMEOUT", "INTERNAL") else 400
        known = ERRORS.get(code, (0, "Không làm được. Mã: " + code, "Could not do this. Code: " + code))
        raise Refuse(code, status, out["message"] if is_text(out.get("message")) else {"vi": known[1], "en": known[2]})

    # -- files of the contract
    def job(self, id_):
        if not JOB_ID.fullmatch(id_):
            return None
        j = read_object(os.path.join(self.cfg.jobs, id_, "job.json"))
        if not j or j.get("id") != id_ or j.get("state") not in JOB_STATES:
            return None
        j = {k: j.get(k) for k in JOB_KEYS}
        if isinstance(j["device"], str):
            j["device"] = self.store.names.get(j["device"], j["device"])
        return j

    def current_job(self):
        """The running job, or else the one that has just ended, so that reopening the page shows how it went."""
        try:
            ids = os.listdir(self.cfg.jobs)
        except FileNotFoundError:
            return None
        jobs, now = [j for j in map(self.job, ids) if j], self.cfg.now()
        when = lambda j, k: j[k] if is_number(j[k]) else 0
        running = [j for j in jobs if j["state"] == "running"]
        if running:
            return max(running, key=lambda j: when(j, "started_at"))
        return max((j for j in jobs if now - when(j, "ended_at") <= JOB_SHOWN), key=lambda j: when(j, "ended_at"), default=None)

    def events(self, id_, offset):
        """Whole lines from this byte on. Returns (events, next offset)."""
        path = os.path.join(self.cfg.jobs, id_, "events.jsonl")
        try:
            with open(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC), "rb") as f:
                if offset > os.fstat(f.fileno()).st_size:
                    raise Refuse("BAD_REQUEST")
                f.seek(offset)
                raw = f.read(CHUNK)
        except FileNotFoundError:       # the job has not written anything yet
            if offset:
                raise Refuse("BAD_REQUEST") from None
            return [], 0
        lost = {"t": int(self.cfg.now()), "type": "log", "line": "[izz-immich] một dòng nhật ký không đọc được / one log line is unreadable"}
        end = raw.rfind(b"\n") + 1
        if not end:
            # Without this, one endless line would stop the log at this place for ever.
            return ([lost], offset + len(raw)) if len(raw) == CHUNK else ([], offset)
        out = []
        for line in raw[:end].splitlines():
            try:
                e = parse(line)
            except ValueError:
                e = None
            if not isinstance(e, dict):
                e = lost
            if e.get("type") == "log":
                e["line"] = redact(e.get("line"))
            out.append(e)
        return out, offset + end

    def history(self, days):
        # python3 -I does not search our own folder, so the module is loaded by its path.
        if not self.history_payload:
            try:
                spec = importlib.util.spec_from_file_location("izz_history", self.cfg.history_module)
                module = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(module)
                self.history_payload = module.history_payload
            except (OSError, ImportError, SyntaxError, AttributeError) as e:
                LOG.error("history.py: %s", e)
                raise Refuse("NO_HISTORY") from None
        out = self.history_payload(self.cfg.history, days)
        # The reader answers "nothing" for a file it cannot open. The page must be able to tell the difference.
        try:
            uri = pathlib.Path(self.cfg.history).resolve().as_uri() + "?mode=ro"
            with contextlib.closing(sqlite3.connect(uri, uri=True, timeout=3)) as con:
                for table in HISTORY_TABLES:
                    con.execute(f"SELECT 1 FROM {table} LIMIT 1").fetchone()
            readable = True
        except (sqlite3.Error, OSError) as e:
            LOG.error("history.db: %s", e)
            readable = False
        return out | {"readable": readable}

    def index(self):
        try:
            st = os.stat(self.cfg.index)
            stamp = (st.st_ino, st.st_mtime_ns, st.st_size)
            if self.page[0] != stamp:
                raw = read_file(self.cfg.index, PAGE_MAX)
                self.page = (stamp, raw, page_csp(raw))
        except (OSError, ValueError) as e:
            LOG.error("page: %s", e)
            raise Refuse("NO_PAGE") from None
        return self.page[1:]


class Reader:
    """Limits the request line and headers together; http.server alone would accept 6 MB of them."""
    def __init__(self, raw):
        self.raw, self.left = raw, HEAD_MAX

    def readline(self, size=-1):
        line = self.raw.readline(self.left + 1 if size < 0 else min(size, self.left + 1))
        self.left -= len(line)
        if self.left < 0:
            raise TooLarge
        return line

    def __getattr__(self, name):
        return getattr(self.raw, name)


class Handler(http.server.BaseHTTPRequestHandler):
    """One request per connection (HTTP/1.0): nothing is left over that could be read as a second one."""
    timeout = 10
    request_version, requestline, path = "HTTP/1.0", "", ""     # for answers to requests that were never parsed
    unread = True                       # the client may still be sending

    # -- plumbing
    def setup(self):
        self.server.deadlines[self.request] = time.monotonic() + self.server.read_seconds
        super().setup()
        self.rfile = Reader(self.rfile)

    def handle(self):
        try:
            self.handle_one_request()
        except TooLarge:
            self.refuse(Refuse("HEAD_TOO_LARGE"))
        except (ConnectionError, TimeoutError):
            return                      # the other side is gone; nobody is left to answer
        if self.unread:
            # Closing with unread input sends a reset, and the client may never see the answer.
            with contextlib.suppress(OSError):
                self.connection.shutdown(socket.SHUT_WR)
                self.connection.settimeout(0.2)
                for _ in range(64):
                    if not self.connection.recv(65536):
                        break

    def version_string(self):
        return "izz-immich"

    def log_request(self, *args):
        pass                            # what matters is logged by note()

    def note(self, what, **more):
        # JSON keeps line breaks sent by a client from forging a second log line.
        LOG.info("%s", json.dumps({"event": what} | more, ensure_ascii=False))

    def send_error(self, code, message=None, explain=None):
        self.refuse(Refuse("UNSUPPORTED" if code in (501, 505) else "HEAD_TOO_LARGE" if code in (414, 431) else "BAD_REQUEST"))

    def refuse(self, r):
        if r.status in (403, 421, 429, 503):
            self.note("refused", code=r.code, path=self.path.partition("?")[0][:80])
        self.answer({"error": r.code, "message": r.message}, r.status, r.cookie)

    def answer(self, obj, status=200, cookie=None):
        # "<" is escaped as well, in case anything ever treats this as HTML.
        self.send(json.dumps(obj).replace("<", "\\u003c").encode(), "application/json; charset=utf-8", API_CSP, status, cookie)

    def send(self, body, kind, csp, status=200, cookie=None):
        self.connection.settimeout(self.server.answer_seconds)      # for the whole body; tunnels can be slow
        self.server.deadlines[self.request] = time.monotonic() + self.server.answer_seconds
        if self.request_version == "HTTP/0.9":
            self.request_version = "HTTP/1.0"                       # or the headers would be left out
        self.send_response(status)
        for k, v in (("Content-Type", kind), ("Content-Length", str(len(body))), ("Content-Security-Policy", csp),
                     ("Cache-Control", "no-store"), ("X-Content-Type-Options", "nosniff"), ("X-Frame-Options", "DENY"),
                     ("Referrer-Policy", "no-referrer"), ("Cross-Origin-Resource-Policy", "same-origin"),
                     ("Cross-Origin-Opener-Policy", "same-origin"), ("Set-Cookie", cookie)):
            if v:
                self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    # -- checks
    def serve(self, routes):
        try:
            self.now = self.server.cfg.now()
            self.check_source()
            path, _, self.query = self.path.partition("?")
            m = re.fullmatch(r"/api/jobs/([^/]+)", path) if self.command == "GET" else None
            self.job_id = m[1] if m else ""
            route = routes.get(path) or (Handler.get_job if m else None)
            if not route:
                raise Refuse("NOT_FOUND")
            route(self)
        except Refuse as r:
            self.refuse(r)
        except (ConnectionError, TimeoutError):
            raise
        except Exception:
            LOG.exception("request failed")
            self.refuse(Refuse("INTERNAL"))

    def check_source(self):
        hosts = self.headers.get_all("Host", [])
        self.origin = self.server.origins.get(hosts[0].strip().lower()) if len(hosts) == 1 else None
        if not self.origin:
            raise Refuse("HOST")
        # tailscaled sets this header itself and removes copies sent by clients.
        if self.headers.get("Tailscale-Funnel-Request"):
            raise Refuse("FUNNEL")
        origins = self.headers.get_all("Origin", [])
        if origins != [self.origin] and (origins or self.command != "GET"):
            raise Refuse("ORIGIN")
        if self.path.startswith("/api/") and self.headers.get("Sec-Fetch-Site", "same-origin") not in ("same-origin", "none"):
            raise Refuse("ORIGIN")

    def cookie_name(self):
        return "__Host-izz" if self.origin.startswith("https:") else "izz"

    def cookie(self, value, age):
        return f"{self.cookie_name()}={value}; Path=/; Max-Age={age}; HttpOnly; SameSite=Strict" + ("; Secure" if self.origin.startswith("https:") else "")

    def cookies(self):
        pairs = [c.strip().partition("=") for c in "; ".join(self.headers.get_all("Cookie", [])).split(";")]
        return [v for k, _, v in pairs if k == self.cookie_name()][:5]

    def enter(self):
        """Every route except the page, /api/session and /api/pair starts here."""
        d = self.server.store.device(self.cookies(), self.now)
        if not d:
            raise Refuse("NOT_PAIRED")
        if not self.server.store.session_valid(d, self.headers.get("X-Izz-Csrf", ""), self.now):
            raise Refuse("CSRF")
        post = self.command == "POST"
        self.server.allow((d["id"], post), POSTS_PER_MINUTE if post else GETS_PER_MINUTE)
        self.server.store.touch(d, self.now)
        return d

    def body(self, required, optional=()):
        """The JSON object of a POST, with exactly the expected keys."""
        length = self.headers.get_all("Content-Length", [])
        if self.headers.get("Transfer-Encoding") or len(length) != 1 or not re.fullmatch(r"[0-9]{1,12}", length[0]):
            raise Refuse("BAD_REQUEST")
        if int(length[0]) > BODY_MAX:
            raise Refuse("TOO_LARGE")
        if self.headers.get("Content-Type", "").partition(";")[0].strip().lower() != "application/json":
            raise Refuse("BAD_REQUEST")
        raw = self.rfile.read(int(length[0]))
        self.unread = False
        try:
            if len(raw) != int(length[0]):
                raise ValueError("cut short")
            out = parse(raw)
        except ValueError:
            raise Refuse("BAD_REQUEST") from None
        if not isinstance(out, dict) or not set(required) <= set(out) <= set(required) | set(optional):
            raise Refuse("BAD_REQUEST")
        return out

    def number(self, name, default, low, high):
        try:
            values = urllib.parse.parse_qs(self.query, keep_blank_values=True, max_num_fields=5).get(name, [str(default)])
        except ValueError:
            raise Refuse("BAD_REQUEST") from None
        if len(values) != 1 or not re.fullmatch(r"[0-9]{1,15}", values[0]) or not low <= int(values[0]) <= high:
            raise Refuse("BAD_REQUEST")
        return int(values[0])

    # -- GET
    def get_page(self):
        body, csp = self.server.index()
        self.send(body, "text/html; charset=utf-8", csp)

    def session(self, d, csrf):
        try:
            pin_set = self.server.ask({"op": "pin.status"}, 5).get("set")
        except Refuse:
            pin_set = None              # not known; the page must not offer to set a first PIN because of this
        return {"paired": True, "csrf": csrf, "device": {"id": d["id"], "name": d["name"]}, "pin_set": pin_set if isinstance(pin_set, bool) else None}

    def get_session(self):
        # The cookie alone does not give a token: Immich on the same machine name receives the cookie too.
        store, cookies = self.server.store, self.cookies()
        d = store.device(cookies, self.now)
        if not d or not hmac.compare_digest(digest(self.headers.get("X-Izz-Key", "")), d["key"]):
            return self.answer({"paired": False})
        self.server.allow((d["id"], False), GETS_PER_MINUTE)
        store.touch(d, self.now)
        csrf = self.headers.get("X-Izz-Csrf", "")
        if not store.session_valid(d, csrf, self.now):
            csrf = store.session_open(d, self.now)
        # Send the cookie again, so that the 30 days start from the last visit.
        mine = [v for v in cookies if hmac.compare_digest(digest(v), d["token"])]
        self.answer(self.session(d, csrf), cookie=self.cookie(mine[0], DEVICE_IDLE) if mine else None)

    def get_status(self):
        self.enter()
        s = read_object(self.server.cfg.status)
        if not s or s.get("schema") != 1 or not is_number(s.get("measured_at")):
            raise Refuse("NO_MEASUREMENT")
        for i in s["issues"] if isinstance(s.get("issues"), list) else []:
            if isinstance(i, dict):
                i["tech"] = redact(i.get("tech"))
        # A time in the future means that the clock was moved. The age is then unknown, and must not look fresh.
        self.answer(s | {"age_s": round(abs(self.now - s["measured_at"]))})

    def get_history(self):
        self.enter()
        self.answer(self.server.history(self.number("days", 30, 1, 730)))

    def get_current(self):
        self.enter()
        self.answer({"job": self.server.current_job()})

    def get_job(self):
        self.enter()
        offset = self.number("offset", 0, 0, 10 ** 12)
        job = self.server.job(self.job_id)      # read before the events: a job shown as ended has all of them on disk
        if not job:
            raise Refuse("NOT_FOUND")
        events, following = self.server.events(self.job_id, offset)
        self.answer({"job": job, "events": events, "next": following})

    def get_devices(self):
        me, store = self.enter(), self.server.store
        with store.lock:
            out = [{"id": d["id"], "name": d["name"], "last_seen": int(d["last_seen"]), "current": d is me}
                   for d in store.devices.values() if self.now - d["last_seen"] <= DEVICE_IDLE]
        self.answer({"devices": out})

    def get_activity(self):
        self.enter()
        store = self.server.store
        with store.lock:
            items = list(store.activity)
        for a in items:
            if a["job"] and a["state"] == "running":
                j = self.server.job(a["job"])
                if j:
                    store.settle(a, j["state"], j["title"] if is_text(j["title"]) else a["title"])
                elif self.now - a["at"] > 60:
                    store.settle(a, "unknown", a["title"])
        self.answer({"items": [{"at": int(a["at"]), "device": a["device"], "title": a["title"], "state": a["state"]} for a in items[:200]]})

    # -- POST
    def post_pair(self):
        self.server.allow("pair", PAIRS_PER_MINUTE)
        b = self.body(["code"], ["device"])
        code, name = b["code"], b.get("device", "")
        if not isinstance(code, str) or not isinstance(name, str) or not code.strip():
            raise Refuse("BAD_REQUEST")
        code = re.sub(r"[\s-]", "", code).upper()
        name = " ".join("".join(c if c.isprintable() else " " for c in name).split())[:40] or "Thiết bị"
        d, token, key = self.server.store.pair(read_object(self.server.cfg.pair), code, name, self.now)
        self.note("paired", device=d["id"], name=name)
        self.answer(self.session(d, self.server.store.session_open(d, self.now)) | {"key": key}, cookie=self.cookie(token, DEVICE_IDLE))

    def post_plan(self):
        d = self.enter()
        b = self.body(["action"], ["args"])
        action, args = b["action"], b.get("args", {})
        # The helper has the list of actions and checks again; this only keeps nonsense away from it.
        if not isinstance(action, str) or not re.fullmatch(r"[a-z]{1,24}\.[a-z]{1,24}", action) or not isinstance(args, dict) \
                or not all(isinstance(v, str) for v in args.values()):
            raise Refuse("BAD_REQUEST")
        r = self.server.ask({"op": "plan", "action": action, "args": args, "device": d["id"]})
        plan_id, plan = r.get("plan_id"), r.get("plan")
        if not isinstance(plan_id, str) or not isinstance(plan, dict) or not is_number(r.get("expires_at")):
            LOG.error("helper, plan: unexpected answer")
            raise Refuse("HELPER_DOWN")
        with self.server.lock:
            plans = self.server.plans
            for k in [k for k, p in plans.items() if self.now > p["until"]]:
                del plans[k]
            plans[plan_id] = {"device": d["id"], "until": self.now + PLAN_LIFE, "action": action, "title": plan.get("title")}
        self.note("plan", device=d["id"], name=d["name"], action=action)
        self.answer({"plan_id": plan_id, "expires_at": r["expires_at"], "plan": plan})

    def post_run(self):
        d = self.enter()
        b = self.body(["plan_id"], ["pin"])
        plan_id, pin = b["plan_id"], b.get("pin")
        if not isinstance(plan_id, str) or not (pin is None or isinstance(pin, str) and len(pin) <= 12):
            raise Refuse("BAD_REQUEST")
        with self.server.lock:
            plan = self.server.plans.get(plan_id)
        if not plan or plan["device"] != d["id"] or self.now > plan["until"]:
            raise Refuse("PLAN_EXPIRED")
        who = {"device": d["id"], "name": d["name"], "action": plan["action"]}
        try:
            r = self.server.ask({"op": "run", "plan_id": plan_id, "device": d["id"]} | ({"pin": pin} if pin else {}))
        except Refuse as e:
            self.note("run refused", code=e.code, **who)
            raise
        job_id = r.get("job_id")
        if not isinstance(job_id, str) or not JOB_ID.fullmatch(job_id):
            LOG.error("helper, run: unexpected answer")
            raise Refuse("HELPER_TIMEOUT")
        with self.server.lock:
            self.server.plans.pop(plan_id, None)
        self.note("run", job=job_id, **who)
        title = plan["title"] if is_text(plan["title"]) else {"vi": plan["action"], "en": plan["action"]}
        self.server.store.record(d["name"], title, self.now, "running", job_id)
        self.answer({"job_id": job_id})

    def post_pin(self):
        d = self.enter()
        pin = self.body(["pin"])["pin"]
        if not isinstance(pin, str) or not re.fullmatch(r"[0-9]{6}", pin):
            raise Refuse("BAD_REQUEST")
        self.server.ask({"op": "pin.set", "pin": pin})
        self.note("pin set", device=d["id"], name=d["name"])
        self.server.store.record(d["name"], {"vi": "Đặt mã PIN", "en": "Set the PIN"}, self.now)
        self.answer({"ok": True})

    def post_revoke(self):
        me, store = self.enter(), self.server.store
        id_ = self.body(["id"])["id"]
        if not isinstance(id_, str) or id_ not in store.devices:
            raise Refuse("BAD_REQUEST")
        self.remove(me, id_)

    def post_logout(self):
        me = self.enter()
        self.body([])
        self.remove(me, me["id"])

    def remove(self, me, id_):
        store, name = self.server.store, self.server.store.names.get(id_, "")
        cookie = self.cookie("", 0) if id_ == me["id"] else None
        self.note("device removed", device=me["id"], name=me["name"], removed=id_)
        store.record(me["name"], {"vi": f"Gỡ thiết bị {name}", "en": f"Removed the device {name}"}, self.now)
        if not store.forget(id_):
            raise Refuse("NOT_SAVED", cookie=cookie)
        self.answer({"ok": True}, cookie=cookie)

    def do_GET(self):
        self.serve(GETS)

    def do_POST(self):
        self.serve(POSTS)


GETS = {"/": Handler.get_page, "/index.html": Handler.get_page, "/api/session": Handler.get_session, "/api/status": Handler.get_status,
        "/api/history": Handler.get_history, "/api/jobs/current": Handler.get_current, "/api/devices": Handler.get_devices,
        "/api/activity": Handler.get_activity}
POSTS = {"/api/pair": Handler.post_pair, "/api/plan": Handler.post_plan, "/api/run": Handler.post_run, "/api/pin": Handler.post_pin,
         "/api/devices/revoke": Handler.post_revoke, "/api/logout": Handler.post_logout}


def make_server(cfg):
    return Server(cfg)


def main():
    logging.basicConfig(stream=sys.stdout, level=logging.INFO, format="%(message)s")
    groups = []
    for gid in {*os.getgroups(), *os.getresgid()}:
        with contextlib.suppress(KeyError):     # a group without a name is not one of ours
            groups.append(grp.getgrgid(gid).gr_name)
    why = too_powerful([*os.getresuid(), *os.getresgid()], groups)
    if why:
        sys.exit("izz-immich web: " + why)
    os.umask(0o077)
    try:
        cfg = Config(port=port_number(os.environ.get("IZZ_WEB_PORT", str(PORT))))
    except ValueError as e:
        sys.exit(f"izz-immich web: IZZ_WEB_PORT: {e}")
    try:
        cfg.tailnet = tailnet_name(os.environ.get("IZZ_WEB_TAILNET", ""))
    except ValueError as e:
        LOG.error("IZZ_WEB_TAILNET ignored, only the SSH tunnel works: %s", e)
    try:
        server = make_server(cfg)
    except OSError as e:
        sys.exit(f"izz-immich web: cannot listen on 127.0.0.1:{cfg.port}: {e}")
    LOG.info("listening on 127.0.0.1:%d%s", cfg.port, f", also as {cfg.tailnet}:{TAILNET_PORT}" if cfg.tailnet else "")
    server.serve_forever()


if __name__ == "__main__":
    main()
