#!/usr/bin/env python3
"""izz-immich collector (root). Every 30 s: run `izz-immich api status`, check it,
publish /run/izz-immich/status.json, keep history, send alerts to ntfy.
Telegram is the work of telegram_bot.py alone, which reuses Alerter from here.

A failed measurement never touches status.json: the page then shows the old
numbers with their real age. Alerts only send; nothing is ever received.

    collector.py                     run for ever (systemd)
    collector.py --once              one cycle, exit 0 only if published
    collector.py --test-alert        send a test message on every configured channel
    collector.py --setup-ntfy [URL]  create a random topic and turn alerts on
    collector.py --mute HOURS        silence alerts for a while (0 = unmute)
    collector.py --alerts-off
"""
import argparse
import datetime
import grp
import json
import math
import os
import re
import secrets
import signal
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

COMMAND = ["/usr/local/bin/izz-immich", "api", "status"]
STATUS_PATH = "/run/izz-immich/status.json"
DB_PATH = "/var/lib/izz-immich-history/history.db"
ALERTS_PATH = "/var/lib/izz-immich/alerts.json"
STATE_PATH = "/var/lib/izz-immich/alert-state.json"
WEB_GROUP = "izz-web"

INTERVAL_S = 30
TIMEOUT_S = 25
MAX_BYTES = 2 * 1024 * 1024
SEND_TIMEOUT_S = 10
SEND_RETRY_S = 300
REPEAT_S = 86400
STREAK = 3              # measurements in a row, both to report and to recover
RAM_RETRY_S = 300
MIN_TOPIC = 24          # anyone who knows a public topic can read it


def log(message):
    print(f"collector: {message}", file=sys.stderr, flush=True)


# ---- Files --------------------------------------------------------------------

def web_gid():
    try:
        return grp.getgrnam(WEB_GROUP).gr_gid
    except KeyError:
        return -1       # no web user yet: the file stays unreadable to it


def give_to_web(fd, mode):
    os.fchown(fd, 0 if os.geteuid() == 0 else -1, web_gid())
    os.fchmod(fd, mode)


def ensure_dir(path, mode, web=False):
    if os.path.isdir(path):
        return
    os.makedirs(path, exist_ok=True)
    os.chmod(path, mode)
    if web:
        os.chown(path, -1, web_gid())


def write_atomic(path, data, mode, web=False):
    folder = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(prefix=".tmp-", dir=folder)
    try:
        with os.fdopen(fd, "wb") as f:
            if web:
                give_to_web(f.fileno(), mode)
            else:
                os.fchmod(f.fileno(), mode)
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def save_json(path, value):
    """Private (0600) JSON: alert settings hold a bot token."""
    ensure_dir(os.path.dirname(path), 0o700)
    write_atomic(path, json.dumps(value).encode(), 0o600)


def load_json(path):
    """{} when absent, None when unreadable or damaged (never overwrite that)."""
    try:
        # Some of these belong to another user: a pipe or a link there must not hold or mislead us.
        with open(os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_CLOEXEC), "rb") as f:
            if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
                raise OSError("not a regular file")
            value = json.loads(f.read(MAX_BYTES))
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as e:
        log(f"cannot read {path}: {type(e).__name__}")
        return None
    return value if isinstance(value, dict) else None


# ---- Measurement --------------------------------------------------------------

def run_status(command, timeout):
    """stdout of the status command, or raise. Output goes to a file so a child
    left holding a pipe cannot hang us; on timeout the whole group is killed."""
    with tempfile.TemporaryFile() as out:
        proc = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=out, start_new_session=True)
        try:
            rc = proc.wait(timeout)
        except subprocess.TimeoutExpired:
            raise RuntimeError(f"timeout after {timeout} s") from None
        finally:
            if proc.returncode is None:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait()
        if rc != 0:
            raise RuntimeError(f"exit code {rc}")
        out.seek(0)
        data = out.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise RuntimeError("output too large")
    return data


def is_num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def is_text(v):
    return isinstance(v, dict) and isinstance(v.get("vi"), str) and isinstance(v.get("en"), str)


def check_status(d):
    """None when d follows CONTRACT 2, else a short reason."""
    if not isinstance(d, dict) or d.get("schema") != 1:
        return "schema"
    if not is_num(d.get("measured_at")) or d["measured_at"] <= 0:
        return "measured_at"
    if not isinstance(d.get("tool_version"), str) or not isinstance(d.get("installed"), bool):
        return "tool_version/installed"
    if d.get("overall") not in ("ok", "warn", "bad", "unknown"):
        return "overall"
    parts = d.get("parts")
    for name in ("phone", "net", "immich", "disk", "backup"):
        p = parts.get(name) if isinstance(parts, dict) else None
        if not isinstance(p, dict) or p.get("state") not in ("ok", "warn", "bad", "off", "unknown"):
            return f"parts.{name}"
    metrics = d.get("metrics")
    if not isinstance(metrics, dict) or not all(v is None or is_num(v) for v in metrics.values()):
        return "metrics"
    for key in ("host", "immich", "backup"):
        if d.get(key) is not None and not isinstance(d[key], dict):
            return key
    for key in ("updates", "links", "disks"):
        if not isinstance(d.get(key, []), list):
            return key
    issues = d.get("issues")
    if not isinstance(issues, list):
        return "issues"
    for i in issues:
        if not (isinstance(i, dict) and isinstance(i.get("code"), str) and isinstance(i.get("part"), str)
                and i.get("severity") in ("critical", "warning", "info") and is_text(i.get("title"))):
            return "issues[]"
    return None


# ---- History ------------------------------------------------------------------

COLUMNS = ("cpu", "ram", "temp", "disk", "backup")
METRICS = ("cpu_pct", "ram_used_gb", "temp_c", "disk_free_gb", "backup_free_gb")
TABLES = (("samples_1m", 60, 48 * 3600), ("samples_15m", 900, 90 * 86400), ("samples_1d", 86400, 730 * 86400))
SET_ID = re.compile(r"(\d{4})(\d\d)(\d\d)-\d{6}")


def make_schema(con):
    for table, _, _ in TABLES:
        con.execute(f"CREATE TABLE IF NOT EXISTS {table} (t INTEGER PRIMARY KEY, "
                    + ", ".join(f"{c} REAL" for c in COLUMNS) + ")")
    # One row per backup set; kept after the set itself is pruned from the disk.
    con.execute("CREATE TABLE IF NOT EXISTS nights (set_id TEXT PRIMARY KEY, date TEXT, at INTEGER, state TEXT)")


def put(con, table, row, conflict="REPLACE"):
    con.execute(f"INSERT OR {conflict} INTO {table} VALUES ({','.join('?' * len(row))})", row)


class HistoryStore:
    """Writes to disk; when that fails (full disk) keeps going in RAM and copies
    the rows back once the disk accepts writes again."""

    def __init__(self, path, now):
        self.path, self.now = path, now
        self.ram = None
        self.retry_at = 0

    @property
    def in_ram(self):
        return self.ram is not None

    def _open_disk(self):
        folder = os.path.dirname(self.path)
        ensure_dir(folder, 0o750, web=True)
        os.chown(folder, -1, web_gid())       # the web user may be created later
        fd = os.open(self.path, os.O_CREAT | os.O_WRONLY, 0o640)
        try:
            give_to_web(fd, 0o640)
        finally:
            os.close(fd)
        con = sqlite3.connect(self.path, timeout=5)
        try:
            con.execute("PRAGMA journal_mode=DELETE")
            make_schema(con)
        except BaseException:
            con.close()
            raise
        return con

    def _write(self, con, doc):
        at = int(doc["measured_at"])
        metrics = doc["metrics"]
        put(con, "samples_1m", [at - at % 60] + [metrics.get(m) for m in METRICS])
        # Coarser rows are recomputed from the finer table, so restarts lose nothing.
        for (src, _, _), (dst, size, _) in zip(TABLES, TABLES[1:]):
            start = at - at % size
            avg = ", ".join(f"AVG({c})" for c in COLUMNS)
            row = con.execute(f"SELECT {avg} FROM {src} WHERE t >= ? AND t < ?", (start, start + size)).fetchone()
            put(con, dst, [start, *row])
        for table, _, keep in TABLES:
            con.execute(f"DELETE FROM {table} WHERE t < ?", (at - keep,))
        sets = (doc.get("backup") or {}).get("sets")
        for s in sets if isinstance(sets, list) else []:
            if not isinstance(s, dict) or s.get("state") not in ("ok", "partial", "failed"):
                continue
            m = SET_ID.fullmatch(str(s.get("id")))
            if m:       # the id carries the server's local date
                put(con, "nights", [m[0], "-".join(m.groups()), s.get("at") if is_num(s.get("at")) else None, s["state"]])
        oldest = datetime.date.fromtimestamp(max(at - TABLES[-1][2], 0)).isoformat()
        con.execute("DELETE FROM nights WHERE date < ?", (oldest,))

    def _to_disk(self, doc):
        con = self._open_disk()
        try:
            with con:
                if self.ram is not None:
                    for table in [t[0] for t in TABLES] + ["nights"]:
                        for row in self.ram.execute(f"SELECT * FROM {table}"):
                            # A RAM average covers only part of its bucket: never let it
                            # replace a coarse row already on disk.
                            put(con, table, row, "IGNORE" if table in ("samples_15m", "samples_1d") else "REPLACE")
                self._write(con, doc)
        finally:
            con.close()

    def add(self, doc):
        """True when the data is safely on disk."""
        if self.ram is None or self.now() >= self.retry_at:
            try:
                self._to_disk(doc)
                if self.ram is not None:
                    log("history is written to disk again")
                    self.ram.close()
                    self.ram = None
                return True
            except (sqlite3.Error, OSError) as e:
                log(f"cannot write history ({e}); keeping it in RAM")
                self.retry_at = self.now() + RAM_RETRY_S
                self._set_aside_if_corrupt(e)
                if self.ram is None:
                    self.ram = sqlite3.connect(":memory:")
                    make_schema(self.ram)
        with self.ram:
            self._write(self.ram, doc)
        return False

    def _set_aside_if_corrupt(self, error):
        text = str(error)
        if "not a database" not in text and "malformed" not in text:
            return
        aside = f"{self.path}.corrupt-{int(self.now())}"
        try:
            os.rename(self.path, aside)       # kept, not deleted
            log(f"damaged history kept as {aside}")
        except OSError as e:
            log(f"cannot move damaged history: {e}")


# ---- Alerts -------------------------------------------------------------------

# Fixed sentences: nothing from the status document may leave the machine.
SENTENCES = {
    "DOCKER_DOWN": ("Docker không chạy.", "Docker is not running."),
    "IMMICH_DOWN": ("Immich không chạy.", "Immich is down."),
    "IMMICH_PARTIAL": ("Immich chỉ chạy một phần.", "Immich is partly running."),
    "IMMICH_NO_ANSWER": ("Immich không trả lời.", "Immich does not answer."),
    "RESTART_LOOP": ("Dịch vụ khởi động lại liên tục.", "A service keeps restarting."),
    "DISK_FULL": ("Ổ đĩa gần đầy.", "Disk almost full."),
    "DISK_LOW": ("Ổ đĩa sắp hết chỗ.", "Disk space is low."),
    "DISK_FAILING": ("Có ổ đĩa sắp hỏng.", "A disk is failing."),
    "DISK_WARNING": ("Có ổ đĩa nên kiểm tra.", "A disk needs a check."),
    "BACKUP_DISK_FAILING": ("Ổ sao lưu sắp hỏng.", "The backup disk is failing."),
    "BACKUP_DISK_WARNING": ("Ổ sao lưu nên kiểm tra.", "The backup disk needs a check."),
    "DB_LOOKS_EMPTY": ("Database trông như trống. Đừng tạo tài khoản mới.", "Database looks empty. Do not create a new account."),
    "DB_MISSING": ("Không thấy database.", "Database is missing."),
    "DATA_MOUNT_MISSING": ("Ổ dữ liệu chưa được gắn.", "Data disk is not mounted."),
    "RESTORE_INTERRUPTED": ("Khôi phục bị dừng giữa chừng.", "A restore was interrupted."),
    "UPDATE_UNVERIFIED": ("Bản cập nhật chưa được xác minh.", "An update is not verified."),
    "UPDATE_SECURITY": ("Có bản vá bảo mật.", "A security update is available."),
    "BACKUP_OFF": ("Chưa bật sao lưu.", "Backup is off."),
    "BACKUP_DISK_OFFLINE": ("Không thấy ổ sao lưu.", "Backup disk is offline."),
    "BACKUP_FAILED": ("Sao lưu thất bại.", "Backup failed."),
    "BACKUP_PARTIAL": ("Sao lưu không đầy đủ.", "Backup is incomplete."),
    "BACKUP_STALE": ("Lâu rồi chưa sao lưu được.", "No recent backup."),
    "BACKUP_TIMER_OFF": ("Lịch sao lưu đang tắt.", "The backup timer is off."),
    "BACKUP_DISK_LOW": ("Ổ sao lưu sắp đầy.", "Backup disk is nearly full."),
    "BACKUP_SUSPECT": ("Bản sao lưu có dấu hiệu bất thường.", "The backup looks unusual."),
    "BACKUP_CORRUPT": ("Bản sao lưu bị hỏng.", "The backup is damaged."),
    "BACKUP_OFFLINE_OLD": ("Bản sao rút khỏi máy đã cũ.", "The offline copy is old."),
    "LAN_EXPOSED": ("Máy đang mở ra mạng nội bộ.", "Open to the local network."),
    "FIREWALL_DRIFT": ("Tường lửa đã bị đổi.", "Firewall has changed."),
    "TAILSCALE_DOWN": ("Tailscale không chạy.", "Tailscale is down."),
    "TAILSCALE_KEY_EXPIRING": ("Khoá Tailscale sắp hết hạn.", "Tailscale key expires soon."),
    "SERVE_MISMATCH": ("Địa chỉ truy cập từ xa bị lệch.", "Remote address is misconfigured."),
    "GPU_UNAVAILABLE": ("Không dùng được GPU.", "GPU is unavailable."),
    "REBOOT_REQUIRED": ("Máy cần khởi động lại.", "A reboot is needed."),
    "PATCHES_PENDING": ("Có bản vá chờ cài.", "Patches are waiting."),
    "SIGNS_OF_INTRUSION": ("Có dấu hiệu bị xâm nhập.", "Signs of intrusion."),
    "NO_MEASUREMENT": ("Không đo được tình trạng máy.", "The server cannot be measured."),
    "HISTORY_NOT_SAVED": ("Không ghi được lịch sử.", "History cannot be saved."),
    "TELEGRAM_FAILED": ("Bot Telegram không hoạt động.", "The Telegram bot is not working."),
    "OTHER_ISSUE": ("Có vấn đề khác.", "Another problem."),
}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    # A followed redirect turns POST into GET and can "succeed" without sending.
    def redirect_request(self, *args, **kwargs):
        return None


def post_json(url, body, headers=None):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST",
                                 headers={"Content-Type": "application/json", **(headers or {})})
    with urllib.request.build_opener(NoRedirect).open(req, timeout=SEND_TIMEOUT_S) as res:
        answer = json.loads(res.read(65536))
    return answer if isinstance(answer, dict) else {}


def ntfy_server_ok(url):
    p = urllib.parse.urlsplit(url)
    return p.scheme in ("http", "https") and bool(p.hostname) and not p.query and not p.fragment


def send_ntfy(c, text):
    server, topic = str(c.get("server") or "https://ntfy.sh"), str(c.get("topic") or "")
    if not ntfy_server_ok(server) or not re.fullmatch(r"[A-Za-z0-9_-]{%d,64}" % MIN_TOPIC, topic):
        raise ValueError("bad ntfy settings")
    auth = {"Authorization": f"Bearer {c['token']}"} if c.get("token") else None
    # JSON publishing keeps the topic out of the URL (and out of proxy logs).
    return bool(post_json(server.rstrip("/") + "/", {"topic": topic, "title": "izz-immich", "message": text}, auth).get("id"))


def send_all(cfg, text, need_all=False):
    """True when a service confirmed the message (every configured one if need_all)."""
    results = []
    for name, fn in (("ntfy", send_ntfy),):
        c = cfg.get(name)
        if not c:
            continue
        try:
            ok = fn(c, text) if isinstance(c, dict) else False
            if not ok:
                log(f"{name}: not confirmed")
        except urllib.error.HTTPError as e:
            ok = False
            log(f"{name}: HTTP {e.code}")
        except Exception as e:          # the message may contain a secret: type only
            ok = False
            log(f"{name}: {type(e).__name__}")
        results.append(ok)
    return bool(results) and (all if need_all else any)(results)


def compose(problems, recovered):
    out = []
    for head, codes in (("Máy chủ ảnh cần xem / Photo server needs attention", problems),
                        ("Đã ổn / Recovered", recovered)):
        if codes:
            out.append(head)
            out += [f"- {c}: {SENTENCES[c][0]} ({SENTENCES[c][1]})" for c in sorted(codes)]
    return "\n".join(out)


# Read from the backup disk. While that disk is away, or while the schedule is
# off, nobody looks at them, so their absence is not good news.
ON_BACKUP_DISK = {"BACKUP_FAILED", "BACKUP_PARTIAL", "BACKUP_STALE", "BACKUP_DISK_LOW"}
HIDDEN_BY = {"BACKUP_DISK_OFFLINE": ON_BACKUP_DISK | {"BACKUP_SUSPECT", "BACKUP_CORRUPT", "BACKUP_DISK_FAILING", "BACKUP_DISK_WARNING"},
             "BACKUP_TIMER_OFF": ON_BACKUP_DISK | {"BACKUP_DISK_OFFLINE", "BACKUP_DISK_FAILING", "BACKUP_DISK_WARNING"},
             "DISK_FAILING": {"DISK_WARNING"}, "BACKUP_DISK_FAILING": {"BACKUP_DISK_WARNING"},
             "BACKUP_OFF": ON_BACKUP_DISK | {"BACKUP_DISK_OFFLINE", "BACKUP_SUSPECT", "BACKUP_CORRUPT", "BACKUP_DISK_FAILING", "BACKUP_DISK_WARNING"}}


def not_measured(issues):
    """Parts, and single codes, that this measurement says nothing about."""
    out = set()
    for i in issues:
        code = i["code"].removesuffix("_UNKNOWN")
        if code == i["code"]:
            out |= HIDDEN_BY.get(code, set())
        elif code == "BACKUP_OFFLINE_OLD":
            out.add(code)
        elif code == "BACKUP_CORRUPT":
            # "Not checked lately" is about damage alone. It can last for weeks and
            # must not hold back the news that the backup itself works again. Without
            # evidence the disk was not read at all.
            out |= {code} if i.get("evidence") else {code, "BACKUP_SUSPECT"}
        elif code in ("DISK_FAILING", "BACKUP_DISK_FAILING"):       # one silent disk says nothing about space or backups
            out |= {code, code.replace("FAILING", "WARNING")}
        else:
            out.add(i["part"])
    return out


def find_problems(doc):
    """({code: part}, what could not be measured) of a checked status."""
    present = {}
    for i in doc["issues"]:
        if not i["code"].endswith("_UNKNOWN") and i["severity"] != "info":
            present[i["code"] if i["code"] in SENTENCES else "OTHER_ISSUE"] = i["part"]
    return present, not_measured(doc["issues"])


class Alerter:
    compose = staticmethod(compose)

    def __init__(self, cfg_path, state_path, send, now):
        self.cfg_path, self.state_path, self.send, self.now = cfg_path, state_path, send, now
        saved = load_json(state_path) or {}
        # code -> {"bad", "good", "sent_at", "part"}; in memory if the disk is full
        self.state = {c: v for c, v in saved.items() if c in SENTENCES and isinstance(v, dict)
                      and all(k in v for k in ("bad", "good", "sent_at", "part"))}
        self.retry_at = 0

    def observe(self, present, unmeasured=()):
        """present: {code: part}. unmeasured: parts, codes (or "*") that could not
        be checked and must not be reported as recovered."""
        before = json.dumps(self.state, sort_keys=True)
        for code, part in present.items():
            s = self.state.setdefault(code, {"bad": 0, "good": 0, "sent_at": 0, "part": part})
            s.update(bad=min(s["bad"] + 1, STREAK), good=0, part=part)
        for code in [c for c in self.state if c not in present]:
            s = self.state[code]
            s["bad"] = 0
            if not s["sent_at"]:
                del self.state[code]
            elif "*" in unmeasured or s["part"] in unmeasured or code in unmeasured:
                s["good"] = 0
            else:
                s["good"] = min(s["good"] + 1, STREAK)
        self._deliver()
        if json.dumps(self.state, sort_keys=True) != before:
            try:
                save_json(self.state_path, self.state)
            except OSError as e:
                log(f"cannot save alert state: {e}")

    def settings(self):
        return load_json(self.cfg_path) or {}

    def _deliver(self):
        now = self.now()
        cfg = self.settings()
        mute = cfg.get("mute_until")
        if cfg.get("enabled") is not True or (is_num(mute) and now < mute) or now < self.retry_at:
            return
        due = [c for c, s in self.state.items() if s["bad"] >= STREAK and now - s["sent_at"] >= REPEAT_S]
        back = [c for c, s in self.state.items() if s["sent_at"] and s["good"] >= STREAK]
        if not due and not back:
            return
        if not self.send(cfg, self.compose(due, back)):
            self.retry_at = now + SEND_RETRY_S
            return
        for c in due:
            self.state[c]["sent_at"] = now
        for c in back:
            del self.state[c]


# ---- Loop ---------------------------------------------------------------------

class Collector:
    def __init__(self, command=COMMAND, timeout=TIMEOUT_S, status_path=STATUS_PATH, db_path=DB_PATH,
                 alerts_path=ALERTS_PATH, state_path=STATE_PATH, send=send_all, now=time.time):
        self.command, self.timeout, self.status_path = command, timeout, status_path
        self.history = HistoryStore(db_path, now)
        self.alerts = Alerter(alerts_path, state_path, send, now)

    def cycle(self):
        """One measurement. True only when a new status.json was published."""
        try:
            data = run_status(self.command, self.timeout)
            doc = json.loads(data)
            reason = check_status(doc)
            if reason:
                raise RuntimeError(f"invalid field {reason}")
            ensure_dir(os.path.dirname(self.status_path), 0o755)
            write_atomic(self.status_path, data, 0o640, web=True)
        except (OSError, RuntimeError, ValueError, RecursionError) as e:
            log(f"measurement failed: {e}")
            self.alerts.observe({"NO_MEASUREMENT": "*collector"}, unmeasured=("*",))
            return False

        saved = True
        if doc["measured_at"] > 1_600_000_000:      # an unset clock would wipe history
            try:
                saved = self.history.add(doc)
            except (sqlite3.Error, OverflowError, ValueError) as e:
                log(f"history skipped: {e}")
                saved = False
        present, unmeasured = find_problems(doc)
        if not saved:
            present["HISTORY_NOT_SAVED"] = "*collector"
        self.alerts.observe(present, unmeasured)
        return True

    def run(self):
        while True:
            start = time.monotonic()
            try:
                self.cycle()
            except Exception as e:      # one bad cycle must not stop the next
                log(f"cycle error: {type(e).__name__}: {e}")
            time.sleep(max(1.0, INTERVAL_S - (time.monotonic() - start)))


# ---- Command line -------------------------------------------------------------

def say(vi, en):
    print(f"{vi}\n{en}")


def main(argv=None):
    p = argparse.ArgumentParser(description="izz-immich collector")
    g = p.add_mutually_exclusive_group()
    g.add_argument("--once", action="store_true")
    g.add_argument("--test-alert", action="store_true")
    g.add_argument("--setup-ntfy", nargs="?", const="https://ntfy.sh", metavar="URL")
    g.add_argument("--mute", type=float, metavar="HOURS")
    g.add_argument("--alerts-off", action="store_true")
    p.add_argument("--alerts", default=ALERTS_PATH, help=argparse.SUPPRESS)
    a = p.parse_args(argv)

    configuring = a.setup_ntfy or a.alerts_off or a.mute is not None
    if not (configuring or a.test_alert):
        c = Collector(alerts_path=a.alerts)
        if a.once:
            return 0 if c.cycle() else 1
        c.run()

    cfg = load_json(a.alerts)
    if cfg is None:
        say(f"Tệp cấu hình bị hỏng, không sửa: {a.alerts}", f"Settings file is damaged, left as is: {a.alerts}")
        return 1
    if a.test_alert:
        if send_all(cfg, "Tin thử từ máy chủ ảnh. / Test message from your photo server.", need_all=True):
            say("Đã gửi. Hãy xem điện thoại.", "Sent. Check your phone.")
            return 0
        say("Chưa gửi được. Kiểm tra cấu hình và mạng.", "Not sent. Check the settings and the network.")
        return 1

    if a.setup_ntfy:
        if not ntfy_server_ok(a.setup_ntfy):
            say("Địa chỉ máy chủ không hợp lệ.", "Invalid server address.")
            return 1
        cfg.update(enabled=True, ntfy={"server": a.setup_ntfy, "topic": "izz-" + secrets.token_urlsafe(24)})
    elif a.alerts_off:
        cfg["enabled"] = False
    else:
        if not 0 <= a.mute <= 24 * 30:
            say("Số giờ từ 0 đến 720.", "The number of hours must be between 0 and 720.")
            return 1
        cfg["mute_until"] = int(time.time() + a.mute * 3600) if a.mute else 0
    save_json(a.alerts, cfg)
    say("Đã lưu.", "Saved.")
    if a.setup_ntfy:
        say(f"Trong ứng dụng ntfy, đăng ký chủ đề: {cfg['ntfy']['topic']}",
            f"In the ntfy app, subscribe to: {cfg['ntfy']['topic']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
