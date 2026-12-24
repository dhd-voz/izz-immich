"""The shell, the scene and the overview, checked in a real browser with the sample data.

Needs playwright and a Chromium. Without them the tests are skipped and say so:
a skipped run proves nothing about the page.
"""
import glob, os, pathlib, subprocess, sys, tempfile, unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
CHROME = os.environ.get("CHROME") or next(iter(sorted(glob.glob("/opt/pw-browsers/chromium-*/chrome-linux64/chrome"))), None)
try:
    from playwright.sync_api import sync_playwright
except ImportError:
    sync_playwright = None

PARTS = ["phone", "net", "immich", "disk", "backup"]
SIZES = [(1440, 900), (1100, 800), (820, 1100), (390, 844), (320, 640)]


@unittest.skipUnless(sync_playwright and CHROME, "playwright or chromium missing: the page was NOT checked")
class Overview(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix="izz-ui-")
        cls.page_file = pathlib.Path(cls.tmp.name) / "demo.html"
        subprocess.run([sys.executable, str(ROOT / "web/ui/build_ui.py"), "demo", str(cls.page_file)], check=True, stdout=subprocess.DEVNULL)
        cls.pw = sync_playwright().start()
        cls.browser = cls.pw.chromium.launch(executable_path=CHROME, args=["--no-sandbox", "--disable-background-networking", "--disable-component-update"])

    @classmethod
    def tearDownClass(cls):
        cls.browser.close(); cls.pw.stop(); cls.tmp.cleanup()

    def open(self, scenario="ok", size=(1440, 900), more=""):
        ctx = self.browser.new_context(viewport={"width": size[0], "height": size[1]}, reduced_motion="reduce")
        self.addCleanup(ctx.close)
        page = ctx.new_page()
        self.errors, self.requests = [], []
        page.on("pageerror", lambda e: self.errors.append(str(e)))
        page.on("request", lambda r: self.requests.append(r.url) if r.url.startswith("http") else None)
        page.goto(f"{self.page_file.as_uri()}?s={scenario}{more}")
        page.wait_for_selector("#scene .hs", state="attached")
        return page

    def set_status(self, page, js):
        """Change the measured status the way a server answer would, then redraw."""
        page.evaluate("js => { const s = App.s.status; (new Function('s', 'S', js))(s, App.s); App.render(); }", js)
        page.wait_for_timeout(60)

    # ---------- shell
    def test_one_screen_without_page_scroll(self):
        for sc in ("ok", "bad", "patch", "warn", "offline", "update", "setup", "pair"):
            with self.subTest(sc):
                p = self.open(sc)
                self.assertLessEqual(p.evaluate("document.documentElement.scrollHeight"), 900)
                self.assertEqual(p.evaluate("getComputedStyle(document.querySelector('#page')).overflowY"), "auto")
                self.assertEqual(p.evaluate("Math.round(document.querySelector('#rail').getBoundingClientRect().width)"), 208)
                if sc not in ("setup", "pair"):
                    self.assertEqual(p.evaluate("Math.round(document.querySelector('#page').getBoundingClientRect().width)"), 400)
                    # nothing of the stage may be pushed out of the window
                    self.assertLessEqual(p.evaluate("Math.round(document.querySelector('#strip').getBoundingClientRect().bottom)"), 900)
                    self.assertGreater(p.evaluate("document.querySelector('#scene').getBoundingClientRect().height"), 330)
                self.assertEqual(self.errors, [])

    def test_no_sideways_scroll(self):
        for size in SIZES:
            for sc in ("ok", "bad", "offline", "setup"):
                with self.subTest(size=size, sc=sc):
                    p = self.open(sc, size)
                    self.assertLessEqual(p.evaluate("document.documentElement.scrollWidth"), size[0])

    def test_five_links_and_current_page(self):
        for size in ((1440, 900), (390, 844)):
            p = self.open("ok", size)
            links = p.locator("#rail .nav a")
            self.assertEqual(links.count(), 5)
            self.assertIn("Tổng quan", p.locator("#rail [aria-current=page]").inner_text())
            for i in range(5):
                box = links.nth(i).bounding_box()
                self.assertGreaterEqual(box["height"], 44); self.assertGreaterEqual(box["width"], 44)

    def test_nothing_leaves_the_page(self):
        self.open("bad"); self.assertEqual(self.requests, [])

    def test_a_quiet_second_redraws_nothing(self):
        p = self.open("ok"); p.evaluate("document.fonts.ready"); p.wait_for_timeout(300)
        p.evaluate("""() => { window.moves = []; new MutationObserver(l => l.forEach(m => { const e = m.target.nodeType === 1 ? m.target : m.target.parentElement; moves.push(m.type + ' ' + (e.id || e.className && e.className.baseVal || e.className)); }))
            .observe(document.querySelector('#app'), {childList: true, subtree: true, attributes: true}); }""")
        p.wait_for_timeout(2300)
        # only the clock text ("measured x s ago") may change
        self.assertEqual([m for m in p.evaluate("moves") if "age" not in m], [])

    # ---------- scene
    def test_every_part_is_a_named_button_of_44px(self):
        for size in SIZES:
            p = self.open("bad", size)
            for part in PARTS:
                with self.subTest(size=size, part=part):
                    b = p.locator(f"#scene button.hs[data-part={part}]")
                    self.assertEqual(b.count(), 1)
                    box = b.bounding_box()
                    self.assertGreaterEqual(round(box["width"]), 44); self.assertGreaterEqual(round(box["height"]), 44)
                    self.assertTrue(b.get_attribute("aria-label"))
            # state is said in words, not by colour alone
            self.assertIn("cần sửa", p.locator(".hs[data-part=disk]").get_attribute("aria-label"))
            self.assertIn("nên xem", p.locator(".hs[data-part=backup]").get_attribute("aria-label"))

    def test_camera_moves_in_and_back(self):
        p = self.open("ok")
        cam = lambda: p.evaluate("new DOMMatrix(getComputedStyle(document.querySelector('#scene .cam')).transform).a")
        self.assertAlmostEqual(cam(), 1, places=2)
        for part in PARTS:
            with self.subTest(part):
                p.evaluate("x => App.select(x)", part); p.wait_for_function("x => document.querySelector('#scene').dataset.sel === x", arg=part); p.wait_for_timeout(150)
                self.assertGreater(cam(), 1.4)
                self.assertEqual(p.locator(f".hs[data-part={part}]").get_attribute("aria-pressed"), "true")
                # the chosen part sits near the middle of the scene
                d = p.evaluate("x => {const m=document.querySelector(`.spot[data-part=${x}] .dot`).getBoundingClientRect(),s=document.querySelector('#scene').getBoundingClientRect();return [(m.x+m.width/2-s.x)/s.width,(m.y+m.height/2-s.y)/s.height]}", part)
                self.assertTrue(.3 < d[0] < .7 and .3 < d[1] < .75, d)
        p.keyboard.press("Escape"); p.wait_for_timeout(300)
        self.assertAlmostEqual(cam(), 1, places=2)
        p.locator(".hs[data-part=immich]").click()
        p.wait_for_function("document.querySelector('#scene').dataset.sel === 'immich'"); p.wait_for_timeout(300)
        self.assertGreater(cam(), 1.4)

    def test_names_never_touch_the_sentence(self):
        for size in ((1440, 900), (1100, 800), (1920, 1080), (1280, 720)):
            for sc in ("ok", "bad", "patch", "warn", "offline", "update"):
                with self.subTest(size=size, sc=sc):
                    p = self.open(sc, size); p.evaluate("document.fonts.ready"); p.wait_for_timeout(400)
                    text = p.evaluate("Math.max(...[...document.querySelectorAll('#head > *')].map(e => e.getBoundingClientRect().bottom))")
                    self.assertGreaterEqual(p.evaluate("Math.min(...[...document.querySelectorAll('.tag')].map(e => e.getBoundingClientRect().top))"), text)

    def test_ember_only_on_the_broken_part(self):
        p = self.open("bad")
        glow = lambda part: float(p.evaluate(f"getComputedStyle(document.querySelector('#scene .glow[data-part={part}]')).opacity"))
        self.assertGreater(glow("disk"), .5); self.assertGreater(glow("immich"), .5)
        self.assertEqual(p.locator("#scene .glow[data-part=backup]").get_attribute("data-state"), "warn")
        p = self.open("ok")
        for part in PARTS: self.assertEqual(glow(part), 0)

    def test_ring_follows_the_job(self):
        p = self.open("ok")
        self.assertEqual(p.locator("#scene .ring.on").count(), 0)
        p.evaluate("App.data.plan('backup.run').then(x => App.data.run(x.plan_id))"); p.wait_for_timeout(700)
        self.assertEqual(p.locator("#scene .ring.on").get_attribute("data-part"), "backup")

    def test_lost_connection_is_never_called_fine(self):
        for sc, js in (("offline", ""), ("ok", "S.stale = true"), ("ok", "s.overall = 'unknown'"), ("ok", "S.offline = true")):
            with self.subTest(js or sc):
                p = self.open(sc)
                if js: self.set_status(p, js)
                text = p.locator("#head").inner_text()
                self.assertIn("Không rõ tình trạng", text); self.assertNotIn("ổn", text)
                self.assertIn("grayscale", p.evaluate("getComputedStyle(document.querySelector('#scene .pic')).filter"))
                for part in PARTS:
                    self.assertIn("không rõ", p.locator(f".hs[data-part={part}]").get_attribute("aria-label"))

    def test_a_cut_connection_keeps_the_running_job_in_view(self):
        p = self.open("update"); step = p.evaluate("App.T(App.s.job.steps[2].title)")
        self.set_status(p, "S.offline = true")
        text = p.locator("#page").inner_text()
        self.assertIn(step, text); self.assertIn("không rõ tình trạng", text.lower())

    def test_cut_line_is_drawn_when_tailscale_is_down(self):
        p = self.open("ok"); self.assertEqual(p.locator("#scene .line").get_attribute("data-state"), "ok")
        self.set_status(p, "s.parts.net = {state:'bad', fact:{vi:'mất nối', en:'down'}}")
        self.assertEqual(p.locator("#scene .line").get_attribute("data-state"), "bad")
        self.assertNotEqual(p.evaluate("getComputedStyle(document.querySelector('#scene .line path')).strokeDasharray"), "none")

    # ---------- overview
    def test_status_sentence(self):
        for sc, want in (("ok", "Máy đang ổn"), ("bad", "3 việc"), ("warn", "Sao lưu hỏng 2 đêm liền"), ("setup", "cài"), ("pair", "ghép")):
            with self.subTest(sc): self.assertIn(want, self.open(sc).locator("#head h1").inner_text().replace("Cài", "cài").replace("Ghép", "ghép"))

    def test_not_ok_without_a_measured_ok(self):
        p = self.open("ok")
        self.set_status(p, "s.overall = 'warn'")
        self.assertNotIn("đang ổn", p.locator("#head h1").inner_text())
        self.set_status(p, "s.overall = 'ok'; s.issues = [{code:'X_UNKNOWN',severity:'info',part:'disk',title:{vi:'Chưa đo được ổ',en:'x'},summary:null,why:null,evidence:[],blocked_by:[],action:null,guide:null}]")
        self.assertIn("Chưa đo được ổ", p.locator("body").inner_text())

    def test_security_fix_is_prominent(self):
        for size in ((1440, 900), (390, 844)):
            p = self.open("patch", size)
            head = p.locator("#head .sec"); self.assertEqual(head.count(), 1)
            self.assertIn("bảo mật", head.inner_text()); self.assertIn("v3.4.3", head.inner_text())
            self.assertGreaterEqual(head.bounding_box()["height"], 44)
            self.assertLess(head.bounding_box()["y"], 420)
        # it stays there when something else is broken too
        p = self.open("bad")
        self.set_status(p, "s.updates[0].available = 'v3.4.9'; s.updates[0].security = true")
        self.assertEqual(p.locator("#head .sec").count(), 1)

    def test_unmeasured_values_are_not_zero(self):
        p = self.open("ok")
        self.set_status(p, "for (const k in s.metrics) s.metrics[k] = null; s.immich.assets = null")
        text = p.locator("#strip").inner_text()
        self.assertIn("chưa đo được", text); self.assertNotIn("0 GB", text.replace("20 GB", "")); self.assertNotIn("0%", text); self.assertNotIn("NaN", text)

    def test_nights_by_pointer_and_keyboard(self):
        p = self.open("bad")
        n = p.locator("#nights"); self.assertEqual(n.get_attribute("role"), "slider")
        n.focus(); first = n.get_attribute("aria-valuetext"); self.assertIn("hỏng", first)
        p.keyboard.press("Home"); p.keyboard.press("ArrowRight"); p.wait_for_timeout(60)
        second = p.locator("#nights").get_attribute("aria-valuetext"); self.assertNotEqual(first, second); self.assertIn("đạt", second)
        self.assertIn(second, p.locator("#strip").inner_text())
        # a redraw while reading must not throw the reader out
        self.set_status(p, "s.metrics.cpu_pct = 55")
        self.assertEqual(p.evaluate("document.activeElement.id"), "nights")
        self.assertEqual(p.locator("#nights").get_attribute("aria-valuetext"), second)
        p.evaluate("document.activeElement.blur()")
        box = n.bounding_box(); p.mouse.move(box["x"] + box["width"] - 2, box["y"] + box["height"] / 2); p.wait_for_timeout(60)
        self.assertIn("hỏng", p.locator("#strip .nights-read").inner_text())

    def test_disk_scale_marks_20_gb(self):
        p = self.open("bad")
        self.assertIn("20 GB", p.locator("#strip").inner_text())
        x = p.evaluate("(()=>{const a=document.querySelector('#strip .need').getBoundingClientRect().x,b=document.querySelector('#strip .i-disk .needle').getBoundingClientRect().x;return [a,b]})()")
        self.assertLess(x[1], x[0])

    def test_shortcuts_only_for_what_exists(self):
        p = self.open("ok")
        self.assertEqual(p.locator("#page .short a").count(), 4)
        self.set_status(p, "s.links = [{id:'immich',url:'https://photos.example'},{id:'beszel',url:'javascript:alert(1)'}]")
        self.assertEqual(p.locator("#page .short a").count(), 1)
        self.assertEqual(p.locator("a[href^='javascript']").count(), 0)
        self.assertIn("noopener", p.locator("#page .short a").get_attribute("rel"))

    def test_server_text_is_never_markup(self):
        p = self.open("bad")
        bad = "<img src=x onerror=\"window.pwned=1\">"
        self.set_status(p, f"""const b = {bad!r}, T = {{vi:b,en:b}}; s.issues.forEach(i => {{ i.title = T; i.summary = T; if (i.action) i.action.label = T; }});
            for (const k in s.parts) s.parts[k].fact = T; s.host.name = b; s.updates[0].available = b; s.updates[0].security = true; s.immich.version = b; s.backup.disk_label = b;
            S.activity = [{{at:1, device:b, title:T, state:'ok'}}]; S.history.nights.forEach(n => n.date = b)""")
        for part in PARTS + [None]: p.evaluate("x => App.select(x)", part); p.wait_for_timeout(40)
        self.set_status(p, "s.issues = []; s.overall = 'ok'")
        for part in PARTS + [None]: p.evaluate("x => App.select(x)", part); p.wait_for_timeout(40)
        self.assertIsNone(p.evaluate("window.pwned || null")); self.assertEqual(p.locator("img[src=x]").count(), 0)

    def test_english(self):
        p = self.open("bad", more="&lang=en")
        self.assertIn("3 things", p.locator("#head h1").inner_text())
        self.assertIn("Overview", p.locator("#rail").inner_text())

    def test_phone_sheet(self):
        p = self.open("ok", (390, 844))
        p.locator(".hs[data-part=disk]").click(); p.wait_for_timeout(100)
        box = p.locator("#page").bounding_box()
        self.assertLessEqual(box["y"], 60); self.assertGreaterEqual(box["height"], 700)
        p.locator("#page [data-a=whole]").first.click(); p.wait_for_timeout(100)
        self.assertEqual(p.evaluate("App.s.sel"), None)


if __name__ == "__main__":
    unittest.main()
