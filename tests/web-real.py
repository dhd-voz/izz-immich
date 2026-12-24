#!/usr/bin/env python3
"""A real person's browser for tests/web-real.sh: real Chromium, one profile that is kept between calls, so
every call also proves that a paired device gets in again. Prints one JSON object. Run it as an ordinary user.

    web-real.py <profile dir> pair <code> <name>
    web-real.py <profile dir> status                    the status as the page has it
    web-real.py <profile dir> api GET|POST <path> [json]    a request with the token of the page
    web-real.py <profile dir> do <action> [--issue CODE | --view NAME] [--args JSON] [--pin PIN] [--no-wait] [--seconds N]
    web-real.py <profile dir> watch [--seconds N]       follow the running job to its end

"do" presses the button that carries data-a="start:<action>", reads the plan, confirms it and follows the job.
Nothing here depends on the layout: only on data-a, the ids of the plan dialog, and window.App.
"""
import argparse, json, os, sys, time
from playwright.sync_api import Error, sync_playwright

p = argparse.ArgumentParser()
p.add_argument("profile"); p.add_argument("verb"); p.add_argument("rest", nargs="*")
p.add_argument("--url", default="http://127.0.0.1:8686/"); p.add_argument("--issue"); p.add_argument("--view"); p.add_argument("--args")
p.add_argument("--pin"); p.add_argument("--no-wait", action="store_true"); p.add_argument("--seconds", type=int, default=900)
p.add_argument("--shots", default="")
a = p.parse_args()


class Bad(Exception):
    pass


def until(page, js, seconds, what):
    # Polling with evaluate(): wait_for_function needs eval, which the page's own policy forbids.
    end = time.time() + seconds
    while time.time() < end:
        if page.evaluate(f"!!({js})"):
            return
        page.wait_for_timeout(250)
    raise Bad(f"never true: {what}")


def shot(page, name):
    if a.shots:
        page.screenshot(path=os.path.join(a.shots, f"{int(time.time())}-{name}.png"))


def job(page):
    return page.evaluate("""() => { const j = App.s.job; return j && { id: j.job.id, action: j.job.action, state: j.job.state, steps: j.steps.map(s => [s.id, s.state]),
        measures: j.measures, result: j.result, log: j.log.slice(-15) }; }""")


def watch(page, since):
    was_offline = False
    end = time.time() + a.seconds
    while time.time() < end:
        was_offline |= page.evaluate("!!App.s.offline")
        j = job(page)
        if j and j["id"] != since and j["state"] != "running" and j["result"]:
            break
        if j and j["id"] != since and j["state"] == "interrupted":
            break
        page.wait_for_timeout(500)
    else:
        raise Bad("the job did not end: " + json.dumps(job(page), ensure_ascii=False))
    page.wait_for_timeout(500)
    shot(page, "job-" + j["action"])
    return j | {"page_was_offline": was_offline}


def press(page, action):
    args = json.loads(a.args or "{}")
    if a.view:
        page.evaluate("v => App.go(v)", a.view)
        page.wait_for_timeout(400)
    if a.issue:
        until(page, f"App.issue({json.dumps(a.issue)})", 120, a.issue + " on the page")
        page.evaluate("App.go('home')")
        page.wait_for_timeout(600)      # the new address arrives later and closes what is open
        page.evaluate("c => App.actions.issue(c)", a.issue)
    button = page.locator(f'[data-a="start:{action}"]:visible')
    if a.issue or a.view:
        # A part of the page may just be redrawing.
        for _ in range(40):
            if button.count():
                break
            page.wait_for_timeout(250)
        shot(page, "before-" + action)
        if not button.count():
            raise Bad(f"no button for {action}")
        button.first.click()
    else:
        page.evaluate("([x, y]) => { App.start(x, y); }", [action, args])


def do(page, action):
    before = (job(page) or {}).get("id")
    press(page, action)
    # Either a plan to confirm, or (risk low) the job at once, or a refusal in a dialog.
    end, plan = time.time() + 100, None
    while time.time() < end:
        if page.locator('[data-a="plan-go"]').count():
            plan = page.locator(".plan").inner_text()
            break
        j = job(page)
        if j and j["id"] != before:
            break
        if page.locator("#dlg[open]").count():
            shot(page, "refused-" + action)
            return {"refused": page.locator("#dlg").inner_text()}
        page.wait_for_timeout(100)
    else:
        raise Bad("neither a plan nor a job")
    if plan is not None:
        shot(page, "plan-" + action)
        if page.locator("#plan-read").count():
            page.locator("#plan-read").check()
        if page.locator("#plan-pin").count():
            if not a.pin:
                raise Bad("the page asks for a PIN")
            page.locator("#plan-pin").fill(a.pin)
        page.locator('[data-a="plan-go"]').click()
        end = time.time() + 100
        while (job(page) or {}).get("id") in (None, before):
            if page.locator("#plan-err").count() and page.locator("#plan-err").inner_text().strip():
                return {"plan": plan, "refused": page.locator("#plan-err").inner_text()}
            if page.locator("#dlg[open]").count() and not page.locator('[data-a="plan-go"]').count():
                return {"plan": plan, "refused": page.locator("#dlg").inner_text()}
            if time.time() > end:
                raise Bad("confirmed, but no job")
            page.wait_for_timeout(100)
    if a.no_wait:
        return {"plan": plan} | job(page)
    return {"plan": plan} | watch(page, before)


with sync_playwright() as pw:
    ctx = pw.chromium.launch_persistent_context(a.profile, viewport={"width": 1360, "height": 850}, locale="vi-VN")
    page = ctx.pages[0] if ctx.pages else ctx.new_page()
    faults, token = [], {}
    page.on("pageerror", lambda e: faults.append(str(e)))
    page.on("console", lambda m: faults.append(m.text) if "Content Security" in m.text else None)
    page.on("request", lambda r: token.update(t=r.headers["x-izz-csrf"]) if "x-izz-csrf" in r.headers else None)
    try:
        page.goto(a.url)
        until(page, "window.App && App.s.session", 30, "a session answer")
        if a.verb == "pair":
            page.evaluate("App.go('pair')")
            page.locator("#pair-code").fill(a.rest[0])
            page.locator("#pair-name").fill(a.rest[1])
            page.locator("#pair-go").click()
            for _ in range(80):
                if page.evaluate("App.s.session.paired") or page.locator("#pair-err").inner_text().strip():
                    break
                page.wait_for_timeout(250)
            out = {"session": page.evaluate("(({csrf, ...x}) => x)(App.s.session)"),
                   "error": page.locator("#pair-err").inner_text() if page.locator("#pair-err").count() else "",
                   "exportable": page.evaluate("""() => new Promise(ok => { const r = indexedDB.open('izz-immich', 1); r.onsuccess = () => {
                       const q = r.result.transaction('keys').objectStore('keys').get('device'); q.onsuccess = () => ok(q.result ? q.result.key.extractable : null); }; })"""),
                   "cookie_seen_by_scripts": "izz=" in page.evaluate("document.cookie")}
        elif a.verb == "session":
            out = {"session": page.evaluate("(({csrf, ...x}) => x)(App.s.session)")}
        else:
            until(page, "App.s.session.paired && App.s.status", 60, "paired, with a status")
            if a.verb == "status":
                out = page.evaluate("({ ...App.s.status, age_s: App.s.age, stale: App.s.stale })")
                shot(page, "status")
            elif a.verb == "api":
                out = page.evaluate("""async ([m, path, body, csrf]) => { const r = await fetch(path, { method: m, body: m === 'POST' ? body || '{}' : undefined,
                    headers: { 'X-Izz-Csrf': csrf, 'Content-Type': 'application/json' } }); return { status: r.status, body: await r.json() }; }""",
                                    [a.rest[0], a.rest[1], a.rest[2] if len(a.rest) > 2 else None, token["t"]])
            elif a.verb == "do":
                out = do(page, a.rest[0])
            elif a.verb == "watch":
                out = watch(page, None)
            else:
                raise Bad("unknown verb")
    except (Bad, Error) as e:
        shot(page, "error")
        out = {"error": str(e)[:1500]}
    out["page_faults"] = faults
    print(json.dumps(out, ensure_ascii=False))
    ctx.close()
sys.exit(1 if out.get("error") else 0)
