# Design: the machine is the interface

**Idea.** A car app shows the car, and everything is done on the car; the numbers and curves stand beside it. Here the rendered home server stands in that place: a server with four bays and a flat lid, the backup disk on top of it, the phone at its side. What is wrong shows on the part itself: the light of that disk or of the server turns amber or red; the bays never move. Press a part or an instrument: the camera moves in and the wide side shows the detail.

**Mood.** Studio at night: neutral dark grey, brushed metal, white light. Quiet, precise, nothing decorative. Take the attitude of a car app, never the logos, names, icons or layouts of a maker. The server always has four bays; the number of lit bays is the number of disks in it (at most four are shown; the last one then shows the worst of the rest).

**Colour has one meaning.** Ember `--ember #FF5A1F` (text: `--ember-soft #FF8A5C`) = "this needs your hand": critical problems and the one button that fixes them. `--amber #F2B24A` = warning. `--ok #3FCF7F` = the battery, good nights and a tick after something was verified. Everything else is white at three strengths. The lights on the machine follow the usual code of a NAS: green `#46EB78` works, amber `#FFC83C` needs a look, red `#FF323E` is broken, dark = no disk. Buttons that are not a critical fix are white or grey. Colour never stands alone: always with a word.

| Token | Value |
|---|---|
| `--bg` | `#141517` column; scene and phone ground `--ground`, a radial gradient `#33363b` to `#141517` |
| `--ink` | `#fff`, `--ink-2 #c9ccd1`, `--ink-3 #a3a6ac` |
| radius | 14px buttons, pills and dialogs, full circle for round controls |
| type | "Be Vietnam Pro" 400/500/600, embedded. Name 34px/600 (phone 28), line title 17px/500, second line 14.5px. Numbers `tabular-nums` |

**Desktop (≥1100px), one screen, no page scroll:** the machine takes about a third on the left (name, state sentence, battery, picture, four round controls of 62px); the other two thirds are for reading and pressing. The overview opens with one large curve (free space or CPU; 24 hours, 7 or 30 days; read by pointer, finger or arrow keys; dotted forecast), then three dials, the 30 nights, and a surface for each part. A dock below holds the five pages and three live values. A page or detail keeps the picture on the left and is at most 760px wide.
**One column (<1100px):** name, battery, sentence, picture, controls, instruments; the dock is fixed at the bottom edge.
**A problem:** the sentence turns orange, the part is named on the picture, then ONE big button for the root cause above the instruments, then the other problems in order. A critical problem takes the place of the round controls. **A job:** its steps stand where the button was; the name on the part shows the progress; a bar above the dock follows while another page is open.

**Motion.** Camera 650ms `cubic-bezier(.2,.8,.2,1)`; change of picture 300ms; detail slides 14px in 220ms; the light on a working part breathes (2.6s). `prefers-reduced-motion`: everything jumps.

**Measured values.** No value, no needle, no arc, no zero: "chưa đo được". A forecast needs at least 7 days of measurements.

**Never:** cards inside cards, gradients on text, glass blur panels, violet, uppercase letter-spaced labels, emoji, English words where Vietnamese exists, dashes as pause marks in copy, captions under the picture.

**Copy.** Two languages, each written as a native speaker would say it, never word for word. The browser decides which one is shown (Vietnamese if it is among its languages, else English) until the reader chooses. No words in the pictures. Plain words, short. A button names what will happen ("Dọn 23,7 GB"). An error says what happened, what is safe, what to do. Never "nguyên vẹn" unless it was measured.

**States every view must have:** normal, loading, empty, measurement old or connection lost ("Không rõ tình trạng", grey scene, time of the last measurement), job running, job failed, not paired, not installed.

**Scene picture** `server.webp` (1210x832, with alpha, from `docs/scene/`): one frame with everything, without any light. The lights are drawn on top as an SVG (`LAMPS` in `10-scene.js`): the strip of the server shows the worst state of disk, Immich and system; the first bay is the main disk; the backup disk has its own strip and light, and its problems never colour the server. Backup off: both dark. Backup disk not found: strip amber, light dark. Nothing known: all dark. Each part is a button; its name is hidden while all is well (hover and focus show it) and stays when it needs a look.
