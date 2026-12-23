# Design: the machine is the interface

**Idea.** A car app shows the car, and everything is done on the car. Here the rendered home server stands in that place: phone (left), Immich board with the fan, drive bay, external backup disk (right). What is broken glows ember, on the part itself. Select it: the camera moves in and the right-hand panel shows cause, measurement and the fix. When nothing is wrong there is no colour at all.

**Mood.** Night garage: near-black warm ground, brushed graphite, light thin type, one ember. Quiet, precise, nothing decorative. References from the owner: the Tesla vehicle app (one large object, few words, round quick controls, lists with chevrons) and the CyFocus dashboard (warm charcoal, ember glow, instrument strip, hot spots). Take the attitude, never their logos, names, icons or layouts.

**Colour has one meaning.** Ember `--ember #FF5A1F` = "this needs your hand": critical issues and the one button that fixes them. `--amber #F2B24A` = warning. `--ok #9FE3C1` only for a tick after something was verified. Everything else is white at four strengths. Buttons that are not a fix are white or outlined. Colour never stands alone: always with a word or an icon.

| Token | Value |
|---|---|
| `--bg` | `#0B0A09` ground, `--bg-2 #131110` panel, `--bg-3 #1C1917` control, `--line #ffffff17` hairline |
| `--ink` | `#F5F2EF`, `--ink-2 #B9B2AB` (≥7:1), `--ink-3 #8E867F` (≥4.5:1, labels only) |
| radius | 14px panels and buttons, 999px round controls; nothing else |
| type | "Be Vietnam Pro" 300/400/500/600, embedded. Status line 300 at `clamp(34px,4.4vw,64px)`, tracking -0.035em. Numbers `tabular-nums`. Text ≥15px, labels ≥13px |

**Desktop (≥1100px), one screen, no page scroll at 1440x900:** left rail 208px (name, five links, language, technical details); stage in the middle with the status line top-left over the render, round quick controls under the object; right panel 400px, scrolls by itself; instrument strip along the bottom of the stage (free space, 30 backup nights, CPU, memory, temperature), divided by hairlines, not cards.
**Phone (390px):** status line, scene (object cropped to the machine, 4:3), round controls, list of issues, strip as a 2-column list; bottom bar with five entries; selecting an issue opens a full-height sheet from below.

**Motion.** Camera move 700ms `cubic-bezier(.2,.8,.2,1)`; ember breathes slowly (3.2s, opacity only); sheet 320ms; buttons press 1px. Nothing moves on scroll. `prefers-reduced-motion`: everything jumps, ember steady.

**Never:** cards inside cards, gradients on text, glass blur panels, violet, uppercase letter-spaced labels, emoji, English words where Vietnamese exists, dashes as pause marks in copy, captions under the picture.

**Copy.** Vietnamese first, plain words, short. A button names what will happen ("Dọn 23,7 GB"). An error says what happened, what is safe, what to do. Never "nguyên vẹn" unless it was measured.

**States every view must have:** normal, loading, empty, measurement old or connection lost ("Không rõ tình trạng", grey scene, time of the last measurement), job running, job failed, not paired, not installed.

**Scene geometry** (percent of the picture 1800x936): phone 10.2/58.6, net (between phone and box) 19/52, immich 36.7/39.6, disk 68.8/32.8, backup 87.9/54.5; box top-left corner 24.9/24.4. Pictures: `img/base.webp`, `img/disk.webp`, `img/board.webp`, `img/copy.webp` (ember light passes on black, `mix-blend-mode:screen`, same framing).
