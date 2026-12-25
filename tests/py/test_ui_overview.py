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

PARTS = ["phone", "immich", "disk", "backup"]        # the pills on the picture
ROWS = ["immich", "disk", "backup", "net", "system", "settings", "log"]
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

    def open(self, scenario="ok", size=(1440, 900), more="", locale="vi-VN"):
        ctx = self.browser.new_context(viewport={"width": size[0], "height": size[1]}, reduced_motion="reduce", locale=locale)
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
        for size in ((1440, 900), (1100, 800)):
            for sc in ("ok", "bad", "patch", "warn", "offline", "update", "setup", "pair"):
                with self.subTest(size=size, sc=sc):
                    p = self.open(sc, size); h = size[1]
                    self.assertLessEqual(p.evaluate("document.documentElement.scrollHeight"), h)
                    self.assertEqual(p.evaluate("getComputedStyle(document.querySelector('#page')).overflowY"), "auto")
                    box = lambda q: p.locator(q).bounding_box()
                    self.assertEqual(round(box("#page")["width"]), 430); self.assertEqual(round(box("#scene")["x"]), 430)
                    self.assertEqual(round(box("#scene")["x"] + box("#scene")["width"]), size[0])
                    self.assertLessEqual(round(box("#page")["y"] + box("#page")["height"]), h); self.assertGreater(box("#page")["height"], 250)
                    self.assertEqual(self.errors, [])

    def test_no_sideways_scroll(self):
        for size in SIZES:
            for sc in ("ok", "bad", "offline", "setup"):
                with self.subTest(size=size, sc=sc):
                    p = self.open(sc, size)
                    self.assertLessEqual(p.evaluate("document.documentElement.scrollWidth"), size[0])

    def test_every_section_is_one_press_away_and_leads_back(self):
        for size in ((1440, 900), (820, 1180), (390, 844)):
            p = self.open("ok", size)
            self.assertEqual([x[4:] for x in p.eval_on_selector_all(".menu .mrow", "e => e.map(x => x.id)")], ROWS)
            for r in ROWS:
                with self.subTest(size=size, row=r):
                    b = p.locator(f"#row-{r}"); self.assertGreaterEqual(b.bounding_box()["height"], 44)
                    name = b.locator("b").inner_text(); b.click(); p.wait_for_function("document.documentElement.dataset.deep === '1'")
                    back = p.locator("#head .back"); self.assertEqual(back.count(), 1); self.assertGreaterEqual(back.bounding_box()["height"], 44)
                    self.assertEqual(p.locator("#head h1").inner_text(), "Immich" if r == "immich" else name)
                    self.assertEqual(p.evaluate("[scrollY, document.querySelector('#page').scrollTop]"), [0, 0])
                    back.click(); p.wait_for_selector(".menu"); p.wait_for_timeout(60); self.assertEqual(p.evaluate("document.activeElement.id"), f"row-{r}")

    def test_round_controls(self):
        for size in ((1440, 900), (390, 844)):
            p = self.open("ok", size)
            self.assertEqual(p.eval_on_selector_all("#controls .qc", "e => e.map(x => x.innerText.trim())"), ["Mở Immich", "Sao lưu ngay", "Cập nhật", "Truy cập"])
            self.assertEqual(p.locator("#qc-open").get_attribute("href"), "https://photos.vi-du.ts.net/".rstrip("/"))
            self.assertIn("noopener", p.locator("#qc-open").get_attribute("rel"))
            for b in p.locator("#controls .qc").all(): self.assertGreaterEqual(b.bounding_box()["width"], 44)
        # where something must be repaired first, one big button takes their place
        p = self.open("bad"); self.assertEqual(p.locator("#controls .qc").count(), 0); self.assertEqual(p.locator("#page .btn").count(), 1)
        self.assertEqual(p.locator("#page .btn.fix.big").inner_text(), "Dọn 23,7 GB")
        # no job is started from old numbers
        self.assertEqual(self.open("offline").locator("#controls .qc").count(), 0)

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
                    self.assertEqual(b.count(), 1); self.assertTrue(b.get_attribute("aria-label"))
                    # on a phone the list below the picture names the parts instead
                    if size[0] < 700: self.assertFalse(b.is_visible()); continue
                    box = b.bounding_box()
                    self.assertGreaterEqual(round(box["width"]), 44); self.assertGreaterEqual(round(box["height"]), 44)
            # state is said in words, not by colour alone
            self.assertIn("cần sửa", p.locator(".hs[data-part=disk]").get_attribute("aria-label"))
            self.assertIn("nên xem", p.locator(".hs[data-part=backup]").get_attribute("aria-label"))

    def test_camera_moves_in_and_back(self):
        p = self.open("ok")
        cam = lambda: p.evaluate("new DOMMatrix(getComputedStyle(document.querySelector('#scene .cam')).transform).a")
        p.wait_for_timeout(300); far = cam()
        for part in PARTS:
            with self.subTest(part):
                p.evaluate("x => App.select(x)", part); p.wait_for_timeout(150)
                self.assertGreater(cam(), far * 1.15)
                # the chosen part sits near the middle of the scene and its neighbours are faded out
                d = p.evaluate("x => {const m=document.querySelector(`.zone[data-part=${x}]`).getBoundingClientRect(),s=document.querySelector('#scene').getBoundingClientRect();return [(m.x+m.width/2-s.x)/s.width,(m.y+m.height/2-s.y)/s.height]}", part)
                self.assertTrue(.3 < d[0] < .7 and .3 < d[1] < .75, d)
                self.assertFalse(p.locator(".hs[data-part=disk]").is_visible())
        p.keyboard.press("Escape"); p.wait_for_timeout(300)
        self.assertAlmostEqual(cam(), far, places=2)
        p.locator(".hs[data-part=immich]").click(); p.wait_for_timeout(300)
        self.assertGreater(cam(), far * 1.15); self.assertEqual(p.evaluate("App.s.sel"), "immich")
        self.assertEqual(p.evaluate("document.activeElement.id"), "back")

    def test_pills_stay_apart_and_inside(self):
        for size in ((1440, 900), (1100, 800), (1920, 1080), (1280, 720), (820, 1180), (700, 900)):
            for sc, loc in (("ok", "vi"), ("ok", "en"), ("bad", "vi"), ("bad", "en"), ("patch", "en"), ("warn", "vi"), ("offline", "en"), ("update", "en")):
                with self.subTest(size=size, sc=sc, loc=loc):
                    p = self.open(sc, size, locale=loc); p.evaluate("document.fonts.ready"); p.wait_for_timeout(300)
                    r = p.evaluate("[...document.querySelectorAll('.hs')].map(e => e.getBoundingClientRect()).map(r => [r.left, r.top, r.right, r.bottom])")
                    s = p.evaluate("(r => [r.left, r.top, r.right, r.bottom])(document.querySelector('#scene').getBoundingClientRect())")
                    self.assertEqual(len(r), 4)
                    self.assertLessEqual(max(x[3] - x[1] for x in r), 60)          # one line each for the name and the state
                    for i, a in enumerate(r):
                        self.assertTrue(a[0] >= s[0] and a[1] >= s[1] and a[2] <= s[2] and a[3] <= s[3], (a, s))
                        for b in r[i + 1:]: self.assertTrue(a[2] <= b[0] or b[2] <= a[0] or a[3] <= b[1] or b[3] <= a[1], (a, b))

    LAMPS = ["nas", "bay1", "bay2", "bay3", "bay4", "box", "copy"]

    def lamps(self, p):
        got = p.evaluate("Object.fromEntries([...document.querySelectorAll('#scene [data-lamp]')].map(e => [e.dataset.lamp, e.dataset.on]))")
        self.assertEqual(sorted(got), sorted(self.LAMPS))
        return [got[k] for k in self.LAMPS]

    def test_lights_follow_the_state(self):
        two = ["ok", "ok", "off", "off"]
        for sc, want in (("ok", ["ok", *two, "ok", "ok"]), ("bad", ["bad", "bad", "ok", "off", "off", "warn", "off"]), ("warn", ["ok", *two, "warn", "off"]),
                         ("offline", ["off"] * 7), ("setup", ["off"] * 7)):
            with self.subTest(sc): p = self.open(sc); p.wait_for_timeout(100); self.assertEqual(self.lamps(p), want)
        # Immich alone is down: the strip is red, the disks are fine
        p = self.open("bad"); self.set_status(p, "s.issues = s.issues.filter(i => i.code !== 'DISK_FULL'); s.parts.disk.state = 'ok'; s.drives[0].state = 'ok'")
        self.assertEqual(self.lamps(p), ["bad", *two, "warn", "off"])
        self.assertEqual([p.locator(f".hs[data-part={x}]").get_attribute("data-state") for x in PARTS], ["ok", "bad", "ok", "warn"])

    def test_one_light_for_each_disk(self):
        p = self.open("ok")
        for n, lit in ((1, 1), (3, 3), (4, 4), (9, 4)):
            with self.subTest(n): self.set_status(p, f"s.drives = Array({n}).fill({{ label: 'x', state: 'ok' }})"); self.assertEqual(self.lamps(p)[1:5], ["ok"] * lit + ["off"] * (4 - lit))
        for n in ("null", "undefined", "[]", "2"):          # an older tool, or not measured: only the main disk is known
            with self.subTest(n): self.set_status(p, f"s.drives = {n}"); self.assertEqual(self.lamps(p)[1:5], ["ok", "off", "off", "off"])
        self.set_status(p, "s.drives = null; s.parts.disk.state = 'warn'"); self.assertEqual(self.lamps(p)[:2], ["warn", "warn"])

    def test_each_bay_shows_its_own_disk(self):
        p = self.open("ok")
        for states, want in ((["ok", "ok", "bad"], ["ok", "ok", "bad", "off"]), (["ok", "warn"], ["ok", "warn", "off", "off"]), (["unknown", "ok"], ["off", "ok", "off", "off"]),
                             (["ok", "ok", "ok", "ok", "ok", "bad"], ["ok", "ok", "ok", "bad"])):
            with self.subTest(states): self.set_status(p, f"s.drives = {states}.map(state => ({{ label: 'x', state }}))"); self.assertEqual(self.lamps(p)[1:5], want)
        self.set_status(p, "s.drives = [{ label: 'NVMe A', size_gb: 480, health: 'ok', state: 'ok' }, { label: '<b>B</b>', size_gb: 4000, health: 'bad', state: 'bad' }, { label: 'C', health: null, state: 'ok' }]")
        p.evaluate("document.querySelector('#row-disk').click()"); p.wait_for_timeout(300); text = p.locator("#app").inner_text()
        for x in ("Khay 1: NVMe A", "Khay 2: <b>B</b>", "sắp hỏng", "Khay 3: C", "chưa đo được"): self.assertIn(x, text)

    def test_no_measurement_yet_is_dark_and_not_an_error(self):
        p = self.open("ok")
        self.assertEqual(p.evaluate("(() => { const s = App.s.status; App.s.status = null; try { return Object.values(App.scene.look()); } finally { App.s.status = s; } })()"), ["off"] * 7)

    def test_backup_light_speaks_for_itself(self):
        p = self.open("ok")
        for st, want in (("ok", "ok"), ("warn", "warn"), ("bad", "bad"), ("off", "off"), ("unknown", "off")):
            with self.subTest(st):
                self.set_status(p, f"s.parts.backup.state = '{st}'"); got = self.lamps(p)
                self.assertEqual(got[5:], [want, want]); self.assertEqual(got[0], "ok")

    def test_backup_disk_unplugged_is_dark_whatever_the_issue(self):
        p = self.open("ok")
        for there, want in (("false", "off"), ("true", "warn"), ("null", "warn")):
            with self.subTest(there):
                self.set_status(p, f"s.parts.backup.state = 'warn'; s.backup.disk_present = {there}")
                self.assertEqual(self.lamps(p)[5:], ["warn", want])

    def test_light_colours(self):
        p = self.open("bad"); p.wait_for_timeout(100)
        fill = lambda k: p.evaluate("k => getComputedStyle(document.querySelector(`[data-lamp=${k}] polygon`)).fill", k)
        self.assertEqual([fill("bay2"), fill("box"), fill("nas")], ["rgb(70, 235, 120)", "rgb(255, 200, 60)", "rgb(255, 50, 62)"])

    def test_pill_follows_the_job(self):
        p = self.open("ok")
        self.assertEqual(p.locator("#scene .hs.on").count(), 0)
        p.evaluate("App.data.plan('backup.run').then(x => App.data.run(x.plan_id))"); p.wait_for_timeout(700)
        self.assertEqual(p.locator("#scene .hs.on").get_attribute("data-part"), "backup")
        self.assertRegex(p.locator("#scene .hs.on").inner_text(), r"Đang làm, \d+%")
        self.assertEqual(p.locator("#scene").get_attribute("data-busy"), "1")

    def test_lost_connection_is_never_called_fine(self):
        for sc, js in (("offline", ""), ("ok", "S.stale = true"), ("ok", "s.overall = 'unknown'"), ("ok", "S.offline = true")):
            with self.subTest(js or sc):
                p = self.open(sc)
                if js: self.set_status(p, js)
                text = p.locator("#head").inner_text()
                self.assertIn("Không rõ tình trạng", text); self.assertNotIn("ổn", text)
                self.assertIn("grayscale", p.evaluate("getComputedStyle(document.querySelector('#scene .ly')).filter"))
                for part in PARTS:
                    self.assertIn("không rõ", p.locator(f".hs[data-part={part}]").get_attribute("aria-label"))

    def test_a_cut_connection_keeps_the_running_job_in_view(self):
        p = self.open("update"); step = p.evaluate("App.T(App.s.job.steps[2].title)")
        self.set_status(p, "S.offline = true")
        text = p.locator("#page").inner_text()
        self.assertIn(step, text); self.assertIn("không rõ tình trạng", text.lower())

    def test_phone_pill_tells_when_tailscale_is_down(self):
        p = self.open("ok"); self.assertEqual(p.locator(".hs[data-part=phone]").get_attribute("data-state"), "ok")
        self.set_status(p, "s.parts.net = {state:'bad', fact:{vi:'mất nối', en:'down'}}")
        self.assertEqual(p.locator(".hs[data-part=phone]").get_attribute("data-state"), "bad")
        self.assertIn("mất nối", p.locator(".hs[data-part=phone]").inner_text()); self.assertIn("mất nối", p.locator("#row-net").inner_text())

    # ---------- overview
    def test_status_sentence(self):
        for sc, want in (("ok", "Mọi thứ đang ổn"), ("bad", "3 việc"), ("bad", "Immich đã dừng vì ổ chính đầy"), ("warn", "Sao lưu hỏng 2 đêm liền"), ("setup", "cài"), ("pair", "ghép")):
            with self.subTest(sc): self.assertIn(want.lower(), self.open(sc).locator("#head").inner_text().lower())

    def test_battery(self):
        p = self.open("ok"); fill = lambda: p.evaluate("document.querySelector('.bat u').getBoundingClientRect().width / document.querySelector('.bat .bar').getBoundingClientRect().width")
        self.assertAlmostEqual(fill(), 214 / 480, delta=.02); self.assertIn("Còn 214 GB", p.locator(".bat").inner_text())
        p = self.open("bad"); self.assertLess(fill(), .06); self.assertIn("Chỉ còn 1,2 GB", p.locator(".bat").inner_text())
        self.set_status(p, "s.metrics.disk_free_gb = null"); self.assertEqual(p.locator(".bat u").count(), 0); self.assertIn("Chưa đo được", p.locator(".bat").inner_text())

    def test_not_ok_without_a_measured_ok(self):
        p = self.open("ok")
        self.set_status(p, "s.overall = 'warn'")
        self.assertNotIn("đang ổn", p.locator("#head").inner_text())
        self.set_status(p, "s.overall = 'ok'; s.issues = [{code:'X_UNKNOWN',severity:'info',part:'disk',title:{vi:'Chưa đo được ổ',en:'x'},summary:null,why:null,evidence:[],blocked_by:[],action:null,guide:null}]")
        self.assertIn("Chưa đo được ổ", p.locator("body").inner_text())

    def test_security_fix_is_prominent(self):
        for size in ((1440, 900), (390, 844)):
            p = self.open("patch", size)
            self.assertIn("bảo mật", p.locator("#head").inner_text())          # said at the very top
            b = p.locator("#fix-UPDATE_SECURITY"); self.assertIn("v3.4.3", b.inner_text())
            self.assertGreaterEqual(b.bounding_box()["height"], 44); self.assertLessEqual(b.bounding_box()["y"] + b.bounding_box()["height"], size[1])
            self.assertIn("bảo mật", p.locator("#qc-up").inner_text())
        # it stays there when something else is broken too
        p = self.open("bad")
        self.set_status(p, "s.updates[0].available = 'v3.4.9'; s.updates[0].security = true")
        self.assertIn("v3.4.9", p.locator("#sec").inner_text()); self.assertGreaterEqual(p.locator("#sec").bounding_box()["height"], 44)

    def test_unmeasured_values_are_not_zero(self):
        p = self.open("ok")
        self.set_status(p, "for (const k in s.metrics) s.metrics[k] = null; s.immich.assets = null; S.history.disk = []")
        for part in (None, "system", "disk", "immich"):
            p.evaluate("x => App.select(x)", part); p.wait_for_timeout(60); text = p.locator("#app").inner_text()
            self.assertIn("chưa đo được", text.lower()); self.assertNotRegex(text, r"(?<!\d)0 GB"); self.assertNotRegex(text, r"\b0 ?%"); self.assertNotIn("NaN", text)

    def test_nights_by_pointer_and_keyboard(self):
        p = self.open("bad", more="#backup")
        n = p.locator("#nights"); self.assertEqual(n.get_attribute("role"), "slider")
        n.focus(); first = n.get_attribute("aria-valuetext"); self.assertIn("hỏng", first)
        p.keyboard.press("Home"); p.keyboard.press("ArrowRight"); p.wait_for_timeout(60)
        second = p.locator("#nights").get_attribute("aria-valuetext"); self.assertNotEqual(first, second); self.assertIn("đạt", second)
        self.assertIn(second, p.locator("#page").inner_text())
        # a redraw while reading must not throw the reader out
        self.set_status(p, "s.metrics.cpu_pct = 55")
        self.assertEqual(p.evaluate("document.activeElement.id"), "nights")
        self.assertEqual(p.locator("#nights").get_attribute("aria-valuetext"), second)
        p.evaluate("document.activeElement.blur()")
        n.scroll_into_view_if_needed(); box = n.bounding_box(); p.mouse.move(box["x"] + box["width"] - 2, box["y"] + box["height"] / 2); p.wait_for_timeout(60)
        self.assertIn("hỏng", p.locator(".nights-read").inner_text())

    def test_disk_scale_marks_20_gb(self):
        p = self.open("bad"); self.set_status(p, "s.issues = []"); p.evaluate("App.select('disk')"); p.wait_for_timeout(80)
        self.assertIn("20 GB", p.locator("#page .i-disk").inner_text())
        x = p.evaluate("(()=>{const a=document.querySelector('.need').getBoundingClientRect().x,b=document.querySelector('.i-disk .fill').getBoundingClientRect().right;return [a,b]})()")
        self.assertLess(x[1], x[0])

    def test_shortcuts_only_for_what_exists(self):
        p = self.open("ok"); p.click("#row-system")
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
        self.assertIn("3 things", p.locator("#head").inner_text())
        self.assertIn("Remote access", p.locator(".menu").inner_text())

    def test_phone_detail_and_back(self):
        p = self.open("bad", (390, 844))
        p.locator("#row-net").scroll_into_view_if_needed(); y = p.evaluate("scrollY"); self.assertGreater(y, 0)
        p.locator("#row-net").click(); p.wait_for_timeout(100)
        self.assertEqual(p.evaluate("scrollY"), 0); self.assertTrue(p.locator("#scene").is_visible()); self.assertEqual(p.locator(".menu").count(), 0)
        p.locator("#back").click(); p.wait_for_timeout(100)
        self.assertEqual(p.evaluate("[App.s.sel, document.activeElement.id]"), [None, "row-net"]); self.assertAlmostEqual(p.evaluate("scrollY"), y, delta=2)


    # ---------- language
    def test_language_follows_the_browser_until_one_is_chosen(self):
        lang = lambda p: p.evaluate("[App.s.lang, document.documentElement.lang]")
        for loc, want in (("vi-VN", "vi"), ("en-US", "en"), ("de-DE", "en")):
            with self.subTest(loc): self.assertEqual(lang(self.open("ok", locale=loc)), [want, want])
        self.assertEqual(lang(self.open("ok", more="&lang=vi", locale="en-US")), ["vi", "vi"])
        self.assertEqual(lang(self.open("ok", more="&lang=xx", locale="vi-VN")), ["vi", "vi"])
        p = self.open("ok", locale="en-US"); p.click("#row-settings"); p.click("#set-l-vi"); p.wait_for_timeout(60)
        p.reload(); p.wait_for_selector("#scene .hs", state="attached"); self.assertEqual(lang(p), ["vi", "vi"])

    def test_language_can_be_changed_before_settings_exist(self):
        for size in ((1440, 900), (390, 844)):
            for sc in ("pair", "setup"):
                with self.subTest(size=size, sc=sc):
                    p = self.open(sc, size, locale="en-US"); b = p.locator("#lang"); self.assertEqual(b.inner_text(), "Tiếng Việt")
                    box = b.bounding_box(); self.assertGreaterEqual(box["height"], 44); self.assertLess(box["y"] + box["height"], 200)
                    title = p.locator("#head h1").inner_text(); b.click(); p.wait_for_timeout(60)
                    self.assertNotEqual(p.locator("#head h1").inner_text(), title); self.assertEqual(p.locator("#lang").inner_text(), "English")

    def test_english_has_no_vietnamese_left(self):
        look = """() => [...document.querySelectorAll('#app, #dlg')].map(e => e.innerText).join(' ').replace('Tiếng Việt', '').match(/[^\\s]*[ăâđêôơưĂÂĐÊÔƠƯà-ỹÀ-Ỹ][^\\s]*/gu)"""
        for sc in ("ok", "patch", "warn", "bad", "update", "updatefail", "offline", "setup", "pair"):
            for view in ("home", "backup", "update", "settings", "log"):
                with self.subTest(sc=sc, view=view):
                    p = self.open(sc, more="#" + view, locale="en-US"); p.wait_for_timeout(150); self.assertIsNone(p.evaluate(look))

    # ---------- the Back button of the browser
    def test_browser_back_closes_what_is_open(self):
        for size in ((1440, 900), (390, 844)):
            with self.subTest(size=size):
                p = self.open("bad", size); start = p.evaluate("history.length")
                back = lambda: (p.evaluate("history.back()"), p.wait_for_timeout(200))
                now = lambda: p.evaluate("[App.s.view, App.s.sel, App.s.open]")
                p.click("#row-disk"); p.wait_for_timeout(100); self.assertEqual(now()[1], "disk"); back(); self.assertEqual(now(), ["home", None, None])
                p.click("#iss-DISK_FULL"); p.wait_for_timeout(100); back(); self.assertEqual(now(), ["home", None, None]); self.assertEqual(p.locator(".hero").count(), 1)
                # from a problem to its cause is one level, not two
                p.click("#iss-IMMICH_DOWN"); p.click("#iss-root"); p.wait_for_timeout(100); back(); self.assertEqual(now(), ["home", None, None])
                # a detail, then a page, then back twice
                p.click("#row-net"); p.click("#page [data-a='go:settings']"); p.wait_for_timeout(100); self.assertEqual(now()[0], "settings")
                p.click("#set-r-pin"); p.wait_for_timeout(100); back(); self.assertEqual(p.locator("#set-r-pin").count(), 1)
                back(); self.assertEqual(now(), ["home", "net", None]); back(); self.assertEqual(now(), ["home", None, None])
                # the buttons on the page leave nothing behind that Back would have to step over
                for _ in range(3): p.click("#row-disk"); p.wait_for_timeout(60); p.click("#back"); p.wait_for_timeout(150); self.assertEqual(now(), ["home", None, None])
                self.assertLessEqual(p.evaluate("history.length"), start + 1 + 2); self.assertIsNone(p.evaluate("history.state && history.state.izz || null"))
                # a job that was started from a problem stays on screen
                p.click("#iss-DISK_FULL"); p.click("#fix-DISK_FULL"); p.click("#plan-go"); p.wait_for_selector("#job"); p.wait_for_timeout(200); self.assertEqual(p.locator("#job").count(), 1)
                self.assertEqual(self.errors, [])

    def test_line_of_the_main_disk_ends_on_the_upper_left_bay(self):
        for sc, bay in (("ok", (.278, .409, .49, .605)), ("bad", (.278, .409, .49, .605))):      # the bay, in the picture; it never moves
            for size in ((1440, 900), (1100, 800), (820, 1180)):
                with self.subTest(sc=sc, size=size):
                    p = self.open(sc, size); p.wait_for_timeout(200)
                    x, y = p.evaluate("""() => { const b = document.querySelector('#hs-disk').getBoundingClientRect(), c = document.querySelector('.cam').getBoundingClientRect(), l = parseFloat(document.querySelector('#hs-disk').style.getPropertyValue('--l'));
                        return [(b.x + b.width / 2 - c.x) / c.width, (b.y - l - c.y) / c.height]; }""")
                    self.assertTrue(bay[0] < x < bay[1] and bay[2] < y < bay[3], (x, y))


if __name__ == "__main__":
    unittest.main()
