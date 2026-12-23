"""web/ui/js/06-live.js in a real browser against the real web/server.py. Skipped without playwright and Chromium."""
import glob
import os
import subprocess
import sys
import unittest

import test_server as base

try:
    from playwright.sync_api import sync_playwright
except ImportError:
    sync_playwright = None
CHROME = next(iter(sorted(glob.glob("/opt/pw-browsers/chromium-*/chrome-linux*/chrome"))), None)
STEPS = {"t": 1, "type": "steps", "steps": [{"id": "a", "title": base.T, "check": base.T}]}


@unittest.skipUnless(sync_playwright, "needs playwright")
class Live(base.Base):
    def setUp(self):
        super().setUp()
        r = subprocess.run([sys.executable, str(base.ROOT / "web/ui/build_ui.py"), "live", self.cfg.index], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.status()
        p = sync_playwright().start()
        self.addCleanup(p.stop)
        browser = p.chromium.launch(executable_path=CHROME, args=["--no-sandbox"])
        self.addCleanup(browser.close)
        self.page = browser.new_page()
        self.console, self.posts = [], []
        self.page.on("console", lambda m: self.console.append(m.text))
        self.page.on("pageerror", lambda e: self.console.append("pageerror " + str(e)))
        self.page.on("request", lambda r: self.posts.append(r.url) if r.method == "POST" else None)
        self.page.goto(f"http://127.0.0.1:{self.port}/")
        self.until("App.s.session")

    def until(self, js):
        # wait_for_function uses eval inside the page, which our Content-Security-Policy forbids.
        for _ in range(200):
            if self.js(f"!!({js})"):
                return
            self.page.wait_for_timeout(100)
        self.fail("never true: " + js)

    def js(self, code):
        return self.page.evaluate(code)

    def pair_page(self):
        self.offer()
        self.js(f"App.data.pair('{base.CODE}', 'Trình duyệt')")
        self.until("App.s.status")

    def refused(self, call):
        return self.js(f"{call}.then(() => 'done', e => [e.code, e.text || null])")

    def test_pairing_reload_and_csp(self):
        self.assertEqual(self.js("App.s.session"), {"paired": False})
        self.offer()
        self.assertEqual(self.refused("App.data.pair('WRONG', 'x')")[0], "CODE_WRONG")
        self.pair_page()
        self.assertEqual(self.js("[App.s.session.pin_set, App.s.offline, App.s.stale, App.unknown()]"), [True, False, False, False])
        self.assertNotIn("izz=", self.js("document.cookie"))
        self.page.reload()
        self.until("App.s.status")
        self.assertEqual(self.js("App.s.session.device.name"), "Trình duyệt")
        self.assertEqual([c for c in self.console if "Content Security" in c or "pageerror" in c], [])

    def test_old_or_missing_measurement_is_stale(self):
        self.pair_page()
        self.status(measured_at=int(self.clock) - 600)
        self.js("App.data.refresh()")
        self.assertEqual(self.js("[App.s.stale, App.s.offline, App.unknown()]"), [True, False, True])
        os.unlink(self.cfg.status)
        self.page.reload()
        self.until("App.s.session")
        self.assertEqual(self.js("[App.s.status, App.unknown()]"), [None, True])

    def test_connection_lost_and_back(self):
        self.pair_page()
        port = self.port
        self.server.shutdown()
        self.server.server_close()
        self.js("App.data.refresh()")
        self.assertEqual(self.js("[App.s.offline, App.s.stale, App.unknown()]"), [True, True, True])
        self.assertIn(self.refused("App.data.plan('disk.clean', {})")[0], ("NETWORK", "TIMEOUT"))
        self.assertIsNone(self.refused("App.data.plan('disk.clean', {})")[1])
        self.cfg.port = port
        self.serve()
        self.js("App.data.refresh()")
        self.assertEqual(self.js("[App.s.offline, App.s.stale]"), [False, False])

    def test_quiet_page_renews_its_token(self):
        self.pair_page()
        self.clock += base.srv.SESSION_IDLE + 5
        self.assertEqual(self.js("App.data.devices()")[0]["current"], True)

    def test_run_is_never_sent_twice(self):
        self.pair_page()
        self.js("App.data.plan('disk.clean', {})")
        self.posts.clear()
        self.page.route("**/api/run", lambda r: r.abort())
        self.assertEqual(self.refused(f"App.data.run('{base.PLAN}')"), ["NETWORK", None])
        self.page.wait_for_timeout(1500)
        self.assertEqual(len(self.posts), 1)

    def test_job_is_followed_to_its_end_and_seen_after_reload(self):
        self.pair_page()
        self.job(events=[STEPS, {"t": 1, "type": "step", "id": "a", "state": "run"}])
        self.js("App.data.plan('disk.clean', {items: 'images'})")
        self.js(f"App.data.run('{base.PLAN}')")
        self.until("App.s.job.steps[0] && App.s.job.steps[0].state === 'run'")
        self.page.reload()
        self.until("App.busy() && App.s.job.steps.length === 1")
        self.job(events=[{"t": 2, "type": "step", "id": "a", "state": "ok"}, {"t": 2, "type": "result", "state": "succeeded", "title": base.T, "detail": base.T}],
                 state="succeeded", ended_at=int(self.clock))
        self.until("App.s.job.result && !App.busy()")
        self.assertEqual(self.js("App.s.job.events.length"), 4)         # nothing lost, nothing twice
        self.page.reload()
        self.until("App.s.job && App.s.job.result")

    def test_revoked_device_sees_the_pairing_page(self):
        self.pair_page()
        self.js("App.data.revoke(App.s.session.device.id)")
        self.assertEqual(self.js("[App.s.session.paired, App.s.status]"), [False, None])


if __name__ == "__main__":
    unittest.main()
