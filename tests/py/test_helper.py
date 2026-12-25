"""Root helper, job runner and systemd units (docs/CONTRACT.md, sections 1, 3, 4).

    cd tests/py && python3 -m unittest test_helper

systemd is replaced by a small stand-in that starts the real job_runner.py; the
izz-immich tool is replaced by a script whose behaviour each test chooses.
"""
import errno
import importlib.util
import json
import os
import pathlib
import re
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import textwrap
import threading
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
WEB = ROOT / "web"
UNITS = WEB / "units"


def load(name):
    spec = importlib.util.spec_from_file_location(name, WEB / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


sys.dont_write_bytecode = True
helper = load("helper")
job_runner = load("job_runner")

DISK_FREE = "1b0c7f3e-5a55-4c0e-9d55-0d3c1f0a1111"
DISK_DATA = "2b0c7f3e-5a55-4c0e-9d55-0d3c1f0a2222"
DISK_GONE = "9b0c7f3e-5a55-4c0e-9d55-0d3c1f0a9999"
GOOD_PIN = "427193"

TOOL = r'''
import json, os, signal, subprocess, sys, time
base = os.path.dirname(os.path.abspath(__file__))
mode = json.load(open(base + "/mode.json"))
with open(base + "/calls", "a") as f: f.write(json.dumps(sys.argv[1:]) + "\n")
T = lambda s: {"vi": s, "en": s}
def emit(**k): print(json.dumps({"t": int(time.time()), **k}), flush=True)
verb, action = sys.argv[2], sys.argv[3]
if verb == "plan":
    m = mode.get("plan", "ok")
    if m == "refuse": print(json.dumps({"error": "NO_SPACE", "message": T("het cho")})); sys.exit(1)
    if m == "garbage": print("hello"); sys.exit(0)
    if m == "crash": sys.exit(3)
    if m == "other": action = "backup.run"
    print(json.dumps({"action": action, "risk": mode.get("risk", "low"), "title": T("viec " + action),
                      "changes": [T("a")], "warnings": [], "minutes": 5, "surprise": "<script>"}))
    sys.exit(0)
m = mode.get("run", "ok")
emit(type="steps", steps=[{"id": "a", "title": T("a"), "check": T("a")}])
emit(type="step", id="a", state="run")
if m == "slow":
    open(base + "/child.pid", "w").write(str(os.getpid()))
    time.sleep(60)
if m == "gate":
    for _ in range(1200):
        if os.path.exists(base + "/go"): break
        time.sleep(0.05)
if m == "noresult": sys.exit(0)
if m == "junk": print("not json <b>", flush=True); print(json.dumps({"type": "evil"}), flush=True)
if m == "huge": print("x" * 300000, flush=True)
if m == "background": subprocess.Popen(["sleep", "100"])     # keeps our stdout open
if m == "refuse_run": print(json.dumps({"error": "BAD_ARGUMENT", "message": T("tham so sai")})); sys.exit(2)
state = {"lie": "succeeded", "failed": "failed", "failed0": "failed", "reboot": "needs_reboot", "unverified": "verify_failed"}.get(m, "succeeded")
emit(type="step", id="a", state="ok")
emit(type="result", state=state, title=T("xong"), detail=T("chi tiet"))
sys.exit({"lie": 1, "failed": 1, "reboot": 1, "unverified": 1}.get(m, 0))
'''

SYSTEMCTL = r'''
import os, re, subprocess, sys, time
base = os.path.dirname(os.path.abspath(__file__)); a = sys.argv[1:]
with open(base + "/systemctl.log", "a") as f: f.write(repr(a) + "\n")
if os.path.exists(base + "/systemctl.broken"): sys.stderr.write("Failed to connect to bus\n"); sys.exit(1)
unit = a[-1]
m = re.fullmatch(r"izz-immich-(job|plan)@([0-9a-f]+)\.service", unit)
assert m, unit
kind, jid = m.groups(); pidf = f"{base}/pid.{jid}"
runner = [sys.executable, "-I", base + "/runner_main.py"]
if a[0] == "start" and kind == "plan": sys.exit(subprocess.call(runner + ["plan", jid]))
if a[0] == "start":
    if os.path.exists(base + "/start.fails"): sys.exit(1)
    p = subprocess.Popen(runner + ["run", jid], start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    open(pidf, "w").write(str(p.pid)); sys.exit(0)
if a[0] == "show":
    try: pid = int(open(pidf).read()); state = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()[0]
    except OSError: state = "gone"
    print("inactive" if state in ("gone", "Z", "X") else "active"); sys.exit(0)
sys.exit(9)
'''


class Box:
    """A throw-away machine: folders, tool, systemctl, status.json."""

    def __init__(self, uid=None):
        self.dir = pathlib.Path(tempfile.mkdtemp(prefix="izz-t14-"))
        for d in ("run", "jobs", "state"):
            (self.dir / d).mkdir(mode=0o755 if d == "run" else 0o700)
        (self.dir / "tool.py").write_text(TOOL)
        (self.dir / "sc.py").write_text(SYSTEMCTL)
        (self.dir / "tool").write_text(f"#!/bin/sh\nexec {sys.executable} -I {self.dir}/tool.py \"$@\"\n")
        (self.dir / "tool").chmod(0o755)
        (self.dir / "runner_main.py").write_text(textwrap.dedent(f"""
            import importlib.util, sys
            s = importlib.util.spec_from_file_location("job_runner", {str(WEB / 'job_runner.py')!r})
            m = importlib.util.module_from_spec(s); sys.dont_write_bytecode = True; s.loader.exec_module(m)
            m.TOOL = {str(self.dir / 'tool')!r}; m.JOBS_DIR = {str(self.dir / 'jobs')!r}; m.PLAN_DIR = {str(self.dir / 'run/plan')!r}
            sys.exit(m.main(sys.argv[1:]))
            """))
        self.config = dict(
            socket_path=str(self.dir / "run/helper.sock"), status_path=str(self.dir / "run/status.json"),
            plan_dir=str(self.dir / "run/plan"), jobs_dir=str(self.dir / "jobs"), state_dir=str(self.dir / "state"),
            systemctl=(sys.executable, "-I", str(self.dir / "sc.py")),
            web_uid=os.getuid() if uid is None else uid, web_gid=os.getgid(), read_timeout_s=0.6)
        self.mode()
        self.status()

    def make(self, **over):
        return helper.Helper(helper.Config(**{**self.config, **over}))

    def mode(self, **m):
        (self.dir / "mode.json").write_text(json.dumps(m))

    def status(self, **over):
        s = {"schema": 1, "measured_at": int(time.time()),
             "disks": [{"uuid": DISK_FREE, "use": "free", "ok_for": ["data", "backup"]},
                       {"uuid": DISK_DATA, "use": "data", "ok_for": []}],
             "updates": [{"id": "immich", "available": "v3.4.4"}, {"id": "tool", "available": "4.0.1"}]}
        s.update(over)
        p = self.dir / "run/status.json"
        p.write_text(json.dumps(s))
        p.chmod(0o640)

    def job(self, jid):
        return json.loads((self.dir / "jobs" / jid / "job.json").read_text())

    def events(self, jid):
        return [json.loads(x) for x in (self.dir / "jobs" / jid / "events.jsonl").read_text().splitlines()]

    def calls(self):
        p = self.dir / "calls"
        return [json.loads(x) for x in p.read_text().splitlines()] if p.exists() else []

    def wait(self, jid, seconds=60):
        end = time.time() + seconds
        while time.time() < end:
            j = self.job(jid)
            if j["state"] != "running":
                return j
            time.sleep(0.05)
        raise AssertionError(f"job still running: {self.events(jid)}")

    def wait_child(self):
        end, p = time.time() + 30, self.dir / "child.pid"
        while time.time() < end:
            if p.exists() and p.read_text():
                return int(p.read_text())
            time.sleep(0.05)
        raise AssertionError("the tool did not start")

    def runner_pid(self, jid):
        return int((self.dir / f"pid.{jid}").read_text())

    def close(self):
        for p in list(self.dir.glob("pid.*")) + list(self.dir.glob("child.pid")):
            try:
                os.killpg(int(p.read_text()), signal.SIGKILL)
            except (OSError, ValueError):
                pass
        shutil.rmtree(self.dir, ignore_errors=True)


class Case(unittest.TestCase):
    def setUp(self):
        self.box = Box()
        self.addCleanup(self.box.close)
        self.h = self.box.make()

    def plan(self, action="immich.start", args=None, device="dev1", h=None):
        return (h or self.h).handle({"op": "plan", "action": action, "args": args or {}, "device": device})

    def run_plan(self, plan_id, **more):
        return self.h.handle({"op": "run", "plan_id": plan_id, **more})

    def set_pin(self, pin=GOOD_PIN):
        """What `sudo izz-immich web pin-reset` runs. Another program than the helper that is running."""
        r = subprocess.run([sys.executable, "-I", str(WEB / "helper.py"), "set-pin", self.box.config["state_dir"]],
                           input=pin + "\n", capture_output=True, text=True)
        self.assertEqual(r.stderr, "")
        self.assertEqual(r.returncode, 1 if r.stdout else 0)
        return {"ok": False, **json.loads(r.stdout)} if r.stdout else {"ok": True}

    def refused(self, answer, code):
        self.assertIs(answer["ok"], False, answer)
        self.assertEqual(answer["error"], code, answer)
        self.assertEqual(set(answer), {"ok", "error", "message"})
        self.assertTrue(answer["message"]["vi"] and answer["message"]["en"])
        self.assertNotIn("—", answer["message"]["vi"])

    def start(self, action="immich.start", args=None, **more):
        p = self.plan(action, args)
        self.assertTrue(p["ok"], p)
        r = self.run_plan(p["plan_id"], **more)
        self.assertTrue(r["ok"], r)
        return r["job_id"]


# ---- What may be asked ------------------------------------------------------
class Requests(Case):
    def test_plan_answer_has_only_contract_fields(self):
        r = self.plan()
        self.assertEqual(set(r), {"ok", "plan_id", "expires_at", "plan"})
        self.assertEqual(set(r["plan"]), {"action", "risk", "title", "changes", "warnings", "minutes"})
        self.assertAlmostEqual(r["expires_at"], time.time() + 300, delta=5)
        self.assertRegex(r["plan_id"], r"^[0-9a-f]{32}$")
        self.assertEqual(self.box.calls(), [["api", "plan", "immich.start"]])

    def test_not_a_request(self):
        for bad in (None, [], "x", 7, {}, {"op": ["plan"]}, {"op": "exec"}, {"op": "start"}):
            self.assertIs(self.h.handle(bad)["ok"], False, bad)

    def test_unknown_keys_are_refused(self):
        self.refused(self.h.handle({"op": "plan", "action": "immich.start", "args": {}, "device": "d", "cmd": "id"}), "BAD_REQUEST")
        self.refused(self.h.handle({"op": "pin.status", "x": 1}), "BAD_REQUEST")
        self.refused(self.h.handle({"op": "run", "plan_id": "0" * 32, "args": {}}), "BAD_REQUEST")

    def test_unknown_actions(self):
        for a in ("immich.restore", "disk.format", "sh -c id", "immich.start;id", "immich.start\n", "", None, ["immich.start"], "../x"):
            self.refused(self.plan(a), "UNKNOWN_ACTION")
        self.assertEqual(self.box.calls(), [])

    def test_no_action_exists_that_can_lose_data(self):
        self.assertEqual(set(helper.ACTIONS), {
            "docker.start", "immich.start", "immich.repair", "disk.clean", "data.mount", "backup.run", "backup.mount",
            "backup.timer", "backup.setup", "backup.verify", "backup.restoretest", "immich.update", "immich.setup",
            "tailscale.up", "tailscale.serve", "tool.update", "system.update"})
        high = {a for a, (risk, _) in helper.ACTIONS.items() if risk == "high"}
        self.assertEqual(high, {"backup.setup", "immich.update", "immich.setup", "tool.update", "system.update"})

    def test_extra_missing_and_wrongly_typed_arguments(self):
        for action, args in (("immich.start", {"cmd": "id"}), ("immich.update", {}), ("immich.update", {"version": ["v3.4.4"]}),
                             ("immich.update", {"version": 3}), ("immich.update", {"version": "v3.4.4", "force": "1"}),
                             ("immich.update", {"version": None}), ("backup.setup", {}), ("disk.clean", {"items": ["apt"]})):
            self.refused(self.plan(action, args), "BAD_ARGUMENT")
        self.refused(self.h.handle({"op": "plan", "action": "immich.start", "args": "x", "device": "d"}), "BAD_ARGUMENT")
        self.assertEqual(self.box.calls(), [])

    def test_injection_in_arguments(self):
        for v in ("v3.4.4;id", "v3.4.4\n", "\nv3.4.4", "v3.4.4 --force", "$(id)", "`id`", "v3.4.4\x00", "--help", "v3.4.4\u0661", "v٣.4.4", "v3.4", "V3.4.4"):
            self.refused(self.plan("immich.update", {"version": v}), "BAD_ARGUMENT")
        for v in ("/dev/sda", "../../etc", DISK_FREE + "\n", DISK_FREE + ";id", "*", "", "system", "%i"):
            self.refused(self.plan("backup.setup", {"disk": v}), "BAD_ARGUMENT")
        for v in ("", "images,", "photos", "images,images", "apt;id", "apt\n", "images,journal,apt,database"):
            self.refused(self.plan("disk.clean", {"items": v}), "BAD_ARGUMENT")
        self.assertEqual(self.box.calls(), [])

    def test_disk_must_be_listed_and_usable_now(self):
        self.assertTrue(self.plan("backup.setup", {"disk": DISK_FREE})["ok"])
        self.refused(self.plan("backup.setup", {"disk": DISK_GONE}), "DISK_NOT_LISTED")
        self.refused(self.plan("backup.setup", {"disk": DISK_DATA}), "DISK_NOT_LISTED")
        self.box.status(disks=None)
        self.refused(self.plan("backup.setup", {"disk": DISK_FREE}), "DISK_NOT_LISTED")

    def test_setup_arguments(self):
        ok = {"disk": "system", "backup": "later", "remote": "none"}
        self.assertTrue(self.plan("immich.setup", ok)["ok"])
        self.assertTrue(self.plan("immich.setup", {**ok, "disk": DISK_FREE, "remote": "tailscale"})["ok"])
        self.refused(self.plan("immich.setup", {**ok, "disk": DISK_FREE, "backup": DISK_FREE}), "BAD_ARGUMENT")
        self.refused(self.plan("immich.setup", {**ok, "remote": "lan"}), "BAD_ARGUMENT")
        self.refused(self.plan("immich.setup", {**ok, "disk": "later"}), "BAD_ARGUMENT")

    def test_version_must_be_offered_by_the_last_measurement(self):
        self.assertTrue(self.plan("immich.update", {"version": "v3.4.4"})["ok"])
        self.refused(self.plan("immich.update", {"version": "v3.4.5"}), "VERSION_NOT_OFFERED")
        self.refused(self.plan("immich.update", {"version": "v4.0.1"}), "VERSION_NOT_OFFERED")   # that is the tool's
        self.assertTrue(self.plan("tool.update", {"version": "4.0.1"})["ok"])
        self.refused(self.plan("tool.update", {"version": "v4.0.1"}), "BAD_ARGUMENT")

    def test_the_next_major_is_accepted_when_it_is_offered(self):
        self.box.status(updates=[{"id": "immich", "current": "v3.4.3", "available": "v4.0.1", "action": "immich.update"}])
        self.assertTrue(self.plan("immich.update", {"version": "v4.0.1"})["ok"])
        self.refused(self.plan("immich.update", {"version": "v4.0.2"}), "VERSION_NOT_OFFERED")

    def test_system_update_only_for_a_part_with_an_update(self):
        self.box.status(updates=[{"id": "ubuntu", "available": "4 bản vá"}, {"id": "docker", "available": None}, {"id": "tool", "available": "4.1.0"}])
        r = self.plan("system.update", {"what": "ubuntu"})
        self.assertTrue(r["ok"])
        self.assertEqual(r["plan"]["risk"], "high")
        for v in ("docker", "tailscale"):               # current, and not in the status at all
            self.refused(self.plan("system.update", {"what": v}), "NOTHING_TO_UPDATE")
        for v in ("tool", "immich", "kernel", "", "Ubuntu", "ubuntu\n", "ubuntu,docker", "ubuntu;id", "--help"):
            self.refused(self.plan("system.update", {"what": v}), "BAD_ARGUMENT")
        for args in ({}, {"what": ["ubuntu"]}, {"what": "ubuntu", "force": "1"}):
            self.refused(self.plan("system.update", args), "BAD_ARGUMENT")
        self.box.status(updates=None)
        self.refused(self.plan("system.update", {"what": "ubuntu"}), "NOTHING_TO_UPDATE")

    def test_old_missing_or_foreign_status_is_not_trusted(self):
        a = ("immich.update", {"version": "v3.4.4"})
        self.box.status(measured_at=int(time.time()) - 900)
        self.refused(self.plan(*a), "STATUS_STALE")
        self.box.status(measured_at=int(time.time()) + 900)
        self.refused(self.plan(*a), "STATUS_STALE")
        self.box.status(measured_at=None)
        self.refused(self.plan(*a), "STATUS_STALE")
        self.box.status()
        os.chmod(self.box.config["status_path"], 0o666)          # somebody else could have written it
        self.refused(self.plan(*a), "STATUS_STALE")
        os.unlink(self.box.config["status_path"])
        self.refused(self.plan(*a), "STATUS_STALE")
        self.assertTrue(self.plan("immich.start")["ok"])          # needs no measurement

    def test_device(self):
        for d in ("", None, 5, "a\nb", "x" * 65, "\ud800"):
            self.refused(self.plan(device=d), "BAD_REQUEST")

    def test_tool_refusal_is_passed_on(self):
        self.box.mode(plan="refuse")
        r = self.plan()
        self.refused(r, "NO_SPACE")
        self.assertEqual(r["message"]["vi"], "het cho")

    def test_useless_plan_is_a_failure(self):
        for m in ("garbage", "crash", "other"):
            self.box.mode(plan=m)
            self.refused(self.plan(), "PLAN_FAILED")
        (self.box.dir / "systemctl.broken").touch()
        self.refused(self.plan(), "PLAN_FAILED")
        self.assertEqual(os.listdir(self.box.config["plan_dir"]), [])


# ---- Plans ------------------------------------------------------------------
class Plans(Case):
    def test_single_use(self):
        p = self.plan()["plan_id"]
        jid = self.run_plan(p)["job_id"]
        self.box.wait(jid)
        self.refused(self.run_plan(p), "PLAN_EXPIRED")

    def test_expires(self):
        self.h = self.box.make(plan_ttl_s=0.2)
        p = self.plan()["plan_id"]
        time.sleep(0.3)
        self.refused(self.run_plan(p), "PLAN_EXPIRED")
        self.assertEqual(os.listdir(self.box.config["jobs_dir"]), [])

    def test_unknown_ids(self):
        self.plan()
        for p in ("0" * 32, "", None, 5, ["x"], "../x"):
            self.assertIs(self.run_plan(p)["ok"], False)

    def test_runs_exactly_what_was_shown(self):
        args = {"disk": DISK_FREE}
        self.set_pin()
        p = self.plan("backup.setup", args)
        self.assertEqual(p["plan"]["risk"], "high")               # it decides where every photo is copied to
        args["disk"] = DISK_DATA                                  # the caller changes its copy
        jid = self.run_plan(p["plan_id"], pin=GOOD_PIN)["job_id"]
        self.assertEqual(self.box.wait(jid)["args"], {"disk": DISK_FREE})
        self.assertEqual(self.box.calls()[-1], ["api", "run", "backup.setup", f"disk={DISK_FREE}"])

    def test_bound_to_the_device(self):
        p = self.plan(device="phone")["plan_id"]
        self.refused(self.run_plan(p, device="laptop"), "PLAN_MISMATCH")
        self.assertTrue(self.run_plan(p, device="phone")["ok"])

    def test_disk_pulled_out_between_plan_and_run(self):
        p = self.plan("backup.setup", {"disk": DISK_FREE})["plan_id"]
        self.box.status(disks=[])
        self.refused(self.run_plan(p), "DISK_NOT_LISTED")

    def test_two_clicks_start_one_job(self):
        p = self.plan()["plan_id"]
        out = []
        t = [threading.Thread(target=lambda: out.append(self.run_plan(p))) for _ in range(6)]
        [x.start() for x in t]; [x.join() for x in t]
        self.assertEqual(sum(x["ok"] for x in out), 1, out)
        self.assertEqual(len(os.listdir(self.box.config["jobs_dir"])), 1)

    def test_memory_is_bounded(self):
        self.h = self.box.make(max_plans=3)
        ids = [self.plan()["plan_id"] for _ in range(5)]
        self.refused(self.run_plan(ids[0]), "PLAN_EXPIRED")
        self.assertTrue(self.run_plan(ids[4])["ok"])


# ---- PIN --------------------------------------------------------------------
class Pin(Case):
    UPDATE = ("immich.update", {"version": "v3.4.4"})

    def clock(self, h, delta):
        h.now = lambda: time.time() + delta

    def test_the_web_process_cannot_set_a_pin(self):
        self.refused(self.h.handle({"op": "pin.set", "pin": GOOD_PIN}), "BAD_REQUEST")
        self.assertEqual(self.h.handle({"op": "pin.status"}), {"ok": True, "set": False, "locked_until": 0})
        self.refused(self.h.handle({"op": "pin.check", "pin": GOOD_PIN}), "PIN_NOT_SET")

    def test_set_and_replace_at_the_terminal(self):
        self.assertEqual(self.set_pin(), {"ok": True})
        self.assertEqual(self.h.handle({"op": "pin.status"}), {"ok": True, "set": True, "locked_until": 0})
        for _ in range(5):
            r = self.h.handle({"op": "pin.check", "pin": "111222"})
        self.refused(r, "PIN_LOCKED")
        old = (self.box.dir / "state/pin").read_bytes()
        self.refused(self.set_pin("123456"), "PIN_WEAK")
        self.assertEqual((self.box.dir / "state/pin").read_bytes(), old)     # a refused one leaves the old one in force
        self.assertEqual(self.set_pin("918273"), {"ok": True})               # and a new one ends the lock
        self.refused(self.h.handle({"op": "pin.check", "pin": GOOD_PIN}), "PIN_WRONG")
        self.assertEqual(self.h.handle({"op": "pin.check", "pin": "918273"}), {"ok": True})

    def test_pin_check_counts_like_a_run(self):
        self.set_pin()
        self.refused(self.h.handle({"op": "pin.check"}), "PIN_REQUIRED")
        for _ in range(4):
            self.refused(self.h.handle({"op": "pin.check", "pin": "111222"}), "PIN_WRONG")
        self.refused(self.run_plan(self.plan(*self.UPDATE)["plan_id"], pin="111222"), "PIN_LOCKED")
        self.refused(self.h.handle({"op": "pin.check", "pin": GOOD_PIN}), "PIN_LOCKED")

    def test_weak_and_malformed(self):
        for p in ("000000", "777777", "123456", "654321", "345678", "987654", "789012"):
            self.refused(self.set_pin(p), "PIN_WEAK")
        for p in ("12345", "1234567", "12345a", " 42719", "٤٢٧١٩٣", ""):
            self.refused(self.set_pin(p), "PIN_FORMAT")
        self.assertIs(self.h.handle({"op": "pin.status"})["set"], False)

    def test_stored_as_scrypt_and_private(self):
        self.set_pin()
        f = self.box.dir / "state/pin"
        self.assertNotIn(GOOD_PIN, f.read_text())
        self.assertEqual(stat.S_IMODE(f.stat().st_mode), 0o600)
        d = json.loads(f.read_text())
        self.assertEqual(d["kdf"], "scrypt")
        self.assertGreaterEqual(d["n"] * d["r"], 2 ** 17)

    def test_high_risk_needs_the_pin(self):
        p = self.plan(*self.UPDATE)
        self.assertEqual(p["plan"]["risk"], "high")               # the tool said "low"; the helper's table wins
        self.refused(self.run_plan(p["plan_id"]), "PIN_NOT_SET")
        self.refused(self.run_plan(p["plan_id"], pin=GOOD_PIN), "PIN_NOT_SET")
        self.set_pin()
        for empty in ({}, {"pin": None}, {"pin": ""}):
            self.refused(self.run_plan(p["plan_id"], **empty), "PIN_REQUIRED")
        self.refused(self.run_plan(p["plan_id"], pin="111222"), "PIN_WRONG")
        self.assertEqual(os.listdir(self.box.config["jobs_dir"]), [])
        self.assertTrue(self.run_plan(p["plan_id"], pin=GOOD_PIN)["ok"])     # a typo does not cost the plan

    def test_risk_reported_higher_by_the_tool_is_respected(self):
        self.box.mode(risk="high")
        p = self.plan("immich.start")
        self.assertEqual(p["plan"]["risk"], "high")
        self.refused(self.run_plan(p["plan_id"]), "PIN_NOT_SET")

    def test_low_risk_needs_no_pin(self):
        self.assertTrue(self.run_plan(self.plan()["plan_id"], pin=None)["ok"])

    def test_lock_after_five_doubling_and_kept_over_a_restart(self):
        self.set_pin()
        p = self.plan(*self.UPDATE)["plan_id"]
        for _ in range(4):
            self.refused(self.run_plan(p, pin="111222"), "PIN_WRONG")
        self.refused(self.run_plan(p, pin="111222"), "PIN_LOCKED")
        self.refused(self.run_plan(p, pin=GOOD_PIN), "PIN_LOCKED")           # even the right one
        until = self.h.handle({"op": "pin.status"})["locked_until"]
        self.assertAlmostEqual(until - time.time(), 900, delta=5)

        self.h = self.box.make()                                             # kill + restart
        self.assertEqual(self.h.handle({"op": "pin.status"})["locked_until"], until)
        p = self.plan(*self.UPDATE)["plan_id"]
        self.refused(self.run_plan(p, pin=GOOD_PIN), "PIN_LOCKED")

        self.clock(self.h, 901)
        self.box.status(measured_at=int(time.time()) + 901)
        for _ in range(5):
            r = self.run_plan(p, pin="111222")
        self.refused(r, "PIN_LOCKED")
        self.assertAlmostEqual(self.h.handle({"op": "pin.status"})["locked_until"] - time.time() - 901, 1800, delta=5)

        self.clock(self.h, 901 + 1801)
        self.box.status(measured_at=int(time.time()) + 2702)
        self.assertTrue(self.run_plan(p, pin=GOOD_PIN)["ok"])                # right PIN clears the count
        self.assertFalse((self.box.dir / "state/pin-tries").exists())

    def test_a_try_is_counted_before_it_is_checked(self):
        # Killing the helper during the comparison must not give a free guess.
        self.set_pin()
        p = self.plan(*self.UPDATE)["plan_id"]
        real, helper.hashlib.scrypt = helper.hashlib.scrypt, lambda *a, **k: (_ for _ in ()).throw(KeyboardInterrupt)
        try:
            with self.assertRaises(KeyboardInterrupt):
                self.run_plan(p, pin="111222")
        finally:
            helper.hashlib.scrypt = real
        self.assertEqual(json.loads((self.box.dir / "state/pin-tries").read_text())["fails"], 1)

    def test_parallel_guesses_do_not_get_extra_tries(self):
        self.set_pin()
        p = self.plan(*self.UPDATE)["plan_id"]
        out = []
        t = [threading.Thread(target=lambda i=i: out.append(self.run_plan(p, pin=f"11122{i}")["error"])) for i in range(9)]
        [x.start() for x in t]; [x.join() for x in t]
        self.assertEqual(sorted(out), ["PIN_LOCKED"] * 5 + ["PIN_WRONG"] * 4)

    def test_damaged_files_never_open_the_door(self):
        self.set_pin()
        p = self.plan(*self.UPDATE)["plan_id"]
        (self.box.dir / "state/pin-tries").write_text("{")
        self.refused(self.run_plan(p, pin=GOOD_PIN), "PIN_LOCKED")
        (self.box.dir / "state/pin-tries").unlink()
        (self.box.dir / "state/pin").write_text("")
        self.refused(self.run_plan(p, pin=GOOD_PIN), "PIN_UNREADABLE")
        self.assertIs(self.h.handle({"op": "pin.status"})["set"], True)
        self.assertEqual(self.set_pin("918273"), {"ok": True})
        self.assertTrue(self.run_plan(p, pin="918273")["ok"])


# ---- Jobs -------------------------------------------------------------------
class Jobs(Case):
    def test_success(self):
        jid = self.start("immich.start")
        j = self.box.wait(jid)
        self.assertEqual(set(j), {"id", "action", "args", "device", "title", "risk", "state", "started_at", "ended_at"})
        self.assertEqual((j["id"], j["state"], j["device"], j["title"]["vi"]), (jid, "succeeded", "dev1", "viec immich.start"))
        self.assertGreaterEqual(j["ended_at"], j["started_at"])
        ev = self.box.events(jid)
        self.assertEqual((ev[0]["type"], ev[-1]["type"]), ("steps", "result"))
        d = self.box.dir / "jobs" / jid
        self.assertEqual(stat.S_IMODE(d.stat().st_mode), 0o750)
        for f in ("job.json", "events.jsonl"):
            self.assertEqual(stat.S_IMODE((d / f).stat().st_mode), 0o640, f)

    def test_only_a_verified_result_is_success(self):
        for mode, state in (("lie", "verify_failed"), ("noresult", "failed"), ("failed", "failed"), ("failed0", "failed"),
                            ("reboot", "needs_reboot"), ("unverified", "verify_failed"), ("refuse_run", "failed")):
            with self.subTest(mode):
                self.box.mode(run=mode)
                jid = self.start()
                self.assertEqual(self.box.wait(jid)["state"], state)
                ev = self.box.events(jid)
                self.assertEqual((ev[-1]["type"], ev[-1]["state"]), ("result", state))
                self.assertEqual(sum(e["type"] == "result" for e in ev), 1)
        self.assertEqual(ev[-1]["detail"]["vi"], "tham so sai")               # the reason is not lost

    def test_strange_output_is_kept_as_text(self):
        self.box.mode(run="junk")
        jid = self.start()
        self.assertEqual(self.box.wait(jid)["state"], "succeeded")
        self.assertIn({"type": "log", "line": "not json <b>"}, [{k: e[k] for k in ("type", "line")} for e in self.box.events(jid) if e["type"] == "log"])
        self.assertNotIn("evil", [e["type"] for e in self.box.events(jid)])

    def test_endless_line_is_cut(self):
        self.box.mode(run="huge")
        jid = self.start()
        self.assertEqual(self.box.wait(jid)["state"], "succeeded")
        self.assertLess((self.box.dir / "jobs" / jid / "events.jsonl").stat().st_size, 100_000)

    def test_left_over_child_does_not_hold_the_job(self):
        self.box.mode(run="background")
        t = time.time()
        self.assertEqual(self.box.wait(self.start())["state"], "succeeded")
        self.assertLess(time.time() - t, 60)

    def test_one_job_at_a_time(self):
        self.box.mode(run="gate")
        a, b = self.plan()["plan_id"], self.plan("backup.run")["plan_id"]
        out = []
        t = [threading.Thread(target=lambda p=p: out.append(self.run_plan(p))) for p in (a, b)]
        [x.start() for x in t]; [x.join() for x in t]
        self.assertEqual(sorted(x["ok"] for x in out), [False, True], out)
        self.refused([x for x in out if not x["ok"]][0], "BUSY")
        (self.box.dir / "go").touch()
        self.box.wait([x for x in out if x["ok"]][0]["job_id"])
        end = time.time() + 20                                                # the unit ends a moment after the state
        while (r := [self.run_plan(p) for p in (a, b)]) and not any(x["ok"] for x in r) and time.time() < end:
            time.sleep(0.1)
        self.assertTrue(any(x["ok"] for x in r))          # busy did not cost the plan

    def test_unmeasurable_is_not_idle(self):
        self.box.mode(run="slow")
        jid = self.start()
        p = self.plan()["plan_id"]
        (self.box.dir / "systemctl.broken").touch()
        self.refused(self.run_plan(p), "BUSY_UNKNOWN")
        self.assertEqual(self.box.job(jid)["state"], "running")               # not guessed to be dead

    def test_runner_killed(self):
        self.box.mode(run="slow")
        jid = self.start()
        self.box.wait_child()
        os.kill(self.box.runner_pid(jid), signal.SIGKILL)
        time.sleep(0.2)
        self.h.reconcile()
        j = self.box.job(jid)
        self.assertEqual(j["state"], "interrupted")
        self.assertIsNotNone(j["ended_at"])
        n = len(self.box.calls())
        self.box.make()                                                       # a new helper does not restart it
        self.assertEqual(len(self.box.calls()), n)

    def test_a_full_disk_does_not_stop_the_helper(self):
        self.box.mode(run="slow")
        jid = self.start()
        self.box.wait_child()
        os.kill(self.box.runner_pid(jid), signal.SIGKILL)
        time.sleep(0.2)
        cls, real = type(self.h), type(self.h).write_job
        def full(*a, **k):
            raise OSError(errno.ENOSPC, "full")
        cls.write_job = full
        try:
            h = self.box.make()                                               # starts, and says why it refuses
            with self.assertRaises(helper.Refuse) as r:
                h.refuse_if_busy()
            self.assertEqual(r.exception.code, "NO_SPACE")
        finally:
            cls.write_job = real
        h.reconcile()
        self.assertEqual(self.box.job(jid)["state"], "interrupted")

    def test_after_a_reboot(self):
        self.box.mode(run="slow")
        jid = self.start()
        self.box.wait_child()
        os.kill(self.box.runner_pid(jid), signal.SIGKILL)
        os.unlink(self.box.dir / f"pid.{jid}")
        time.sleep(0.1)
        h = self.box.make()
        self.assertEqual(self.box.job(jid)["state"], "interrupted")
        self.box.mode(run="ok")
        self.h = h
        self.box.wait(self.start())

    def test_needs_reboot_is_kept_over_the_reboot(self):
        # The page compares ended_at with the uptime and offers to go on with the same args.
        self.set_pin()
        self.box.mode(run="reboot")
        args = {"disk": DISK_FREE, "backup": "later", "remote": "none"}
        jid = self.start("immich.setup", args, pin=GOOD_PIN)
        before = self.box.wait(jid)
        self.assertEqual((before["state"], before["args"]), ("needs_reboot", args))
        self.assertAlmostEqual(before["ended_at"], time.time(), delta=60)
        shutil.rmtree(self.box.config["plan_dir"])                            # /run is empty after a boot
        os.unlink(self.box.dir / f"pid.{jid}")
        self.box.make().reconcile()
        self.assertEqual(self.box.job(jid), before)

    def test_the_pin_is_never_written_down(self):
        self.set_pin()
        jid = self.start("immich.update", {"version": "v3.4.4"}, pin=GOOD_PIN)
        self.box.wait(jid)
        self.assertEqual(self.box.job(jid)["args"], {"version": "v3.4.4"})
        for p in self.box.dir.rglob("*"):
            if p.is_file():
                self.assertNotIn(GOOD_PIN.encode(), p.read_bytes(), p)

    def test_stop_signal(self):
        self.box.mode(run="slow")
        jid = self.start()
        child = self.box.wait_child()
        os.kill(self.box.runner_pid(jid), signal.SIGTERM)
        self.assertEqual(self.box.wait(jid)["state"], "interrupted")
        time.sleep(0.2)
        self.assertRaises(ProcessLookupError, os.kill, child, 0)

    def test_a_job_never_runs_twice(self):
        jid = self.start()
        self.box.wait(jid)
        j = self.box.job(jid)
        n = len(self.box.calls())
        runner = [sys.executable, "-I", str(self.box.dir / "runner_main.py")]
        self.assertNotEqual(subprocess.run(runner + ["run", jid], capture_output=True).returncode, 0)
        self.assertEqual((self.box.job(jid), len(self.box.calls())), (j, n))
        # restarted by hand while it still says "running"
        (self.box.dir / "jobs" / jid / "job.json").write_text(json.dumps({**j, "state": "running"}))
        self.assertNotEqual(subprocess.run(runner + ["run", jid], capture_output=True).returncode, 0)
        self.assertEqual(len(self.box.calls()), n)
        self.assertEqual(self.box.job(jid)["state"], "interrupted")

    def test_finish_marks_only_unfinished_jobs(self):
        runner = [sys.executable, "-I", str(self.box.dir / "runner_main.py")]
        jid = self.start()
        self.box.wait(jid)
        subprocess.run(runner + ["finish", jid], check=True)
        self.assertEqual(self.box.job(jid)["state"], "succeeded")
        p = self.box.dir / "jobs" / jid / "job.json"
        p.write_text(json.dumps({**self.box.job(jid), "state": "running", "ended_at": None}))
        subprocess.run(runner + ["finish", jid], check=True)
        self.assertEqual(self.box.job(jid)["state"], "interrupted")

    def test_runner_refuses_strange_ids(self):
        runner = [sys.executable, "-I", str(self.box.dir / "runner_main.py")]
        for bad in (["run", "../../etc"], ["run", ""], ["run"], ["rm", "0" * 16], []):
            self.assertEqual(subprocess.run(runner + bad, capture_output=True).returncode, 2, bad)

    def test_start_failure_is_reported_and_closed(self):
        (self.box.dir / "start.fails").touch()
        p = self.plan()["plan_id"]
        self.refused(self.run_plan(p), "JOB_START_FAILED")
        (jid,) = os.listdir(self.box.config["jobs_dir"])
        self.assertEqual(self.box.job(jid)["state"], "failed")
        self.assertEqual(self.box.events(jid)[-1]["type"], "result")
        (self.box.dir / "start.fails").unlink()
        self.box.wait(self.start())

    def test_keeps_the_newest_100(self):
        jobs = self.box.dir / "jobs"
        for i in range(120):
            d = jobs / f"{i:016x}"
            d.mkdir()
            (d / "job.json").write_text(json.dumps({"id": d.name, "state": "succeeded", "started_at": 1000 + i}))
            (d / "events.jsonl").write_text("")
        (jobs / "notes").mkdir()                                              # not ours: stays
        os.symlink("/etc", jobs / ("f" * 16))                                 # never followed
        jid = self.start()
        self.box.wait(jid)
        left = {p.name for p in jobs.iterdir()} - {"notes", "f" * 16}
        self.assertEqual(len(left), 100)
        self.assertIn(jid, left)
        self.assertNotIn(f"{0:016x}", left)
        self.assertIn(f"{119:016x}", left)
        self.assertTrue((jobs / "notes").exists() and os.path.exists("/etc/passwd"))


# ---- Socket -----------------------------------------------------------------
class Socket(Case):
    def serve(self, h=None):
        h = h or self.h
        s = h.bind()
        threading.Thread(target=h.serve, args=(s,), daemon=True).start()
        self.addCleanup(h.stop)

    def talk(self, data, wait=None):
        c = socket.socket(socket.AF_UNIX)
        self.addCleanup(c.close)
        c.settimeout(60)
        c.connect(self.box.config["socket_path"])
        try:
            c.sendall(data)
            if wait:
                time.sleep(wait)
            out = b""
            while chunk := c.recv(65536):
                out += chunk
        except (BrokenPipeError, ConnectionResetError):
            return None
        return json.loads(out) if out else None

    def test_request_and_answer(self):
        self.serve()
        r = self.talk(b'{"op":"pin.status"}\n')
        self.assertEqual(r, {"ok": True, "set": False, "locked_until": 0})
        m = os.stat(self.box.config["socket_path"])
        self.assertEqual(stat.S_IMODE(m.st_mode), 0o660)

    def test_other_uid(self):
        self.serve(self.box.make(web_uid=os.getuid() + 12345))
        self.refused(self.talk(b'{"op":"pin.status"}\n'), "FORBIDDEN")
        self.refused(self.talk(b'{"op":"plan","action":"immich.start","args":{},"device":"d"}\n'), "FORBIDDEN")
        self.assertEqual(self.box.calls(), [])

    @unittest.skipUnless(os.geteuid() == 0, "needs root to become somebody else")
    def test_a_real_other_user(self):
        code = ("import socket,sys\ns=socket.socket(socket.AF_UNIX)\ntry: s.connect(sys.argv[1])\n"
                "except PermissionError: print('denied'); sys.exit()\ns.sendall(b'{\"op\":\"pin.status\"}\\n'); print(s.recv(999).decode())")
        self.box.dir.chmod(0o755)
        self.serve()
        who = dict(user=65534, group=65534, extra_groups=[])
        run = lambda: subprocess.run([sys.executable, "-I", "-c", code, self.box.config["socket_path"]], capture_output=True, text=True, cwd="/", **who).stdout
        self.assertEqual(run().strip(), "denied")                             # file mode
        os.chmod(self.box.config["socket_path"], 0o666)
        self.assertIn("FORBIDDEN", run())                                     # and the kernel's word on who is calling

    def test_bad_bytes(self):
        self.serve()
        for data in (b"\n", b"nope\n", b"\xff\xfe\n", b"[" * 4000 + b"\n", b'{"op":"pin.status","op":"pin.status"}\n',
                     b'{"op":"pin.status"}\n{"op":"pin.status"}\n', b'{"op":NaN}\n'):
            r = self.talk(data)
            if r is not None:
                self.refused(r, "BAD_REQUEST")
        r = self.talk(b'{"op":"' + b"x" * 200_000 + b'"}\n')
        if r is not None:
            self.refused(r, "BAD_REQUEST")
        self.assertTrue(self.talk(b'{"op":"pin.status"}\n')["ok"])            # still alive

    def test_slow_caller_is_dropped(self):
        self.serve()
        t = time.time()
        self.refused(self.talk(b'{"op":', wait=0.8), "TIMEOUT")
        self.assertLess(time.time() - t, 3)

    def test_crowd_does_not_block_or_crash(self):
        self.serve(self.box.make(max_connections=2))
        idle = []
        for _ in range(5):
            c = socket.socket(socket.AF_UNIX); c.connect(self.box.config["socket_path"]); idle.append(c)
        time.sleep(0.9)
        self.assertTrue(self.talk(b'{"op":"pin.status"}\n')["ok"])
        [c.close() for c in idle]

    def test_second_helper_does_not_take_the_socket(self):
        self.serve()
        with self.assertRaises(SystemExit):
            self.box.make().bind()
        self.assertTrue(self.talk(b'{"op":"pin.status"}\n')["ok"])

    def test_stale_socket_and_foreign_file(self):
        p = self.box.config["socket_path"]
        s = socket.socket(socket.AF_UNIX); s.bind(p); s.close()               # left by a killed helper
        self.serve()
        self.assertTrue(self.talk(b'{"op":"pin.status"}\n')["ok"])
        b = Box(); self.addCleanup(b.close)
        pathlib.Path(b.config["socket_path"]).write_text("not a socket")
        with self.assertRaises(SystemExit):
            b.make().bind()

    def test_inner_error_is_an_answer_not_a_crash(self):
        self.h.reconcile = lambda *a, **k: 1 / 0
        self.serve()
        p = self.talk(b'{"op":"plan","action":"immich.start","args":{},"device":"d"}\n')
        self.refused(self.talk(json.dumps({"op": "run", "plan_id": p["plan_id"]}).encode() + b"\n"), "INTERNAL")
        self.assertTrue(self.talk(b'{"op":"pin.status"}\n')["ok"])

    def test_kill_9_of_the_helper_does_not_touch_the_job(self):
        cfg = {k: v for k, v in self.box.config.items()}
        main = self.box.dir / "helper_main.py"
        main.write_text(textwrap.dedent(f"""
            import importlib.util, sys
            s = importlib.util.spec_from_file_location("helper", {str(WEB / 'helper.py')!r})
            m = importlib.util.module_from_spec(s); sys.dont_write_bytecode = True; sys.modules["helper"] = m; s.loader.exec_module(m)
            h = m.Helper(m.Config(**{cfg!r})); h.serve(h.bind())
            """))

        def spawn():
            p = subprocess.Popen([sys.executable, "-I", str(main)], stderr=subprocess.DEVNULL)
            self.addCleanup(lambda: (p.kill(), p.wait()))
            for _ in range(100):
                try:
                    c = socket.socket(socket.AF_UNIX); c.connect(cfg["socket_path"]); c.close(); return p
                except OSError:
                    time.sleep(0.05)
            self.fail("helper did not start")

        self.box.mode(run="gate")
        p = spawn()
        ask = lambda **r: self.talk(json.dumps(r).encode() + b"\n")
        plan = lambda: ask(op="plan", action="backup.run", args={}, device="d")["plan_id"]
        spare = plan()
        jid = ask(op="run", plan_id=plan())["job_id"]
        p.kill(); p.wait()
        spawn()
        self.assertEqual(self.box.job(jid)["state"], "running")
        self.refused(ask(op="run", plan_id=spare), "PLAN_EXPIRED")            # plans do not outlive the helper
        self.refused(ask(op="run", plan_id=plan()), "BUSY")
        (self.box.dir / "go").touch()
        self.assertEqual(self.box.wait(jid)["state"], "succeeded")


# ---- Units ------------------------------------------------------------------
def directives(name):
    out = {}
    for line in (UNITS / name).read_text().splitlines():
        line = line.strip()
        if line and line[0] not in "#;[" and "=" in line:
            k, v = line.split("=", 1)
            out.setdefault(k, []).append(v)
    return out


class Units(unittest.TestCase):
    ALL = ["izz-immich-web.socket", "izz-immich-web-taken.service", "izz-immich-web.service", "izz-immich-helper.service", "izz-immich-collector.service",
           "izz-immich-job@.service", "izz-immich-plan@.service", "izz-immich-telegram.service"]
    # Any of these gives the unit its own view of the mounts (systemd.exec(5)).
    OWN_MOUNTS = re.compile(r"^(ProtectSystem|ProtectHome|PrivateTmp|PrivateDevices|PrivateMounts|ProtectKernelTunables|ProtectKernelModules|"
                            r"ProtectKernelLogs|ProtectControlGroups|ProtectProc|ProcSubset|ProtectHostname|ReadWritePaths|ReadOnlyPaths|"
                            r"InaccessiblePaths|ExecPaths|NoExecPaths|BindPaths|BindReadOnlyPaths|TemporaryFileSystem|RootDirectory|RootImage|"
                            r"MountImages|ExtensionImages|PrivateNetwork|PrivateIPC|PrivateUsers|DynamicUser|MountFlags|LogNamespace)$")

    def test_measuring_and_working_units_see_the_real_mounts(self):
        # Measured with systemd 255: "mount" inside such a unit returns 0 and the
        # host never sees the disk; lsblk there reports a wrong mount point.
        for u in ("izz-immich-job@.service", "izz-immich-plan@.service", "izz-immich-collector.service"):
            self.assertEqual([k for k in directives(u) if self.OWN_MOUNTS.match(k)], [], u)

    def test_job_cannot_be_restarted_or_stopped_half_way(self):
        d = directives("izz-immich-job@.service")
        self.assertEqual(d["RefuseManualStop"], ["yes"])
        self.assertEqual(d["Restart"], ["no"])
        self.assertEqual(d["OOMPolicy"], ["continue"])
        self.assertEqual(d["Type"], ["exec"])
        self.assertNotIn("RuntimeMaxSec", d)
        self.assertNotIn("Install", (UNITS / "izz-immich-job@.service").read_text())

    def test_shared_run_folder(self):
        for u in ("izz-immich-helper.service", "izz-immich-collector.service"):
            d = directives(u)
            self.assertEqual((d["RuntimeDirectory"], d["RuntimeDirectoryMode"], d["RuntimeDirectoryPreserve"], d["Group"]),
                             (["izz-immich"], ["0755"], ["yes"], ["izz-web"]), u)

    def test_strict_units_stay_strict(self):
        web, hlp = directives("izz-immich-web.service"), directives("izz-immich-helper.service")
        self.assertEqual(web["User"], ["izz-web"])
        self.assertEqual(web["CapabilityBoundingSet"], [""])
        self.assertEqual(web["IPAddressDeny"], ["any"])
        self.assertEqual(hlp["CapabilityBoundingSet"], [""])
        self.assertEqual(hlp["RestrictAddressFamilies"], ["AF_UNIX"])
        # Its user may talk to sockets that are open to everybody: tailscaled, D-Bus.
        self.assertEqual(set(web["InaccessiblePaths"][0].split()), {"-/run/docker.sock", "-/run/dbus", "-/run/tailscale"})
        for d in (web, hlp):
            self.assertEqual((d["ProtectSystem"], d["ProtectHome"], d["NoNewPrivileges"]), (["strict"], ["yes"], ["yes"]))

    def test_the_telegram_bot_cannot_reach_private_networks(self):
        d = directives("izz-immich-telegram.service")
        denied = " ".join(d["IPAddressDeny"]).split()
        for a in ("localhost", "link-local", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "fc00::/7"):
            self.assertIn(a, denied)
        self.assertEqual(d["IPAddressAllow"], ["127.0.0.53 127.0.0.54"])

    def test_systemd_holds_the_port_whatever_happens_to_the_page(self):
        sock, web = directives("izz-immich-web.socket"), directives("izz-immich-web.service")
        self.assertEqual(sock["ListenStream"], ["127.0.0.1:8686"])
        self.assertEqual((sock["IPAddressDeny"], sock["IPAddressAllow"]), (["any"], ["localhost"]))
        self.assertEqual(web["Requires"], ["izz-immich-web.socket"])
        self.assertEqual(sock["OnFailure"], ["izz-immich-web-taken.service"])
        self.assertNotIn("helper", web["Wants"][0])
        # When systemd gives up on a service it also closes the socket. So it must never give up.
        self.assertEqual((web["Restart"], web["StartLimitIntervalSec"], sock["TriggerLimitIntervalSec"]), (["always"], ["0"], ["0"]))

    def test_nothing_goes_through_a_shell(self):
        for u in self.ALL:
            for v in sum((v for k, v in directives(u).items() if k.startswith("Exec")), []):
                self.assertRegex(v, r"^\+?/usr/bin/(python3 -I /opt/izz-immich/web/\w+\.py( taken)?|install -d) ?", u)

    @unittest.skipUnless(shutil.which("systemd-analyze"), "systemd-analyze is not installed")
    def test_systemd_accepts_them(self):
        with tempfile.TemporaryDirectory() as t:
            for u in self.ALL:
                text = (UNITS / u).read_text().replace("/opt/izz-immich/web/", f"{WEB}/")
                pathlib.Path(t, u).write_text(text)
            r = subprocess.run(["systemd-analyze", "verify", "--man=no", *[f"{t}/{u.replace('@.', '@0123456789abcdef.')}" for u in self.ALL]],
                               capture_output=True, text=True, env={**os.environ, "SYSTEMD_UNIT_PATH": f"{t}:"})
            ours = [x for x in (r.stdout + r.stderr).splitlines() if "izz-immich" in x]
            self.assertEqual(ours, [])

    @unittest.skipUnless(shutil.which("systemd-analyze"), "systemd-analyze is not installed")
    def test_exposure(self):
        for u, limit in (("izz-immich-web.service", 15), ("izz-immich-helper.service", 15)):
            r = subprocess.run(["systemd-analyze", "security", "--offline=true", f"--threshold={limit}", str(UNITS / u)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout[-400:] + r.stderr[-400:])


if __name__ == "__main__":
    unittest.main()
