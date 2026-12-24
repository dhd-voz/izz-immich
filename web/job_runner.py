#!/usr/bin/env python3
"""Runs one izz-immich action. Started by systemd only, with an id made by helper.py.

    job_runner.py run <job id>      izz-immich-job@.service, ExecStart
    job_runner.py finish <job id>   the same unit, ExecStopPost: also after kill -9
    job_runner.py plan <plan id>    izz-immich-plan@.service

What to run is read from a file that only root can write. A job succeeds only
when the tool SAID that it verified the result and also exited with 0.
"""
import contextlib
import json
import os
import re
import secrets
import selectors
import signal
import subprocess
import sys
import time

TOOL = "/usr/local/bin/izz-immich"
JOBS_DIR = "/var/lib/izz-immich-jobs"
PLAN_DIR = "/run/izz-immich/plan"

EVENTS = {"steps", "step", "progress", "log", "measure", "no_return", "link", "result"}
RESULTS = ("succeeded", "needs_reboot", "verify_failed", "failed")      # from best to worst
MAX_LINE = 64 * 1024
MAX_LOG = 32 * 1024 * 1024      # after this only progress and log lines are dropped
MAX_PLAN = 256 * 1024
PLAN_SECONDS = 55               # the unit is stopped after 60
STOP_SECONDS = 90               # the unit is killed after 120
ENV = {"PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", "HOME": "/root", "USER": "root", "LOGNAME": "root",
       "LANG": "C.UTF-8", "TERM": "dumb", "DEBIAN_FRONTEND": "noninteractive",
       # apt inside a job must not restart services, and least of all this one
       "NEEDRESTART_SUSPEND": "1"}


def log(text):
    print(f"job: {text}", file=sys.stderr, flush=True)


def write_json(path, value, mode):
    tmp = f"{path}.{secrets.token_hex(4)}.tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        with open(fd, "w", encoding="utf-8") as f:
            json.dump(value, f, ensure_ascii=False)
            f.flush()
            os.fchown(f.fileno(), -1, os.stat(os.path.dirname(path)).st_gid)     # the web's group on a job, root's on a plan
            os.fchmod(f.fileno(), mode)
            os.fsync(f.fileno())
        os.replace(tmp, path)
    except BaseException:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(tmp)
        raise


def read_json(path):
    with open(path, encoding="utf-8") as f:
        value = json.load(f)
    if not isinstance(value, dict):
        raise ValueError(f"{path}: not an object")
    return value


def command(verb, request):
    """argv for the tool. helper.py has checked all of this; a second look costs nothing."""
    action, args = request["action"], request["args"]
    if not re.fullmatch(r"[a-z]+\.[a-z]+", action):
        raise ValueError("bad action")
    for k, v in args.items():
        if not re.fullmatch(r"[a-z_]{1,24}", k) or not re.fullmatch(r"[A-Za-z0-9._:,-]{1,200}", v):
            raise ValueError("bad argument")
    return [TOOL, "api", verb, action, *[f"{k}={v}" for k, v in args.items()]]


# ---- Plan ------------------------------------------------------------------------
def plan(plan_id):
    folder = os.path.join(PLAN_DIR, plan_id)
    argv = command("plan", read_json(f"{folder}/request.json"))
    p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, env=ENV, cwd="/", start_new_session=True)
    try:
        out, _ = p.communicate(timeout=PLAN_SECONDS)
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        log("the plan took too long")
        return 1
    if len(out) > MAX_PLAN:
        log("the plan is too large")
        return 1
    write_json(f"{folder}/answer.json", {"rc": p.returncode, "out": out.decode("utf-8", "replace")}, 0o600)
    return 0


# ---- Job ---------------------------------------------------------------------------
def T(vi, en):
    return {"vi": vi, "en": en}


class Events:
    """events.jsonl. A full disk must not stop an update half-way, so a failed
    write is reported and remembered, and the job goes on."""

    def __init__(self, path):
        self.fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_NOFOLLOW | os.O_CLOEXEC)
        self.size, self.torn, self.full, self.lost = os.fstat(self.fd).st_size, False, False, 0

    def add(self, event):
        kind = event["type"]
        if self.size > MAX_LOG and kind in ("progress", "log"):
            if self.full:
                return
            self.full = True
            event = {"t": event["t"], "type": "log", "line": "[izz-immich] nhật ký quá dài, bỏ bớt / log too long, shortened"}
        data = (json.dumps(event, ensure_ascii=False) + "\n").encode("utf-8", "replace")
        if self.torn:
            data = b"\n" + data
        try:
            n = os.write(self.fd, data)             # one call, so a reader never sees two halves mixed
            self.size += n
            self.torn = n != len(data)
            if self.torn:
                raise OSError("short write")
            if kind in ("step", "no_return", "result"):
                os.fsync(self.fd)                   # must survive a power cut
        except OSError as e:
            self.lost += 1
            if self.lost == 1:
                log(f"cannot write events: {e}")


class Job:
    def __init__(self, job_id):
        self.folder = os.path.join(JOBS_DIR, job_id)
        self.path = os.path.join(self.folder, "job.json")
        self.stopped, self.child, self.result, self.refusal = False, None, None, None

    def close(self, state):
        write_json(self.path, {**read_json(self.path), "state": state, "ended_at": int(time.time())}, 0o640)
        log(f"{os.path.basename(self.folder)}: {state}")

    def on_stop(self, *_):
        self.stopped = True
        if self.child and self.child.poll() is None:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(self.child.pid, signal.SIGTERM)

    def run(self):
        job = read_json(self.path)
        if job["state"] != "running":
            log("this job has already ended; it is not run again")
            return 1
        try:
            os.close(os.open(f"{self.folder}/started", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600))
        except FileExistsError:
            log("this job was started before; it is not run again")
            self.close("interrupted")
            return 1
        self.events = Events(f"{self.folder}/events.jsonl")
        signal.signal(signal.SIGTERM, self.on_stop)
        signal.signal(signal.SIGINT, self.on_stop)
        try:
            self.child = subprocess.Popen(command("run", job), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, env=ENV, cwd="/", start_new_session=True)
        except (OSError, ValueError) as e:
            log(f"cannot start the tool: {e}")
            self.refusal = T("Không chạy được công cụ izz-immich.", "The izz-immich tool could not be started.")
            return self.end(None)
        if self.stopped:                            # the signal came before there was a child
            self.on_stop()
        return self.end(self.follow())

    def follow(self):
        """Read events until the tool ends. Returns its exit code."""
        pipe, buf, skipping, kill_at, quiet_at = self.child.stdout, b"", False, None, None
        os.set_blocking(pipe.fileno(), False)
        with selectors.DefaultSelector() as sel:
            sel.register(pipe, selectors.EVENT_READ)
            while True:
                now = time.monotonic()
                if self.stopped and kill_at is None:
                    kill_at = now + STOP_SECONDS
                if kill_at and now > kill_at and self.child.poll() is None:
                    log("the tool did not stop; killed")
                    os.killpg(self.child.pid, signal.SIGKILL)
                    kill_at = now + STOP_SECONDS
                chunk = None
                if sel.select(0.5):
                    with contextlib.suppress(BlockingIOError):
                        chunk = os.read(pipe.fileno(), 65536)
                if chunk == b"":
                    break
                if chunk:
                    quiet_at = None
                    *lines, buf = (buf + chunk).split(b"\n")
                    for line in lines:
                        if not skipping:
                            self.line(line)
                        skipping = False
                    if len(buf) > MAX_LINE:
                        if not skipping:
                            self.line(buf)
                        buf, skipping = b"", True
                elif self.child.poll() is not None:
                    # Something it left running still holds the pipe; the tool itself is done.
                    quiet_at = quiet_at or now + 1.5
                    if now > quiet_at:
                        break
        if buf and not skipping:
            self.line(buf)
        while True:                                 # stdout can be closed before the end
            try:
                return self.child.wait(timeout=1)
            except subprocess.TimeoutExpired:
                if self.stopped and kill_at is None:
                    kill_at = time.monotonic() + STOP_SECONDS
                if kill_at and time.monotonic() > kill_at:
                    os.killpg(self.child.pid, signal.SIGKILL)

    def line(self, raw):
        if not raw.strip():
            return
        text = raw[:MAX_LINE].decode("utf-8", "replace")
        try:
            e = json.loads(text)
        except (ValueError, RecursionError):
            e = None
        now = int(time.time())
        if isinstance(e, dict) and isinstance(e.get("type"), str) and e["type"] in EVENTS:
            if e["type"] == "result":
                # Held back until the exit code is known. A bad result is never overwritten by a better one.
                if e.get("state") not in RESULTS:
                    e["state"] = "failed"
                if self.result is None or RESULTS.index(e["state"]) >= RESULTS.index(self.result["state"]):
                    self.result = e
                return
            self.events.add({"t": now, **e})
            return
        if isinstance(e, dict) and "error" in e and isinstance(e.get("message"), dict):
            self.refusal = T(str(e["message"].get("vi", "")), str(e["message"].get("en", "")))
        self.events.add({"t": now, "type": "log", "line": text[:4000]})

    def end(self, rc):
        r = self.result
        if self.stopped and not (r and rc == 0):
            self.close("interrupted")               # no result event: nobody measured one
            return 1
        if r is None:
            r = {"type": "result", "state": "failed", "title": T("Dừng giữa chừng", "Stopped half-way"),
                 "detail": self.refusal or T(f"Công cụ kết thúc mà không báo kết quả đã kiểm. Mã thoát: {rc}.",
                                             f"The tool ended without a verified result. Exit code: {rc}.")}
        elif r["state"] == "succeeded" and rc != 0:
            r = {**r, "state": "verify_failed", "title": T("Chưa xác nhận được kết quả", "The result could not be confirmed"),
                 "detail": T(f"Công cụ báo xong nhưng thoát với mã lỗi {rc}. Hãy kiểm tra lại tình trạng.",
                             f"The tool reported success but exited with error {rc}. Check the status again.")}
        self.events.add({"t": int(time.time()), **r})
        self.close(r["state"])                      # after the result: whoever sees the state can read it
        return 0 if r["state"] in ("succeeded", "needs_reboot") else 1


def finish(job_id):
    job = Job(job_id)
    if read_json(job.path)["state"] == "running":
        job.close("interrupted")
    return 0


def main(argv):
    verbs = {"run": lambda i: Job(i).run(), "finish": finish, "plan": plan}
    if len(argv) != 2 or argv[0] not in verbs or not re.fullmatch(r"[0-9a-f]{16}", argv[1]):
        print("usage: job_runner.py run|finish|plan <id>", file=sys.stderr)
        return 2
    try:
        return verbs[argv[0]](argv[1])
    except (OSError, ValueError, KeyError) as e:
        log(f"{argv[0]} {argv[1]}: {type(e).__name__} {e}")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
