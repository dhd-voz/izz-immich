# shellcheck shell=bash
# Telegram bot at the terminal: the real program runs as a user of its own and
# talks to a fake Telegram on 127.0.0.1. Only systemctl is fake.
echo "== telegram bot"
R45="$HERE/.."; U45="izzt4$$"; W45="izzw4$$"; B45="$T/bin45"; mkdir -p "$B45"
TOK45="123456789:AAsecretSECRETsecretSECRET_-12345678"

cat > "$B45/systemctl" <<'X'
#!/usr/bin/env bash
# One unit is real enough: izz-immich-telegram. Everything else is up.
a=(); now=false; for x in "$@"; do case "$x" in --now) now=true;; --quiet|--value) ;; *) a+=("$x");; esac; done
u="${!#}"; case "$u" in *telegram*) ;; *) exit 0 ;; esac
pid() { cat "$TT/tele.pid" 2>/dev/null; }
alive() { local p; p=$(pid); [ -n "$p" ] && grep -qE '^State:[[:space:]]+[^ZX]' "/proc/$p/status" 2>/dev/null; }
stop() { alive && kill "$(pid)" && for _ in $(seq 40); do alive || break; sleep .05; done; rm -f "$TT/tele.pid"; }
case "${a[0]}" in
  enable) touch "$TT/tele.on" ;;
  disable) rm -f "$TT/tele.on"; [ $now = false ] || stop ;;
  is-enabled) [ -e "$TT/tele.on" ] ;;
  is-active) alive ;;
  show) alive && pid || echo 0 ;;
  restart) stop; [ -s "$TT/state/telegram-token" ] || exit 0
    install -m 400 -o "$FAKE_TELE" "$TT/state/telegram-token" "$TT/cred"
    setsid setpriv --reuid "$FAKE_TELE" --regid "$FAKE_WEB" --clear-groups env -i PATH=/usr/bin:/bin IZZ_TELEGRAM_TEST_API="$IZZ_TELEGRAM_TEST_API" \
      python3 -I "$TT/opt/web/telegram_bot.py" run --state "$TT/tele" --status "$TT/run/status.json" --history "$TT/h.db" --jobs "$TT/jobs" --page "$TT/page" --token-file "$TT/cred" \
      </dev/null >"$TT/journal" 2>&1 3>&- 6>&- 7>&- &
    echo $! > "$TT/tele.pid" ;;
esac
X
cat > "$B45/tg.py" <<'X'
"""The fake Telegram of tests/py; writes its address to $TT/url, reads "<user> <text>" lines from $TT/say."""
import json, os, sys, time
sys.path.insert(0, sys.argv[1])
import test_telegram as t
d, s, n = os.environ["TT"], t.Fake(), 0
with open(d + "/url.new", "w") as f: f.write(s.url)
os.rename(d + "/url.new", d + "/url")
while True:
    time.sleep(0.05)
    if os.path.exists(d + "/say"):
        with open(d + "/say") as f: lines = f.read().splitlines()
        for x in lines[n:]:
            who, text = x.split(" ", 1); s.text(text, int(who), lang="en")
        n = len(lines)
    with open(d + "/sent.new", "w") as f: json.dump(s.sent, f)
    os.rename(d + "/sent.new", d + "/sent")
X
cat > "$B45/typist.py" <<'X'
"""typist.py <file> <cmd...>: like a person, types each answer after its question. File: question<TAB>answer.
The token is only in that file, so whatever shows it elsewhere is the tool's own fault."""
import os, pty, sys
with open(sys.argv[1]) as f: todo = [x.rstrip("\n").split("\t") for x in f]
pid, fd = pty.fork()
if pid == 0: os.execvp(sys.argv[2], sys.argv[2:])
seen = b""
while True:
    try: d = os.read(fd, 65536)
    except OSError: break
    if not d: break
    seen += d; sys.stdout.buffer.write(d); sys.stdout.buffer.flush()
    if todo and todo[0][0].encode() in seen: os.write(fd, todo.pop(0)[1].encode() + b"\n"); seen = b""
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
X
chmod 755 "$B45/systemctl"
useradd --system --no-create-home --shell /usr/sbin/nologin --user-group "$W45" && useradd --system --no-create-home --shell /usr/sbin/nologin --user-group "$U45"

box45() {
    fresh; mkdir -p "$TT/opt/releases/r/web" "$TT/run" "$TT/jobs" "$TT/units"; chmod 755 "$TT/run" "$TT/jobs"
    cp "$R45"/web/*.py "$TT/opt/releases/r/web/"; ln -s releases/r "$TT/opt/current"; ln -s current/web "$TT/opt/web"
    touch "$TT/units/izz-immich-telegram.service"
    python3 -c 'import sys, json, time; sys.path.insert(0, sys.argv[1]); import test_telegram as t; json.dump(t.status(time.time() + 30), open(sys.argv[2], "w"))' "$R45/tests/py" "$TT/run/status.json"
    chmod 644 "$TT/run/status.json"
    python3 "$B45/tg.py" "$R45/tests/py" >"$TT/tg.log" 2>&1 3>&- 6>&- 7>&- & TG45=$!
    for _ in $(seq 100); do [ -s "$TT/url" ] && break; sleep 0.05; done
    IZZ_TELEGRAM_TEST_API=$(cat "$TT/url"); export IZZ_TELEGRAM_TEST_API FAKE_TELE="$U45" FAKE_WEB="$W45"
    cat > "$TT/run.sh" <<X
source "$T/lib.sh"
for m in 00-api 50-web 60-selfupdate 85-telegram; do source "$R45/lib/\$m.sh"; done
WEB_ROOT="$TT/opt"; WEB_USER="$W45"; WEB_UNIT_DIR="$TT/units"; WEB_LOCK="$TT/web.lock"; WEB_PYTHON=$(command -v python3)
TELE_USER="$U45"; TELE_DIR="$TT/tele"; TELE_WAIT_SEC=15; TELE_PAIR_SEC=\${PAIR:-12}
state_set LANG_UI "\${L45:-vi}"
if [ "\$1" = fn ]; then shift; LANG_UI="\${L45:-vi}"; "\$@"; else tele_main "\$@"; fi
X
}
end45() { [ ! -s "$TT/tele.pid" ] || kill "$(cat "$TT/tele.pid")" 2>/dev/null; kill "$TG45" 2>/dev/null; wait "$TG45" 2>/dev/null; }
x45() { PATH="$B45:$PATH" timeout 100 setsid -w bash "$TT/run.sh" "$@" </dev/null 2>&1; echo "rc=$?"; }
tty45() { local a="$1"; shift; PATH="$B45:$PATH" timeout 100 python3 "$HERE/ptyrun.py" "$a" bash "$TT/run.sh" "$@" </dev/null 2>&1; echo "rc=$?"; }
sent45() { local i; for i in $(seq 60); do grep -qF -- "$1" "$TT/sent" 2>/dev/null && return 0; sleep 0.25; done; return 1; }

box45
o=$(x45 status); has "nothing connected: said so" "telegram setup" "$o"; has "and not a success" "rc=1" "$o"
has "status document: off" '{"enabled": false, "state": "off", "recipients": null, "last_sent_at": null}' "$(x45 fn tele_state_json)"
o=$(x45 setup); has "no terminal: no setup" "ssh -t" "$o"
o=$(tty45 '\n' setup); has "Enter at the privacy note changes nothing" "Không thay đổi gì" "$o"; has "the note says where messages go" "máy chủ của Telegram" "$o"; [ ! -e "$TT/state/telegram-token" ] && ok "no token stored" || bad "token stored"
o=$(tty45 "dongy\njunk\n${TOK45%?}x\n\n" setup); has "junk is not a token" "không phải token" "$o"; has "a refused token is named" "không nhận token" "$o"; [ ! -e "$TT/state/telegram-token" ] && ok "and none is stored" || bad "token stored"
# The whole way: token, start, code, a person writes to the bot.
( for _ in $(seq 200); do c=$(grep -oE '^ {4}[A-Z2-7]{5}-[A-Z2-7]{5}' "$TT/out" 2>/dev/null | tr -d ' '); [ -n "$c" ] && { echo "1001 /start $c" >> "$TT/say"; break; }; sleep 0.2; done ) &
ps45=$!; ( for _ in $(seq 60); do ps -eo args; sleep 0.1; done > "$TT/ps" ) &
printf "Gõ 'dongy'\tdongy\nDán token\t %s \n" "$TOK45" > "$TT/typed"
{ PAIR=40 PATH="$B45:$PATH" timeout 100 python3 "$B45/typist.py" "$TT/typed" bash "$TT/run.sh" setup </dev/null 2>&1; echo "rc=$?"; } > "$TT/out"; o=$(cat "$TT/out"); wait $ps45
has "setup and pairing succeed" "rc=0" "$o"; has "the bot is named" "@nha_minh_bot" "$o"; has "the link is offered" "https://t.me/nha_minh_bot?start=" "$o"
SEC45="${TOK45#*:}"
hasnt "the token is not echoed" "$SEC45" "$o"; hasnt "not in the log" "$SEC45" "$(cat "$TT/log")"; hasnt "not in the journal" "$SEC45" "$(cat "$TT/journal")"
hasnt "not in the list of processes" "$SEC45" "$(cat "$TT/ps")"; hasnt "not in the folder of the bot" "$SEC45" "$(cat "$TT"/tele/*.json)"
c=$(grep -oE '^ {4}[A-Z2-7]{5}-[A-Z2-7]{5}' "$TT/out" | tr -d ' '); hasnt "the code is not logged" "${c:-none}" "$(cat "$TT/log")"
[ "$(stat -c '%U %a' "$TT/state/telegram-token")" = "root 600" ] && ok "only root reads the token" || bad "token mode"
[ "$(stat -c '%U %a' "$TT/tele")" = "$U45 700" ] && ok "the bot's folder is its own" || bad "folder mode" "$(stat -c '%U %a' "$TT/tele")"
sent45 "Paired." && ok "the person gets a welcome in the language of their phone" || bad "no welcome" "$(cat "$TT/sent")"
echo "1001 /status" >> "$TT/say"; sent45 "Measured at" && ok "a question is answered" || bad "no answer" "$(cat "$TT/journal")"
o=$(x45 status); has "status is good" "rc=0" "$o"; has "one person" "Đã ghép: 1" "$o"
o=$(L45=en x45 status); has "English status" "connected to Telegram" "$o"; hasnt "without Vietnamese" "Đã" "$o"
o=$(x45 fn tele_state_json); has "status document: ok" '"enabled": true, "state": "ok", "recipients": 1' "$o"; hasnt "no ids in it" 1001 "$o"
mv "$TT/tele/people.json" "$TT/tele/people.keep"; mkfifo "$TT/tele/people.json"; t0=$SECONDS; o=$(x45 fn tele_state_json); rm -f "$TT/tele/people.json"; mv "$TT/tele/people.keep" "$TT/tele/people.json"
[ $((SECONDS - t0)) -lt 5 ] && has "a pipe in the bot's folder holds nobody up" '"recipients": null' "$o" || bad "a pipe held the status up" "$o"
o=$(x45 test); has "test message" "rc=0" "$o"
o=$(x45 summary 25:00); has "a wrong time is refused" "rc=1" "$o"; o=$(x45 summary 7:30); has "a time is accepted" "07:30" "$o"; has "and shown" "07:30" "$(x45 status)"
o=$(x45 notify backup on); has "choice stored" "rc=0" "$o"; o=$(x45 notify everything on); has "unknown choice refused" "rc=2" "$o"
o=$(x45 "$TOK45"); hasnt "a token given as an argument is not logged" "$SEC45" "$(cat "$TT/log")"; x45 summary "$TOK45" >/dev/null; hasnt "nor as a wrong argument" "$SEC45" "$(cat "$TT/log")"
o=$(PAIR=1 tty45 '\n' setup); has "setup with a working bot adds a person" "MÃ GHÉP" "$o"; hasnt "without asking for the token" "Dán token" "$o"
o=$(tty45 'token\n\n' setup); hasnt "or replaces the token when asked" "MÃ GHÉP" "$o"; has "after the same note" "máy chủ của Telegram" "$o"; has "the bot goes on" "rc=0" "$(x45 status)"
o=$(PAIR=1 x45 pair); has "nobody sends the code: said so" "rc=1" "$o"
o=$(x45 fn tele_after_install); has "after an upgrade the bot runs again" "bản mới" "$o"
o=$(x45 off); has "off" "rc=0" "$o"; has "status document: off again" '"state": "off"' "$(x45 fn tele_state_json)"; o=$(x45 fn tele_after_install); hasnt "an upgrade does not switch it on" "bản mới" "$o"
o=$(x45 on); has "on" "rc=0" "$o"
kill "$(cat "$TT/tele.pid")"; sleep 0.5; has "a dead service is not off" '"state": "stopped"' "$(x45 fn tele_state_json)"; x45 on >/dev/null
o=$(x45 unpair 7); has "wrong number refused" "rc=1" "$o"; o=$(x45 unpair 1); has "a person is removed" "rc=0" "$o"; has "nobody left" "Đã ghép: 0" "$(x45 status)"
o=$(tty45 '\n' remove); [ -s "$TT/state/telegram-token" ] && ok "Enter keeps the bot" || bad "removed"
o=$(tty45 'go\n' remove); [ ! -e "$TT/state/telegram-token" ] && [ ! -e "$TT/tele" ] && [ ! -e "$TT/tele.on" ] && ok "remove: token, people and folder are gone" || bad "left over" "$o$(ls -la "$TT/tele")"
end45
# The menu: offers a setup, and its texts work without a bot.
fresh; : > "$TT/run.sh"
o=$(run 'for m in 00-api 50-web 60-selfupdate 85-telegram; do source "'"$R45"'/lib/$m.sh"; done; WEB_ROOT="$TT/none"; telegram_menu; echo rc=$?'); has "menu without the control panel" "rc=1" "$o"
# A failing bot becomes an issue; the bot switched off does not.
pr45() { python3 -I - "$R45/lib/10-issues.sh" "$1" <<'P'
import json, re, sys
src = open(sys.argv[1]).read(); a = src.index("# ---- Telegram bot: a bot"); code = src[a:src.index("# ---- Root causes", a)]
got = []
env = {"json": json, "NOW": 10000, "fact": lambda n: sys.argv[2] or None, "guide": lambda *a: a, "T": lambda *a: a, "issue": lambda c, *a, **k: got.append(c), "unknown": lambda c, *a, **k: got.append(c + "_UNKNOWN")}
exec(code, env); print(got, (env["telegram"] or {}).get("state")); assert env["telegram"] is None or set(env["telegram"]) == {"enabled", "state", "recipients", "last_sent_at"}, env["telegram"]
P
}
has "revoked is an issue" "['TELEGRAM_FAILED'] revoked" "$(pr45 '{"state":"revoked"}')"; has "stopped is an issue" "['TELEGRAM_FAILED']" "$(pr45 '{"state":"stopped"}')"
has "a short outage is not" "[] offline" "$(pr45 '{"state":"offline","since":9000}')"; has "a long one is" "['TELEGRAM_FAILED']" "$(pr45 '{"state":"offline","since":100}')"
has "off is not" "[] off" "$(pr45 '{"state":"off"}')"; has "unreadable is unknown" "['TELEGRAM_FAILED_UNKNOWN'] unknown" "$(pr45 'x')"; has "no module: nothing" "[] None" "$(pr45 '')"
# ---- private networks are closed, except the name service in use (security review 2, N5)
fresh; mkdir -p "$TT/b"; printf '#!/bin/sh\nexit 0\n' > "$TT/b/systemctl"; chmod +x "$TT/b/systemctl"
dns45() { printf "$1" > "$TT/resolv"; run 'for m in 00-api 50-web 85-telegram; do . "'"$R45"'/lib/$m.sh"; done; PATH="$TT/b:$PATH"; WEB_UNIT_DIR="$TT/u"; TELE_RESOLV="$TT/resolv"; tele_dns_allow; echo "rc=$?"; grep -h IPAddress "$TT"/u/*/*.conf 2>/dev/null'; }
has "DNS of the home network is let through" "IPAddressAllow=192.168.1.1 fe80::1" "$(dns45 'search x\nnameserver 192.168.1.1\nnameserver fe80::1%%eth0\nnameserver 127.0.0.53\n')"
o=$(dns45 'nameserver 127.0.0.53\n'); has "back to systemd-resolved" "rc=0" "$o"; hasnt "and closed again" IPAddress "$o"
hasnt "a network instead of an address is ignored" IPAddress "$(dns45 'nameserver 0.0.0.0/0\nnameserver ::/0\nnameserver 0.0.0.0\nnameserver 127.0.0.1\nnameserver any\n')"
u=$(cat "$R45/web/units/izz-immich-telegram.service")
for x in "User=izz-tele" "RestrictAddressFamilies=AF_INET AF_INET6" "LoadCredential=telegram-token:" "CapabilityBoundingSet=" "ProtectSystem=strict" "NoNewPrivileges=yes"; do has "unit: $x" "$x" "$u"; done
unset IZZ_TELEGRAM_TEST_API FAKE_TELE FAKE_WEB
userdel "$U45" >/dev/null 2>&1; userdel "$W45" >/dev/null 2>&1
