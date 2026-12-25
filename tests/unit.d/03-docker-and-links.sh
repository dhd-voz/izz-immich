# Task 03: Docker stopped, Tailscale SSH, backup during an interrupted restore,
# adopting without a downgrade, v2 update labels, links that work over SSH.
# Sourced by tests/unit.sh.

echo "== a stopped Docker is started, not reinstalled"
# A Docker whose daemon answers only after "systemctl start docker".
# SYS_START=no: the start never works. SYS_STATE: what systemd reports then.
SLEEPY='sleep(){ echo "sleep" >> "$TT/sleep.log"; }
docker(){ [ -e "$TT/daemon-up" ] || { echo "down: docker $*" >> "$TT/docker.log"; return 1; }; command docker "$@"; }
systemctl(){ echo "systemctl $*" >> "$TT/sys.log"
  case "$*" in "start docker"*) [ "${SYS_START:-yes}" = yes ] && touch "$TT/daemon-up" || return 1 ;;
    *ActiveState*|*LoadState*) printf "%s\n" "${SYS_STATE:-ActiveState=inactive}" ;; esac; }
journalctl(){ echo "journal: failed to start daemon: SAMPLE CAUSE"; }
snap(){ return 1; }; apt_wait(){ return 0; }; curl(){ return 0; }; install(){ return 0; }; chmod(){ return 0; }
apt-get(){ echo "apt-get $*" >> "$TT/apt.log"; case "$*" in *docker-ce*) touch "$TT/daemon-up" ;; esac; return 0; }
apt_key_is(){ return 0; }   # the key check has its own tests (04, 60)
apt_get(){ echo "apt_get $*" >> "$TT/apt.log"; case "$*" in *docker-ce*) touch "$TT/daemon-up" ;; esac; return 0; }
apt_install(){ echo "apt_install $*" >> "$TT/apt.log"; return 0; }
PLATFORM_CAN_MUTATE=true; '
aptlog() { cat "$TT/apt.log" 2>/dev/null; }

fresh; o=$(run "$SLEEPY"'install_docker_ce; echo rc=$?')
has "stopped Docker: succeeds" "rc=0" "$o"; has "stopped Docker: systemd was asked to start it" "systemctl start docker" "$(cat "$TT/sys.log")"
hasnt "stopped Docker: no package is touched" "apt" "$(aptlog)"
fresh; o=$(run "$SLEEPY"'PLATFORM_CAN_MUTATE=false; install_docker_ce; echo rc=$?'); has "stopped Docker is started on other systems too" "rc=0" "$o"
fresh; o=$(SYS_START=no run "$SLEEPY"'docker_pkg_broken(){ return 1; }; install_docker_ce; echo rc=$?; echo "WHY=$DOCKER_WHY"')
has "sound packages, no start: fails" "rc=1" "$o"; hasnt "sound packages, no start: nothing is reinstalled" "apt" "$(aptlog)"
has "sound packages, no start: the cause is shown" "SAMPLE CAUSE" "$o"; has "sound packages, no start: the cause reaches the log file" "SAMPLE CAUSE" "$(cat "$TT/log")"
has "a reason is kept for the dialog" "WHY=Gói Docker còn nguyên" "$o"
fresh; o=$(SYS_START=no run "$SLEEPY"'docker_pkg_broken(){ return 0; }; install_docker_ce; echo rc=$?')
has "damaged packages: repaired" "rc=0" "$o"; has "damaged packages: files are really unpacked again" "--reinstall" "$(aptlog)"
fresh; o=$(SYS_START=no SYS_STATE=ActiveState=failed run "$SLEEPY"'ensure_docker_running; echo rc=$?')
has "failed unit: reported" "rc=1" "$o"; n=$(wc -l < "$TT/sleep.log" 2>/dev/null || echo 0); [ "$n" -le 1 ] && ok "failed unit: no pointless minute of waiting" || bad "waited $n times" "$o"
fresh; o=$(SYS_START=no SYS_STATE=LoadState=masked run "$SLEEPY"'docker_pkg_broken(){ return 1; }; install_docker_ce; echo "WHY=$DOCKER_WHY"')
has "masked service: says how to unmask" "systemctl unmask docker" "$o"
fresh; run "$SLEEPY"'ensure_docker_running' >/dev/null; has "crash counter is cleared before the start" "reset-failed" "$(head -1 "$TT/sys.log")"

echo "== damaged packages are recognised"
PKG='dpkg-query(){ case "${!#}" in docker-ce|docker-ce-cli|containerd.io) printf "%s" "${PST:-installed}";; *) return 1;; esac; }
dpkg(){ [ "$1" = --verify ] && [ "$2" = "${VPKG:-docker-ce}" ] && printf "%s\n" "${VOUT:-}"; return 0; }
command(){ if [ "${1:-}" = -v ]; then case "$2" in dockerd|containerd) [ "${NOBIN:-}" != "$2" ]; return;; esac; fi; builtin command "$@"; }; docker_pkg_broken; echo rc=$?'
fresh; o=$(run "$PKG"); has "intact packages" "rc=1" "$o"
fresh; o=$(VOUT='missing     /usr/share/man/man8/dockerd.8.gz' run "$PKG"); has "missing manual pages are not damage" "rc=1" "$o"
fresh; o=$(VOUT='??5?????? c /etc/default/docker' run "$PKG"); has "an edited config file is not damage" "rc=1" "$o"
fresh; o=$(VOUT='missing     /usr/bin/dockerd' run "$PKG"); has "a missing program is damage" "rc=0" "$o"
fresh; o=$(VOUT='??5??????   /usr/lib/systemd/system/docker.service' run "$PKG"); has "an altered unit file is damage" "rc=0" "$o"
fresh; o=$(VPKG=containerd.io VOUT='??5??????   /usr/bin/containerd' run "$PKG"); has "a damaged containerd counts" "rc=0" "$o"
fresh; o=$(PST=half-configured run "$PKG"); has "an unfinished installation is damage" "rc=0" "$o"
fresh; o=$(NOBIN=dockerd run "$PKG"); has "no daemon program at all is damage" "rc=0" "$o"
fresh; o=$(PST=not-installed run "$PKG"); has "no Docker package at all needs an install" "rc=0" "$o"

echo "== the dashboard sends Docker problems to Repair, and Repair solves them"
fresh; printf '0|\n' > "$TT/ans"
o=$(run "$SLEEPY"'module_repair; echo rc=$?'); has "Repair starts Docker" "systemctl start docker" "$(cat "$TT/sys.log")"
has "Repair then recreates the pinned version" "up -d --force-recreate [IMMICH_VERSION=v3.4.3]" "$(cat "$TT/docker.log")"; hasnt "Repair reinstalls nothing" "apt" "$(aptlog)"
fresh; sed -i 's/^IMMICH_VERSION=.*/IMMICH_VERSION=release/' "$TT/app/.env"; printf '0|\n0|\n' > "$TT/ans"
o=$(SYS_START=no run "$SLEEPY"'docker_pkg_broken(){ return 0; }; module_repair; echo rc=$?')
has "damaged Docker and a moving tag: Docker first, then the real version" "up -d --force-recreate [IMMICH_VERSION=v3.4.3]" "$(cat "$TT/docker.log")"
fresh; printf '0|\n' > "$TT/ans"; o=$(SYS_START=no run "$SLEEPY"'docker_pkg_broken(){ return 1; }; module_repair; echo rc=$?')
has "Repair that cannot help says so" "rc=1" "$o"; hasnt "and starts no container" "up -d" "$(cat "$TT/docker.log")"; has "and names the reason in the dialog" "journalctl -u docker" "$(cat "$TT/wt.log")"
fresh; printf '1|\n' > "$TT/ans"; o=$(SYS_START=no run "$SLEEPY"'docker_pkg_broken(){ return 0; }; module_repair'); hasnt "declining keeps the packages" "apt" "$(aptlog)"

echo "== Tailscale SSH counts as SSH"
cp "$(command -v bash)" "$T/tailscaled"
fresh; printf 'source "%s/lib.sh"; dies_with_ssh; echo rc=$?\n' "$T" > "$TT/s.sh"
o=$("$T/tailscaled" -c "bash '$TT/s.sh'; true" 2>&1); has "a session under tailscaled is recognised" "rc=0" "$o"
cp "$(command -v bash)" "$T/tailscale"
grep -qE 'sshd|tailscaled' <<< "$(ps -o comm= -p $PPID)" || { o=$(setsid -w "$T/tailscale" -c "bash '$TT/s.sh'; true" 2>&1); has "another tailscale program is not" "rc=1" "$o"; }

echo "== no backup of a half-restored database"
mkbk() { run 'install(){ return 0; }; mv(){ case "$*" in */usr/local/bin/*) return 0;; esac; command mv "$@"; }; write_backup_script "$TT/app" u-1; cp "$WORK_DIR/izz-immich-backup.sh.new" "$TT/bk.sh"'; }
runbk() { PATH="$HERE/stubs:$PATH" timeout 60 bash "$TT/bk.sh" 2>&1; echo "rc=$?"; }
fresh; o=$(mkbk); [ -s "$TT/bk.sh" ] && ok "job is generated" || bad "job is generated" "$o"
before=$(cat "$TT/bk/.izz-last-status"); echo RESTORE_IN_PROGRESS=1 >> "$TT/state/state"; o=$(runbk)
has "interrupted restore: skipped with code 75" "rc=75" "$o"; has "the reason is given" "KHÔI PHỤC" "$o"
[ "$(cat "$TT/bk/.izz-last-status")" = "$before" ] && ok "the last status is untouched" || bad "the last status changed" "$(cat "$TT/bk/.izz-last-status")"
[ -z "$(ls -A "$TT/bk/sets")" ] && ok "no backup set is made" || bad "a set was made" "$(ls "$TT/bk/sets")"; hasnt "the database is not read" "pg_dumpall" "$(cat "$TT/docker.log")"
fresh; mkbk >/dev/null; echo RESTORE_IN_PROGRESS= >> "$TT/state/state"; o=$(runbk); has "a cleared marker does not block" "=== backup" "$o"
fresh; mkbk >/dev/null; printf 'RESTORE_IN_PROGRESS=$(touch %s/pwned)\nX=`touch %s/pwned`\n' "$TT" "$TT" >> "$TT/state/state"; runbk >/dev/null; [ ! -e "$TT/pwned" ] && ok "the state file is read, never executed" || bad "state file was executed"
fresh; mkbk >/dev/null; rm "$TT/state/state"; mkdir "$TT/state/state"; o=$(runbk); has "an unreadable state file is an error, not a guess" "rc=1" "$o"; hasnt "and no backup is started" "=== backup" "$o"
fresh; echo RESTORE_IN_PROGRESS=1 >> "$TT/state/state"; o=$(run 'state_get(){ [ "$1" = RESTORE_IN_PROGRESS ] && echo 1; }; backup_skipped_reason'); has "a manual backup points to Repair" "Sửa lỗi" "$o"
fresh; o=$(run 'backup_skipped_reason'); has "a plain skip still says another operation runs" "thao tác khác" "$o"

echo "== adopting never downgrades"
# An unregistered installation in $TT/other whose database folder is missing.
adoptable() { fresh; mv "$TT/app" "$TT/other"; rm -rf "$TT/other/postgres"; sed -i -e "s#$TT/app#$TT/other#" -e "s/^IMMICH_VERSION=.*/IMMICH_VERSION=${1}/" "$TT/other/.env"
    printf '0|2\n0|%s/other\n0|2283\n0|\n0|\n' "$TT" > "$TT/ans"; }
NOCONT='docker(){ case "$*" in "compose ps"*"-q immich-server"|"ps "*|"compose ps -aq"*) return 0;; "volume ls"*) printf "%s\n" "${VOLS:-}"; return 0;; esac; command docker "$@"; }; '
ADOPT='validate_app_dir(){ VALID_DIR="$1"; }; validate_port(){ return 0; }; preflight_setup(){ return 0; }; install_docker_ce(){ return 0; }; verify_immich(){ return 1; }; APP_DIR="$TT/app"; setup_wizard; echo rc=$?'
pulled() { grep -E 'up -d' "$TT/docker.log"; }
adoptable v3.3.5; o=$(FAKE_VERSION=v3.4.3 run "$ADOPT"); has "container is newer than the pin: container wins" "IMMICH_VERSION=v3.4.3" "$(pulled)"
adoptable release; o=$(FAKE_VERSION=v4.0.1 FAKE_TAGS="v3.4.3" run "$ADOPT"); has "a v4 container is not taken back to v3" "IMMICH_VERSION=v4.0.1" "$(pulled)"
adoptable v3.3.5; o=$(FAKE_VERSION='<no value>' run "docker(){ case \"\$*\" in \"compose ps -aq\"*) echo cid1; return;; esac; command docker \"\$@\"; }; $ADOPT")
has "container with an unknown version: stop" "rc=1" "$o"; [ -z "$(pulled)" ] && ok "and nothing is started" || bad "started" "$(pulled)"
adoptable release; o=$(FAKE_TAGS="v3.4.3" run "$NOCONT$ADOPT"); has "never started before: gets the install version" "IMMICH_VERSION=v3.4.3" "$(pulled)"
adoptable v3.3.5; o=$(run "$NOCONT$ADOPT"); has "an exact pin is respected" "IMMICH_VERSION=v3.3.5" "$(pulled)"
adoptable release; mkdir -p "$TT/other/library/thumbs/a"; touch "$TT/other/library/thumbs/.immich"; o=$(FAKE_TAGS="v3.4.3" run "$NOCONT$ADOPT")
has "photos but no version: stop" "rc=1" "$o"; [ -z "$(pulled)" ] && ok "and nothing is started (photos)" || bad "started" "$(pulled)"; has "the dialog says what to fill in" "IMMICH_VERSION" "$(cat "$TT/wt.log")"
adoptable release; mkdir -p "$TT/other/postgres/18/docker"; echo 18 > "$TT/other/postgres/18/docker/PG_VERSION"; o=$(FAKE_TAGS="v3.4.3" run "$NOCONT$ADOPT"); [ -z "$(pulled)" ] && ok "Postgres 18 folder layout is noticed" || bad "started" "$(pulled)"
adoptable release; mkdir -p "$TT/other/postgres.rollback-20260101-000000"; o=$(FAKE_TAGS="v3.4.3" run "$NOCONT$ADOPT"); [ -z "$(pulled)" ] && ok "a rollback copy is noticed" || bad "started" "$(pulled)"
adoptable release; o=$(VOLS=immich_pgdata FAKE_TAGS="v3.4.3" run "$NOCONT$ADOPT"); [ -z "$(pulled)" ] && ok "an old database volume is noticed" || bad "started" "$(pulled)"
adoptable v3.3.5; o=$(FAKE_DOCKER=down run "sleep(){ :; }; $ADOPT"); has "Docker does not answer: version is unknown, stop" "rc=1" "$o"; [ -z "$(pulled)" ] && ok "and nothing is started (Docker down)" || bad "started" "$(pulled)"

echo "== v2 is never the recommended update"
fresh; o=$(FAKE_VERSION=v2.7.5 FAKE_TAGS="v2.9.1 v3.4.3" run 'module_update'); m=$(cat "$TT/wt.log")
has "v2 is still offered" "v2.9.1" "$m"; hasnt "v2 is not recommended" "nên chọn" "$m"; has "v2 is marked as unpatched" "v2.9.1 (CHƯA có bản vá bảo mật)" "$m"; has "v3 is marked as patched" "v3.4.3 (CÓ bản vá" "$m"
has "the text names the first patched version" "từ v3.4.3" "$m"
fresh; o=$(FAKE_VERSION=v3.3.5 FAKE_TAGS="v2.9.1 v3.4.4" run 'module_update'); has "patched v3 stays recommended" "v3.4.4 (nên chọn)" "$(cat "$TT/wt.log")"
fresh; o=$(FAKE_VERSION=v3.3.5 FAKE_TAGS="v3.4.1" run 'module_update'); hasnt "an old v3 list is not recommended either" "nên chọn" "$(cat "$TT/wt.log")"

echo "== links work for someone who is not sitting at the server"
NET='qrencode(){ echo "QR:${!#}"; }; ip(){ case "$*" in *"route show default"*) echo "default via 192.168.1.1 dev enp3s0 proto dhcp src 192.168.1.20 metric 100";; *"addr show"*) printf "2: enp3s0    inet 192.168.1.20/24 brd x scope global enp3s0\n3: docker0    inet 172.17.0.1/16 scope global docker0\n";; esac; }
ss(){ [ -n "${LISTEN:-}" ] && printf "LISTEN 0 4096 %s 0.0.0.0:*\n" $LISTEN; return 0; }
tailscale(){ [ "$*" = "serve status" ] && printf "%b\n" "${SERVE:-No serve config}"; return 0; }
PROC_DIR="$TT/noproc"; TS_OK="${TSOK:-false}"; TS_HOST="${TSH:-}"; dies_with_ssh(){ [ "${SSHD:-yes}" = yes ]; }; '
URL="$NET"'best_immich_url 2283; echo; echo rc=$?'
S='https://box.t1.ts.net (tailnet only)\n|-- / proxy http://127.0.0.1:2283'; S2='https://box.t1.ts.net (tailnet only)\n|-- / proxy http://127.0.0.1:3000\n\nhttps://box.t1.ts.net:8443 (tailnet only)\n|-- / proxy http://127.0.0.1:2283'
unset DISPLAY WAYLAND_DISPLAY SSH_CONNECTION
fresh; o=$(DISPLAY=:0 SSHD=no run "$URL"); has "at the desktop: localhost" "http://localhost:2283" "$o"
fresh; o=$(TSOK=true TSH=box.t1.ts.net SERVE="$S" LISTEN=127.0.0.1:2283 run "$URL"); has "Tailscale address when it is published" "https://box.t1.ts.net" "$o"; hasnt "and no localhost" "localhost" "$o"
fresh; o=$(TSOK=true TSH=box.t1.ts.net SERVE="$S2" LISTEN=127.0.0.1:2283 run "$URL"); has "the listener that really serves Immich" "https://box.t1.ts.net:8443" "$o"
fresh; o=$(TSOK=true TSH=box.t1.ts.net LISTEN=0.0.0.0:2283 run "$URL"); has "open port and Tailscale: the Tailscale name" "http://box.t1.ts.net:2283" "$o"
fresh; o=$(LISTEN=0.0.0.0:2283 run "$URL"); has "open port: the LAN address" "http://192.168.1.20:2283" "$o"; hasnt "not Docker's own address" "172.17" "$o"
fresh; o=$(LISTEN=192.168.7.9:2283 run "$URL"); has "a port bound to one address uses that address" "http://192.168.7.9:2283" "$o"
fresh; o=$(SUDO_USER=dat TSOK=true TSH=box.t1.ts.net LISTEN=127.0.0.1:2283 run "$URL"); has "private port: an ssh tunnel command" "ssh -L 2283:127.0.0.1:2283 dat@192.168.1.20" "$o"; hasnt "no dead Tailscale link" "https://box" "$o"
fresh; o=$(SUDO_USER=dat SSH_CONNECTION="100.90.1.2 5000 100.101.2.3 22" LISTEN=127.0.0.1:2283 run "$URL"); has "the tunnel uses the address this session already reached" "dat@100.101.2.3" "$o"
fresh; o=$(LISTEN=127.0.0.1:2283 run "$NET"'open_url http://localhost:2283 Immich'); has "open_url explains the tunnel" "ssh -L 2283" "$o"; hasnt "no QR code for localhost" "QR:" "$o"
fresh; o=$(LISTEN=0.0.0.0:2283 run "$NET"'open_url http://localhost:2283 Immich'); has "QR code for the LAN address" "QR:http://192.168.1.20:2283" "$o"
fresh; o=$(DISPLAY=localhost:10.0 LISTEN=127.0.0.1:2283 run "$NET"'open_url http://localhost:2283 Immich'); has "SSH with X forwarding is still SSH" "ssh -L 2283" "$o"
fresh; o=$(run "$NET"'open_url file:///opt/x.html Home'); hasnt "no QR code for a file on the server" "QR:" "$o"
fresh; printf '0|2\n' > "$TT/ans"
o=$(TSOK=true TSH=box.t1.ts.net LISTEN=127.0.0.1:2283 run "$NET"'scan_hardware(){ IMMICH_INSTALLED=true; }; generate_homepage(){ :; }; HOMEPAGE_FILE="$TT/h"; touch "$TT/h"; menu_simple'); hasnt "the menu shows no unpublished Tailscale link" "https://box" "$o"
fresh; printf '0|\n' > "$TT/ans"; o=$(LISTEN=0.0.0.0:2283 run "$NET"'module_repair'); m=$(cat "$TT/wt.log"); has "Repair's last dialog has a usable address" "http://192.168.1.20:2283" "$m"; hasnt "and not localhost" "http://localhost" "$m"
