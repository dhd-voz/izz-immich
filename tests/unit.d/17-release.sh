# shellcheck shell=bash
# Release build, control panel installer, signature, self-update. A REAL release
# is built from a small tree with private paths, then run as a program. Only
# systemctl, tailscale and the download are fake; page, port, user are real.
echo "== release, control panel, self-update"
R17="$HERE/.."
U17="izzw$$"
P17=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
B17="$T/bin17"; mkdir -p "$B17"

cat > "$B17/systemctl" <<'X'
#!/usr/bin/env bash
# Remembers units in $TT/sys; the page is really started, as the web user.
S="$TT/sys"; mkdir -p "$S"; echo "$*" >> "$S/log"
a=(); for x in "$@"; do case "$x" in --quiet|--now|--value|--plain|--no-legend) ;; *) a+=("$x");; esac; done
now=false; case " $* " in *" --now "*) now=true;; esac
u="${a[1]:-none}"; [ "${a[0]:-}" = show ] && u="${!#}"; u="${u%.service}"
# Nobody collects dead children here, so a zombie has to count as gone.
alive() { [ -n "$1" ] && grep -qE '^State:[[:space:]]+[^ZX]' "/proc/$1/status" 2>/dev/null; }
pid() { cat "$S/$u.pid" 2>/dev/null; }
stop() { local p; p=$(pid); if [ -n "$p" ]; then kill "$p" 2>/dev/null; for _ in $(seq 40); do alive "$p" || break; sleep .05; done; fi; rm -f -- "${S:?}/${u:?}.pid"; }
# The socket unit: only remembered; the fake page opens the port by itself.
case "${a[0]:-} ${a[*]: -1}" in *" izz-immich-web.socket"|"stop "*)
  k="$S/web.socket"
  case "${a[0]}" in
    enable) [ -e "$TT/units/$u" ]; exit ;;
    start) [ -z "${FAKE_SOCKET_FAILS:-}" ] && touch "$k"; exit ;;
    disable) [ $now = false ] || rm -f -- "${k:?}"; exit 0 ;;
    is-active) [ -e "$k" ]; exit ;;
    show) l=$(cat "$TT/units/$u" "$TT/units/$u.d/"*.conf 2>/dev/null | sed -n 's/^ListenStream=//p' | tail -1); echo "$l (Stream)"; exit ;;
    stop) for u in "${a[@]:1}"; do case "$u" in *.socket) rm -f -- "${k:?}" ;; *) u="${u%.service}"; stop ;; esac; done; exit 0 ;;
  esac ;;
esac
case "${a[0]:-}" in
  daemon-reload) ;;
  enable)  [ -e "$TT/units/$u.service" ] || exit 1; touch "$S/$u.on" ;;
  disable) rm -f -- "${S:?}/${u:?}.on"; [ $now = false ] || stop ;;
  is-enabled) [ -e "$S/$u.on" ] ;;
  is-active)  p=$(pid) && alive "$p" ;;
  restart) stop
     if [ "$u" = izz-immich-web ]; then
         e=(); while IFS= read -r l; do e+=("${l#Environment=}"); done < <(grep '^Environment=' "$TT/units/izz-immich-web.service.d/izz-immich.conf" 2>/dev/null)
         id=$(id -u "$FAKE_WEB_USER"); gid=$(id -g "$FAKE_WEB_USER"); [ -n "${FAKE_AS_ROOT:-}" ] && id=0
         setsid env "${e[@]}" setpriv --reuid "$id" --regid "$gid" --clear-groups python3 -I "$TT/opt/web/server.py" </dev/null >/dev/null 2>&1 3>&- 6>&- 7>&- &
     else
         setsid sleep 300 </dev/null >/dev/null 2>&1 3>&- 6>&- 7>&- &
         [ "$u" = izz-immich-collector ] && echo "{\"measured_at\":$(date +%s)}" > "$TT/run/status.json"
     fi
     echo $! > "$S/$u.pid" ;;
  show) p=$(pid); alive "$p" && echo "$p" || echo 0 ;;
  list-units) [ -z "${FAKE_JOB:-}" ] || echo "izz-immich-job@x.service loaded active" ;;
esac
X
cat > "$B17/tailscale" <<'X'
#!/usr/bin/env bash
f="$TT/serve.json"; [ -f "$f" ] || echo '{}' > "$f"
case "$*" in
  "serve status --json") [ -z "${FAKE_TS_DOWN:-}" ] && cat "$f" ;;
  "status --json") echo '{"Self":{"DNSName":"box.tail1.ts.net."}}' ;;
  "serve --https=10443 off") [ -n "${FAKE_TS_STUCK:-}" ] || echo '{}' > "$f" ;;
  "serve --bg --https=10443 "*) printf '{"TCP":{"10443":{"HTTPS":true}},"Web":{"box.tail1.ts.net:10443":{"Handlers":{"/":{"Proxy":"%s"}}}}}' "${!#}" > "$f" ;;
  *) exit 1 ;;
esac
X
cat > "$B17/curl" <<X
#!/usr/bin/env bash
# Downloads come from \$TT/net/<version>/; the local page is asked for real.
o=""; p=""; u="\${!#}"
for x in "\$@"; do [ "\$p" = -o ] && o="\$x"; p="\$x"; done
case "\$u" in
  https://box.tail1.ts.net:10443/*) echo '{"paired": false}' ;;
  */releases/download/v*) r="\${u##*/releases/download/v}"; cp "\$TT/net/\$r" "\$o" 2>/dev/null || exit 22 ;;
  https://*) exit 7 ;;
  *) exec "$(command -v curl)" "\$@" ;;
esac
X
printf '#!/bin/sh\nexit 0\n' > "$B17/journalctl"
chmod 755 "$B17"/*
ssh-keygen -q -t ed25519 -N '' -C test-1 -f "$T/key1"; ssh-keygen -q -t ed25519 -N '' -C test-2 -f "$T/key2"

# tree17 <dir> <version> [server mode: good|dead|lan|nosession]
tree17() {
    local d="$1" v="$2" mode="${3:-good}" f
    mkdir -p "$d/lib" "$d/web/units" "$d/web/ui"
    sed -e "s/^VERSION=.*/VERSION=\"$v\"/" -e "s/^#  Version : .*/#  Version : $v/" \
        -e "s#^STATE_DIR=.*#STATE_DIR=\"$TT/state\"#" -e "s#^LOG_FILE=.*#LOG_FILE=\"$TT/log\"#" \
        -e "s#^DEFAULT_APP_DIR=.*#DEFAULT_APP_DIR=\"$TT/app\"#" -e "s#^BACKUP_MOUNT=.*#BACKUP_MOUNT=\"$TT/bk\"#" \
        -e "s#^OP_LOCK=.*#OP_LOCK=\"$TT/op.lock\"#" "$R17/izz-immich.sh" > "$d/izz-immich.sh"
    cp "$R17/lib/00-api.sh" "$d/lib/"; cp -rL "$R17/client" "$d/"
    sed -e "s#^WEB_ROOT=.*#WEB_ROOT=\"$TT/opt\"#" -e "s#^WEB_PORT_DEFAULT=.*#WEB_PORT_DEFAULT=$P17#" -e "s#^WEB_USER=.*#WEB_USER=\"$U17\"#" \
        -e "s#^WEB_RUN=.*#WEB_RUN=\"$TT/run\"#" -e "s#^WEB_DB_DIR=.*#WEB_DB_DIR=\"$TT/webdb\"#" -e "s#^WEB_JOBS_DIR=.*#WEB_JOBS_DIR=\"$TT/jobs\"#" \
        -e "s#^WEB_HISTORY_DIR=.*#WEB_HISTORY_DIR=\"$TT/history\"#" -e "s#^WEB_UNIT_DIR=.*#WEB_UNIT_DIR=\"$TT/units\"#" \
        -e "s#^WEB_DROPIN=.*#WEB_DROPIN=\"$TT/units/izz-immich-web.service.d/izz-immich.conf\"#" -e "s#^WEB_TMPFILES=.*#WEB_TMPFILES=\"$TT/tmpfiles.conf\"#" \
        -e "s#^WEB_LOCK=.*#WEB_LOCK=\"$TT/web.lock\"#" -e "s#^WEB_WAIT_SEC=[0-9]*#WEB_WAIT_SEC=4#" -e "s#^WEB_PYTHON=.*#WEB_PYTHON=\"$(command -v python3)\"#" \
        "$R17/lib/50-web.sh" > "$d/lib/50-web.sh"
    sed -e "s#^TOOL_BIN=.*#TOOL_BIN=\"$TT/bin/izz-immich\"#" -e "s#^SU_KEEP_DIR=.*#SU_KEEP_DIR=\"$TT/opt/tool\"#" \
        -e "s#^SU_PUBLIC_KEYS=.*#SU_PUBLIC_KEYS=\"${KEYS17-$(cat "$T/key1.pub")}\"#" "$R17/lib/60-selfupdate.sh" > "$d/lib/60-selfupdate.sh"
    cat > "$d/lib/99-test.sh" <<'X'
web_has_systemd() { :; }
scan_hardware() { :; }
status_json() { api_emit "{\"tool_version\":\"$VERSION\"}"; }
sec_signs_json() { cat "$STATE_DIR/signs" 2>/dev/null || echo '[]'; }
sec_verdict() { case "$1" in *critical*) echo suspicious;; "[]") echo normal;; *) echo review;; esac; }
X
    cat > "$d/web/server.py" <<X
import http.server, os, sys
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import extra
MODE = "$mode"
if sys.argv[1:] == ["taken"]: open("$TT/webdb/port-taken", "w").close(); sys.exit()
OFF = os.environ.get("IZZ_WEB_OFF") == "1"
if MODE == "dead": sys.exit(1)
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        if OFF: self.send_response(503 if "/api/" in self.path else 200); self.end_headers(); self.wfile.write(b'<title>izz-immich</title><body data-izz="off">$v'); return
        b = b'{"paired": false}' if self.path == "/api/session" else b"<title>izz-immich</title> $v " + os.environ.get("IZZ_WEB_TAILNET", "-").encode()
        ok = not (MODE == "nosession" and self.path == "/api/session")
        self.send_response(200 if ok else 500); self.end_headers(); self.wfile.write(b if ok else b"")
http.server.ThreadingHTTPServer(("0.0.0.0" if MODE == "lan" else "127.0.0.1", int(os.environ.get("IZZ_WEB_PORT", $P17))), H).serve_forever()
X
    echo 'X = 1' > "$d/web/extra.py"
    for f in helper collector job_runner history telegram_bot; do echo "print('$f')" > "$d/web/$f.py"; done
    for f in web web-taken helper collector telegram job@ plan@; do printf '[Unit]\nDescription=%s %s\n' "$f" "$v" > "$d/web/units/izz-immich-$f.service"; done
    printf '[Socket]\nListenStream=127.0.0.1:%s\n' "$P17" > "$d/web/units/izz-immich-web.socket"
    cp "$R17/web/helper.py" "$d/web/helper.py"      # it stores the PIN
    cat > "$d/web/ui/build_ui.py" <<'X'
import sys, pathlib
pathlib.Path(sys.argv[2]).write_text("<title>izz-immich</title> 'a' \"b\" $HOME `id` \\\\ end")
X
}
mk17() { tree17 "$TT/src-$1" "$1" "${2:-good}" && "$R17/build/build.sh" --root "$TT/src-$1" --out "$TT/dist-$1" 2>&1; }
pub17() { mkdir -p "$TT/net/$1"; "$R17/build/sign.sh" "$T/key1" "$TT/dist-$1" >/dev/null 2>&1; cp "$TT/dist-$1/izz-immich.sh" "$TT/dist-$1/izz-immich.sh.sig" "$TT/net/$1/"; }
new17() { fresh; mkdir -p "$TT/run" "$TT/units" "$TT/bin"; ALL17+=("$TT"); echo LANG_UI=vi >> "$TT/state/state"; }
x17() { PATH="$B17:$PATH" FAKE_WEB_USER="$U17" timeout 120 setsid -w bash "$@" </dev/null 2>&1; }
page17() { curl -s --noproxy '*' --max-time 3 "http://127.0.0.1:${1:-$P17}/"; }
halt17() { local p; for p in "$TT"/sys/*.pid; do [ -f "$p" ] && kill "$(cat "$p")" 2>/dev/null; done; }
eq17() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want: $2 | got: $3"; fi; }
ALL17=(); unset CI GITHUB_ACTIONS

# ---- build
new17; o=$(mk17 5.0.0); has "build succeeds" "built" "$o"; D="$TT/dist-5.0.0/izz-immich.sh"
"$R17/build/build.sh" --root "$TT/src-5.0.0" --out "$TT/again" >/dev/null 2>&1
cmp -s "$D" "$TT/again/izz-immich.sh" && ok "two builds are identical" || bad "builds differ"
eq17 "the last line is kept" 'main "$@"' "$(tail -1 "$D")"
(cd "$TT/dist-5.0.0" && sha256sum -c --quiet SHA256SUMS) && ok "SHA256SUMS matches" || bad "SHA256SUMS"
o=$(bash "$D" web self-check 2>&1); has "embedded files are intact" "OK " "$o"
l=$(sed -n "/^WEB_PAYLOAD_LIST='/,/'\$/p" "$D"); for f in "$TT/src-5.0.0"/web/*.py; do has "packed: ${f##*/}" "  web/${f##*/}" "$l"; done
sed '/^import http.server/s/server/serveR/' "$D" > "$TT/bad.sh"; o=$(bash "$TT/bad.sh" web self-check 2>&1); has "a changed embedded file is noticed" "web/server.py" "$o"
echo 'import notthere' >> "$TT/src-5.0.0/web/helper.py"; o=$("$R17/build/build.sh" --root "$TT/src-5.0.0" --out "$TT/x" 2>&1); has "an import nobody packed stops the build" "notthere" "$o"
[ ! -e "$TT/x/izz-immich.sh" ] && ok "and writes nothing" || bad "a broken release was written"
new17; tree17 "$TT/s" 5.0.0; : > "$TT/s/web/units/izz-immich-helper.service"; o=$("$R17/build/build.sh" --root "$TT/s" --out "$TT/x" 2>&1); has "an empty unit stops the build" "missing units/izz-immich-helper" "$o"
if [ -f "$R17/web/server.py" ] && [ -f "$R17/web/helper.py" ] && [ -f "$R17/web/collector.py" ] && [ -d "$R17/web/units" ]; then
    o=$("$R17/build/build.sh" --out "$TT/real" 2>&1); has "the real tree builds" "built" "$o"
    D="$TT/real/izz-immich.sh"; l=$(sed -n "/^WEB_PAYLOAD_LIST='/,/'\$/p" "$D")
    for f in "$R17"/web/*.py; do has "real: packed ${f##*/}" "  web/${f##*/}" "$l"; done
    for f in "$R17"/web/units/*; do has "real: packed ${f##*/}" "  units/${f##*/}" "$l"; done
    # The real page, installed by the real installer.
    new17; tree17 "$TT/s" 5.0.0; cp "$R17"/web/*.py "$TT/s/web/"; cp "$R17/web/ui/build_ui.py" "$TT/s/web/ui/"
    for f in css js fonts img; do cp -r "$R17/web/ui/$f" "$TT/s/web/ui/"; done
    sed -i "s#\"/run/izz-immich/#\"$TT/run/#; s#\"/var/lib/izz-immich-web/#\"$TT/webdb/#; s#^PORT, TAILNET_PORT = 8686,#PORT, TAILNET_PORT = $P17,#" "$TT/s/web/server.py"
    "$R17/build/build.sh" --root "$TT/s" --out "$TT/d" >/dev/null 2>&1
    o=$(x17 "$TT/d/izz-immich.sh" web install; echo "rc=$?"); has "real page: install succeeds" "rc=0" "$o"
    code=$(grep -E '^    [A-Z2-7]{5} [A-Z2-7]{5} ' <<< "$o")
    pair17() { curl -s --noproxy '*' -H "Origin: http://127.0.0.1:$P17" -H 'Content-Type: application/json' -H 'X-Izz-Csrf: pair' -d "{\"code\":\"$code\",\"device\":\"t\",\"key\":\"BGD-1LolWp0xyWHrdMY1bWjASbiSO2H6bOZpYi5g8p-2eQP-EAi4vJmkGunpVii8ZPLxsgwtfp9Rd6PClNRGIpk\"}" "http://127.0.0.1:$P17/api/pair"; }
    o=$(pair17); hasnt "real page: accepts the printed code" '"error"' "${o:-\"error\"}"
    o=$(pair17); has "real page: the code works once" "CODE_WRONG" "$o"
    halt17
else echo "  skip (web files not merged yet): the real tree builds"; fi

# ---- install
new17; mk17 5.0.0 >/dev/null; D="$TT/dist-5.0.0/izz-immich.sh"; I="$TT/bin/izz-immich"
o=$(x17 "$TT/src-5.0.0/izz-immich.sh" web install); has "the source tree refuses to install" "build/build.sh" "$o"
o=$(x17 "$D" web install; echo "rc=$?"); has "install succeeds" "rc=0" "$o"
has "the page of this version answers" "5.0.0" "$(page17)"
has "the ssh line is printed" "ssh -N -L 127.0.0.1:$P17:127.0.0.1:$P17" "$o"
cmp -s "$D" "$I" && ok "the tool is installed" || bad "tool not installed"
code=$(grep -E '^    [A-Z2-7]{5} [A-Z2-7]{5} ' <<< "$o" | tr -d ' ')
eq17 "the code has 26 characters" 26 "${#code}"
has "only its hash is stored" "\"code_sha256\":\"$(printf %s "$code" | sha256sum | cut -d' ' -f1)\"" "$(cat "$TT/run/pair.json")"
hasnt "the code is not logged" "${code:-none}" "$(tr -d ' ' < "$TT/log")"
eq17 "pair.json: root writes, the page reads" "root:$U17 640" "$(stat -c '%U:%G %a' "$TT/run/pair.json")"
eq17 "history folder" "root:$U17 750" "$(stat -c '%U:%G %a' "$TT/history")"
o=$(x17 "$I" web status; echo "rc=$?"); has "status is good" "rc=0" "$o"
o=$(x17 "$I" web install; echo "rc=$?"); has "installing again is safe" "rc=0" "$o"
o=$(FAKE_JOB=1 x17 "$D" web install; echo "rc=$?"); has "a running job blocks a reinstall" "rc=1" "$o"
[ -e "$TT/sys/web.socket" ] && ok "systemd holds the port" || bad "no socket"; grep -q 'stop izz-immich-web.socket' <(tail -n +"$(grep -n 'start izz-immich-web.socket' "$TT/sys/log" | head -1 | cut -d: -f1)" "$TT/sys/log") && bad "the port was let go during a reinstall" || ok "a reinstall never lets go of the port"
has "install without a terminal says that there is no PIN" "web pin-reset" "$(x17 "$I" web install)"
o=$(x17 "$I" web off; echo "rc=$?"); has "off" "rc=0" "$o"; [ -e "$TT/sys/web.socket" ] && ok "off: systemd still holds the port" || bad "the port is free"; has "off: only the notice answers" 'data-izz="off"' "$(page17)"
[ ! -e "$TT/sys/izz-immich-helper.on" ] && [ ! -e "$TT/sys/izz-immich-helper.pid" ] && ok "off: the helper is stopped" || bad "helper runs"
o=$(x17 "$I" web upgrade; echo "rc=$?"); has "an update keeps it off" "rc=0" "$o"; has "off: still the notice after an update" 'data-izz="off"' "$(page17)"
[ -s "$TT/sys/izz-immich-collector.pid" ] && ok "alerts keep running when off" || bad "collector stopped"
o=$(x17 "$I" web status; echo "rc=$?"); has "off is reported" "rc=1" "$o"
o=$(x17 "$I" web pair; echo "rc=$?"); has "no code while off" "rc=1" "$o"
o=$(x17 "$I" web on; echo "rc=$?"); has "on" "rc=0" "$o"; has "answers again" "5.0.0" "$(page17)"; hasnt "on: no notice" 'data-izz="off"' "$(page17)"; [ ! -e "$TT/webdb/port-taken" ] && ok "off and on: the devices stay" || bad "devices removed"
# Somebody else has the port although the page is installed (security review 2, N1).
kill "$(cat "$TT/sys/izz-immich-web.pid")"; rm -f "$TT/sys/web.socket"; sleep 1; python3 -m http.server --bind 127.0.0.1 "$P17" >/dev/null 2>&1 & bp=$!; sleep 1
o=$(x17 "$I" web on; echo "rc=$?"); has "taken port: refused" "rc=1" "$o"; has "taken port: the program is named" "python3" "$o"; has "taken port: said that devices must pair again" "ghép lại" "$o"
[ -e "$TT/webdb/port-taken" ] && [ "$(stat -c %U "$TT/webdb/port-taken")" = "$U17" ] && ok "taken port: noted for the page" || bad "no note"; rm -f "$TT/webdb/port-taken"
kill $bp; wait $bp 2>/dev/null; o=$(x17 "$I" web on; echo "rc=$?"); has "free again: on works" "rc=0" "$o"; [ -e "$TT/webdb/port-taken" ] && ok "a port that was left free is noted too" || bad "no note" "$o"; rm -f "$TT/webdb/port-taken"

# ---- a bad new page never replaces a good one
n=0
for m in dead lan nosession; do
    n=$((n + 1)); v="5.$n.0"; mk17 $v $m >/dev/null; o=$(x17 "$TT/dist-$v/izz-immich.sh" web install; echo "rc=$?")
    has "$m page: install fails" "rc=1" "$o"; has "$m page: the old page is back" "5.0.0" "$(page17)"
    eq17 "$m page: the old tool is back" 5.0.0 "$(bash "$I" --version)"
    has "$m page: old units are back" "web 5.0.0" "$(cat "$TT/units/izz-immich-web.service")"
    [ ! -e "$TT/opt/releases/$v" ] && ok "$m page: nothing left over" || bad "$m: release left"
done
o=$(FAKE_AS_ROOT=1 x17 "$I" web on; echo "rc=$?"); has "a page running as root is not accepted" "rc=1" "$o"
x17 "$I" web on >/dev/null

# ---- tailscale
o=$(x17 "$I" web tailscale; echo "rc=$?"); has "tailscale works" "rc=0" "$o"; has "the page knows its name" "box.tail1.ts.net" "$(page17)"
# Off must not leave an address that leads to a free port (security review, C1).
o=$(x17 "$I" web install --port 8999; echo "rc=$?"); has "a published page does not change its port" "rc=1" "$o"
o=$(x17 "$I" web off; echo "rc=$?"); has "off while published" "rc=0" "$o"; eq17 "off: Tailscale no longer leads here" '{}' "$(cat "$TT/serve.json")"
o=$(x17 "$I" web on; echo "rc=$?"); has "on again" "rc=0" "$o"; has "on: Tailscale leads here again" "127.0.0.1:$P17" "$(cat "$TT/serve.json")"; has "on: the page knows its name" "box.tail1.ts.net" "$(page17)"
o=$(FAKE_TS_STUCK=1 x17 "$I" web off; echo "rc=$?"); has "off, but Tailscale keeps the address: not a success" "rc=1" "$o"; has "and the command is given" "tailscale serve --https=10443 off" "$o"; has "the page itself is off" 'data-izz="off"' "$(page17)"
o=$(FAKE_TS_DOWN=1 x17 "$I" web off; echo "rc=$?"); has "off, Tailscale cannot be asked: not a success" "rc=1" "$o"
echo "{\"TCP\":{\"443\":{\"HTTPS\":true}},\"Web\":{\"box.tail1.ts.net:443\":{\"Handlers\":{\"/\":{\"Proxy\":\"http://localhost:$P17\"}}}}}" > "$TT/serve.json"
o=$(x17 "$I" web off; echo "rc=$?"); has "an address made by hand on another port is found" "rc=1" "$o"; has "and named" "box.tail1.ts.net:443/" "$o"
echo '{}' > "$TT/serve.json"; x17 "$I" web on >/dev/null
o=$(x17 "$I" web tailscale off; echo "rc=$?"); has "tailscale off" "rc=0" "$o"; hasnt "the name is forgotten" "box.tail1" "$(page17)"
echo '{"AllowFunnel":{"box.tail1.ts.net:443":true}}' > "$TT/serve.json"; o=$(x17 "$I" web tailscale; echo "rc=$?"); has "Funnel is refused" "rc=1" "$o"; has "and named" "Funnel" "$o"
echo '{"Foreground":{"a":{"AllowFunnel":{"b:443":true}}}}' > "$TT/serve.json"; o=$(x17 "$I" web tailscale); has "a foreground Funnel is refused" "Funnel" "$o"
b='{"TCP":{"10443":{"HTTPS":true}},"Web":{"box.tail1.ts.net:10443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:9"}}}}}'
echo "$b" > "$TT/serve.json"; o=$(x17 "$I" web tailscale; echo "rc=$?"); has "a foreign mapping is refused" "rc=1" "$o"
x17 "$I" web tailscale off >/dev/null; eq17 "and never touched" "$b" "$(cat "$TT/serve.json")"
o=$(FAKE_TS_DOWN=1 x17 "$I" web tailscale; echo "rc=$?"); has "unreadable state changes nothing" "rc=1" "$o"; echo '{}' > "$TT/serve.json"

# ---- pin-reset and remove ask first (typed on a terminal of their own)
tty17() { local a="$1"; shift; PATH="$B17:$PATH" FAKE_WEB_USER="$U17" timeout 60 python3 "$HERE/ptyrun.py" "$a" bash "$I" web "$@" 2>&1 </dev/null; }
pin17() { printf '%s\n' "$1" | python3 -I -c 'import importlib.util, sys, time
s = importlib.util.spec_from_file_location("h", sys.argv[1]); h = importlib.util.module_from_spec(s); sys.modules["h"] = h; s.loader.exec_module(h)
print(h.Pin(sys.argv[2], time.time).compare(sys.stdin.readline().strip()))' "$R17/web/helper.py" "$TT/state"; }
o=$(tty17 '\n' pin-reset); [ ! -e "$TT/state/pin" ] && ok "Enter sets no PIN" || bad "PIN set" "$o"
o=$(tty17 '427193\n427193\n' pin-reset); eq17 "a PIN is set at the terminal" True "$(pin17 427193)"; hasnt "and not logged" 427193 "$(cat "$TT/log")"
eq17 "only root reads it" "root 600" "$(stat -c '%U %a' "$TT/state/pin")"
o=$(tty17 '123456\n123456\n918273\n918274\n\n' pin-reset); has "a weak PIN is refused" "quá dễ đoán" "$o"; has "a typing error is noticed" "khác nhau" "$o"; eq17 "and the old PIN stays" True "$(pin17 427193)"
echo '{"fails": 0, "locks": 1, "locked_until": 9999999999}' > "$TT/state/pin-tries"; chmod 600 "$TT/state/pin-tries"
o=$(tty17 '918273\n918273\n' pin-reset); eq17 "a new PIN replaces the old one" True "$(pin17 918273)"; [ ! -e "$TT/state/pin-tries" ] && ok "and ends the lock" || bad "still locked"
o=$(x17 "$I" web pin-reset; echo "rc=$?"); has "no terminal: no PIN" "rc=1" "$o"
echo x > "$TT/webdb/web.db"
tty17 '\n' remove >/dev/null; has "Enter keeps the page" "5.0.0" "$(page17)"
o=$(tty17 'go\n\n' remove); eq17 "remove: nothing answers" "" "$(page17)"; [ -z "$(ls "$TT/units"/*.service 2>/dev/null)" ] && [ ! -e "$TT/opt/current" ] && ok "remove: units are gone" || bad "units left" "$o"
[ -d "$TT/history" ] && [ -d "$TT/webdb" ] && [ -x "$I" ] && ok "remove: history and tool are kept" || bad "data removed"
[ ! -e "$TT/webdb/web.db" ] && ok "remove: the device list is deleted" || bad "device list left"
x17 "$TT/dist-5.0.0/izz-immich.sh" web install >/dev/null; echo x > "$TT/webdb/web.db"; o=$(tty17 'go\ngiu\n' remove); [ -e "$TT/webdb/web.db" ] && ok "remove: the device list is kept only when asked" || bad "device list lost" "$o"
halt17
new17; mk17 5.0.0 >/dev/null; o=$(FAKE_SOCKET_FAILS=1 x17 "$TT/dist-5.0.0/izz-immich.sh" web install; echo "rc=$?"); has "no socket, no page" "rc=1" "$o"; [ ! -e "$TT/opt/current" ] && ok "and nothing is left" || bad "leftovers" "$o"; halt17

# ---- busy port, first install that fails, machine check
new17; mk17 5.0.0 >/dev/null; D="$TT/dist-5.0.0/izz-immich.sh"
python3 -m http.server --bind 127.0.0.1 "$P17" >/dev/null 2>&1 & bp=$!; sleep 1
o=$(x17 "$D" web install; echo "rc=$?"); has "busy port: refused" "rc=1" "$o"; has "busy port: the program is named" "python3" "$o"; [ ! -e "$TT/opt/current" ] && ok "busy port: nothing installed" || bad "installed anyway"
Q17=$((P17 > 60000 ? P17 - 7 : P17 + 7)); o=$(x17 "$D" web install --port $Q17; echo "rc=$?"); has "another port works" "rc=0" "$o"; has "the page is there" "5.0.0" "$(page17 $Q17)"
kill $bp; wait $bp 2>/dev/null; halt17
new17; mk17 5.0.0 dead >/dev/null; o=$(x17 "$TT/dist-5.0.0/izz-immich.sh" web install; echo "rc=$?"); has "failed first install" "rc=1" "$o"
[ ! -e "$TT/opt/current" ] && [ -z "$(ls "$TT/units"/*.service 2>/dev/null)" ] && ok "failed first install is removed" || bad "leftovers" "$o"; halt17
new17; mk17 5.0.0 >/dev/null; D="$TT/dist-5.0.0/izz-immich.sh"
echo '[{"code":"SIGNS_OF_INTRUSION","severity":"critical","title":{"vi":"X","en":"X"},"evidence":[{"label":{"vi":"UID 0 thừa","en":"extra"},"value":"evil"}]}]' > "$TT/state/signs"
o=$(x17 "$D" web install; echo "rc=$?"); has "suspicious machine: refused" "rc=1" "$o"; has "suspicious machine: the sign is named" "UID 0 thừa: evil" "$o"
sed -i s/critical/warning/ "$TT/state/signs"; o=$(x17 "$D" web install; echo "rc=$?"); has "review without a terminal: refused" "rc=1" "$o"; has "review: the item is shown" "evil" "$o"
echo broken > "$TT/state/signs"; o=$(x17 "$D" web install; echo "rc=$?"); has "unreadable check: refused" "rc=1" "$o"
echo '[]' > "$TT/state/signs"; sed -i '/^sec_/d' "$TT/src-5.0.0/lib/99-test.sh"; "$R17/build/build.sh" --root "$TT/src-5.0.0" --out "$TT/n" >/dev/null 2>&1; o=$(x17 "$TT/n/izz-immich.sh" web install; echo "rc=$?"); has "missing check: refused" "rc=1" "$o"; has "missing check: said so" "thiếu phần kiểm tra" "$o"
[ ! -e "$TT/opt/current" ] && ok "nothing was installed in any of these" || bad "installed"

# ---- signature and self-update
upd17() { x17 "$TT/bin/izz-immich" api run tool.update "version=$1"; echo "rc=$?"; }
ver17() { bash "$TT/bin/izz-immich" --version; }
NOSIG='"id":"verify","state":"fail"'
new17; mk17 5.0.0 >/dev/null; I="$TT/bin/izz-immich"; x17 "$TT/dist-5.0.0/izz-immich.sh" web install >/dev/null
for v in 4.9.0 5.1.0; do mk17 $v >/dev/null; pub17 $v; done
o=$(x17 "$I" api plan tool.update version=5.1.0); python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["risk"]=="high" and d["changes"]' "$o" 2>/dev/null && ok "the plan is valid JSON" || bad "plan" "$o"
o=$(x17 "$I" api plan tool.update version=4.9.0); has "an older version is refused in the plan" "NOT_NEWER" "$o"
o=$(upd17 4.9.0); has "an older version is refused, signature or not" "rc=1" "$o"; eq17 "still 5.0.0" 5.0.0 "$(ver17)"
printf X | dd of="$TT/net/5.1.0/izz-immich.sh" bs=1 seek=900 conv=notrunc 2>/dev/null
o=$(upd17 5.1.0); has "one changed byte is refused" "$NOSIG" "$o"; eq17 "still 5.0.0 after the bad file" 5.0.0 "$(ver17)"
cp "$TT/dist-5.1.0/izz-immich.sh" "$TT/net/5.1.0/"; ssh-keygen -q -Y sign -f "$T/key2" -n izz-immich-release < "$TT/net/5.1.0/izz-immich.sh" > "$TT/net/5.1.0/izz-immich.sh.sig" 2>/dev/null
o=$(upd17 5.1.0); has "a foreign key is refused" "$NOSIG" "$o"
ssh-keygen -q -Y sign -f "$T/key1" -n git < "$TT/net/5.1.0/izz-immich.sh" > "$TT/net/5.1.0/izz-immich.sh.sig" 2>/dev/null
o=$(upd17 5.1.0); has "a signature made for something else is refused" "$NOSIG" "$o"
cp "$TT/net/4.9.0/"* "$TT/net/5.1.0/"; o=$(upd17 5.1.0); has "an old signed file under a new name is refused" "$NOSIG" "$o"
pub17 5.1.0; cp "$TT/state/state" "$TT/keep"
for k in RESTORE_IN_PROGRESS UPDATE_IN_PROGRESS PENDING_WORKFLOW; do echo "$k=1" >> "$TT/state/state"; o=$(upd17 5.1.0); has "$k blocks the update" "rc=1" "$o"; eq17 "$k: still 5.0.0" 5.0.0 "$(ver17)"; cp "$TT/keep" "$TT/state/state"; done
o=$(exec 5>"$TT/op.lock"; flock 5; upd17 5.1.0 5>&-); has "a busy machine is refused" "rc=1" "$o"
o=$(upd17 5.1.0); has "a good update succeeds" "rc=0" "$o"; has "result event" '"state":"succeeded"' "$o"; eq17 "tool is 5.1.0" 5.1.0 "$(ver17)"; has "page is 5.1.0" "5.1.0" "$(page17)"
[ -n "$(ls "$TT/opt/tool"/izz-immich-5.0.0-* 2>/dev/null)" ] && ok "the old copy is kept" || bad "no old copy"
e=$(grep '^{' <<< "$o" | python3 -c 'import json,sys
for l in sys.stdin: json.loads(l)' 2>&1); eq17 "every event is JSON" "" "$e"
mk17 5.2.0 dead >/dev/null; pub17 5.2.0
o=$(upd17 5.2.0); has "signed, but its page is dead: fails" "rc=2" "$o"; eq17 "back to tool 5.1.0" 5.1.0 "$(ver17)"; has "back to page 5.1.0" "5.1.0" "$(page17)"
tree17 "$TT/src-5.3.0" 5.3.0; echo 'status_json() { return 1; }' >> "$TT/src-5.3.0/lib/99-test.sh"; "$R17/build/build.sh" --root "$TT/src-5.3.0" --out "$TT/dist-5.3.0" >/dev/null 2>&1; pub17 5.3.0
o=$(upd17 5.3.0); has "signed, but cannot measure: fails" "rc=2" "$o"; eq17 "back to tool 5.1.0 again" 5.1.0 "$(ver17)"
halt17
new17; KEYS17="" mk17 5.0.0 >/dev/null; cp "$TT/dist-5.0.0/izz-immich.sh" "$TT/bin/izz-immich"
o=$(x17 "$TT/bin/izz-immich" api plan tool.update version=5.1.0); has "without a key the feature is off and says so" "NO_SIGNING_KEY" "$o"
o=$("$R17/build/sign.sh" "$T/key1" "$TT/dist-5.0.0" 2>&1); has "sign.sh refuses a release without a key" "no public key" "$o"
new17; mk17 5.0.0 >/dev/null; o=$("$R17/build/sign.sh" "$T/key2" "$TT/dist-5.0.0" 2>&1); [ ! -e "$TT/dist-5.0.0/izz-immich.sh.sig" ] && ok "sign.sh refuses the wrong key" || bad "wrong key accepted" "$o"
for TT in "${ALL17[@]}"; do halt17; done
userdel "$U17" >/dev/null 2>&1
