#!/usr/bin/env python3
"""Join web/ui into one HTML file.
   build_ui.py live OUT.html   the page served by the control panel
   build_ui.py demo OUT.html   the mockup with sample data"""
import base64, pathlib, re, sys
mode, out = sys.argv[1], pathlib.Path(sys.argv[2])
root = pathlib.Path(__file__).resolve().parent
b64 = lambda p: base64.b64encode(p.read_bytes()).decode()
fonts = []
for w in (300, 400, 500, 600):
    for sub, rng in (("vietnamese", "U+0102-0103,U+0110-0111,U+0128-0129,U+0168-0169,U+01A0-01A1,U+01AF-01B0,U+0300-0301,U+0303-0304,U+0308-0309,U+0323,U+0329,U+1EA0-1EF9,U+20AB"),
                     ("latin", "U+0000-00FF,U+0131,U+0152-0153,U+02BB-02BC,U+02C6,U+02DA,U+02DC,U+0304,U+0308,U+0329,U+2000-206F,U+20AC,U+2122,U+2191,U+2193,U+2212,U+2215,U+FEFF,U+FFFD")):
        f = root / "fonts" / f"be-vietnam-pro-{sub}-{w}-normal.woff2"
        fonts.append(f'@font-face{{font-family:"Be Vietnam Pro";font-weight:{w};font-display:swap;src:url(data:font/woff2;base64,{b64(f)}) format("woff2");unicode-range:{rng}}}')
css = "\n".join(fonts + [p.read_text() for p in sorted((root / "css").glob("*.css"))])
skip = {"live": "05-demo.js", "demo": "06-live.js"}[mode]
js = "\n".join(p.read_text() for p in sorted((root / "js").glob("*.js")) if p.name != skip)
def img(m):
    p = root / "img" / m.group(1)
    if not p.exists():
        print("missing image:", p.name, file=sys.stderr); return "data:,"
    return f"data:image/{p.suffix[1:]};base64,{b64(p)}"
css, js = (re.sub(r"@@img/([\w.-]+)@@", img, x) for x in (css, js))
assert "</script" not in js.lower()
html = f"""<!DOCTYPE html>
<html lang="vi"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="dark"><meta name="theme-color" content="#0B0A09"><title>izz-immich</title>
<style>
{css}
</style></head><body>
<script>
{js}
</script></body></html>
"""
if re.search(r"""(src|href)=["']https?://|url\(["']?https?://|@import""", html):
    sys.exit("the page must not load anything from the network")
out.write_text(html); print(f"{out} {len(html)//1024} KB ({mode})")
