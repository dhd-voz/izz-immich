# izz-immich v4.0 — contract between the parts

Everything here is binding. If a part needs a change, it says so in its report; it does not change the contract on its own.

## 1. Processes and rights

```
browser ── SSH tunnel / tailscale serve ──> izz-immich-web.service      user izz-web, 127.0.0.1:8686
                                               │ /run/izz-immich/helper.sock  (0660 root:izz-web, SO_PEERCRED uid check)
                                               ▼
                                            izz-immich-helper.service   root, fixed action list
                                               │ systemctl start izz-immich-job@<job id>.service
                                               ▼
                                            izz-immich-job@.service     root, runs: izz-immich api run <action> k=v...
izz-immich-web.socket         systemd holds 127.0.0.1:8686 and hands it to the page, also while the page restarts or is off
izz-immich-web-taken.service  runs when the socket cannot have the port: notes that all devices must pair again
izz-immich-collector.service  root, every 30 s: izz-immich api status -> /run/izz-immich/status.json
izz-immich-telegram.service   user izz-tele, reads status.json, history and job.json; outwards only, to api.telegram.org
```

| Path | Owner, mode | Content |
|---|---|---|
| `/usr/local/bin/izz-immich` | root 0755 | the release script (single file) |
| `/opt/izz-immich/web/` | root 0755 | `server.py helper.py collector.py ui/index.html` unpacked by `izz-immich web install` |
| `/run/izz-immich/status.json` | root:izz-web 0640 | Status, written atomically |
| `/var/lib/izz-immich-jobs/<id>/` | root:izz-web 0750 | `job.json`, `events.jsonl` (0640) |
| `/var/lib/izz-immich-history/history.db` | root:izz-web 0640 | SQLite, journal_mode=DELETE; web opens `mode=ro` |
| `/var/lib/izz-immich-web/` | izz-web 0700 | `web.db`: devices (cookie hashed, public key, address), used codes (hashed), activity. Sessions and challenges are only in memory |
| `/var/lib/izz-immich/telegram-token` | root 0600 | bot token; the bot gets a copy through `LoadCredential` |
| `/var/lib/izz-immich-telegram/` | izz-tele 0700 | paired people, settings, outbox and state of the bot; root goes there only as izz-tele |
| `/var/lib/izz-immich/` | root 0700 | existing state; `pin` (scrypt), `alerts.json` (0600) |

`izz-web` is a system user without shell, home, `docker` or `sudo` group. Python 3.12 standard library only. No CDN, no network request from the UI except to its own origin.

**The port is never given back while the panel is installed.** For a browser every program that answers on `127.0.0.1:8686` is this page: a tab of it that stays open, or a service worker it leaves, can use the key of the device when the real page is back. `izz-immich web off` therefore first withdraws the address in the tailnet and measures that nothing in Tailscale leads to the port, stops the helper, and restarts the page with `IZZ_WEB_OFF=1` (state `WEB_OFF=1`): a static notice without script or cookie, every `/api/` path answers 503 `OFF`. `web on` undoes that; pairings stay. If the port was not held for us (the socket failed, `web on` or `web install` finds another program or a free port), the command says so, does not start beside another program, and `server.py taken` writes `/var/lib/izz-immich-web/port-taken`; the next start removes every device and then the note. A change of port removes the devices paired on the old one, and is refused while the page is published. `web remove` frees the port and deletes the device list unless the person types otherwise.

Files that belong to other accounts (key files, cron) are read only when they are ordinary and at most 1 MB, with a time limit for each file and for the whole check; anything else is shown as "needs a look". Every mount uses `nosuid,nodev`; the fstab line that 3.x wrote for the backup disk gets both options when v4 is opened or the panel is installed (that exact line only, saved first, checked with `findmnt --verify`, put back on failure).

The Telegram bot cannot reach this machine or private networks (`IPAddressDeny`), except the name service in use, read from `/etc/resolv.conf` at each `telegram on`. Names of people and devices never contain a backslash. Text from logs and file names loses bytes that are not UTF-8 (`j_str`).

Text shown to people is always `{"vi": "...", "en": "..."}` (written **T** below). Times are epoch seconds.

## 2. Status JSON (`izz-immich api status`)

```json
{"schema":1,"measured_at":1798000000,"tool_version":"4.1.0","installed":true,
 "overall":"ok|warn|bad|unknown",
 "host":{"name":"","os":"Ubuntu 24.04","cpus":8,"ram_gb":32,"uptime_s":100},
 "parts":{"phone":{"state":"ok|warn|bad|off|unknown","fact":T},"net":{},"immich":{},"disk":{},"backup":{}},
 "metrics":{"cpu_pct":7,"ram_used_gb":5.1,"ram_total_gb":32,"temp_c":48,"disk_free_gb":214,"disk_total_gb":480,"backup_free_gb":900},
 "immich":{"version":"v3.4.3","assets":48212,"running":4,"required":4,"port":2283,"admin_exists":true},
 "backup":{"enabled":true,"disk_present":true,"last_ok_at":0,"next_at":0,"last_verify_at":0,"last_restoretest_at":0,"disk_label":"",
           "sets":[{"id":"20261223-031700","at":0,"version":"v3.4.3","assets":48212,"state":"ok|partial|failed"}]},
 "updates":[{"id":"immich|ubuntu|docker|tailscale|tool","current":"","available":"","checked":true,"security":true,"action":"immich.update"}],
 "issues":[Issue], "links":[{"id":"immich|tailscale|beszel|dockhand","url":""}],
 "disks":[{"uuid":"","label":"","size_gb":0,"free_gb":0,"fstype":"","use":"system|data|backup|free","ok_for":["data","backup"]}],
 "drives":[{"name":"nvme0n1","label":"","size_gb":0,"health":"ok|warn|bad|null","state":"ok|warn|bad|unknown"}],
 "telegram":{"enabled":true,"state":"ok","recipients":2,"last_sent_at":0},
 "pending":null}
```
`immich.admin_exists`: `false` on a new installation without an administrator, `null` when it could not be measured. A new installation is not `DB_LOOKS_EMPTY`; in doubt (photo files on disk, a backup that may hold photos, accounts seen earlier) the issue is reported.
`backup.last_verify_at`, `backup.last_restoretest_at`: epoch or `null`, from the state keys `BACKUP_LAST_VERIFY` and `BACKUP_LAST_RESTORETEST`.
`updates` always has the five entries. `available:null` means no newer version, but only when `checked` is `true`; `checked:false` means it could not be measured. `current:null` with `checked:true`: not installed. `action:null`: shown, no button (for example an Immich major this tool does not support yet). For `ubuntu`, `available` is a phrase in the tool's language ("4 bản vá").
`ubuntu`, `docker` and `tailscale` have `action:"system.update"` when `available` is set; it is started with `what=<id>`. `ubuntu` counts neither Docker nor Tailscale, but installs them too when they wait, like `apt upgrade`; the plan then says so. While Ubuntu packages wait, `PATCHES_PENDING` offers the same action, otherwise its guide. For Immich v3.4.3 or later a v4 release has the button too (`immich.update`); a newer version of the running major comes first.
`pending`: `null` or `{"workflow":"setup|repair|migrate","needs_reboot":true,"SETUP_DISK":"","SETUP_BACKUP":"","SETUP_REMOTE":""}`; the last three are the saved answers of an unfinished setup, or `null`.
`disks`: on the system disk only the `/` entry has `ok_for:["data"]` (the choice `system`); its other partitions have none.
`drives`: the physical disks inside the server in the order of the bays, the main disk first; `null` when they could not be measured. The registered backup disk is not listed, a USB disk or memory card only when the system or the data is on it. `health` is what the disk says about itself (`smartctl`, read in the background once an hour, never waking a sleeping disk), `null` when that is not known. `state` is the light: `health`, or `ok` when it is not known (`unknown` for a disk that had trouble and has not answered since the restart); for the first disk also its space, mounts and the database.
While an update is unverified, `updates[immich].available` is its target and `UPDATE_UNVERIFIED` offers `immich.update` with that version: it only verifies, or updates again when the new version was never started (stage `prepared`). When the running version fits neither, there is a guide to Repair and `updates[immich].action` is `null`; it is also `null` while data is missing.
`telegram`: `enabled` is `false` without a bot or when it is switched off. `state`: `ok` works, `off` not switched on; every other value means a problem: `waiting` (nobody paired yet), `offline`, `revoked` (token refused), `conflict` (another program uses the token), `stopped` (service not running), `unknown`. `recipients` is the number of paired people, `last_sent_at` an epoch; both are `null` when not known. No names, no ids, no token. The page only names commands (`sudo izz-immich telegram setup|test|status|off`); the bot is set up at the terminal, and `setup` with a working bot adds a person. `revoked`, `conflict`, `stopped` and more than an hour of `offline` also give the issue `TELEGRAM_FAILED`.
A value that could not be measured is `null`, never 0. `overall` is `unknown` when Docker or Immich state could not be measured.

**Issue**
```json
{"code":"IMMICH_DOWN","severity":"critical|warning|info","part":"phone|net|immich|disk|backup|system",
 "title":T,"summary":T,"why":T,"evidence":[{"label":T,"value":"exited (1)"}],
 "blocked_by":["DISK_FULL"],
 "action":{"id":"immich.start","args":{},"label":T,"risk":"low|medium|high"},
 "guide":{"text":T,"command":"sudo izz-immich"},
 "security":false,"tech":"raw lines"}
```
`action` or `guide` may be null, not both. Values in `args` are always strings. A root cause is listed before what it causes. A detector that cannot measure returns an issue with `severity:"info"` and code suffix `_UNKNOWN`; it never stays silent.

Codes: DOCKER_DOWN, IMMICH_DOWN, IMMICH_PARTIAL, IMMICH_NO_ANSWER, RESTART_LOOP, DISK_FULL (<5 GB), DISK_LOW (<20 GB), DISK_FAILING (the disk reports its failure or no longer answers), DISK_WARNING (unreadable sectors, new media errors, below the maker's limit, worn out, too hot), DB_LOOKS_EMPTY, DB_MISSING, DATA_MOUNT_MISSING, RESTORE_INTERRUPTED, UPDATE_UNVERIFIED, UPDATE_SECURITY, BACKUP_OFF, BACKUP_DISK_OFFLINE, BACKUP_FAILED, BACKUP_PARTIAL, BACKUP_STALE, BACKUP_TIMER_OFF, BACKUP_DISK_LOW, BACKUP_DISK_FAILING, BACKUP_DISK_WARNING, BACKUP_SUSPECT, BACKUP_CORRUPT, BACKUP_OFFLINE_OLD, LAN_EXPOSED, FIREWALL_DRIFT, TAILSCALE_DOWN, TAILSCALE_KEY_EXPIRING, SERVE_MISMATCH, GPU_UNAVAILABLE, REBOOT_REQUIRED, PATCHES_PENDING, SIGNS_OF_INTRUSION, TELEGRAM_FAILED.

**Telegram bot** (`web/telegram_bot.py`, `lib/85-telegram.sh`). It only looks: it has no command that changes anything and no Unix sockets, so neither `helper.sock` nor `docker.sock`. It alone sends to Telegram; the collector sends to ntfy only, and both use the same rules (`collector.Alerter`). It answers only people paired with a one-time code from the terminal, in their private chat; everybody else, and every group, gets no answer. Messages consist of sentences in its source, numbers, versions and the tailnet address of the page; no text of the status document is passed on. A new issue code needs an entry in `collector.SENTENCES` and in `telegram_bot.EXPLAIN`. Command names are English (`/status`), the Vietnamese ones are aliases; every person has a language of their own.

## 3. Actions

| id | risk | args | does |
|---|---|---|---|
| `docker.start` | low | | start the daemon |
| `immich.start` | low | | start missing services, same version |
| `immich.repair` | medium | | recreate containers, same version |
| `disk.clean` | medium | `items=images,journal,apt` | free space; never photos, database, backups |
| `data.mount` | medium | | stop Immich, mount the data disk by UUID, start |
| `backup.run` | low | | run a backup now |
| `backup.mount` | low | | mount the registered backup disk |
| `backup.timer` | low | | re-enable the nightly timer |
| `backup.setup` | high | `disk=<UUID>` | nightly backup on an already formatted free disk |
| `backup.verify` | low | | re-read and hash the backup |
| `backup.restoretest` | low | | load the newest dump into a throw-away database |
| `immich.update` | high | `version=vX.Y.Z` | backup, then update |
| `immich.setup` | high | `disk=<UUID or system>`, `backup=<UUID or later>`, `remote=tailscale or none` | first installation |
| `tailscale.up` | low | | sign-in link as a `link` event |
| `tailscale.serve` | medium | | HTTPS address for Immich |
| `system.update` | high | `what=ubuntu` or `docker` or `tailscale` | install waiting packages; never removes one, never changes the Ubuntu release, never restarts the machine |
| `tool.update` | high | `version=X.Y.Z` | signed izz-immich release only |

There is no action for: restore, delete, format, downgrade, firewall, free-form paths or commands. The page shows the terminal command instead.

`izz-immich api plan <action> [k=v]` → Plan `{"action","risk","title":T,"changes":[T],"warnings":[T],"minutes":5}` or `{"error":"CODE","message":T}`.
`izz-immich api run <action> [k=v]` → events, one JSON per line; exit 0 only when verified. Helpers are in `lib/00-api.sh`.

Events: `steps` (`steps:[{id,title:T,check:T}]`, always first), `step` (`id`, `state: run|ok|fail`), `progress` (`id,done,total,unit`; `system.update` counts in `packages`), `log` (`line`), `measure` (`label:T,before,after`), `no_return` (`id`), `link` (`url,title:T`), `result` (`state: succeeded|verify_failed|failed|needs_reboot`, `title:T`, `detail:T`, always last). All carry `t`.

## 4. Helper socket (newline-delimited JSON, one request per connection)

| Request | Answer |
|---|---|
| `{"op":"plan","action","args","device"}` | `{"ok":true,"plan_id","expires_at","plan":Plan}`; plan ids are random, single use, 5 minutes |
| `{"op":"run","plan_id","pin":"......"}` | `{"ok":true,"job_id"}`; `pin` is required for risk `high`; checked here, not in the web process |
| `{"op":"pin.status"}` | `{"ok":true,"set":true,"locked_until":0}` |
| `{"op":"pin.check","pin":"......"}` | `{"ok":true}` or a `PIN_*` error; wrong tries count together with those of `run` |
| any failure | `{"ok":false,"error":"CODE","message":T}` |

A PIN cannot be set through the socket, not even the first one: that happens only at the terminal of the server (`sudo izz-immich web install` or `web pin-reset`, which run `helper.py set-pin <state dir>` as root with the PIN on standard input).

PIN: exactly 6 digits; all-equal and sequential PINs are rejected; scrypt; 5 wrong tries lock for 15 minutes, doubling.
`job.json`: `{"id","action","args","device","title":T,"risk","state":"running|succeeded|verify_failed|failed|interrupted|needs_reboot","started_at","ended_at"}`. One job at a time. After a reboot a `running` job without a live unit becomes `interrupted` and is never restarted by itself.

## 5. HTTP API (JSON; every POST needs a matching `Origin` and, except `pair` and `session`, the header `X-Izz-Csrf`)

| Method, path | Answer |
|---|---|
| `GET /api/session` | `{"paired":true,"csrf","device":{"id","name"},"pin_set":true}` with a valid token; `{"paired":false,"challenge","device":{"id"}}` with only the cookie; else `{"paired":false}` |
| `POST /api/session` `{"challenge","signature"}` | the first answer above, or 401 |
| `POST /api/pair` `{"code","device","key"}` | sets the cookie, answers like a session; code from `sudo izz-immich web pair` |
| `GET /api/status` | Status + `"age_s"` |
| `GET /api/history?days=30` | `{"disk":[[t,free_gb]],"nights":[{"date":"2026-12-23","state":"ok|partial|failed|none"}],"cpu":[[t,pct]]}` |
| `GET /api/jobs/current` | `{"job":Job|null}` |
| `GET /api/jobs/<id>?offset=0` | `{"job":Job,"events":[...],"next":1234}` |
| `POST /api/plan` `{"action","args"}` | `{"plan_id","expires_at","plan"}` |
| `POST /api/run` `{"plan_id","pin"}` | `{"job_id"}` |
| `GET /api/devices`, `POST /api/devices/revoke` `{"id","pin"}` (`pin` for every device but the own one) | `{"devices":[{"id","name","last_seen","current"}]}` |
| `GET /api/activity` | `{"items":[{"at","device","title":T,"state"}]}` |
| `POST /api/logout` | |

Errors: `{"error":"CODE","message":T}` with 400, 401 (not paired), 403 (CSRF/origin/PIN), 409 (busy), 421 (unknown Host), 429 (locked, too many requests), 503 (no measurement yet, busy).

**Who is a paired device.** While pairing the browser makes an ECDSA P-256 key pair with WebCrypto, private key not exportable, kept in IndexedDB (`izz-immich`, store `keys`, entry `device` = `{id,key}`). `key` is the public key: uncompressed point, 65 bytes, base64url without padding. A browser that cannot do this is refused (`NO_WEBCRYPTO`, made by the page); there is no weaker way in. To open a session it signs, with SHA-256, the UTF-8 text

```
izz-immich session 1\n<origin>\n<device id>\n<challenge>
```

`signature` is r and s, 64 bytes, base64url. A challenge is random, works once, for one device, for 60 seconds, and ends when the server restarts. A device is valid only at the origin where it was paired: another port, `localhost` instead of `127.0.0.1`, or a new tailnet name means pairing again.

**How long.** A device stays paired for 30 days after its last visit, and each visit starts the 30 days again; nobody has to type anything in between. So whoever holds an unlocked paired device can look at everything and start low and medium risk actions. The PIN guards risk `high` and the removal of other devices. A token (`csrf`) ends after 15 quiet minutes and with every restart of the server.

**Limits.** A wrong code never cancels the code; the right code passes whatever the limit says. Wrong codes, challenges and signatures are counted per address: the tailnet address reported by tailscaled, else "local" (all tunnels and programs of the server together); never per device, or a stolen cookie could use up the share of its owner. One caller (a paired device, else an address) gets 8 answers at the same time, all unpaired ones together 16 of 32. When all places are taken, the connection that has been silent for longest is closed.

**Secrets.** Every text in every answer passes the secret rules of `redact_report` (values of password, token, key, cookie; user parts of URLs; share links). Addresses and host names stay. This is the second layer: the tool must not print secrets.

## 6. Bash modules (`lib/*.sh`)

Loaded after `izz-immich.sh`, so they may use and must reuse its functions. Prefix by topic (`iss_`, `act_`, `flow_`, `bk_`, `web_`, `sec_`). No top-level side effects except `api_register` lines. `set -u` is on. No whiptail, no `/dev/tty`, no `eval`. English comments that say why. Every step has an independent check; a zero exit code is not proof.

## 7. UI (`web/ui`)

`css/*.css` and `js/*.js` are concatenated in name order into one `index.html`. Two data sources with the same interface: `05-demo.js` (sample scenarios, for the mockup) and `06-live.js` (HTTP API). Views never know which one is active.

```js
App.t(vi, en)            App.T({vi,en})           App.esc(s)      App.ic(name, size)
App.num(x, digits)       App.gb(x)                App.ago(sec)    App.clock(epoch)   App.date(epoch)
App.s                    // {status, age, stale, offline, session, history, job:{job,events}|null, view, sel, tech, lang}
App.view(name, {title(){}, render(){return html}, mounted(el){}, wide:true|false, part:'backup'|null})
                         // every view is drawn in #page (the column); part selects that part in the scene; back(){return [id, action, label]} gives a view its own way back
App.region(id, fn)       // html for #head #controls #dock, redrawn only when it changed 
App.onRender(fn)         // for elements that keep their own DOM (#scene)
App.issueOfPart(name)    App.unknown()            App.busy()
App.newJob(job)          App.applyEvents(j, events)   // S.job = {job, steps:[{id,title,check,state}], progress:{id:event}, links, measures, log, noReturn, result}
App.on('name', (arg, el, ev) => {})       // <button data-a="name:arg">
App.go(view)             App.select(part|null)    App.render()
App.toast(text)          App.dialog({title, body, actions:[{label, a, kind}]})   App.closeDialog()
App.issues()             App.issue(code)          App.part(name)
App.start(action, args)  // plan -> confirm by risk -> run; the only way to start work (js/21-jobs.js)
App.data.{init, refresh, history, plan, run, pinCheck, pair, devices, revoke, activity, logout}   // promises
                         // revoke(id, pin); pinCheck() asks again whether a PIN exists: it is only set at the terminal
```
`App.sel` drives the scene: selecting a part moves the camera to it. Never insert text from the server with innerHTML without `App.esc`.

Page skeleton (made by the core): `#demo`, `#app > main#stage(#head #scene #controls) + section#page + nav#dock`, `#dlg`, `#toast`, `#say`. `<html>` carries `data-view`, `data-wide`, `data-mood` (ok|warn|bad|unknown), `data-sel`. Images in css/js: `@@img/server.webp@@`. `App.dash()` draws the overview and `App.trend(metric)` one curve (js/12-dash.js). Rejected promises carry `.code` and `.text` (T). Build: `python3 web/ui/build_ui.py demo out.html`; situations `?s=ok|patch|warn|bad|update|updatefail|offline|setup|pair&speed=10#home`. Views: `home`, `backup`, `update`, `settings`, `log`, `setup`, `pair`; `home` is registered by 11-overview.js, which shows `setup` when `status.installed` is false and `pair` when `session.paired` is false.

Job records: when a job cannot be recorded before it starts, the helper refuses with `NO_SPACE` (disk or quota full) or `JOB_NOT_RECORDED` (any other write error); nothing has run. `izz-immich web review` shows changes since the security baseline and saves a new one after the owner agrees; `web install` saves the first.
