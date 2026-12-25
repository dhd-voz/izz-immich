# Design: the machine is the interface

**Idea.** A car app shows the car, and everything is done on the car. Here the rendered home server stands in that place: phone (left), server with four bays (middle), backup disk (right). What is wrong shows on the part itself: the light of that disk or of the server turns amber or red; the bays never move. Press a part or a line of the list: the camera moves in and the column shows the detail.

**Mood.** Studio at night: neutral dark grey, brushed metal, white light. Quiet, precise, nothing decorative. Take the attitude of a car app, never the logos, names, icons or layouts of a maker. The server always has four bays; the number of lit bays is the number of disks in it (at most four are shown; the last one then shows the worst of the rest).

**Colour has one meaning.** Ember `--ember #FF5A1F` (text: `--ember-soft #FF8A5C`) = "this needs your hand": critical problems and the one button that fixes them. `--amber #F2B24A` = warning. `--ok #3FCF7F` = the battery, good nights and a tick after something was verified. Everything else is white at three strengths. The lights on the machine follow the usual code of a NAS: green `#46EB78` works, amber `#FFC83C` needs a look, red `#FF323E` is broken, dark = no disk. Buttons that are not a critical fix are white or grey. Colour never stands alone: always with a word.

| Token | Value |
|---|---|
| `--bg` | `#141517` column; scene and phone ground `--ground`, a radial gradient `#33363b` to `#141517` |
| `--ink` | `#fff`, `--ink-2 #c9ccd1`, `--ink-3 #a3a6ac` |
| radius | 14px buttons, pills and dialogs, full circle for round controls |
| type | "Be Vietnam Pro" 400/500/600, embedded. Name 34px/600 (phone 28), line title 17px/500, second line 14.5px. Numbers `tabular-nums` |

**Desktop (≥1100px), one screen, no page scroll:** column 430px (padding 34): name, state sentence, battery with the free space, four round controls (62px), list of seven lines. The scene fills the rest, with four pills that can be pressed. A detail replaces the column (way back on top); the scene stays, moves to the part and fades the others.
**One column (<1100px):** name, battery, sentence, scene, controls, list. From 700px the scene shows everything with pills; below that only the server, or the backup disk when that is the one with the problem, and the list names the parts. No bottom bar, no sheet.
**A problem:** the sentence turns orange, then ONE big button for the root cause, then the other problems in order. A critical problem takes the place of the round controls. **A job:** its steps stand where the button was; the pill of the part shows the progress; a bar at the bottom follows while another page is open.

**Motion.** Camera 650ms `cubic-bezier(.2,.8,.2,1)`; change of picture 300ms; detail slides 14px in 220ms; the light on a working part breathes (2.6s). `prefers-reduced-motion`: everything jumps.

**Never:** cards inside cards, gradients on text, glass blur panels, violet, uppercase letter-spaced labels, emoji, English words where Vietnamese exists, dashes as pause marks in copy, captions under the picture.

**Copy.** Two languages, each written as a native speaker would say it, never word for word. The browser decides which one is shown (Vietnamese if it is among its languages, else English) until the reader chooses. No words in the pictures. Plain words, short. A button names what will happen ("Dọn 23,7 GB"). An error says what happened, what is safe, what to do. Never "nguyên vẹn" unless it was measured.

**States every view must have:** normal, loading, empty, measurement old or connection lost ("Không rõ tình trạng", grey scene, time of the last measurement), job running, job failed, not paired, not installed.

**Scene pictures** (one 1800x1012 frame, in percent): pills phone 11.6/33.4, Immich 46.2/37, disk 33.6/56, backup 85.4/51.8. The frame is cut into two halves that fade into each other between 70% and 71.5%: `nas.webp` (left) and `copy.webp` (right), both without any light, drawn with `mix-blend-mode:plus-lighter` so that their sum is exact. No cable joins them. The lights are drawn on top as an SVG (`LAMPS` in `10-scene.js`): the strip of the server shows the worst state of disk, Immich and system; the first bay is the main disk; the backup disk has its own strip and light, and its problems never colour the server. Backup off: both dark. Backup disk not found: strip amber, light dark. Nothing known: all dark.
