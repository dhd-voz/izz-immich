"""Setup, pairing, settings, log and "connection lost" in a real browser, on the sample data. Skipped without playwright."""
import os, pathlib, subprocess, sys, tempfile, unittest

try:
    from playwright.sync_api import sync_playwright
except ImportError:
    sync_playwright = None
ROOT = pathlib.Path(__file__).resolve().parents[2]
CHROME = os.environ.get("CHROME_PATH", "/opt/pw-browsers/chromium-1243/chrome-linux64/chrome")
START = "() => { App.start = async (a, args) => { window._started = {a, args}; const p = await App.data.plan(a, args); await App.data.run(p.plan_id, '274913'); }; }"


@unittest.skipUnless(sync_playwright and os.path.exists(CHROME), "no browser")
class Ui(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix="izz-ui10-")
        cls.page_file = pathlib.Path(cls.tmp.name) / "demo.html"
        subprocess.run([sys.executable, str(ROOT / "web/ui/build_ui.py"), "demo", str(cls.page_file)], check=True, capture_output=True)
        cls.pw = sync_playwright().start()
        cls.browser = cls.pw.chromium.launch(executable_path=CHROME, args=["--no-sandbox"])

    @classmethod
    def tearDownClass(cls):
        cls.browser.close(); cls.pw.stop(); cls.tmp.cleanup()

    def setUp(self):
        self.ctx = self.browser.new_context(viewport={"width": 1440, "height": 900}, locale="vi-VN")
        self.g = self.ctx.new_page(); self.g.set_default_timeout(8000); self.errors = []
        self.g.on("pageerror", lambda e: self.errors.append(str(e)))

    def tearDown(self):
        self.ctx.close(); self.assertEqual(self.errors, [])

    def open(self, query):
        self.g.goto("about:blank"); self.g.goto(self.page_file.as_uri() + query); self.g.wait_for_timeout(300); self.g.evaluate(START)

    def text(self):
        self.g.wait_for_timeout(150); return self.g.inner_text("#page")

    def ended(self, state, uptime=99999):
        self.g.evaluate("""([state, uptime]) => { const t = Date.now() / 1000 | 0; App.s.job = App.applyEvents(App.newJob({ id: 'x', action: 'immich.setup', args: { disk: 'bbbb-0002', backup: 'later', remote: 'none' }, state: 'running' }), [
            { t: t - 200, type: 'steps', steps: [{ id: 'dk', title: 'Docker', check: 'c' }] }, { t: t - 200, type: 'step', id: 'dk', state: state === 'failed' ? 'fail' : 'ok' }, { t: t - 200, type: 'result', state, title: '<img src=x onerror=alert(1)>', detail: 'chi tiet' }]);
            App.s.status.host.uptime_s = uptime; App.render(); }""", [state, uptime])

    # ---------- installation ----------
    def test_install_sends_the_contract_arguments_and_ends_at_the_account(self):
        self.open("?s=setup&speed=20#setup")
        self.g.click("#su-next"); self.assertTrue(self.g.is_checked("#su-disk-bbbb-0002"))
        self.g.click("#su-next"); self.g.click("#su-next"); self.g.click("#su-next")
        self.assertEqual(self.g.locator("#su-go").count(), 0, "no install button before a PIN exists")
        self.g.click("#pin-check"); self.g.click("#su-go")
        self.g.wait_for_selector("#su-made")
        self.assertEqual(self.g.evaluate("_started"), {"a": "immich.setup", "args": {"disk": "bbbb-0002", "backup": "7c1e-a90f", "remote": "tailscale"}})

    def test_system_disk_and_backup_later_keep_a_way_back(self):
        self.open("?s=setup&speed=20#setup"); self.g.evaluate("App.s.session.pin_set = true")
        self.g.click("#su-next"); self.g.click("label:has(#su-disk-system)"); self.g.click("#su-next"); self.g.click("label:has(#su-remote-none)"); self.g.click("#su-next")
        self.g.click("label:has(#su-backup-later)"); self.assertIn("mất ảnh", self.text()); self.g.click("#su-next"); self.g.click("#su-go")
        self.g.wait_for_selector("#su-bk")
        self.assertEqual(self.g.evaluate("_started.args"), {"disk": "system", "backup": "later", "remote": "none"})

    def test_one_disk_warns_and_no_disk_explains(self):
        self.open("?s=setup#setup"); self.g.evaluate("App.s.status.disks = App.s.status.disks.slice(0, 1); App.render()")
        self.assertIn("chỉ có một ổ", self.text())
        self.g.click("#su-next"); self.g.click("#su-next"); self.g.click("#su-next"); self.assertIn("chỉ có một ổ", self.text())
        self.g.evaluate("App.s.status.disks = []; App.render()"); self.g.click("#su-back"); self.g.click("#su-back")
        self.assertTrue(self.g.is_disabled("#su-next")); self.assertIn("Quét lại", self.text())

    def test_wrong_system_is_stopped_and_unknown_is_not_ok(self):
        self.open("?s=setup#setup"); self.g.evaluate("App.s.status.host.os = 'Debian 13'; App.s.status.metrics.ram_total_gb = null; App.s.status.host.ram_gb = null; App.render()")
        self.assertIn("Không đo được", self.text()); self.assertTrue(self.g.is_disabled("#su-next"))

    def test_failure_can_continue_with_the_same_answers(self):
        self.open("?s=setup&speed=20#setup"); self.ended("failed"); t = self.text()
        self.assertIn("<img src=x", t); self.assertEqual(self.g.locator("#page img").count(), 0)
        self.g.click("#su-continue"); self.g.wait_for_timeout(100)
        self.assertEqual(self.g.evaluate("_started.args"), {"disk": "bbbb-0002", "backup": "later", "remote": "none"})

    def test_restart_is_waited_for(self):
        self.open("?s=setup&speed=20#setup"); self.ended("needs_reboot"); self.assertIn("sudo reboot", self.text())
        self.assertTrue(self.g.is_disabled("#su-continue"))
        self.g.evaluate("App.s.offline = true; App.render()"); self.assertIn("Đang chờ máy khởi động lại", self.text())
        self.g.evaluate("App.s.offline = false; App.s.status.host.uptime_s = 40; App.render()"); self.assertTrue(self.g.is_enabled("#su-continue"))

    def test_empty_database_never_asks_for_an_account(self):
        self.open("?s=ok"); self.g.evaluate("App.store.set('setup-account','todo'); App.go('setup')"); self.g.wait_for_selector("#su-made")
        self.g.evaluate("App.s.status.issues = [{code:'DB_LOOKS_EMPTY',severity:'critical',part:'immich',title:'x',summary:'y',why:'z'}]; App.render()")
        self.assertIn("Khoan tạo tài khoản", self.text()); self.assertEqual(self.g.locator("#su-made").count(), 0)

    # ---------- pairing ----------
    def test_pairing_errors_then_pin(self):
        self.open("?s=pair#pair"); self.g.fill("#pair-code", "!!"); self.g.click("#pair-go"); self.assertIn("Mã không đúng hoặc đã hết hạn", self.text())
        self.assertEqual(self.g.input_value("#pair-code"), "!!")
        for code, words in (("CODE_EXPIRED", "hết hạn sau 10 phút"), ("NO_WEBCRYPTO", "Cập nhật trình duyệt")):
            self.g.evaluate("c => { App._p = App._p || App.data.pair; App.data.pair = () => Promise.reject(Object.assign(new Error(c), { code: c, text: { vi: 'Cập nhật trình duyệt', en: 'x' } })) }", code)
            self.g.click("#pair-go"); self.assertIn(words, self.text())
        self.g.evaluate("() => { App.data.pair = App._p; }"); self.g.fill("#pair-code", "ABCD-1234"); self.g.click("#pair-go")
        self.g.wait_for_selector("#pin-form"); self.assertIn("sudo izz-immich web pin-reset", self.text())     # never typed on the page
        self.assertEqual(self.g.locator("#pin-form input").count(), 0)
        self.g.click("#pin-check"); self.g.wait_for_function("App.s.session.pin_set === true")

    def test_typing_survives_the_redraw_every_second(self):
        self.open("?s=pair#pair"); self.g.fill("#pair-name", "Máy của mẹ"); self.g.wait_for_timeout(1300); self.g.evaluate("App.s.lang = 'en'; App.render()"); self.g.wait_for_timeout(100)
        self.assertEqual(self.g.input_value("#pair-name"), "Máy của mẹ")

    # ---------- settings, log ----------
    def test_settings_revoke_asks_first(self):
        self.open("?s=ok#settings"); self.g.click("#set-r-devices"); self.g.evaluate("() => { App.data.revoke = async (id, pin) => { window._gone = id + pin; }; }")
        self.g.click("#set-rm-d2"); self.g.click("#set-yes"); self.assertIsNone(self.g.evaluate("window._gone ?? null")); self.g.fill("#set-rm-pin", "274913"); self.g.click("#set-yes"); self.g.wait_for_function("window._gone === 'd2274913'")

    def test_unsafe_link_is_not_shown(self):
        self.open("?s=ok#settings"); self.g.evaluate("App.s.status.links[0].url = 'javascript:alert(1)'"); self.g.click("#set-r-remote")
        self.assertNotIn("javascript", self.g.inner_html("#page"))

    def test_telegram_says_only_what_the_server_reports(self):
        def look(js):
            self.open("?s=bad#settings"); self.g.evaluate("js => { App.s.status.telegram = eval('(' + js + ')'); App.data.refresh = async () => {}; App.render(); }", js); self.g.wait_for_timeout(80)
            row = self.g.inner_text("#set-r-telegram"); self.g.click("#set-r-telegram"); return row, self.text()
        row, page = look("undefined"); self.assertIn("Xem cách bật", row); self.assertIn("sudo izz-immich telegram setup", page)
        self.assertEqual(self.g.locator("#page input").count(), 0, "a bot token is never typed into the page")
        row, page = look("{enabled:true,state:'ok',recipients:2,last_sent_at:1}"); self.assertIn("2 người nhận", row); self.assertIn("telegram test", page)
        row, page = look("{enabled:true,state:'ok'}"); self.assertIn("Đang bật", row); self.assertIn("Không rõ", page)
        row, page = look("{enabled:true,state:'token_revoked',recipients:2}"); self.assertIn("Có vấn đề", row); self.assertIn("telegram status", page)
        row, page = look("{enabled:false}"); self.assertIn("Chưa bật", row)

    def test_log_filter_and_empty(self):
        self.open("?s=bad#log"); self.assertIn("Không xong", self.text()); self.g.click("#lg-f-ok"); self.assertNotIn("Không xong", self.text())
        self.open("?s=setup#log"); self.assertIn("Chưa có việc nào", self.text())

    # ---------- connection lost ----------
    def test_no_page_calls_old_numbers_fine(self):
        for what in ("offline", "stale"):
            self.open("?s=ok"); self.g.evaluate("App.s.age = 840")
            for view in self.g.evaluate("Object.keys(App.views)"):
                self.g.evaluate("([v, w]) => { App.go(v); App.s.age = w === 'stale' ? 5 : 840;  // the sample data measures again by itself after 30 s\n App.s[w] = true; App.render(); }", [view, what]); self.g.wait_for_timeout(200)
                body = self.g.inner_text("body"); self.assertNotIn("đang ổn", body, (view, what)); self.assertIn("rõ tình trạng", body, (view, what))
                if what == "offline" and view != "pair": self.assertIn("phút trước", body)

    def test_reconnects_by_itself(self):
        self.open("?s=offline#settings"); self.assertIn("ssh -N -L 8686", self.text())
        self.g.evaluate("() => { App.data.refresh = async () => { App.s.offline = false; }; }"); self.g.wait_for_function("!App.s.offline", timeout=12000); self.g.wait_for_timeout(100)
        self.assertEqual(self.g.locator(".of").count(), 0)


if __name__ == "__main__":
    unittest.main()
