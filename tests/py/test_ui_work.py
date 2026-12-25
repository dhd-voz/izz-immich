"""Problems, jobs, Backup and Update pages in a real browser, on the sample data.
Skipped when Playwright or Chromium is not on this machine.
    python3 -m unittest tests/py/test_ui_work.py"""
import glob, os, pathlib, shutil, subprocess, sys, tempfile, unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
UI = ROOT / "web" / "ui"
CHROME = os.environ.get("IZZ_CHROME") or next(iter(sorted(glob.glob("/opt/pw-browsers/chromium-*/chrome-linux*/chrome"))), None)
try:
    from playwright.sync_api import sync_playwright
except ImportError:
    sync_playwright = None

# The shell and the overview come from another part. Until they are in this tree, IZZ_SHELL names a web/ui that has them.
SHELL = ("css/10-shell.css", "css/20-scene.css", "js/10-scene.js", "js/11-overview.js")


@unittest.skipUnless(sync_playwright and CHROME, "needs Playwright and Chromium")
class Work(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(prefix="izz-ui09-")
        ui = pathlib.Path(cls.tmp) / "ui"
        shutil.copytree(UI, ui)
        for f in SHELL:
            src = pathlib.Path(os.environ.get("IZZ_SHELL", "/nonexistent")) / f
            if not (ui / f).exists() and src.exists():
                shutil.copy(src, ui / f)
        if not (ui / "js" / "11-overview.js").exists():
            shutil.rmtree(cls.tmp); raise unittest.SkipTest("no shell in web/ui yet")
        cls.html = pathlib.Path(cls.tmp) / "demo.html"
        subprocess.run([sys.executable, str(ui / "build_ui.py"), "demo", str(cls.html)], check=True, stdout=subprocess.DEVNULL)
        cls.pw = sync_playwright().start()
        cls.br = cls.pw.chromium.launch(executable_path=CHROME, args=["--no-sandbox"])

    @classmethod
    def tearDownClass(cls):
        cls.br.close(); cls.pw.stop(); shutil.rmtree(cls.tmp, ignore_errors=True)

    def open(self, s="ok", view="home", w=1440, h=900, speed=10, extra=""):
        ctx = self.br.new_context(viewport={"width": w, "height": h}, reduced_motion="reduce", locale="vi-VN", has_touch=w < 800)
        self.addCleanup(ctx.close)
        p = ctx.new_page(); p.set_default_timeout(8000)
        self.errors = []
        p.on("pageerror", lambda e: self.errors.append(str(e)))
        p.goto(f"file://{self.html}?s={s}&speed={speed}{extra}#{view}")
        p.wait_for_function("window.App && App.s.status && document.querySelector('#page').innerHTML")
        self.addCleanup(lambda: self.assertEqual(self.errors, []))
        return p

    def text(self, p, sel="#page"):
        return p.locator(sel).first.inner_text()

    def patch(self, p, js):
        """Change the sample status and keep the demo from measuring over it."""
        p.evaluate("js => { const S = App.s; (new Function('S', js))(S); App.data.refresh = async () => {}; S.age = -1e6; App.render(); }", js)
        p.wait_for_timeout(60)

    # ---- the list -------------------------------------------------------------
    def test_root_cause_first_with_words_for_each_level(self):
        p = self.open("bad")
        ids = p.eval_on_selector_all("[data-a^='issue:']", "e => e.map(x => x.dataset.a.slice(6)).filter(Boolean)")
        self.assertEqual(ids, ["DISK_FULL", "IMMICH_DOWN", "BACKUP_DISK_OFFLINE"])
        self.assertIn("Cần sửa", self.text(p, "#iss-DISK_FULL"))
        self.assertIn("Nên xem", self.text(p, "#iss-BACKUP_DISK_OFFLINE"))

    def test_blocked_first_in_list_is_still_shown_after_its_cause(self):
        p = self.open("bad")
        self.patch(p, "S.status.issues.reverse()")
        ids = p.eval_on_selector_all("[data-a^='issue:']", "e => e.map(x => x.dataset.a.slice(6)).filter(Boolean)")
        self.assertEqual(ids, ["DISK_FULL", "IMMICH_DOWN", "BACKUP_DISK_OFFLINE"])

    def test_circular_blocking_does_not_hang_or_hide(self):
        p = self.open("bad")
        self.patch(p, "S.status.issues[0].blocked_by = ['IMMICH_DOWN']")
        self.assertEqual(p.locator("[id^='iss-'][data-a^='issue:']").count(), 3)
        p.click("#iss-DISK_FULL"); self.assertEqual(p.locator("#fix-DISK_FULL").count(), 1)

    def test_blocked_problem_leads_to_the_root(self):
        p = self.open("bad")
        p.click("#iss-BACKUP_DISK_OFFLINE")
        self.assertEqual(p.locator("#fix-BACKUP_DISK_OFFLINE").count(), 0)
        p.click("#iss-root")
        self.assertIn("Ổ chính chỉ còn", self.text(p, "#iss-h"))

    def test_detail_says_why_what_was_measured_and_what_is_not_touched(self):
        p = self.open("bad"); p.click("#iss-DISK_FULL")
        s = self.text(p)
        for x in ("Vì sao", "Máy đo được", "1,2 / 480 GB", "Dọn 23,7 GB", "Không động tới"):
            self.assertIn(x, s)
        self.assertNotIn("No space left on device", s)
        p.evaluate("App.actions.tech()"); p.wait_for_timeout(60)
        self.assertIn("No space left on device", self.text(p))

    def test_guide_only_problem_shows_the_command_to_copy(self):
        p = self.open("ok")
        self.patch(p, """S.status.issues = [{code:'FIREWALL_DRIFT',severity:'warning',part:'net',title:{vi:'Tường lửa lệch',en:'x'},summary:{vi:'a',en:'a'},why:{vi:'b',en:'b'},evidence:[],blocked_by:[],action:null,guide:{text:{vi:'Làm trong terminal',en:'x'},command:'sudo izz-immich'},security:false,tech:''},
          {code:'LAN_EXPOSED',severity:'warning',part:'disk',title:{vi:'Mở ra mạng nhà',en:'x'},summary:null,why:null,evidence:null,blocked_by:null,action:null,guide:null,security:false,tech:''}]""")
        p.click("#iss-FIREWALL_DRIFT")
        self.assertEqual(p.get_attribute("#page [data-a=copy]", "data-copy"), "sudo izz-immich")
        p.click("#iss-back"); p.click("#iss-LAN_EXPOSED")
        self.assertIn("sudo izz-immich", self.text(p))          # no dead end, even without action and guide

    def test_server_text_is_never_html(self):
        p = self.open("bad")
        bad = "<img src=x onerror=window.pwn=1>"
        self.patch(p, f"""const x='{bad}'; const i=S.status.issues[0]; i.title={{vi:x,en:x}}; i.summary=i.why=i.title; i.evidence=[{{label:i.title,value:x}}]; i.tech=x; i.action.label=i.title; S.tech=true;
          S.job=App.newJob({{id:'j9',action:'disk.clean',args:{{}},title:i.title,state:'running',started_at:1}});
          App.applyEvents(S.job,[{{type:'steps',steps:[{{id:'a',title:i.title,check:i.title}}]}},{{type:'step',id:'a',state:'run'}},{{type:'progress',id:'a',done:1,total:2,unit:x}},{{type:'log',line:x}},{{type:'link',url:'javascript:window.pwn=1',title:i.title}}]);""")
        self.assertEqual(p.locator("#page a[href^='javascript']").count(), 0)
        p.evaluate("App.actions.issue('DISK_FULL')"); p.wait_for_timeout(150)
        self.assertEqual(p.locator("#page img, #jobdock img").count(), 0)
        self.assertIsNone(p.evaluate("window.pwn || null"))

    # ---- starting work --------------------------------------------------------
    def test_medium_shows_changes_first_and_cancel_starts_nothing(self):
        p = self.open("bad"); p.click("#iss-DISK_FULL"); p.click("#fix-DISK_FULL")
        self.assertIn("18,4 GB", self.text(p, "#dlg"))
        p.click("#dlg [data-a=close-dialog]")
        self.assertIsNone(p.evaluate("App.s.job"))
        p.click("#fix-DISK_FULL"); p.click("#plan-go")
        p.wait_for_selector("#job[data-state=succeeded]")
        s = self.text(p, "#job")
        for x in ("Đã xác minh", "Ổ chính đã đủ chỗ", "1,2 GB", "24,9 GB", "Tiếp theo"):
            self.assertIn(x, s)
        p.click("#job-next")
        self.assertIn("Immich không phản hồi", self.text(p, "#iss-h"))

    def test_low_runs_at_once_fails_honestly_then_retries(self):
        p = self.open("warn"); p.click("#iss-BACKUP_DISK_OFFLINE"); p.click("#fix-BACKUP_DISK_OFFLINE")
        p.wait_for_selector("#job[data-state=verify_failed]")
        s = self.text(p, "#job")
        self.assertIn("chưa đạt", s); self.assertNotIn("Đã xác minh", s); self.assertIn("cắm sang cổng khác", s)
        p.click("#job-retry"); p.wait_for_selector("#job[data-state=succeeded]")

    def test_high_needs_reading_and_pin(self):
        p = self.open("patch"); p.click("#iss-UPDATE_SECURITY"); p.click("#fix-UPDATE_SECURITY")
        p.click("#plan-go"); self.assertIn("ô", self.text(p, "#plan-err")); self.assertIsNone(p.evaluate("App.s.job"))
        p.check("#plan-read"); p.fill("#plan-pin", "12"); p.click("#plan-go")
        self.assertIn("6 số", self.text(p, "#plan-err")); self.assertIsNone(p.evaluate("App.s.job"))
        p.fill("#plan-pin", "482915"); p.click("#plan-go")
        p.wait_for_selector("#job .nr"); self.assertIn("không dừng được", self.text(p, "#job .nr"))
        p.wait_for_selector("#job[data-state=succeeded]")

    def test_wrong_pin_keeps_the_dialog_and_gets_a_fresh_plan(self):
        p = self.open("patch")
        p.evaluate("""() => { const run = App.data.run, plan = App.data.plan; let n = 0; window.plans = 0;
          App.data.plan = (...a) => { window.plans++; return plan(...a); };
          App.data.run = (id, pin) => n++ ? run(id, pin) : Promise.reject(Object.assign(new Error('x'), { code: 'PIN_WRONG', text: { vi: 'Mã PIN sai. Còn 4 lần.', en: 'x' } })); }""")
        p.click("#iss-UPDATE_SECURITY"); p.click("#fix-UPDATE_SECURITY"); p.check("#plan-read"); p.fill("#plan-pin", "482915"); p.click("#plan-go")
        p.wait_for_function("document.querySelector('#plan-err').textContent.includes('Còn 4 lần')")
        self.assertEqual(p.input_value("#plan-pin"), "")
        p.fill("#plan-pin", "482916"); p.click("#plan-go"); p.wait_for_selector("#job")
        self.assertEqual(p.evaluate("window.plans"), 2)

    def test_changed_plan_is_shown_again_not_run(self):
        p = self.open("bad")
        p.evaluate("""() => { const run = App.data.run, plan = App.data.plan; let n = 0;
          App.data.plan = async (...a) => { const r = await plan(...a); if (n++) r.plan.changes = [{ vi: 'Việc khác hẳn', en: 'x' }]; return r; };
          App.data.run = (id, pin) => n > 1 ? run(id, pin) : Promise.reject(Object.assign(new Error('x'), { code: 'PLAN_EXPIRED', text: { vi: 'Hết hạn', en: 'x' } })); }""")
        p.click("#iss-DISK_FULL"); p.click("#fix-DISK_FULL"); p.click("#plan-go")
        p.wait_for_function("document.querySelector('#dlg').textContent.includes('Việc khác hẳn')")
        self.assertIsNone(p.evaluate("App.s.job")); self.assertIn("đã thay đổi", self.text(p, "#dlg"))
        p.click("#plan-go"); p.wait_for_selector("#job")

    def test_no_pin_yet_says_where_to_set_one_then_continues(self):
        p = self.open("patch"); p.evaluate("App.s.session.pin_set = false")
        p.click("#iss-UPDATE_SECURITY"); p.click("#fix-UPDATE_SECURITY"); p.wait_for_selector("#pin-check")
        self.assertIn("sudo izz-immich web pin-reset", self.text(p, "#dlg")); self.assertEqual(p.locator("#dlg input").count(), 0)
        p.click("#pin-check"); p.wait_for_selector("#plan-read")

    def test_refusals_and_lost_connection_are_explained(self):
        p = self.open("bad")
        p.evaluate("() => { App.data.plan = () => Promise.reject(Object.assign(new Error('x'), { code: 'BUSY', text: { vi: 'Đang có việc khác chạy.', en: 'x' } })); }")
        p.click("#iss-DISK_FULL"); p.click("#fix-DISK_FULL"); p.wait_for_selector("#dlg[open]")
        self.assertIn("Đang có việc khác chạy", self.text(p, "#dlg")); self.assertIn("Chưa có gì thay đổi", self.text(p, "#dlg"))
        p.click("#dlg [data-a=close-dialog]")
        p.evaluate("() => { App.data.plan = async () => ({ plan_id: 'x', plan: { risk: 'low', title: { vi: 'a', en: 'a' }, changes: [], warnings: [] } }); App.data.run = () => Promise.reject(new TypeError('Failed to fetch')); }")
        p.click("#fix-DISK_FULL"); p.wait_for_function("document.querySelector('#dlg').textContent.includes('Không rõ')")
        self.assertNotIn("Chưa có gì thay đổi", self.text(p, "#dlg"))

    def test_plan_error_inside_a_good_answer(self):
        p = self.open("bad")
        p.evaluate("() => { App.data.plan = async () => ({ plan_id: 'x', plan: { error: 'NOT_READY', message: { vi: 'Chưa làm được lúc này.', en: 'x' } } }); }")
        p.click("#iss-DISK_FULL"); p.click("#fix-DISK_FULL"); p.wait_for_selector("#dlg[open]")
        self.assertIn("Chưa làm được lúc này", self.text(p, "#dlg"))

    # ---- a job, whatever happens to it ----------------------------------------
    def job(self, p, state, events="", action="immich.update"):
        self.patch(p, f"""S.job = App.newJob({{id:'jx',action:'{action}',args:{{version:'v3.4.3'}},title:{{vi:'Việc thử',en:'x'}},risk:'high',state:'running',started_at:1}});
          App.applyEvents(S.job,[{{t:1,type:'steps',steps:[{{id:'a',title:{{vi:'Bước A',en:'A'}},check:{{vi:'Kiểm A',en:'A'}}}},{{id:'b',title:{{vi:'Bước B',en:'B'}},check:{{vi:'Kiểm B',en:'B'}}}}]}},{{type:'step',id:'a',state:'ok'}},{events}]); S.job.job.state='{state}';""")

    def test_interrupted_and_reboot_and_failed_after_no_return(self):
        p = self.open("ok")
        self.job(p, "interrupted", "{type:'step',id:'b',state:'run'}")
        s = self.text(p, "#job"); self.assertIn("Bị ngắt giữa chừng", s); self.assertNotIn("Đã xác minh", s)
        self.assertEqual(p.locator("#job [aria-current=step]").count(), 0)     # nothing is running any more
        self.job(p, "needs_reboot", "{type:'result',state:'needs_reboot',title:{vi:'Cần khởi động lại',en:'x'},detail:{vi:'',en:''}}", "immich.setup")
        self.assertIn("sudo reboot", self.text(p, "#job"))
        self.job(p, "failed", "{type:'no_return',id:'b'},{type:'step',id:'b',state:'fail'},{type:'result',state:'failed',title:{vi:'Hỏng',en:'x'},detail:{vi:'d',en:'d'}}")
        self.assertEqual(p.locator("#job-retry").count(), 0)
        s = self.text(p, "#job"); self.assertIn("Đừng đổi về bản cũ", s); self.assertIn("sudo izz-immich", s)

    def test_finished_job_is_there_after_coming_back_until_dismissed(self):
        p = self.open("ok")
        done = "{type:'step',id:'b',state:'ok'},{type:'result',state:'succeeded',title:{vi:'Xong việc thử',en:'x'},detail:{vi:'',en:''}}"
        self.job(p, "succeeded", done, "backup.run"); self.assertIn("Xong việc thử", self.text(p))
        p.click("#job-close"); p.wait_for_timeout(60); self.assertEqual(p.locator("#job").count(), 0)
        self.job(p, "succeeded", done, "backup.run"); self.assertEqual(p.locator("#job").count(), 0)   # same id: already read

    def test_sign_in_link_and_lost_connection_while_running(self):
        p = self.open("ok", "backup")
        self.job(p, "running", "{type:'step',id:'b',state:'run'},{type:'link',url:'https://login.tailscale.com/a/x',title:{vi:'Đăng nhập Tailscale',en:'x'}}", "tailscale.up")
        self.assertEqual(p.get_attribute("#job a.btn", "href"), "https://login.tailscale.com/a/x")
        self.assertIn("noopener", p.get_attribute("#job a.btn", "rel"))
        self.patch(p, "S.offline = true"); self.assertIn("Mất kết nối", self.text(p, "#job"))

    def test_progress_does_not_redraw_the_page(self):
        p = self.open("ok")
        self.job(p, "running", "{type:'step',id:'b',state:'run'},{type:'progress',id:'b',done:1,total:4,unit:'GB'}")
        p.evaluate("document.querySelector('#job').dataset.same = '1'")
        self.patch(p, "App.applyEvents(S.job,[{type:'progress',id:'b',done:3,total:4,unit:'GB'},{type:'log',line:'x'}])")
        self.assertEqual(p.get_attribute("#job", "data-same"), "1"); self.assertIn("3 / 4 GB", self.text(p, "#job"))

    def test_phone_always_shows_the_running_step(self):
        p = self.open("patch", w=390, h=844, speed=4)
        p.click("#iss-UPDATE_SECURITY"); p.click("#fix-UPDATE_SECURITY"); p.check("#plan-read"); p.fill("#plan-pin", "482915"); p.click("#plan-go")
        p.wait_for_selector("#job")
        seen = lambda sel: p.evaluate("""s => { const c = App.s.job.steps.find(x => x.state === 'run'); if (!c) return true; const e = [...document.querySelectorAll(s)].find(x => x.textContent.includes(App.T(c.title)));
          if (!e) return false; const r = e.getBoundingClientRect(); return r.top >= 0 && r.bottom <= innerHeight && document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2).closest(s) === e; }""", sel)
        for i in range(12):
            if i == 5:
                p.click("#row-disk")                      # reading something else while it runs
            self.assertTrue(seen(".job-now" if i < 5 else "#jobdock button"), i); p.wait_for_timeout(250)
        p.click("#jobdock button"); p.wait_for_selector("#job"); self.assertEqual(p.locator("#jobdock button").count(), 0)

    # ---- Backup ---------------------------------------------------------------
    OFF = "S.status.backup={enabled:false,last_ok_at:null,next_at:null,disk_label:'',sets:[]};"

    def test_backup_ok_runs_and_restore_is_terminal_only(self):
        p = self.open("ok", "backup"); s = self.text(p)
        for x in ("03:17", "48.212", "Elements 4 TB", "Khôi phục thử", "terminal"):
            self.assertIn(x, s)
        p.click("#bk-how"); self.assertIn("sudo izz-immich", self.text(p))
        self.assertEqual(p.locator("[data-act*='restore']:not([data-act='backup.restoretest'])").count(), 0)
        p.click("#bk-run"); p.wait_for_selector("#job[data-state=succeeded]")

    def test_backup_off_offers_only_usable_disks_with_reasons(self):
        p = self.open("ok", "backup"); self.patch(p, self.OFF + "S.status.disks[2].use='free'")
        s = self.text(p); self.assertIn("SSD 4 TB", s); self.assertIn("hệ điều hành", s)
        self.assertEqual(p.locator("input[name=bk-disk]").count(), 2)
        p.click("#bk-setup"); self.assertIn("Chọn", self.text(p, "#bk-err")); self.assertEqual(p.locator("#dlg[open]").count(), 0)
        p.check("#bk-d-1"); p.wait_for_timeout(1200); self.assertTrue(p.is_checked("#bk-d-1"))
        p.evaluate("() => { const f = App.data.plan; App.data.plan = (a, b) => { window.asked = [a, b]; return f(a, b); }; }")
        p.click("#bk-setup"); p.wait_for_selector("#dlg[open]")
        self.assertEqual(p.evaluate("window.asked"), ["backup.setup", {"disk": "7c1e-a90f"}])

    def test_backup_off_without_a_disk_is_not_a_dead_end(self):
        p = self.open("ok", "backup"); self.patch(p, self.OFF + "S.status.disks=S.status.disks.slice(0,1)")
        s = self.text(p); self.assertIn("Cắm", s); self.assertIn("ext4", s); self.assertTrue(p.is_enabled("#bk-scan"))
        self.assertEqual(p.locator("#page button:disabled").count(), 0)
        self.patch(p, "S.status.disks=null"); self.assertIn("Chưa đọc được danh sách ổ", self.text(p))

    def test_old_or_missing_measurements_never_look_fine(self):
        p = self.open("ok", "backup"); self.patch(p, "S.offline=true")
        self.assertIn("không rõ", self.text(p, "#page h2").lower()); p.evaluate("App.go('update')"); p.wait_for_timeout(80)
        self.assertIn("không rõ", self.text(p, "#page h2").lower())

    # ---- Update ---------------------------------------------------------------
    def test_security_is_first_and_separate(self):
        p = self.open("patch", "update"); s = self.text(p)
        self.assertIn("bảo mật", self.text(p, "#page h2")); self.assertLess(s.index("Immich"), s.index("Docker"))
        self.assertLess(s.index("Ubuntu"), s.index("Tailscale"))
        p.click("#up-immich"); p.wait_for_selector("#plan-pin")

    def asked(self, p):
        p.evaluate("() => { const f = App.data.plan; App.data.plan = (a, b) => { window.asked = [a, b]; return f(a, b); }; }")

    def test_system_update_has_a_button_and_the_commands_are_folded(self):
        p = self.open("patch", "update"); s = self.text(p)
        self.assertIn("Cài 4 bản vá", self.text(p, "#up-ubuntu"))
        self.assertIn("Tự chạy trong terminal", s); self.assertNotIn("sudo apt upgrade", s)
        p.click("#up-run-ubuntu")
        self.assertEqual(p.eval_on_selector_all("#up-row-ubuntu code", "e => e.map(x => x.textContent)"), ["sudo apt update", "sudo apt upgrade"])
        p.evaluate("() => { App.s.status.measured_at += 3600; App.data.refresh = async () => {}; App.render(); }"); p.wait_for_timeout(80)
        self.assertTrue(p.locator("#up-row-ubuntu details").evaluate("d => d.open"))       # a new measurement does not fold it again
        self.asked(p); p.click("#up-ubuntu"); p.wait_for_selector("#plan-pin")
        self.assertEqual(p.evaluate("window.asked"), ["system.update", {"what": "ubuntu"}])
        self.assertIn("Không động tới", self.text(p, "#dlg"))
        p.check("#plan-read"); p.fill("#plan-pin", "482915"); p.click("#plan-go")
        p.wait_for_selector("#job[data-state=succeeded]")
        self.assertIn("Gói đang chờ", self.text(p, "#job")); self.assertEqual(p.locator("#up-ubuntu").count(), 0)

    def test_docker_and_tailscale_start_with_their_own_name(self):
        p = self.open("ok", "update")
        self.patch(p, "for (const u of S.status.updates) if (u.id === 'docker' || u.id === 'tailscale') Object.assign(u, { available: '99.1', action: 'system.update' })")
        for what, name in (("docker", "Docker"), ("tailscale", "Tailscale")):
            self.assertIn(f"Cập nhật {name} lên 99.1", self.text(p, f"#up-{what}"))
            self.asked(p); p.click(f"#up-{what}"); p.wait_for_selector("#plan-pin")
            self.assertEqual(p.evaluate("window.asked"), ["system.update", {"what": what}])
            p.click("#dlg [data-a=close-dialog]")

    def test_without_an_action_the_commands_are_the_only_way(self):
        p = self.open("patch", "update"); self.patch(p, "S.status.updates[1].action=null")
        self.assertEqual(p.locator("#up-ubuntu, #up-row-ubuntu details").count(), 0)
        self.assertIn("sudo apt upgrade", self.text(p, "#up-row-ubuntu"))

    def test_system_update_does_not_wait_for_a_backup(self):
        p = self.open("bad", "update")
        self.patch(p, "Object.assign(S.status.updates[1],{available:'7 bản vá',action:'system.update'})")
        self.assertEqual(p.locator("#up-ubuntu").count(), 1)          # full disk and missing backup disk do not lock it
        for code in ("RESTORE_INTERRUPTED", "UPDATE_UNVERIFIED"):
            self.patch(p, f"S.status.issues=[{{code:'{code}',severity:'critical',part:'immich',title:{{vi:'Việc đang dở',en:'x'}},summary:null,why:null,evidence:[],blocked_by:[],action:null,guide:null,security:false,tech:''}}]")
            self.assertEqual(p.locator("#up-ubuntu, #up-row-ubuntu details").count(), 0)
            self.assertIn("Việc đang dở", self.text(p, "#up-why-ubuntu"))

    def test_v4_is_offered_with_what_is_special_about_it(self):
        p = self.open("v4", "update"); s = self.text(p, "#up-row-immich")
        for x in ("một chiều", "khôi phục thử", "app Immich từ v3", "Nâng Immich lên v4.0.1", "Tự chạy trong terminal"):
            self.assertIn(x, s)
        self.assertNotIn("chưa hỗ trợ", s); self.assertIn("Cài 23 bản vá", self.text(p, "#up-ubuntu"))
        self.asked(p); p.click("#up-immich"); p.wait_for_selector("#plan-pin")
        self.assertEqual(p.evaluate("window.asked"), ["immich.update", {"version": "v4.0.1"}])
        p.check("#plan-read"); p.fill("#plan-pin", "482915"); p.click("#plan-go"); p.wait_for_selector("#job")
        self.assertIn("Khôi phục thử bản sao vừa làm", self.text(p, "#job .steps"))
        p.wait_for_selector("#job[data-state=succeeded]"); self.assertEqual(p.locator("#up-immich").count(), 0)

    def test_an_ordinary_update_has_no_restore_test_step(self):
        p = self.open("patch", "update"); p.click("#up-immich"); p.check("#plan-read"); p.fill("#plan-pin", "482915"); p.click("#plan-go")
        p.wait_for_selector("#job"); self.assertNotIn("Khôi phục thử", self.text(p, "#job .steps"))

    def test_system_update_words(self):
        p = self.open("ok")
        self.assertTrue(all(p.evaluate("App.does('system.update')")))
        self.job(p, "running", "{type:'step',id:'b',state:'run'},{type:'progress',id:'b',done:3,total:23,unit:'packages'}", "system.update")
        p.wait_for_timeout(60); self.assertIn("3 / 23 gói", self.text(p, "#job"))
        self.job(p, "failed", "{type:'step',id:'b',state:'fail'},{type:'result',state:'failed',title:{vi:'Hỏng',en:'x'},detail:{vi:'',en:''}}", "system.update")
        self.assertIn("sudo dpkg --configure -a", self.text(p, "#job"))

    def test_unsupported_v4_is_explained(self):
        p = self.open("ok", "update"); self.patch(p, "Object.assign(S.status.updates[0],{available:'v4.0.2',action:null,security:false})")
        s = self.text(p); self.assertIn("v4", s); self.assertIn("chưa hỗ trợ", s); self.assertEqual(p.locator("#up-immich").count(), 0)

    def test_update_waits_for_problems_and_says_which(self):
        p = self.open("bad", "update"); self.patch(p, "Object.assign(S.status.updates[0],{current:'v3.3.5',available:'v3.4.3',action:'immich.update'})")
        self.assertEqual(p.locator("#up-immich").count(), 0); self.assertIn("Ổ chính chỉ còn", self.text(p))
        p.click("#up-why-immich"); self.assertIn("Ổ chính chỉ còn", self.text(p, "#iss-h"))

    def test_unknown_newest_version_is_not_called_current(self):
        p = self.open("ok", "update"); self.patch(p, "S.status.updates=S.status.updates.filter(u=>u.id!=='docker')")
        self.assertIn("Không rõ", self.text(p, "#up-row-docker"))
        self.patch(p, "S.status.updates=null"); self.assertIn("Không rõ", self.text(p, "#page h2"))

    # ---- everywhere -----------------------------------------------------------
    def test_fits_and_is_touchable_and_stable(self):
        for w, h in ((320, 640), (390, 844), (820, 1100), (1100, 800), (1440, 900)):
            for s, v in (("bad", "home"), ("ok", "backup"), ("patch", "update"), ("v4", "update"), ("updatefail", "home")):
                with self.subTest(w=w, s=s, v=v):
                    p = self.open(s, v, w, h)
                    if s == "updatefail":
                        p.wait_for_selector("#job[data-state=verify_failed]")
                    self.assertLessEqual(p.evaluate("document.documentElement.scrollWidth"), w)
                    small = p.eval_on_selector_all("#page button, #page a.btn, #jobdock button", "e => e.filter(x => x.offsetParent && (x.offsetHeight < 44 || x.offsetWidth < 44)).map(x => x.outerHTML.slice(0, 90))")
                    self.assertEqual(small, [])
                    self.assertTrue(p.evaluate("() => { const v = App.views[App.s.view]; return v.render() === v.render(); }"))
                    p.context.close()


if __name__ == "__main__":
    unittest.main()
