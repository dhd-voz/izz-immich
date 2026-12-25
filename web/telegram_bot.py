#!/usr/bin/env python3
"""izz-immich Telegram bot (user izz-tele, izz-immich-telegram.service).

It answers questions about the server and sends alerts to the people who were
paired at the terminal. It only LOOKS: no command here changes anything, starts
a program or reaches the helper. It reads status.json, the history and the
result of jobs, and connects outwards only (long polling, no open port).

What leaves the machine is made of the sentences in this file, numbers and
version numbers. No text of the status document is ever passed on.

    telegram_bot.py run              the service; token from systemd (LoadCredential)
    telegram_bot.py check-token      token on standard input, prints the bot's name
    telegram_bot.py code             new pairing code, printed once
    telegram_bot.py wait N SECONDS   until there are more than N people
    telegram_bot.py people | unpair N | set KEY VALUE
    telegram_bot.py test             asks the service to send a test message
    telegram_bot.py status [en]      in words, 0 only when it works
    telegram_bot.py settings | bot-name
    telegram_bot.py state-json       for `izz-immich api status`
"""
import argparse
import contextlib
import dataclasses
import datetime
import email.utils
import fcntl
import hashlib
import hmac
import json
import os
import pathlib
import random
import re
import secrets
import sqlite3
import sys
import time
import urllib.error
import urllib.request

# -I leaves out the folder of the script; it belongs to root.
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import collector  # noqa: E402
import history    # noqa: E402

API = "https://api.telegram.org"
TEST_API = "IZZ_TELEGRAM_TEST_API"
CREDENTIAL = "telegram-token"
PAGE_PORT = 10443

STALE_S = 180           # older numbers are not an answer
MESSAGE_AGE_S = 120     # older questions are not answered
POLL_S = 15
CODE_TTL_S = 600
RATE_MAX = 20           # questions of one person in a minute
MAX_PEOPLE = 10
MAX_TEXT = 3900         # Telegram takes 4096
ALERT_TTL_S = 12 * 3600
ANSWER_TTL_S = 120
MUTE_MAX_H = 168
BASE32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"


def log(message):
    print(f"telegram: {message}", file=sys.stderr, flush=True)


def where(e):
    """Type and line of an error. Its text may quote an address with the token."""
    tb = e.__traceback__
    while tb and tb.tb_next:
        tb = tb.tb_next
    return f"{type(e).__name__} at line {tb.tb_lineno if tb else '?'}"


# ---- Texts ----------------------------------------------------------------------

def L(lang, vi, en):
    return en if lang == "en" else vi


# code -> why (vi, en), what to do (vi, en)
EXPLAIN = {
    "DOCKER_DOWN": ("Immich chạy bên trong Docker, nên cũng dừng theo.", "Immich runs inside Docker, so it has stopped too.",
                    "Bấm nút bật Docker trên trang điều khiển.", "Use the button on the control panel to start Docker."),
    "IMMICH_DOWN": ("Các dịch vụ của Immich đã dừng, điện thoại không xem và không tải ảnh lên được.", "Its services have stopped, so phones cannot view or upload photos.",
                    "Bấm nút bật Immich trên trang điều khiển.", "Use the button on the control panel to start Immich."),
    "IMMICH_PARTIAL": ("Một vài dịch vụ của Immich đã dừng.", "Some of its services have stopped.",
                       "Bấm nút bật Immich trên trang điều khiển.", "Use the button on the control panel to start Immich."),
    "IMMICH_NO_ANSWER": ("Dịch vụ đang chạy nhưng không phản hồi. Có thể vừa khởi động xong.", "It is running but does not respond. It may have just started.",
                         "Đợi vài phút. Vẫn vậy thì chọn Sửa Immich trên trang điều khiển.", "Wait a few minutes. If nothing changes, choose Repair Immich on the control panel."),
    "RESTART_LOOP": ("Dịch vụ gặp lỗi ngay sau khi khởi động.", "The service fails right after it starts.",
                     "Mở trang điều khiển để xem nguyên nhân.", "Open the control panel to see the cause."),
    "DISK_FULL": ("Khi hết chỗ, Immich và database có thể dừng.", "When space runs out, Immich and its database can stop.",
                  "Dọn ổ từ trang điều khiển. Việc này không đụng tới ảnh.", "Free up space from the control panel. This does not touch your photos."),
    "DISK_LOW": ("Ảnh và video mới sẽ dần dùng hết chỗ còn lại.", "New photos and videos will use up what is left.",
                 "Dọn ổ từ trang điều khiển, hoặc tính chuyện thêm ổ.", "Free up space from the control panel, or plan for a bigger disk."),
    "DISK_FAILING": ("Ổ tự báo sắp hỏng, hoặc không còn trả lời.", "It reports that it is failing, or no longer answers.",
                     "Sao lưu ngay, rồi thay ổ.", "Back up now, then replace the disk."),
    "DISK_WARNING": ("Ổ vẫn chạy nhưng quá nóng hoặc có dấu hiệu xuống cấp.", "It still works, but is too hot or shows wear.",
                     "Kiểm tra bản sao lưu và chuẩn bị ổ thay.", "Check your backup and have a replacement ready."),
    "BACKUP_DISK_FAILING": ("Nếu ổ này hỏng, bạn mất bản sao thứ hai.", "If it fails, your second copy is gone.",
                            "Chuẩn bị ổ mới và đăng ký lại ổ sao lưu.", "Get a new disk and register it for backups."),
    "BACKUP_DISK_WARNING": ("Ổ vẫn chạy nhưng quá nóng hoặc có dấu hiệu xuống cấp.", "It still works, but is too hot or shows wear.",
                            "Chuẩn bị một ổ sao lưu thay thế.", "Have another backup disk ready."),
    "DB_LOOKS_EMPTY": ("Có thể ổ dữ liệu chưa được gắn, hoặc Immich đang mở nhầm chỗ.", "The data disk may not be mounted, or Immich may be looking in the wrong place.",
                       "Đừng tạo tài khoản mới và đừng xoá gì. Mở trang điều khiển.", "Do not create an account and do not delete anything. Open the control panel."),
    "DB_MISSING": ("Không có database thì Immich không biết các ảnh của bạn.", "Without its database Immich does not know about your photos.",
                   "Đừng cài lại. Mở trang điều khiển xem hướng dẫn.", "Do not reinstall. Open the control panel for guidance."),
    "DATA_MOUNT_MISSING": ("Ổ chứa ảnh có thể bị lỏng dây, mất điện hoặc hỏng.", "The disk with your photos may be unplugged, without power or broken.",
                           "Kiểm tra dây và nguồn của ổ, rồi gắn lại từ trang điều khiển.", "Check its cable and power, then mount it again from the control panel."),
    "RESTORE_INTERRUPTED": ("Dữ liệu có thể mới về được một phần.", "Only part of the data may be back.",
                            "Đừng khởi động Immich. Chọn Sửa lỗi trong công cụ trên máy chủ.", "Do not start Immich. Choose Repair in the tool on the server."),
    "UPDATE_UNVERIFIED": ("Lần cập nhật trước chưa kiểm tra xong.", "The last update did not finish its checks.",
                          "Mở trang điều khiển để kiểm tra lại.", "Open the control panel to run the checks again."),
    "UPDATE_SECURITY": ("Bản Immich đang dùng có lỗi bảo mật đã được công bố.", "The installed Immich has a publicly known security flaw.",
                        "Cập nhật Immich hôm nay từ trang điều khiển.", "Update Immich today from the control panel."),
    "BACKUP_OFF": ("Nếu ổ hỏng, ảnh sẽ mất.", "If the disk fails, your photos are gone.",
                   "Thiết lập sao lưu trên trang điều khiển.", "Set up backups on the control panel."),
    "BACKUP_DISK_OFFLINE": ("Ổ có thể đã bị rút, mất điện hoặc hỏng.", "It may be unplugged, without power or broken.",
                            "Cắm lại ổ, rồi gắn từ trang điều khiển.", "Plug it in again, then mount it from the control panel."),
    "BACKUP_FAILED": ("Lần sao lưu gần nhất dừng vì lỗi.", "The latest backup stopped with an error.",
                      "Mở trang điều khiển xem lý do, rồi sao lưu lại.", "See the reason on the control panel, then back up again."),
    "BACKUP_PARTIAL": ("Lần sao lưu gần nhất thiếu một phần.", "Part of the latest backup is missing.",
                       "Sao lưu lại từ trang điều khiển.", "Back up again from the control panel."),
    "BACKUP_STALE": ("Bản mới nhất đã cũ. Ảnh thêm sau đó chưa có bản sao.", "The newest one is old. Photos added since then have no copy.",
                     "Sao lưu ngay từ trang điều khiển.", "Back up now from the control panel."),
    "BACKUP_TIMER_OFF": ("Máy sẽ không tự sao lưu mỗi đêm.", "Nightly backups will not run.",
                         "Bật lại lịch trên trang điều khiển.", "Turn the schedule back on from the control panel."),
    "BACKUP_DISK_LOW": ("Hết chỗ thì lần sao lưu sau sẽ hỏng.", "Once it is full, backups will fail.",
                        "Chuẩn bị một ổ lớn hơn.", "Plan for a larger disk."),
    "BACKUP_SUSPECT": ("Nhiều ảnh gốc bị đổi hoặc biến mất cùng lúc. Công cụ đang giữ mọi bản cũ.", "Many originals changed or disappeared at once. All older copies are being kept.",
                       "Đừng xoá gì. Mở trang điều khiển kiểm tra.", "Do not delete anything. Look into it on the control panel."),
    "BACKUP_CORRUPT": ("Có tệp trên ổ sao lưu không còn giống lúc chép. Ổ có thể đang hỏng.", "Some files no longer match what was written. The disk may be failing.",
                       "Kiểm tra lại từ trang điều khiển và chuẩn bị ổ thay thế.", "Verify the backup from the control panel and have a replacement disk ready."),
    "BACKUP_OFFLINE_OLD": ("Bản cất ngoài máy không có ảnh gần đây.", "The copy you keep elsewhere lacks recent photos.",
                           "Cắm ổ đó vào và chép lại.", "Plug that disk in and copy again."),
    "LAN_EXPOSED": ("Mọi thiết bị trong mạng nhà đều mở được Immich.", "Any device on your home network can open Immich.",
                    "Nếu không cố ý, xem mục Bảo mật mạng trong công cụ.", "If you did not intend this, see Network security in the tool."),
    "FIREWALL_DRIFT": ("Luật tường lửa không còn đúng như đã đặt.", "Its rules no longer match your settings.",
                       "Xem mục Bảo mật mạng trong công cụ.", "See Network security in the tool."),
    "TAILSCALE_DOWN": ("Khi ra khỏi nhà, điện thoại không vào được Immich.", "Phones cannot reach Immich away from home.",
                       "Nối lại Tailscale từ trang điều khiển.", "Reconnect Tailscale from the control panel."),
    "TAILSCALE_KEY_EXPIRING": ("Hết hạn thì mất truy cập từ xa.", "Remote access stops when it expires.",
                               "Đăng nhập lại Tailscale từ trang điều khiển.", "Sign in to Tailscale again from the control panel."),
    "SERVE_MISMATCH": ("Địa chỉ Tailscale không dẫn tới Immich.", "The Tailscale address does not lead to Immich.",
                       "Sửa từ trang điều khiển.", "Fix it from the control panel."),
    "GPU_UNAVAILABLE": ("Xử lý ảnh và video sẽ chậm hơn. Ảnh không bị ảnh hưởng.", "Photos and videos are processed more slowly. Your photos are not affected.",
                        "Khởi động lại máy khi tiện. Vẫn lỗi thì chọn Sửa lỗi trong công cụ.", "Restart the server when convenient. If the problem remains, choose Repair in the tool."),
    "REBOOT_REQUIRED": ("Bản vá đã cài chỉ có tác dụng sau khi khởi động lại.", "Installed updates take effect only after a restart.",
                        "Khởi động lại máy chủ khi không ai đang dùng.", "Restart the server when nobody is using it."),
    "PATCHES_PENDING": ("Bản vá sửa các lỗi mà kẻ xấu có thể lợi dụng.", "They fix flaws that attackers could use.",
                        "Cài bản vá trên máy chủ.", "Install them on the server."),
    "SIGNS_OF_INTRUSION": ("Có thứ lạ trên máy. Có thể bạn tự cài, cũng có thể là người khác.", "Something unfamiliar is on the server. It may be yours, or someone else's.",
                           "Xem từng mục trên trang điều khiển. Không nhận ra thì rút dây mạng.", "Go through the items on the control panel. If you do not recognise them, unplug the network cable."),
    "NO_MEASUREMENT": ("Phần đo của công cụ đã dừng hoặc gặp lỗi.", "The part of the tool that takes measurements has stopped or failed.",
                       "Kiểm tra trên máy chủ: sudo izz-immich web status", "Check on the server: sudo izz-immich web status"),
    "HISTORY_NOT_SAVED": ("Thường là vì ổ hệ thống đã đầy.", "This usually means the system disk is full.",
                          "Xem chỗ trống của ổ.", "Check the free disk space."),
    "TELEGRAM_FAILED": ("Bot gặp trục trặc.", "The bot ran into trouble.",
                        "Kiểm tra trên máy chủ: sudo izz-immich telegram status", "Check on the server: sudo izz-immich telegram status"),
    "OTHER_ISSUE": ("Tin nhắn này không có chi tiết.", "This message has no details.",
                    "Mở trang điều khiển để xem.", "Open the control panel to see it."),
}
PARTS = {"immich": ("Immich", "Immich"), "phone": ("Điện thoại", "Phones"), "net": ("Kết nối", "Network"), "disk": ("Ổ đĩa", "Disk"),
         "backup": ("Sao lưu", "Backup"), "system": ("Hệ thống", "System")}
STATES = {"ok": ("ổn", "OK"), "warn": ("cần xem", "needs attention"), "bad": ("có vấn đề", "problem"), "off": ("chưa bật", "off"), "unknown": ("không rõ", "unknown")}
JOBS = {
    "immich.update": ("Cập nhật Immich", "Immich update"), "immich.start": ("Bật Immich", "Starting Immich"), "immich.repair": ("Sửa Immich", "Immich repair"),
    "immich.setup": ("Cài Immich", "Immich installation"), "docker.start": ("Bật Docker", "Starting Docker"), "disk.clean": ("Dọn ổ đĩa", "Disk cleanup"),
    "data.mount": ("Gắn ổ dữ liệu", "Mounting the data disk"), "backup.run": ("Sao lưu", "Backup"), "backup.mount": ("Gắn ổ sao lưu", "Mounting the backup disk"),
    "backup.timer": ("Bật lịch sao lưu", "Turning on the backup schedule"), "backup.setup": ("Thiết lập sao lưu", "Backup setup"),
    "backup.verify": ("Kiểm tra bản sao lưu", "Backup verification"), "backup.restoretest": ("Khôi phục thử", "Restore test"),
    "tailscale.up": ("Nối Tailscale", "Connecting Tailscale"), "tailscale.serve": ("Đặt địa chỉ Tailscale", "Setting the Tailscale address"),
    "system.update": ("Cập nhật hệ thống", "System update"), "tool.update": ("Cập nhật công cụ", "izz-immich update"),
}
RESULTS = {"succeeded": ("✅ đã xong", "✅ finished"), "needs_reboot": ("⚠️ đã xong, cần khởi động lại máy", "⚠️ finished, a restart is needed"),
           "verify_failed": ("⚠️ đã chạy nhưng kiểm tra lại không đạt", "⚠️ ran, but the check afterwards failed"),
           "failed": ("❌ bị lỗi", "❌ failed"), "interrupted": ("❌ bị ngắt giữa chừng", "❌ was interrupted")}
# English name -> Vietnamese name, description (vi, en). The first is the real one.
MENU = {
    "status": ("tinhtrang", "Tình trạng máy chủ", "How the server is doing"),
    "issues": ("loi", "Các vấn đề và cách xử lý", "Problems and what to do"),
    "backup": ("saoluu", "Sao lưu", "Backups"),
    "disk": ("odia", "Chỗ trống trên ổ", "Disk space"),
    "updates": ("capnhat", "Bản cập nhật", "Available updates"),
    "mute": ("tatthongbao", "Tắt thông báo, ví dụ 8 giờ", "Pause notifications, e.g. for 8 hours"),
    "unmute": ("batthongbao", "Bật lại thông báo", "Turn notifications back on"),
    "language": ("ngonngu", "Đổi ngôn ngữ", "Change the language"),
    "help": ("trogiup", "Trợ giúp", "Help"),
}
COMMANDS = {**{k: k for k in MENU}, **{v[0]: k for k, v in MENU.items()}, "start": "help"}
BUTTONS = {"status": ("Tình trạng", "Status"), "issues": ("Vấn đề", "Issues"), "backup": ("Sao lưu", "Backup"), "disk": ("Ổ đĩa", "Disk"),
           "updates": ("Cập nhật", "Updates"), "mute": ("Tắt thông báo 8 giờ", "Mute for 8 hours"), "unmute": ("Bật thông báo", "Unmute"), "help": ("Trợ giúp", "Help")}
MONTHS = "Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split()

FORBIDDEN = re.compile(r"\b\d{1,3}(?:\.\d{1,3}){3}\b"                       # IPv4
                       r"|\b[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{0,4}){2,}"       # IPv6
                       r"|[\w.+-]+@[\w-]+(?:\.[\w-]+)+"                      # e-mail
                       r"|(?<![\w:/.])/(?:[^\s/]+/)+\S*")                    # path


def scrub(text):
    """Second layer: the sentences above contain none of these."""
    return FORBIDDEN.sub("[…]", text)


def num(v):
    return v if collector.is_num(v) else None


def amount(v, lang, digits=0):
    s = f"{v:,.{digits}f}"
    if digits:
        s = s.removesuffix("." + "0" * digits)
    return s if lang == "en" else s.translate({44: ".", 46: ","})


def size(v, lang):
    return L(lang, "không rõ", "unknown") if num(v) is None else amount(v, lang, 0 if v >= 100 else 1) + " GB"


def clock(t, lang, now):
    """In the time zone of the server; with the date when it is not today."""
    if num(t) is None or not 0 < t < 4e9:
        return L(lang, "không rõ", "unknown")
    a, b = time.localtime(t), time.localtime(now)
    out = time.strftime("%H:%M", a)
    if a[:3] != b[:3]:
        out += L(lang, f" ngày {a.tm_mday}/{a.tm_mon}", f" on {a.tm_mday} {MONTHS[a.tm_mon - 1]}")
    return out


def capital(s):
    return s[:1].upper() + s[1:]


# ---- Telegram ---------------------------------------------------------------------

class ApiError(Exception):
    """kind: offline | revoked | conflict | limited | refused"""

    def __init__(self, kind, code=0, retry_after=0):
        super().__init__(f"{kind} {code}")
        self.kind, self.code, self.retry_after = kind, code, retry_after


def token_ok(token):
    return bool(re.fullmatch(r"[0-9]{5,20}:[A-Za-z0-9_-]{30,100}", token))


def api_base(env):
    """Another address only for tests, only on this machine, and never in the unit."""
    url = env.get(TEST_API, "")
    if "INVOCATION_ID" not in env and "CREDENTIALS_DIRECTORY" not in env and re.fullmatch(r"http://127\.0\.0\.1:[0-9]{1,5}", url):
        return url
    return API


def call(base, token, method, params, timeout=10):
    """(result, time at Telegram or None). Errors never carry the address: it holds the token."""
    kind = code = data = None
    try:
        req = urllib.request.Request(f"{base}/bot{token}/{method}", data=json.dumps(params).encode(),
                                     headers={"Content-Type": "application/json"}, method="POST")
        try:
            with urllib.request.build_opener(collector.NoRedirect).open(req, timeout=timeout) as res:
                code, date, data = res.status, res.headers.get("Date"), res.read(collector.MAX_BYTES)
        except urllib.error.HTTPError as e:
            code = e.code
            data = e.read(65536)
        answer = json.loads(data)
        if not isinstance(answer, dict):
            answer = {}
    except Exception:       # http.client and urllib have many; all mean "no usable answer"
        answer = {}
    if code == 200 and answer.get("ok") is True:
        try:
            at = email.utils.parsedate_to_datetime(date).timestamp()
        except (TypeError, ValueError):
            at = None
        return answer.get("result"), at
    kind = {401: "revoked", 404: "revoked", 409: "conflict", 429: "limited", 400: "refused", 403: "refused", 413: "refused"}.get(code, "offline")
    wait = answer.get("parameters")
    wait = num(wait.get("retry_after")) if isinstance(wait, dict) else None
    raise ApiError(kind, code or 0, min(max(wait if wait is not None else 30, 1), 86400))


# ---- Files of the bot -----------------------------------------------------------------

@dataclasses.dataclass
class Paths:
    state: str = "/var/lib/izz-immich-telegram"
    status: str = collector.STATUS_PATH
    history: str = collector.DB_PATH
    jobs: str = "/var/lib/izz-immich-jobs"
    page: str = "/etc/systemd/system/izz-immich-web.service.d/izz-immich.conf"


SETTINGS = {"lang": "vi", "summary": "off", "backup": "off", "security": "on", "jobs": "on", "bot": ""}


class Store:
    """Small JSON files, used by the service and by the terminal at the same time."""

    def __init__(self, folder, now=time.time):
        self.folder, self.now = folder, now

    def path(self, name):
        return os.path.join(self.folder, name)

    def load(self, name):
        return collector.load_json(self.path(name))

    def save(self, name, value):
        collector.write_atomic(self.path(name), json.dumps(value, ensure_ascii=False).encode(), 0o600)

    def drop(self, name):
        os.unlink(self.path(name))

    @contextlib.contextmanager
    def lock(self):
        fd = os.open(self.path(".lock"), os.O_CREAT | os.O_RDWR | os.O_CLOEXEC, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            yield
        finally:
            os.close(fd)

    def _people(self):
        """None when the list is damaged: then nobody is let in and nothing is overwritten."""
        d = self.load("people.json")
        if d == {}:
            return []
        rows = d.get("people") if d else None
        if not isinstance(rows, list) or not all(isinstance(p, dict) and type(p.get("id")) is int and p["id"] > 0 for p in rows):
            return None
        return rows

    def people(self):
        return self._people() or []

    def change_people(self, change):
        with self.lock():
            rows = self._people()
            if rows is None:
                raise ValueError("people.json is damaged")
            out = change(rows)
            self.save("people.json", {"people": rows})
            return out

    def add(self, who, name, lang):
        def change(rows):
            if len(rows) >= MAX_PEOPLE and all(p["id"] != who for p in rows):
                raise ValueError("too many people")
            rows[:] = [p for p in rows if p["id"] != who] + [{"id": who, "name": name, "at": int(self.now()), "lang": lang}]
        self.change_people(change)

    def unpair(self, n):
        return self.change_people(lambda rows: rows.pop(n - 1) if 1 <= n <= len(rows) else None)

    def settings(self):
        d = self.load("config.json") or {}
        return {k: d[k] if isinstance(d.get(k), str) else v for k, v in SETTINGS.items()} | {"summary_since": num(d.get("summary_since")) or 0}

    def set(self, key, value):
        good = {"lang": "vi|en", "summary": r"off|([01][0-9]|2[0-3]):[0-5][0-9]", "bot": r"[A-Za-z0-9_]{1,64}"}.get(key, "on|off")
        if key not in SETTINGS or not re.fullmatch(good, value):
            raise ValueError("bad setting")
        with self.lock():
            d = self.load("config.json") or {}
            d[key] = value
            if key == "summary":
                d["summary_since"] = int(self.now())        # never for a time that is already over
            self.save("config.json", d)


def code_hash(code):
    return hashlib.sha256(code.encode()).hexdigest()


def new_code(store):
    """50 random bits for 10 minutes: guessing is hopeless, so wrong tries need no
    limit, and nobody can use up the code of the owner with them."""
    code = "".join(secrets.choice(BASE32) for _ in range(10))
    with store.lock():
        store.save("pair.json", {"hash": code_hash(code), "expires_at": int(store.now()) + CODE_TTL_S})
    return f"{code[:5]}-{code[5:]}"


def take_code(store, code):
    """True once. A code that cannot be deleted is not accepted (OSError)."""
    with store.lock():
        d = store.load("pair.json") or {}
        left = (num(d.get("expires_at")) or 0) - store.now()
        if not 0 < left <= CODE_TTL_S or not hmac.compare_digest(str(d.get("hash")), code_hash(code)):
            return False
        store.drop("pair.json")
        return True


def public_state(store):
    """What the page and the terminal may know: no names, no ids."""
    h, people, conf = store.load("health.json") or {}, store._people(), store.settings()
    state = h.get("state")
    if state not in ("ok", "offline", "revoked", "conflict") or not -60 < store.now() - (num(h.get("updated_at")) or 0) < STALE_S:
        state = "unknown"
    if state == "ok" and people == []:
        state = "waiting"
    if people is None:
        state = "unknown"
    return {"enabled": True, "state": state, "recipients": None if people is None else len(people), "since": num(h.get("since")), "last_sent_at": num(h.get("last_sent_at")),
            "blocked": num(h.get("blocked")) or 0, "summary": None if conf["summary"] == "off" else conf["summary"]}


# ---- The bot ----------------------------------------------------------------------------

class BotAlerter(collector.Alerter):
    """Same rules as the collector (three measurements, daily reminder); the text
    is made later, for each person."""
    compose = staticmethod(lambda due, back: (sorted(due), sorted(back)))

    def settings(self):
        return {"enabled": True}


class Bot:
    def __init__(self, token, paths, api=API, now=time.time, sleep=time.sleep, poll_s=POLL_S, mono=time.monotonic):
        self.token, self.p, self.api, self.now, self.sleep, self.poll_s, self.mono = token, paths, api, now, sleep, poll_s, mono
        self.store = Store(paths.state, now)
        me = token.split(":")[0]
        saved = self.store.load("state.json") or {}
        fresh = {"bot": me, "offset": None, "offset_at": 0, "outbox": [], "muted": {}, "blocked": [], "last_sent_at": None,
                 "last_set": None, "jobs_since": int(now()), "summary_day": ""}
        if saved.get("bot", me) != me:          # another bot cannot write to the old chats
            log("this is another bot: everybody has to be paired again")
            self.store.save("people.json", {"people": []})
            self.store.save("alert-state.json", {})
            saved = {}
        self.state = {k: saved[k] if k in saved and (v is None or isinstance(saved[k], type(v))) else v for k, v in fresh.items()}
        self.alerter = BotAlerter("", self.store.path("alert-state.json"), self.send_alert, now)
        self.poll_at = self.send_at = 0         # monotonic: not before
        self.fails, self.caught_up, self.last_poll = 0, False, -1e9
        self.skew = 0                           # clock of Telegram minus ours
        self.health = {"state": "starting", "since": int(now())}
        self.health_at = 0
        self.asked, self.sent_to = {}, {}
        self.measured, self.blind_at, self.jobs_seen, self.test = None, 0, {}, None
        self.lists = {p["id"] for p in self.store.people()}
        self.save()

    # -- bookkeeping
    def save(self):
        try:
            self.store.save("state.json", self.state)
        except OSError as e:
            log(f"cannot save the state: {where(e)}")

    def set_health(self, state=None, force=False):
        now = int(self.now())
        if state and state != self.health["state"]:
            log(f"state: {state}")
            self.health.update(state=state, since=now)
        elif not force and abs(now - self.health_at) < 60:
            return
        self.health_at = now
        self.health.update(updated_at=now, last_sent_at=self.state["last_sent_at"], blocked=len(self.state["blocked"]))
        if self.test:
            self.health["test"] = self.test
        try:
            self.store.save("health.json", self.health)
        except OSError as e:
            log(f"cannot save the health: {where(e)}")

    def lang(self, person):
        return person["lang"] if person.get("lang") in ("vi", "en") else self.store.settings()["lang"]

    def person(self, who):
        return next((p for p in self.store.people() if p["id"] == who), None)

    # -- sending
    def enqueue(self, who, text, ttl, test=False):
        box = self.state["outbox"]
        box.append({"to": who, "text": text, "until": self.now() + ttl, "tries": 0, "next": 0, "test": test})
        mine = [m for m in box if m["to"] == who]
        if len(mine) > 30:
            box.remove(mine[0])
        self.save()

    def tell(self, make, ttl=ALERT_TTL_S):
        """make(lang) -> text, for everybody who has not muted the bot."""
        for p in self.store.people():
            if str(p["id"]) not in self.state["muted"]:
                self.enqueue(p["id"], make(self.lang(p)), ttl)

    def keyboard(self, lang, who):
        quiet = "unmute" if str(who) in self.state["muted"] else "mute"
        rows = [["status", "issues"], ["backup", "disk"], ["updates", quiet]]
        out = [[{"text": BUTTONS[k][lang == "en"], "callback_data": k} for k in row] for row in rows]
        return {"inline_keyboard": out + [[{"text": "Tiếng Việt", "callback_data": "lang:vi"} if lang == "en" else {"text": "English", "callback_data": "lang:en"},
                                           {"text": BUTTONS["help"][lang == "en"], "callback_data": "help"}]]}

    def drain(self):
        if self.mono() < self.send_at:
            return
        start = self.mono()
        for m in list(self.state["outbox"]):
            if self.mono() - start > 60:
                return
            person, now, box = self.person(m["to"]), self.now(), self.state["outbox"]
            if person is None or now > m["until"]:
                box.remove(m)
                self.count(m, False)
                continue
            if m["next"] > now:
                continue
            wait = self.sent_to.get(m["to"], -9) + 1 - self.mono()      # Telegram: about one a second
            if wait > 0:
                self.sleep(wait)
            try:
                call(self.api, self.token, "sendMessage", {"chat_id": m["to"], "text": scrub(m["text"])[:4096], "link_preview_options": {"is_disabled": True},
                                                           "reply_markup": self.keyboard(self.lang(person), m["to"])})
            except ApiError as e:
                if e.kind == "limited":
                    self.send_at = self.mono() + e.retry_after
                    return
                if e.kind == "refused":         # this message, or this chat, will never work
                    log(f"a message was refused: {e.code}")
                    box.remove(m)
                    if e.code == 403 and m["to"] not in self.state["blocked"]:
                        self.state["blocked"].append(m["to"])
                        self.set_health(force=True)
                    self.count(m, False)
                    self.save()
                    continue
                if e.kind == "revoked":
                    self.set_health("revoked")
                m["tries"] += 1
                m["next"] = now + min(900, 15 * 2 ** min(m["tries"] - 1, 6))
                self.save()
                return
            self.sent_to[m["to"]] = self.mono()
            box.remove(m)
            self.state["last_sent_at"] = int(now)
            if m["to"] in self.state["blocked"]:
                self.state["blocked"].remove(m["to"])
            self.save()
            self.count(m, True)

    def count(self, m, good):
        if m.get("test") and self.test:
            self.test["sent" if good else "failed"] += 1
            self.set_health(force=True)

    # -- receiving
    def poll(self):
        # First look what waited while we were away: how old a pressed button is
        # cannot be seen, so those are dropped.
        fresh = self.caught_up and self.mono() - self.last_poll < 120
        wait = self.poll_s if fresh and not self.state["outbox"] else 0
        body = {"timeout": wait, "limit": 20, "allowed_updates": ["message", "callback_query"]}
        offset = self.state["offset"] if self.now() - self.state["offset_at"] < 6 * 86400 else None
        if offset is not None:
            body["offset"] = offset
        try:
            updates, date = call(self.api, self.token, "getUpdates", body, wait + 10)
            if not isinstance(updates, list):
                raise ApiError("offline")
        except ApiError as e:
            self.fails += 1
            delay = {"revoked": 600, "conflict": 60, "limited": e.retry_after}.get(e.kind, min(300, 2 ** min(self.fails, 9)) * random.uniform(0.8, 1.2))
            self.poll_at = self.mono() + delay
            if e.kind != "limited":
                self.set_health(e.kind if e.kind in ("revoked", "conflict") else "offline")
            return
        if self.fails:
            self.fails = 0
            for m in self.state["outbox"]:
                m["next"] = 0
        self.last_poll = self.mono()
        self.caught_up = self.caught_up and fresh or len(updates) < 20
        if date:
            self.skew = date - self.now()
        self.set_health("ok")
        ids = [u["update_id"] for u in updates if isinstance(u, dict) and type(u.get("update_id")) is int]
        # Once confirmed, no number is kept: after a quiet week Telegram may go on
        # with lower ones, and an old high number would throw those away.
        if ids or offset is not None:
            self.state.update(offset=max(ids) + 1 if ids else None, offset_at=int(self.now()))
            self.save()
        for u in updates:
            try:
                if isinstance(u, dict) and "message" in u:
                    self.on_message(u["message"])
                elif isinstance(u, dict) and "callback_query" in u and fresh:
                    self.on_button(u["callback_query"])
            except Exception as e:          # one odd message must not stop the bot
                log(f"message skipped: {where(e)}")
        for who in list(self.lists):
            self.lists.discard(who)
            self.publish_menu(who)

    @staticmethod
    def private_sender(sender, chat):
        """The id, only for a person writing in their own private chat."""
        if not isinstance(sender, dict) or not isinstance(chat, dict) or sender.get("is_bot"):
            return None
        who = sender.get("id")
        return who if type(who) is int and who > 0 and chat.get("type") == "private" and chat.get("id") == who else None

    def on_message(self, m):
        if not isinstance(m, dict):
            return
        who, text, date = self.private_sender(m.get("from"), m.get("chat")), m.get("text"), num(m.get("date"))
        if who is None or not isinstance(text, str) or date is None or self.now() + self.skew - date > MESSAGE_AGE_S:
            return
        person = self.person(who)
        if person is None:
            self.pair(m["from"], text)
        elif self.allowed(who, person):
            words = text[:200].split()
            name = words[0].lower() if words else ""
            known = COMMANDS.get(name[1:].split("@")[0]) if name.startswith("/") else None
            self.answer(person, known, words[1] if len(words) > 1 else None)

    def on_button(self, q):
        if not isinstance(q, dict) or not isinstance(q.get("message"), dict):
            return
        who, data = self.private_sender(q.get("from"), q["message"].get("chat")), q.get("data")
        person = self.person(who) if who else None
        if person is None or not isinstance(data, str) or data not in (*BUTTONS, "lang:vi", "lang:en") or not self.allowed(who, person):
            return
        with contextlib.suppress(ApiError):     # it only stops the spinner on the button
            call(self.api, self.token, "answerCallbackQuery", {"callback_query_id": str(q.get("id"))})
        if data.startswith("lang:"):
            self.answer(person, "language", data[5:])
        else:
            self.answer(person, data, None)

    def allowed(self, who, person):
        now = self.now()
        times = self.asked[who] = [t for t in self.asked.get(who, []) if 0 <= now - t < 60]
        if len(times) > RATE_MAX:
            return False
        times.append(now)
        if len(times) > RATE_MAX:
            self.enqueue(who, L(self.lang(person), "Bạn hỏi hơi nhanh. Đợi một phút rồi thử lại.", "That was a lot of messages. Try again in a minute."), ANSWER_TTL_S)
            return False
        return True

    def pair(self, sender, text):
        """A stranger gets no answer at all, unless this is the right code."""
        code = re.sub(r"[\s-]", "", text[:64].removeprefix("/start")).upper()
        if not re.fullmatch(rf"[{BASE32}]{{10}}", code) or not take_code(self.store, code):
            return
        # Shown at the terminal too, where a backslash would start an escape such as "\n".
        name = "".join(c for c in str(sender.get("first_name") or "") if c.isprintable() and c != "\\").strip()[:40] or "?"
        spoken = sender.get("language_code")
        lang = self.store.settings()["lang"] if not isinstance(spoken, str) else "vi" if spoken.lower().split("-")[0] == "vi" else "en"
        others = self.store.people()
        self.store.add(sender["id"], name, lang)
        log("a person was paired")
        self.enqueue(sender["id"], L(lang, "✅ Đã ghép. Từ giờ bot sẽ báo cho bạn khi máy chủ ảnh có vấn đề.", "✅ Paired. You will be notified when your photo server needs attention.")
                     + "\n\n" + self.make_status(lang) + "\n\n" + self.make_help(lang), ANSWER_TTL_S)
        for p in others:
            self.enqueue(p["id"], L(self.lang(p), "Vừa có thêm một người được ghép với bot. Nếu không phải do bạn, chạy trên máy chủ: sudo izz-immich telegram people",
                                    "Someone else was just paired with this bot. If that was not you, run this on the server: sudo izz-immich telegram people"), ALERT_TTL_S)
        self.lists.add(sender["id"])

    def publish_menu(self, who):
        person = self.person(who)
        if person is None:
            return
        lang = self.lang(person)
        try:        # only for this chat: strangers see no commands
            call(self.api, self.token, "setMyCommands", {
                "commands": [{"command": k if lang == "en" else v[0], "description": v[2] if lang == "en" else v[1]} for k, v in MENU.items()],
                "scope": {"type": "chat", "chat_id": who}})
        except ApiError as e:
            log(f"the command list was not set: {e.kind}")

    def answer(self, person, what, arg):
        who, lang = person["id"], self.lang(person)
        if what in ("status", "issues", "backup", "disk", "updates", "help"):
            text = getattr(self, "make_" + what)(lang)
        elif what == "mute":
            text = self.mute(who, lang, arg)
        elif what == "unmute":
            self.state["muted"].pop(str(who), None)
            text = L(lang, "🔔 Thông báo đang bật.", "🔔 Notifications are on.")
        elif what == "language":
            if arg in ("vi", "en"):
                def change(rows):
                    for p in rows:
                        if p["id"] == who:
                            p["lang"] = arg
                self.store.change_people(change)
                lang = arg
                self.lists.add(who)
            text = L(lang, "Ngôn ngữ: Tiếng Việt. Đổi bằng nút bên dưới, hoặc gửi /language en", "Language: English. To change it, use the button below or send /language vi")
        else:
            text = L(lang, "Bot không hiểu câu này.", "Sorry, I did not understand that.") + "\n\n" + self.make_help(lang)
        self.enqueue(who, text, ANSWER_TTL_S)

    def mute(self, who, lang, arg):
        hours = 8 if arg is None else int(arg) if re.fullmatch(r"[0-9]{1,3}", arg) else 0
        if not 1 <= hours <= MUTE_MAX_H:
            return L(lang, f"Số giờ từ 1 tới {MUTE_MAX_H}, ví dụ: /tatthongbao 8", f"Choose between 1 and {MUTE_MAX_H} hours, for example: /mute 8")
        until = self.state["muted"][str(who)] = int(self.now()) + hours * 3600
        at = clock(until, lang, self.now())
        return L(lang, f"🔕 Tắt thông báo {hours} giờ, tới {at}. Bạn vẫn hỏi được. Bật lại: /batthongbao",
                 f"🔕 Notifications are paused for {hours} {'hour' if hours == 1 else 'hours'}, until {at}. You can still ask questions. To turn them back on: /unmute")

    # -- what the machine says
    def read(self):
        """(status, None) when it is good and new, else (None, time of the last one)."""
        try:
            with open(self.p.status, "rb") as f:
                doc = json.loads(f.read(collector.MAX_BYTES))
        except (OSError, ValueError, RecursionError):
            return None, None
        if collector.check_status(doc):
            return None, None
        at = doc["measured_at"]
        return (doc, None) if -60 <= self.now() - at <= STALE_S else (None, at if at < self.now() else None)

    def page(self, lang):
        try:
            with open(self.p.page, encoding="utf-8", errors="replace") as f:
                text = f.read(65536)
            # While the page is off this address leads nowhere.
            m = None if "Environment=IZZ_WEB_OFF=1" in text else re.search(r"^Environment=IZZ_WEB_TAILNET=([a-z0-9-]+(?:\.[a-z0-9-]+)+)$", text, re.M)
        except OSError:
            m = None
        if m:
            return L(lang, "Xem và sửa: ", "View and fix: ") + f"https://{m[1]}:{PAGE_PORT}"
        return L(lang, "Để xem và sửa, mở trang điều khiển trên máy tính của bạn.", "To view and fix things, open the control panel on your computer.")

    def blind(self, lang, at):
        last = L(lang, f"Lần đo gần nhất lúc {clock(at, lang, self.now())}, đã quá cũ.", f"The last measurement, at {clock(at, lang, self.now())}, is too old.") if at \
            else L(lang, "Không đọc được số đo của máy chủ.", "The measurements of the server cannot be read.")
        return L(lang, f"❓ KHÔNG RÕ\n{last}\nHiện không biết máy chủ đang ổn hay không.", f"❓ UNKNOWN\n{last}\nThere is no way to tell right now whether the server is fine.") + "\n\n" + self.page(lang)

    def stamp(self, lang, doc):
        at = clock(doc["measured_at"], lang, self.now())
        return "\n\n" + L(lang, f"Đo lúc {at}", f"Measured at {at}")

    def problems(self, doc):
        """([codes, worst first], [parts that could not be measured])"""
        rank = {"critical": 0, "warning": 1}
        codes = [i["code"] if i["code"] in EXPLAIN else "OTHER_ISSUE" for i in sorted((i for i in doc["issues"] if i["severity"] in rank), key=lambda i: rank[i["severity"]])]
        parts = [i["part"] if i["part"] in PARTS else "system" for i in doc["issues"] if i["code"].endswith("_UNKNOWN")]
        return list(dict.fromkeys(codes)), list(dict.fromkeys(parts))

    def issue_text(self, lang, code):
        e, k = EXPLAIN[code], lang == "en"
        return f"• {collector.SENTENCES[code][k]}\n" + L(lang, "  Vì sao: ", "  Why: ") + e[k] + "\n" + L(lang, "  Làm gì: ", "  Next: ") + e[2 + k]

    def make_status(self, lang):
        doc, at = self.read()
        if doc is None:
            return self.blind(lang, at)
        codes = self.problems(doc)[0]
        n, overall = len(codes), doc["overall"]
        if not doc["installed"]:
            head = L(lang, "Immich chưa được cài.", "Immich is not installed yet.")
        elif overall == "bad":
            head = L(lang, f"❌ Có vấn đề nghiêm trọng ({n})", f"❌ Something is seriously wrong ({n})")
        elif overall == "warn" or n:
            head = L(lang, f"⚠️ Có việc cần xem ({n})", f"⚠️ Needs your attention ({n})")
        elif overall == "ok" and all(p["state"] != "unknown" for p in doc["parts"].values()):
            head = L(lang, "✅ Mọi thứ đang ổn", "✅ Everything looks good")
        else:
            head = L(lang, "❓ KHÔNG RÕ, có phần không đo được", "❓ UNKNOWN, some checks could not be done")
        out = [head] + [f"• {collector.SENTENCES[c][lang == 'en']}" for c in codes[:5]] + [""]
        k = lang == "en"
        for name in ("immich", "phone", "net", "disk", "backup"):
            out.append(f"{PARTS[name][k]}: {STATES[doc['parts'][name]['state']][k]}")
        im, m = doc.get("immich") or {}, doc["metrics"]
        v = self.version("immich", im.get("version"))
        if v:
            out[-5] += f" ({v})"
        if num(im.get("assets")) is not None:
            out.append(L(lang, f"Ảnh và video: {amount(im['assets'], lang)}", f"Photos and videos: {amount(im['assets'], lang)}"))
        facts = []
        if num(m.get("cpu_pct")) is not None:
            facts.append(f"CPU {m['cpu_pct']:.0f}%")
        if num(m.get("ram_used_gb")) is not None and num(m.get("ram_total_gb")) is not None:
            facts.append(f"RAM {amount(m['ram_used_gb'], lang, 1)}/{amount(m['ram_total_gb'], lang, 1)} GB")
        if num(m.get("temp_c")) is not None:
            facts.append(f"{m['temp_c']:.0f}°C")
        if facts:
            out.append(", ".join(facts))
        if n:
            out += ["", L(lang, "Vì sao và làm gì: /loi", "Why, and what to do: /issues")]
        return "\n".join(out) + self.stamp(lang, doc)

    def make_issues(self, lang):
        doc, at = self.read()
        if doc is None:
            return self.blind(lang, at)
        codes, unknown = self.problems(doc)
        tail = ""
        if unknown:
            names = ", ".join(PARTS[p][lang == "en"] for p in unknown)
            tail += L(lang, f"\n\n❓ Không đo được một số mục của: {names}", f"\n\n❓ Some checks could not be done: {names}")
        if codes or unknown:
            tail += "\n\n" + self.page(lang)
        tail += self.stamp(lang, doc)
        if not codes:
            good = doc["overall"] == "ok" and not unknown
            return (L(lang, "✅ Không có vấn đề nào.", "✅ No problems found.") if good
                    else L(lang, "Chưa thấy vấn đề, nhưng KHÔNG RÕ hết vì có phần không đo được.", "No problem found so far, but some checks could not be done.")) + tail
        out = L(lang, f"Có {len(codes)} vấn đề", f"{len(codes)} {'problem' if len(codes) == 1 else 'problems'}")
        for i, c in enumerate(codes):
            text = "\n\n" + self.issue_text(lang, c)
            if len(out) + len(text) + len(tail) > MAX_TEXT - 60:
                left = len(codes) - i
                out += L(lang, f"\n\n… và {left} vấn đề khác", f"\n\n… and {left} more")
                break
            out += text
        return out + tail

    def make_backup(self, lang):
        doc, at = self.read()
        if doc is None:
            return self.blind(lang, at)
        b, now, dunno = doc.get("backup") or {}, self.now(), L(lang, "không rõ", "unknown")
        state = doc["parts"]["backup"]["state"]
        if b.get("enabled") is False:
            head = L(lang, "⚠️ Sao lưu đang TẮT", "⚠️ Backups are OFF")
        elif b.get("enabled") is not True or state in ("unknown", "off"):
            head = L(lang, "❓ Sao lưu: không rõ", "❓ Backup: unknown")
        else:
            head = {"ok": "✅ ", "warn": "⚠️ ", "bad": "❌ "}[state] + L(lang, "Sao lưu: ", "Backup: ") + STATES[state][lang == "en"]
        last = num(b.get("last_ok_at"))
        out = [head, L(lang, "Lần tốt gần nhất: ", "Last good backup: ") + (clock(last, lang, now) if last else L(lang, "chưa có hoặc không rõ", "none yet, or unknown"))]
        if b.get("enabled") is True:
            out.append(L(lang, "Lần tới: ", "Next: ") + clock(b.get("next_at"), lang, now))
        out.append(L(lang, "Chỗ trống trên ổ sao lưu: ", "Free on the backup disk: ") + size(doc["metrics"].get("backup_free_gb"), lang))
        if num(b.get("last_restoretest_at")):
            out.append(L(lang, "Khôi phục thử gần nhất: ", "Last restore test: ") + clock(b["last_restoretest_at"], lang, now))
        nights = [n["state"] for n in history.history_payload(self.p.history, 7, now)["nights"]]
        good = nights.count("ok")
        out.append(L(lang, "7 ngày qua: ", "Past 7 days: ") + (L(lang, f"{good} ngày có bản tốt", f"good backups on {good}" + (" day" if good == 1 else " days")) if nights else dunno))
        for i in self.problems({**doc, "issues": [i for i in doc["issues"] if i["part"] == "backup"]})[0]:
            out.append(f"• {collector.SENTENCES[i][lang == 'en']}")
        return "\n".join(out) + self.stamp(lang, doc)

    def make_disk(self, lang):
        doc, at = self.read()
        if doc is None:
            return self.blind(lang, at)
        m, state = doc["metrics"], doc["parts"]["disk"]["state"]
        free, total = num(m.get("disk_free_gb")), num(m.get("disk_total_gb"))
        mark = {"ok": "✅ ", "warn": "⚠️ ", "bad": "❌ "}.get(state, "❓ ") if free is not None else "❓ "
        out = [mark + L(lang, "Ổ chứa ảnh còn trống: ", "Free on the photo disk: ") + size(free, lang) + (f" / {size(total, lang)}" if total else "")]
        old = history.history_payload(self.p.history, 7, self.now())["disk"]
        if free is not None and old and self.now() - old[0][0] > 5 * 86400:
            used = old[0][1] - free
            if abs(used) >= 1:
                out.append(L(lang, f"So với tuần trước: {'bớt' if used > 0 else 'thêm'} {size(abs(used), lang)} trống", f"{size(abs(used), lang)} {'less' if used > 0 else 'more'} free than a week ago"))
        out.append(L(lang, "Ổ sao lưu còn trống: ", "Free on the backup disk: ") + size(m.get("backup_free_gb"), lang))
        return "\n".join(out) + self.stamp(lang, doc)

    @staticmethod
    def version(name, v):
        strict = r"v?\d{1,4}\.\d{1,4}\.\d{1,4}(-[0-9a-z.]{1,12})?"
        return v if isinstance(v, str) and re.fullmatch(strict if name in ("immich", "tool") else r"\d[0-9A-Za-z.:+~-]{0,40}", v) else None

    def make_updates(self, lang):
        doc, at = self.read()
        if doc is None:
            return self.blind(lang, at)
        rows = {u["id"]: u for u in doc.get("updates", []) if isinstance(u, dict) and isinstance(u.get("id"), str)}
        out, waiting, dunno = [], 0, 0
        for name, title in (("immich", "Immich"), ("ubuntu", "Ubuntu"), ("docker", "Docker"), ("tailscale", "Tailscale"), ("tool", "izz-immich")):
            u = rows.get(name) or {}
            new, cur = u.get("available"), self.version(name, u.get("current"))
            if new is not None:
                waiting += 1
                n = re.match(r"\d{1,5}(?=\D|$)", str(new)) if name == "ubuntu" else None
                if name == "ubuntu":
                    text = L(lang, f"{n[0]} bản vá đang chờ", f"{n[0]} updates waiting" if n[0] != "1" else "1 update waiting") if n else L(lang, "có bản vá đang chờ", "updates waiting")
                else:
                    new = self.version(name, new)
                    text = L(lang, "có bản mới", "update available") + (f": {cur} → {new}" if cur and new else f": {new}" if new else "")
                if u.get("security") is True:
                    text += L(lang, ", có vá bảo mật", ", includes security fixes")
            elif u.get("checked") is not True:
                dunno += 1
                text = L(lang, "không rõ, chưa kiểm tra được", "unknown, the check did not work")
            elif u.get("current") is None:
                text = L(lang, "chưa cài", "not installed")
            else:
                text = L(lang, "đã mới nhất", "up to date") + (f" ({cur})" if cur else "")
            out.append(f"{title}: {text}")
        head = L(lang, f"⬆️ Có {waiting} mục cần cập nhật", f"⬆️ Updates available: {waiting}") if waiting else L(lang, "❓ Cập nhật: không rõ hết", "❓ Updates: not everything could be checked") if dunno \
            else L(lang, "✅ Mọi thứ đều mới nhất", "✅ Everything is up to date")
        return "\n".join([head, *out]) + ("\n\n" + self.page(lang) if waiting else "") + self.stamp(lang, doc)

    def make_help(self, lang):
        out = [L(lang, "Bot này chỉ xem, không thay đổi gì trên máy chủ.", "This bot only looks. It never changes anything on your server."), ""]
        out += [f"/{k if lang == 'en' else v[0]}  {v[2] if lang == 'en' else v[1]}" for k, v in MENU.items()]
        return "\n".join(out + ["", self.page(lang)])

    # -- what it says by itself
    def send_alert(self, _cfg, codes):
        due, back = codes
        now = self.now()

        def make(lang):
            k, out = lang == "en", []
            if due:
                out += [L(lang, f"⚠️ Máy chủ ảnh cần bạn xem ({clock(now, lang, now)})", f"⚠️ Your photo server needs attention ({clock(now, lang, now)})")]
                out += [f"• {collector.SENTENCES[c][k]}" for c in due] + [L(lang, "Vì sao và làm gì: /loi", "Why, and what to do: /issues")]
            if back:
                out += [""] * bool(due) + [L(lang, f"✅ Đã hết ({clock(now, lang, now)})", f"✅ Resolved ({clock(now, lang, now)})")]
                out += [f"• {collector.SENTENCES[c][k]}" for c in back]
            return "\n".join(out)
        self.tell(make)
        return True         # it is in the outbox now, which survives a restart

    def tick(self):
        conf, now = self.store.settings(), self.now()
        self.set_health()
        people = self.store.people()
        doc, _ = self.read()
        for who, until in list(self.state["muted"].items()):
            if now >= until:
                del self.state["muted"][who]
                self.save()
                p = self.person(int(who))
                if p:
                    text, bad = L(self.lang(p), "🔔 Thông báo đã bật lại.", "🔔 Notifications are back on."), doc is None or any(self.problems(doc))
                    self.enqueue(p["id"], text + ("\n\n" + self.make_issues(self.lang(p)) if bad else ""), ALERT_TTL_S)
        if people:
            self.watch(doc, conf, now)
        self.jobs(conf)
        if doc:
            self.backups(doc, conf)
        self.summary(conf, now)
        self.send_test(people)

    def watch(self, doc, conf, now):
        if doc is None:
            if abs(now - self.blind_at) >= 30:
                self.blind_at = now
                self.alerter.observe({"NO_MEASUREMENT": "*bot"}, ("*",))
            return
        if doc["measured_at"] == self.measured:
            return
        self.measured = doc["measured_at"]
        present, unmeasured = collector.find_problems(doc)
        present.pop("TELEGRAM_FAILED", None)        # whoever reads this can see that it works
        if conf["security"] == "off":
            present.pop("UPDATE_SECURITY", None)
            self.alerter.state.pop("UPDATE_SECURITY", None)
        newest = self.newest_sample()
        if newest is None:
            unmeasured.add("*history")
        elif now - newest > 900:
            present["HISTORY_NOT_SAVED"] = "*history"
        self.alerter.observe(present, unmeasured)

    def newest_sample(self):
        try:
            with contextlib.closing(sqlite3.connect(pathlib.Path(self.p.history).resolve().as_uri() + "?mode=ro", uri=True, timeout=3)) as con:
                return num(con.execute("SELECT MAX(t) FROM samples_1m").fetchone()[0])
        except (sqlite3.Error, OSError):
            return None

    def jobs(self, conf):
        since = last = self.state["jobs_since"]
        try:
            names = [n for n in os.listdir(self.p.jobs) if re.fullmatch(r"[A-Za-z0-9_-]{1,80}", n)]
        except OSError:
            return
        for n in names:
            path = os.path.join(self.p.jobs, n, "job.json")
            try:
                mark = os.stat(path).st_mtime_ns
                if self.jobs_seen.get(n) == mark:
                    continue
                with open(path, "rb") as f:
                    job = json.loads(f.read(65536))
            except (OSError, ValueError):
                continue
            self.jobs_seen[n] = mark
            end = num(job.get("ended_at")) if isinstance(job, dict) else None
            if end is None or end <= since or job.get("state") not in RESULTS:
                continue
            last = max(last, int(end))
            title, result = JOBS.get(str(job.get("action")), ("Một việc trên trang điều khiển", "A task from the control panel")), RESULTS[job["state"]]
            if conf["jobs"] == "on":
                self.tell(lambda lang, title=title, result=result, end=end: f"{result[lang == 'en'].split(' ', 1)[0]} {title[lang == 'en']}: {result[lang == 'en'].split(' ', 1)[1]} ({clock(end, lang, self.now())})")
        if last != since:
            self.state["jobs_since"] = last
            self.save()

    def backups(self, doc, conf):
        sets = (doc.get("backup") or {}).get("sets")
        good = [s["id"] for s in (sets if isinstance(sets, list) else []) if isinstance(s, dict) and s.get("state") == "ok" and collector.SET_ID.fullmatch(str(s.get("id")))]
        new, old = max(good, default=""), self.state["last_set"]
        if new and (not isinstance(old, str) or new > old):
            self.state["last_set"] = new
            self.save()
            if isinstance(old, str) and conf["backup"] == "on":
                self.tell(lambda lang: L(lang, "✅ Đã sao lưu xong.", "✅ The backup is complete.") + "\n\n" + self.make_backup(lang))

    def summary(self, conf, now):
        if conf["summary"] == "off":
            return
        lt = time.localtime(now)
        h, m = (int(x) for x in conf["summary"].split(":"))
        due, day = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, h, m, 0, 0, 0, -1)), time.strftime("%Y-%m-%d", lt)
        if due <= now < due + 7200 and due > conf["summary_since"] and self.state["summary_day"] != day:
            self.state["summary_day"] = day
            self.save()
            self.tell(lambda lang: L(lang, "Tóm tắt hằng ngày", "Daily summary") + "\n" + self.make_status(lang), 7200)

    def send_test(self, people):
        if not os.path.exists(self.store.path("test.json")):
            return
        d = self.store.load("test.json") or {}
        self.store.drop("test.json")
        self.test = {"id": str(d.get("id"))[:40], "sent": 0, "failed": 0}
        for p in people:
            self.enqueue(p["id"], L(self.lang(p), "Tin thử từ máy chủ ảnh. Bot đang hoạt động.", "Test message from your photo server. The bot is working."), 60, True)

    # -- loop
    def step(self):
        for part in (self.tick, self.drain):
            try:
                part()
            except Exception as e:      # one bad round must not stop the next
                log(f"error: {where(e)}")
        left = self.poll_at - self.mono()
        if left > 0:
            self.set_health()           # still alive, and this is still the state: silence would read as "unknown"
            self.sleep(min(left, 5))
            return
        for part in (self.poll, self.drain):
            try:
                part()
            except Exception as e:
                log(f"error: {where(e)}")

    def run(self):
        while True:
            start = self.mono()
            self.step()
            if self.mono() - start < 0.5:       # never a busy loop, whatever Telegram answers
                self.sleep(0.5)


# ---- Command line -----------------------------------------------------------------------------

def check_token(token, base):
    """(name of the bot, None) or (None, bad | revoked | offline | webhook)"""
    if not token_ok(token):
        return None, "bad"
    try:
        me = call(base, token, "getMe", {})[0]
        hook = call(base, token, "getWebhookInfo", {})[0]
    except ApiError as e:
        return None, "revoked" if e.kind == "revoked" else "offline"
    name = me.get("username") if isinstance(me, dict) else None
    if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_]{1,64}", name) or not isinstance(hook, dict):
        return None, "offline"
    return (None, "webhook") if hook.get("url") else (name, None)


def print_status(store, lang):
    d, now, conf = public_state(store), store.now(), store.settings()
    since = clock(d["since"], lang, now)
    words = {
        "ok": ("✅ Bot đang nối với Telegram", "✅ The bot is connected to Telegram"),
        "waiting": ("⚠️  Bot chạy nhưng chưa ghép với ai. Ghép: sudo izz-immich telegram pair", "⚠️  The bot is running but nobody is paired yet. Pair: sudo izz-immich telegram pair"),
        "offline": (f"❌ Không nối được Telegram từ {since}. Bot vẫn đang thử lại.", f"❌ No connection to Telegram since {since}. The bot keeps trying."),
        "revoked": ("❌ Telegram không nhận token này nữa. Tạo token mới ở @BotFather rồi chạy: sudo izz-immich telegram setup", "❌ Telegram no longer accepts this token. Get a new one from @BotFather, then run: sudo izz-immich telegram setup"),
        "conflict": ("❌ Có chương trình khác đang dùng cùng token. Tắt chương trình đó, hoặc lấy token mới (/revoke ở @BotFather) rồi chạy: sudo izz-immich telegram setup",
                     "❌ Another program is using the same token. Stop it, or get a new token (/revoke at @BotFather) and run: sudo izz-immich telegram setup"),
        "unknown": ("❓ Không rõ bot có hoạt động không", "❓ It is not known whether the bot works"),
    }[d["state"]]
    print(words[lang == "en"] + (f" (@{conf['bot']})" if conf["bot"] and d["state"] == "ok" else ""))
    n = L(lang, "không rõ", "unknown") if d["recipients"] is None else d["recipients"]
    print(L(lang, f"   Đã ghép: {n} người", f"   People paired: {n}"))
    if d["blocked"]:
        print(L(lang, f"⚠️  Không gửi được cho {d['blocked']} người, có thể họ đã chặn bot", f"⚠️  {d['blocked']} of them cannot be reached; they may have blocked the bot"))
    print(L(lang, "   Lần gửi gần nhất: ", "   Last message sent: ") + (clock(d["last_sent_at"], lang, now) if d["last_sent_at"] else L(lang, "chưa có", "none yet")))
    on = {"on": L(lang, "bật", "on"), "off": L(lang, "tắt", "off")}
    print(L(lang, "   Tóm tắt mỗi ngày: ", "   Daily summary: ") + on.get(conf["summary"], conf["summary"]))
    print(L(lang, f"   Báo sao lưu xong: {on[conf['backup']]}, bản vá bảo mật Immich: {on[conf['security']]}, việc từ trang điều khiển: {on[conf['jobs']]}",
            f"   Backup finished: {on[conf['backup']]}, Immich security updates: {on[conf['security']]}, tasks from the control panel: {on[conf['jobs']]}"))
    return 0 if d["state"] == "ok" else 1


def read_token(path):
    folder = os.environ.get("CREDENTIALS_DIRECTORY")
    with open(os.path.join(folder, CREDENTIAL) if folder else path, encoding="ascii") as f:
        return f.read(1000).strip()


def main(argv=None):
    p = argparse.ArgumentParser(description="izz-immich Telegram bot")
    p.add_argument("what", choices=("run", "check-token", "code", "wait", "people", "unpair", "set", "test", "status", "state-json", "settings", "bot-name"))
    p.add_argument("args", nargs="*")
    for f in dataclasses.fields(Paths):
        p.add_argument("--" + f.name, default=f.default)
    p.add_argument("--token-file", default="")
    a = p.parse_args(argv)
    paths = Paths(**{f.name: getattr(a, f.name) for f in dataclasses.fields(Paths)})
    store, base = Store(paths.state), api_base(os.environ)

    if a.what == "run":
        # The text of an error can hold the token; it must never reach the journal.
        sys.excepthook = lambda _t, e, _tb: log(f"stopped: {where(e)}")
        try:
            token = read_token(a.token_file)
        except (OSError, ValueError):
            token = ""
        if not token_ok(token):
            log("no usable token")
            store.save("health.json", {"state": "revoked", "since": int(time.time()), "updated_at": int(time.time())})
            return 1
        Bot(token, paths, base).run()
    elif a.what == "check-token":
        name, why = check_token(sys.stdin.readline().strip(), base)
        print(name or why)
        return 0 if name else 1
    elif a.what == "code":
        if store._people() is None or len(store.people()) >= MAX_PEOPLE:
            return 1
        print(new_code(store))
    elif a.what == "wait":
        end = time.monotonic() + int(a.args[1])
        while len(store.people()) <= int(a.args[0]):
            if time.monotonic() > end:
                return 1
            time.sleep(1)
    elif a.what == "people":
        for n, x in enumerate(store.people(), 1):
            print(f"{n}. {x.get('name')}  ({x.get('lang')}, {datetime.date.fromtimestamp(num(x.get('at')) or 0).isoformat()})")
    elif a.what == "unpair":
        return 0 if len(a.args) == 1 and a.args[0].isdecimal() and store.unpair(int(a.args[0])) else 1
    elif a.what == "set":
        try:
            store.set(*a.args)
        except (TypeError, ValueError):
            return 1
    elif a.what == "test":
        if not store.people():
            return 1
        nonce = secrets.token_hex(8)
        store.save("test.json", {"id": nonce})
        end, done = time.monotonic() + 60, {}
        while time.monotonic() < end:
            done = (store.load("health.json") or {}).get("test") or {}
            if done.get("id") == nonce and done["sent"] + done["failed"] >= len(store.people()):
                break
            time.sleep(0.5)
        return 0 if done.get("id") == nonce and done["sent"] >= len(store.people()) and not done["failed"] else 1
    elif a.what == "status":
        return print_status(store, "en" if a.args == ["en"] else "vi")
    elif a.what == "settings":
        for k, v in store.settings().items():
            print(f"{k}={v}")
    elif a.what == "bot-name":
        print(store.settings()["bot"])
    else:
        print(json.dumps(public_state(store)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
