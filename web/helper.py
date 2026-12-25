#!/usr/bin/env python3
"""izz-immich root helper (docs/CONTRACT.md, section 4).

The web process is assumed to be hostile: whoever controls it can send anything
here, and gets nothing but the actions in ACTIONS with arguments that this file
checked itself. One JSON line in, one JSON line out, one request per connection.

The helper runs neither the izz-immich tool nor a shell. It writes the checked
request to a root-only file and asks systemd to start a unit whose name contains
nothing but a random hexadecimal id. So this process can stay in a tight sandbox
while the work sees the real machine.
"""
import collections
import contextlib
import dataclasses
import errno
import hashlib
import hmac
import json
import math
import os
import pwd
import re
import secrets
import shutil
import socket
import stat
import struct
import subprocess
import sys
import threading
import time

MAX_REQUEST = 8192
MAX_FILE = 2 * 1024 * 1024
JOB_ID = re.compile(r"[0-9a-f]{16}")
UUID = re.compile(r"[0-9A-Fa-f][0-9A-Fa-f-]{3,63}")
CODE = re.compile(r"[A-Z][A-Z0-9_]{1,39}")
RISKS = ("low", "medium", "high")
PIN_TRIES, PIN_LOCK_S, PIN_LOCK_MAX_S = 5, 900, 86400
SCRYPT = {"n": 2 ** 15, "r": 8, "p": 1}      # about 0.1 s and 32 MB


def log(text):
    print(f"helper: {text}", file=sys.stderr, flush=True)


class Refuse(Exception):
    def __init__(self, code, vi, en):
        super().__init__(code)
        self.code, self.message = code, {"vi": vi, "en": en}


def bad_request():
    return Refuse("BAD_REQUEST", "Yêu cầu không hợp lệ.", "Invalid request.")


def bad_argument():
    return Refuse("BAD_ARGUMENT", "Tham số không hợp lệ.", "Invalid argument.")


# ---- Actions: the whole list, nothing else exists ----------------------------
# A checker gets (value, status()) and raises Refuse. status() is the last
# measurement of this machine, read only when a checker needs it.

def match(pattern, value):
    # fullmatch, not "$": "$" would accept a trailing newline.
    if not re.fullmatch(pattern, value):
        raise bad_argument()


def items(value, _status):
    parts = value.split(",")
    if len(set(parts)) != len(parts) or not set(parts) <= {"images", "journal", "apt"}:
        raise bad_argument()


def disk(purpose, *words):
    def check(value, status):
        if value in words:
            return
        if not UUID.fullmatch(value):
            raise bad_argument()
        disks = status().get("disks")
        for d in disks if isinstance(disks, list) else []:
            if isinstance(d, dict) and d.get("uuid") == value and isinstance(d.get("ok_for"), list) and purpose in d["ok_for"]:
                return
        raise Refuse("DISK_NOT_LISTED", "Ổ này không còn trong danh sách ổ dùng được. Kiểm tra dây cắm rồi thử lại.",
                     "This disk is no longer on the list of usable disks. Check the cable and try again.")
    return check


def version(update_id, pattern):
    def check(value, status):
        match(pattern, value)
        updates = status().get("updates")
        for u in updates if isinstance(updates, list) else []:
            if isinstance(u, dict) and u.get("id") == update_id and u.get("available") == value:
                return
        raise Refuse("VERSION_NOT_OFFERED", "Phiên bản này không nằm trong danh sách cập nhật hiện tại. Kiểm tra lại rồi thử.",
                     "This version is not in the current list of updates. Check again and retry.")
    return check


def component(value, status):
    """A part of the system that has an update waiting by the last measurement."""
    if value not in ("ubuntu", "docker", "tailscale"):
        raise bad_argument()
    updates = status().get("updates")
    for u in updates if isinstance(updates, list) else []:
        if isinstance(u, dict) and u.get("id") == value and u.get("available"):
            return
    raise Refuse("NOTHING_TO_UPDATE", "Phần này không có bản cập nhật nào chờ cài.", "No update is waiting for this part.")


def remote(value, _status):
    match(r"tailscale|none", value)


NUM = r"[0-9]{1,4}"
ACTIONS = {
    "docker.start": ("low", {}),
    "immich.start": ("low", {}),
    "immich.repair": ("medium", {}),
    "disk.clean": ("medium", {"items": items}),
    "data.mount": ("medium", {}),
    "backup.run": ("low", {}),
    "backup.mount": ("low", {}),
    "backup.timer": ("low", {}),
    "backup.setup": ("high", {"disk": disk("backup")}),
    "backup.verify": ("low", {}),
    "backup.restoretest": ("low", {}),
    "immich.update": ("high", {"version": version("immich", rf"v{NUM}\.{NUM}\.{NUM}")}),
    "immich.setup": ("high", {"disk": disk("data", "system"), "backup": disk("backup", "later"), "remote": remote}),
    "tailscale.up": ("low", {}),
    "tailscale.serve": ("medium", {}),
    "system.update": ("high", {"what": component}),
    "tool.update": ("high", {"version": version("tool", rf"{NUM}\.{NUM}\.{NUM}")}),
}


# ---- Files ---------------------------------------------------------------------
def write_json(path, value, mode, gid=-1):
    """Atomic: a reader sees the old file or the new one; power loss leaves one of them."""
    tmp = f"{path}.{secrets.token_hex(4)}.tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        with open(fd, "w", encoding="utf-8") as f:
            json.dump(value, f, ensure_ascii=False)
            f.flush()
            os.fchown(f.fileno(), -1, gid)
            os.fchmod(f.fileno(), mode)
            os.fsync(f.fileno())
        os.replace(tmp, path)
    except BaseException:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(tmp)
        raise
    sync_dir(os.path.dirname(path))


def sync_dir(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def read_json(path):
    """A JSON object that only root could have written. Raises OSError or ValueError."""
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    with open(fd, "rb") as f:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid() or st.st_mode & 0o022:
            raise ValueError("not a file of ours")
        raw = f.read(MAX_FILE + 1)
    if len(raw) > MAX_FILE:
        raise ValueError("too large")
    value = parse(raw)
    if not isinstance(value, dict):
        raise ValueError("not an object")
    return value


def parse(raw):
    def pairs(p):
        d = dict(p)
        if len(d) != len(p):
            raise ValueError("duplicate key")
        return d

    def constant(_):
        raise ValueError("not a number")
    try:
        return json.loads(raw.decode("utf-8"), object_pairs_hook=pairs, parse_constant=constant)
    except RecursionError:
        raise ValueError("too deep") from None


def is_number(x):
    return isinstance(x, (int, float)) and not isinstance(x, bool) and math.isfinite(x)


def is_text(x):
    return isinstance(x, dict) and set(x) == {"vi", "en"} and all(isinstance(v, str) and len(v) <= 4000 for v in x.values())


# ---- PIN -------------------------------------------------------------------------
class Pin:
    """Checked here and not in the web process: a hostile web process must not
    be able to start an update by itself. Callers hold the helper's lock."""

    def __init__(self, folder, clock):
        self.path, self.tries_path, self.clock = os.path.join(folder, "pin"), os.path.join(folder, "pin-tries"), clock

    def exists(self):
        return os.path.lexists(self.path)      # a damaged file still counts: it must not allow a new PIN

    def tries(self):
        """(wrong tries, locks so far, locked until). Survives a restart of the helper."""
        now = int(self.clock())
        try:
            d = read_json(self.tries_path)
            fails, locks, until = d["fails"], d["locks"], d["locked_until"]
            if not all(type(x) is int and x >= 0 for x in (fails, locks, until)):
                raise ValueError("bad values")
        except FileNotFoundError:
            return 0, 0, 0
        except (OSError, ValueError, KeyError) as e:
            log(f"pin-tries is damaged ({e}); locked for {PIN_LOCK_S} s")
            self.save(0, 1, now + PIN_LOCK_S)
            return 0, 1, now + PIN_LOCK_S
        if until - now > PIN_LOCK_MAX_S:       # the clock went back
            until = now + PIN_LOCK_MAX_S
        return fails, locks, until if until > now else 0

    def save(self, fails, locks, until):
        write_json(self.tries_path, {"fails": fails, "locks": locks, "locked_until": until}, 0o600)

    def locked_until(self):
        return self.tries()[2] if self.exists() else 0

    @staticmethod
    def shape(pin):
        if not isinstance(pin, str) or not re.fullmatch(r"[0-9]{6}", pin):
            raise Refuse("PIN_FORMAT", "Mã PIN gồm đúng 6 chữ số.", "The PIN has exactly 6 digits.")

    def set(self, pin):
        """Only for set_pin(). Replaces an old PIN in one step, so there is never a moment without one."""
        self.shape(pin)
        steps = {(int(b) - int(a)) % 10 for a, b in zip(pin, pin[1:])}
        if len(steps) == 1 and steps <= {0, 1, 9}:       # 777777, 456789, 654321
            raise Refuse("PIN_WEAK", "Mã PIN quá dễ đoán. Chọn mã khác.", "This PIN is too easy to guess. Choose another one.")
        salt = secrets.token_bytes(16)
        write_json(self.path, {"kdf": "scrypt", **SCRYPT, "salt": salt.hex(), "hash": self.derive(pin, salt, **SCRYPT).hex()}, 0o600)
        if not self.compare(pin):                        # proof that what is on the disk works
            raise Refuse("PIN_UNREADABLE", "Đã ghi mã PIN nhưng đọc lại không khớp. Thử lại.", "The PIN was written but does not match when read back. Try again.")
        with contextlib.suppress(FileNotFoundError):     # the count belonged to the old PIN
            os.unlink(self.tries_path)

    @staticmethod
    def derive(pin, salt, n, r, p):
        return hashlib.scrypt(pin.encode(), salt=salt, n=n, r=r, p=p, maxmem=256 * n * r, dklen=32)

    def compare(self, pin):
        try:
            d = read_json(self.path)
            if d["kdf"] != "scrypt" or not (d["n"] <= 2 ** 17 and d["r"] <= 16 and d["p"] <= 4):
                raise ValueError("unknown format")
            salt, want = bytes.fromhex(d["salt"]), bytes.fromhex(d["hash"])
            if len(want) != 32:
                raise ValueError("bad length")
            return hmac.compare_digest(self.derive(pin, salt, d["n"], d["r"], d["p"]), want)
        except (OSError, ValueError, KeyError, TypeError) as e:
            log(f"pin file is unreadable: {e}")
            raise Refuse("PIN_UNREADABLE", "Tệp mã PIN bị hỏng. Đặt lại bằng: sudo izz-immich web pin-reset",
                         "The PIN file is damaged. Reset it with: sudo izz-immich web pin-reset") from None

    def check(self, pin):
        if not self.exists():
            raise Refuse("PIN_NOT_SET", "Việc này cần mã PIN mà chưa có mã nào. Đặt trên máy chủ: sudo izz-immich web pin-reset", "This needs a PIN and there is none. Set one on the server: sudo izz-immich web pin-reset")
        fails, locks, until = self.tries()
        if until:
            raise self.locked(until)
        if pin is None or pin == "":
            raise Refuse("PIN_REQUIRED", "Nhập mã PIN để tiếp tục.", "Enter the PIN to continue.")
        self.shape(pin)
        # Counted BEFORE comparing: killing the helper in between gives no free try.
        fails += 1
        if fails >= PIN_TRIES:
            fails, until = 0, int(self.clock()) + min(PIN_LOCK_S * 2 ** min(locks, 10), PIN_LOCK_MAX_S)
            locks += 1
        self.save(fails, locks, until)
        if self.compare(pin):
            os.unlink(self.tries_path)
            return
        if until:
            raise self.locked(until)
        left = PIN_TRIES - fails
        raise Refuse("PIN_WRONG", f"Sai mã PIN. Còn {left} lần thử.", f"Wrong PIN. Tries left: {left}.")

    def locked(self, until):
        minutes = max(1, math.ceil((until - self.clock()) / 60))
        return Refuse("PIN_LOCKED", f"Sai mã PIN quá nhiều lần. Thử lại sau {minutes} phút.",
                      f"Too many wrong PINs. Try again in {minutes} minutes.")


# ---- Helper ------------------------------------------------------------------------
@dataclasses.dataclass(frozen=True)
class Config:
    """Set in code only: no option or environment variable can change it."""
    web_uid: int
    web_gid: int
    socket_path: str = "/run/izz-immich/helper.sock"
    status_path: str = "/run/izz-immich/status.json"
    plan_dir: str = "/run/izz-immich/plan"
    jobs_dir: str = "/var/lib/izz-immich-jobs"
    state_dir: str = "/var/lib/izz-immich"
    systemctl: tuple = ("/usr/bin/systemctl",)
    status_max_age_s: int = 180          # measured every 30 s
    plan_ttl_s: float = 300
    plan_timeout_s: int = 75             # the unit gives up after 60
    max_plans: int = 32
    max_connections: int = 8
    keep_jobs: int = 100
    read_timeout_s: float = 3


@dataclasses.dataclass
class Plan:
    action: str
    args: dict
    device: str
    risk: str
    title: dict
    until: float                         # time.monotonic(): setting the clock does not extend it


class Unknown(Exception):
    """systemd could not be asked."""


class Helper:
    def __init__(self, config):
        self.cfg = config
        self.now = time.time
        self.lock = threading.RLock()                    # plans, PIN and starting a job
        self.planning = threading.BoundedSemaphore(2)
        self.slots = threading.BoundedSemaphore(config.max_connections)
        self.plans = collections.OrderedDict()
        self.pin = Pin(config.state_dir, lambda: self.now())
        self.sock, self.stopping = None, False
        shutil.rmtree(config.plan_dir, ignore_errors=True)       # requests of a helper that was killed
        os.makedirs(config.plan_dir, 0o700, exist_ok=True)
        os.makedirs(config.jobs_dir, 0o750, exist_ok=True)
        try:
            self.reconcile()                             # after a power cut
        except Refuse as e:
            log(f"unfinished jobs could not be closed ({e}); will try again")

    # -- requests
    def handle(self, req):
        try:
            if not isinstance(req, dict):
                raise bad_request()
            op, keys = req.get("op"), set(req)
            if op == "plan" and {"op", "action", "device"} <= keys <= {"op", "action", "args", "device"}:
                return self.op_plan(req["action"], req.get("args", {}), req["device"])
            if op == "run" and {"op", "plan_id"} <= keys <= {"op", "plan_id", "pin", "device"}:
                return self.op_run(req["plan_id"], req.get("pin"), req.get("device"))
            if op == "pin.status" and keys == {"op"}:
                with self.lock:
                    return {"ok": True, "set": self.pin.exists(), "locked_until": self.pin.locked_until()}
            # There is no way to set a PIN from here: whoever controlled the page would choose the first
            # one. It is set at the terminal, see set_pin().
            if op == "pin.check" and {"op"} <= keys <= {"op", "pin"}:
                with self.lock:
                    self.pin.check(req.get("pin"))
                return {"ok": True}
            raise bad_request()
        except Refuse as r:
            # repr(): text from the caller must not be able to forge a log line
            log(f"refused {r.code}: op={req.get('op')!r:.40} action={req.get('action')!r:.60}" if isinstance(req, dict) else f"refused {r.code}")
            return {"ok": False, "error": r.code, "message": r.message}

    def op_plan(self, action, args, device):
        if not isinstance(device, str) or not 1 <= len(device) <= 64 or not device.isprintable():
            raise bad_request()
        self.check(action, args)
        args = dict(args)
        shown = self.ask_tool(action, args)
        # This table decides; the tool can only ask for more care, never for less.
        shown["risk"] = max(ACTIONS[action][0], shown["risk"], key=RISKS.index)
        plan_id = secrets.token_hex(16)
        with self.lock:
            self.drop_old_plans()
            while len(self.plans) >= self.cfg.max_plans:
                self.plans.popitem(last=False)
            self.plans[plan_id] = Plan(action, args, device, shown["risk"], shown["title"], time.monotonic() + self.cfg.plan_ttl_s)
        log(f"plan {action} {args} device={device!r}")
        return {"ok": True, "plan_id": plan_id, "expires_at": int(self.now() + self.cfg.plan_ttl_s), "plan": shown}

    def op_run(self, plan_id, pin, device):
        if not isinstance(plan_id, str):
            raise bad_request()
        with self.lock:
            self.drop_old_plans()
            plan = self.plans.get(plan_id)
            if plan is None:
                raise Refuse("PLAN_EXPIRED", "Kế hoạch đã hết hạn hoặc đã dùng. Làm lại từ đầu.", "The confirmation expired or was already used. Start again.")
            if device is not None and device != plan.device:
                raise Refuse("PLAN_MISMATCH", "Kế hoạch này được lập trên thiết bị khác.", "This plan was made on another device.")
            self.check(plan.action, plan.args)           # the disk may have been pulled out since
            self.refuse_if_busy()
            if plan.risk == "high":
                self.pin.check(pin)
            del self.plans[plan_id]                      # used from here on, even if the start fails
            job_id = self.start_job(plan)
        log(f"job {job_id} started: {plan.action} {plan.args} device={plan.device!r}")
        self.prune()
        return {"ok": True, "job_id": job_id}

    def drop_old_plans(self):
        for k in [k for k, p in self.plans.items() if p.until <= time.monotonic()]:
            del self.plans[k]

    def check(self, action, args):
        if not isinstance(action, str) or action not in ACTIONS:
            raise Refuse("UNKNOWN_ACTION", "Thao tác không có trong danh sách.", "This action is not on the list.")
        checks = ACTIONS[action][1]
        if not isinstance(args, dict) or set(args) != set(checks) or not all(isinstance(v, str) for v in args.values()):
            raise bad_argument()
        for name, checker in checks.items():
            checker(args[name], self.status)
        if action == "immich.setup" and args["disk"] == args["backup"]:
            raise bad_argument()                         # a backup on the same disk is not a backup

    def status(self):
        try:
            s = read_json(self.cfg.status_path)
            at = s.get("measured_at")
            if not is_number(at) or not -60 <= self.now() - at <= self.cfg.status_max_age_s:
                raise ValueError(f"measured_at={at!r}")
            return s
        except (OSError, ValueError) as e:
            log(f"no usable measurement: {e}")
            raise Refuse("STATUS_STALE", "Chưa có số đo mới của máy. Đợi một phút rồi thử lại.",
                         "There is no recent measurement of this machine. Wait a minute and try again.") from None

    # -- systemd
    def systemctl(self, *args, timeout):
        try:
            return subprocess.run([*self.cfg.systemctl, *args], stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace",
                                  timeout=timeout, env={"PATH": "/usr/bin:/bin", "LC_ALL": "C"})
        except (OSError, subprocess.TimeoutExpired) as e:
            raise Unknown(type(e).__name__) from None

    def alive(self, job_id):
        r = self.systemctl("show", "-p", "ActiveState", "--value", f"izz-immich-job@{job_id}.service", timeout=10)
        state = r.stdout.strip()
        if r.returncode == 0 and state in ("inactive", "failed"):
            return False
        if r.returncode == 0 and state in ("active", "activating", "reloading", "refreshing", "deactivating", "maintenance"):
            return True
        raise Unknown(f"{r.returncode} {state!r} {r.stderr.strip()[:200]!r}")

    def ask_tool(self, action, args):
        failed = Refuse("PLAN_FAILED", "Không lập được kế hoạch. Chưa có gì thay đổi. Thử lại hoặc dùng terminal: sudo izz-immich",
                        "Could not prepare the plan. Nothing was changed. Try again or use the terminal: sudo izz-immich")
        if not self.planning.acquire(timeout=10):
            raise Refuse("BUSY", "Đang lập kế hoạch khác. Thử lại sau ít giây.", "Another plan is being prepared. Try again in a few seconds.")
        plan_id = secrets.token_hex(8)
        folder = os.path.join(self.cfg.plan_dir, plan_id)
        try:
            os.mkdir(folder, 0o700)
            write_json(f"{folder}/request.json", {"action": action, "args": args}, 0o600)
            r = self.systemctl("start", f"izz-immich-plan@{plan_id}.service", timeout=self.cfg.plan_timeout_s)
            if r.returncode != 0:
                log(f"plan unit: {r.returncode} {r.stderr.strip()[:300]!r}")
            answer = read_json(f"{folder}/answer.json")
            p = parse(str(answer.get("out")).encode())
        except (OSError, ValueError, Unknown) as e:
            log(f"plan {action} failed: {type(e).__name__} {e}")
            raise failed from None
        finally:
            shutil.rmtree(folder, ignore_errors=True)
            self.planning.release()
        if isinstance(p, dict) and isinstance(p.get("error"), str) and CODE.fullmatch(p["error"]) and is_text(p.get("message")):
            raise Refuse(p["error"], p["message"]["vi"], p["message"]["en"])
        if answer.get("rc") != 0 or not isinstance(p, dict) or p.get("action") != action or p.get("risk") not in RISKS \
           or not is_text(p.get("title")) or not is_number(p.get("minutes")) \
           or not all(isinstance(p.get(k), list) and all(map(is_text, p[k])) for k in ("changes", "warnings")):
            log(f"plan {action}: unusable answer, exit {answer.get('rc')!r}")
            raise failed
        return {k: p[k] for k in ("action", "risk", "title", "changes", "warnings", "minutes")}

    # -- jobs
    def job_path(self, job_id, name="job.json"):
        return os.path.join(self.cfg.jobs_dir, job_id, name)

    def job_ids(self):
        with os.scandir(self.cfg.jobs_dir) as it:
            return [e.name for e in it if JOB_ID.fullmatch(e.name) and e.is_dir(follow_symlinks=False)]

    def read_job(self, job_id):
        try:
            return read_json(self.job_path(job_id))
        except (OSError, ValueError) as e:
            log(f"job {job_id} is unreadable: {e}")
            return None

    def write_job(self, job):
        write_json(self.job_path(job["id"]), job, 0o640, self.cfg.web_gid)

    def reconcile(self):
        """Close jobs whose unit is gone. Returns the id of the job that runs now."""
        with self.lock:
            running = None
            for job_id in self.job_ids():
                job = self.read_job(job_id)
                if not job or job.get("state") != "running":
                    continue
                try:
                    if self.alive(job_id):
                        running = job_id
                        continue
                except Unknown as e:
                    log(f"cannot tell whether job {job_id} runs: {e}")
                    raise Refuse("BUSY_UNKNOWN", "Không rõ việc trước đã xong chưa nên chưa chạy việc mới. Thử lại sau một phút.",
                                 "It is unclear whether the previous job has ended, so nothing new was started. Try again in a minute.") from None
                job = self.read_job(job_id)              # it may have ended between the two looks
                if job and job.get("state") == "running":
                    try:                                 # when it last said something
                        ended = os.stat(self.job_path(job_id, "events.jsonl")).st_mtime
                    except OSError:
                        ended = self.now()
                    try:
                        self.write_job({**job, "state": "interrupted", "ended_at": int(ended)})
                    except OSError as e:
                        raise self.not_recorded(job_id, e) from None
                    log(f"job {job_id} was interrupted")
            return running

    @staticmethod
    def not_recorded(job_id, e):
        log(f"job {job_id} could not be recorded: {type(e).__name__} {e}")
        return Refuse("NO_SPACE" if e.errno in (errno.ENOSPC, errno.EDQUOT) else "JOB_NOT_RECORDED",
                      "Không ghi được việc này xuống ổ hệ thống, có thể ổ đã đầy. Mở terminal, chạy: sudo izz-immich, rồi chọn Dọn dẹp.",
                      "This job could not be written to the system disk, which may be full. In a terminal run: sudo izz-immich, then choose Cleanup.")

    def refuse_if_busy(self):
        if self.reconcile():
            raise Refuse("BUSY", "Đang có việc khác chạy. Đợi việc đó xong.", "Another job is running. Wait for it to finish.")

    def start_job(self, plan):
        job_id = secrets.token_hex(8)
        folder = os.path.join(self.cfg.jobs_dir, job_id)
        try:
            os.mkdir(folder, 0o700)
            os.chown(folder, -1, self.cfg.web_gid)
            os.chmod(folder, 0o750)
            with open(self.job_path(job_id, "events.jsonl"), "xb") as f:
                os.fchown(f.fileno(), -1, self.cfg.web_gid)
                os.fchmod(f.fileno(), 0o640)
            job = {"id": job_id, "action": plan.action, "args": plan.args, "device": plan.device, "title": plan.title, "risk": plan.risk,
                   "state": "running", "started_at": int(self.now()), "ended_at": None}
            self.write_job(job)
            sync_dir(self.cfg.jobs_dir)
        except OSError as e:
            shutil.rmtree(folder, ignore_errors=True)
            raise self.not_recorded(job_id, e) from None
        why = ""
        try:
            r = self.systemctl("start", f"izz-immich-job@{job_id}.service", timeout=40)
            if r.returncode != 0:
                why = f"exit {r.returncode} {r.stderr.strip()[:300]!r}"
        except Unknown as e:
            why = str(e)
        # Not the exit code decides, but whether it runs or has already ended.
        try:
            alive = self.alive(job_id)
        except Unknown as e:
            log(f"job {job_id}: start {why or 'accepted'}, state unknown: {e}")
            if not why:
                return job_id                            # reconcile() settles it later
            alive = None
        now_job = self.read_job(job_id)
        if alive or (now_job and now_job.get("state") != "running"):
            return job_id
        log(f"job {job_id} did not start: {why or 'no live unit'}")
        text = {"vi": "Không khởi chạy được việc này.", "en": "This job could not be started."}
        if alive is False:                               # while unknown, it stays "running" so that nothing runs beside it
            with open(self.job_path(job_id, "events.jsonl"), "ab") as f:
                f.write(json.dumps({"t": int(self.now()), "type": "result", "state": "failed", "title": text,
                                    "detail": {"vi": "Chưa có gì thay đổi.", "en": "Nothing was changed."}}, ensure_ascii=False).encode() + b"\n")
            self.write_job({**job, "state": "failed", "ended_at": int(self.now())})
        raise Refuse("JOB_START_FAILED", text["vi"], text["en"])

    def prune(self):
        with self.lock:
            done = []
            for job_id in self.job_ids():
                job = self.read_job(job_id) or {}
                if job.get("state") != "running":
                    at = job.get("started_at")
                    done.append((at if is_number(at) else 0, job_id))
            done.sort(reverse=True)
            keep = self.cfg.keep_jobs - (len(self.job_ids()) - len(done))
            for _, job_id in done[max(0, keep):]:
                try:
                    shutil.rmtree(os.path.join(self.cfg.jobs_dir, job_id))
                except OSError as e:
                    log(f"could not delete old job {job_id}: {e}")

    # -- socket
    def bind(self):
        path = self.cfg.socket_path
        try:
            if not stat.S_ISSOCK(os.lstat(path).st_mode):
                sys.exit(f"helper: {path} is not a socket")
            with socket.socket(socket.AF_UNIX) as c:
                c.settimeout(2)
                try:
                    c.connect(path)
                    sys.exit("helper: another helper is already running")
                except ConnectionRefusedError:
                    os.unlink(path)                      # left behind by a helper that was killed
        except FileNotFoundError:
            pass
        s = socket.socket(socket.AF_UNIX)
        old = os.umask(0o177)                            # nobody can connect before the rights are set
        try:
            s.bind(path)
        finally:
            os.umask(old)
        os.chown(path, -1, self.cfg.web_gid)
        os.chmod(path, 0o660)
        s.listen(16)
        self.sock = s
        return s

    def serve(self, s):
        s.settimeout(1)
        next_look = time.monotonic() + 30
        while not self.stopping:
            if time.monotonic() >= next_look:
                next_look = time.monotonic() + 30
                threading.Thread(target=self.look_after_jobs, daemon=True).start()
            try:
                conn, _ = s.accept()
            except TimeoutError:
                continue
            except OSError as e:
                if self.stopping:
                    return
                log(f"accept: {e}")
                time.sleep(0.5)
                continue
            if not self.slots.acquire(timeout=5):
                log("too many connections")
                conn.close()
                continue
            threading.Thread(target=self.connection, args=(conn,), daemon=True).start()

    def look_after_jobs(self):
        try:
            self.reconcile()
        except Refuse:
            pass                                         # already logged
        except Exception as e:
            log(f"looking after jobs: {type(e).__name__} {e}")

    def stop(self):
        self.stopping = True
        if self.sock:
            self.sock.close()

    def connection(self, conn):
        try:
            with conn:
                try:
                    _, uid, _ = struct.unpack("3i", conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
                    if uid != self.cfg.web_uid:
                        log(f"refused uid {uid}")
                        raise Refuse("FORBIDDEN", "Chương trình này không được phép.", "This program is not allowed.")
                    out = self.handle(self.read(conn))
                except Refuse as r:
                    out = {"ok": False, "error": r.code, "message": r.message}
                except OSError as e:
                    log(f"request failed: {type(e).__name__} {e}")
                    out = self.internal()
                except Exception as e:
                    log(f"BUG: {type(e).__name__} {e} at line {e.__traceback__.tb_lineno}")
                    out = self.internal()
                conn.settimeout(self.cfg.read_timeout_s)
                conn.sendall(json.dumps(out, ensure_ascii=False).encode("utf-8", "replace") + b"\n")
                # Closing with unread bytes would throw the answer away on the other side.
                conn.shutdown(socket.SHUT_WR)
                end = time.monotonic() + 0.5
                with contextlib.suppress(TimeoutError):
                    while (left := end - time.monotonic()) > 0:
                        conn.settimeout(left)
                        if not conn.recv(65536):
                            break
        except OSError as e:
            log(f"answer not delivered: {type(e).__name__}")
        finally:
            self.slots.release()

    @staticmethod
    def internal():
        return {"ok": False, "error": "INTERNAL", "message": {
            "vi": "Trợ thủ gặp lỗi. Xem Nhật ký trước khi thử lại.", "en": "The helper had an error. Check the log before trying again."}}

    def read(self, conn):
        end, buf = time.monotonic() + self.cfg.read_timeout_s, b""      # for the whole request, not per byte
        while b"\n" not in buf:
            left = end - time.monotonic()
            try:
                conn.settimeout(max(left, 0.001))
                chunk = conn.recv(4096)
            except TimeoutError:
                chunk = None
            if chunk is None or left <= 0:
                raise Refuse("TIMEOUT", "Yêu cầu gửi quá chậm.", "The request was sent too slowly.")
            buf += chunk
            if not chunk or len(buf) > MAX_REQUEST:
                raise bad_request()
        line, rest = buf.split(b"\n", 1)
        try:
            if rest:
                raise ValueError("more than one request")
            return parse(line)
        except ValueError:
            raise bad_request() from None


def tell_systemd(text):
    path = os.environ.get("NOTIFY_SOCKET")
    if path:
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as s:
            s.connect("\0" + path[1:] if path[0] == "@" else path)
            s.sendall(text)


def set_pin(folder, text):
    """`izz-immich web` runs this for the person at the terminal; the PIN arrives on standard input,
    because arguments are visible to every user of the machine."""
    try:
        Pin(folder, time.time).set(text.rstrip("\n"))
    except Refuse as r:
        print(json.dumps({"error": r.code, "message": r.message}, ensure_ascii=False))
        return 1
    return 0


def main():
    if os.geteuid() != 0:
        sys.exit("helper: must run as root")
    if len(sys.argv) == 3 and sys.argv[1] == "set-pin":
        sys.exit(set_pin(sys.argv[2], sys.stdin.readline(64)))
    try:
        user = pwd.getpwnam("izz-web")
    except KeyError:
        sys.exit("helper: the user izz-web does not exist; run: sudo izz-immich web install")
    if user.pw_uid == 0:
        sys.exit("helper: izz-web must not be root")
    if not os.path.isdir(Config.state_dir):
        sys.exit(f"helper: {Config.state_dir} is missing; run: sudo izz-immich web install")
    os.umask(0o077)
    h = Helper(Config(web_uid=user.pw_uid, web_gid=user.pw_gid))
    s = h.bind()
    tell_systemd(b"READY=1")
    log("ready")
    h.serve(s)


if __name__ == "__main__":
    main()
