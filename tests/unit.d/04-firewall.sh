# shellcheck shell=bash
# The dead-man switch, late confirmation, and a dashboard that asks the firewall
# instead of the stored flag. ufw, iptables, systemctl and the rollback itself
# are pretended; the generated job and all decisions are the real ones.
echo "== firewall: dead-man switch and live state (04)"
fw() { # a machine in the middle of an unconfirmed change
    fresh; mkdir -p "$TT/bin" "$TT/sd" "$TT/proc/sys/kernel/random" "$TT/state/fw-snapshot"
    echo boot-A > "$TT/proc/sys/kernel/random/boot_id"; echo '1000.55 1.0' > "$TT/proc/uptime"
    echo old > "$TT/state/fw-snapshot/compose.yml"; echo on > "$TT/ufw"; echo '127.0.0.1:2283' > "$TT/addrs"
    cat > "$TT/bin/ufw" <<'X'
#!/usr/bin/env bash
[ "$LANGUAGE" = C ] || { echo 'État : actif'; exit; }
case "$(cat "$TT/ufw")" in
 on) printf 'Status: active\nLogging: on (low)\nDefault: deny (incoming), allow (outgoing), deny (routed)\n\nAnywhere on tailscale0     ALLOW IN    Anywhere\n';;
 open) printf 'Status: active\nDefault: allow (incoming), allow (outgoing)\nAnywhere on tailscale0     ALLOW IN    Anywhere\n';;
 off) echo 'Status: inactive';; *) echo ERROR >&2; exit 1;; esac
X
    cat > "$TT/bin/iptables" <<'X'
#!/usr/bin/env bash
[ -e "$TT/nochain" ] && { echo 'iptables: No chain/target/match by that name.' >&2; exit 1; }
printf -- '-N DOCKER-USER\n-A DOCKER-USER -j ufw-user-forward\n-A DOCKER-USER -d 172.18.0.0/16 -m conntrack --ctstate NEW -j ufw-docker-logging-deny\n'
X
    cat > "$TT/bin/systemctl" <<'X'
#!/usr/bin/env bash
echo "$*" >> "$TT/sc.log"
case "$*" in
 "disable --now izz-rollback.timer") rm -f "$TT/timer";;
 "enable --now izz-rollback.timer") [ -e "$TT/noarm" ] || : > "$TT/timer";;
 *is-active*izz-rollback.timer|*is-enabled*izz-rollback.timer) [ -e "$TT/timer" ];;
 *is-active*|*is-enabled*) [ "${FAKE_TIMER:-on}" = on ];;
esac
X
    printf '#!/bin/sh\nexit 0\n' > "$TT/bin/logger"; cp "$TT/bin/logger" "$TT/bin/sleep"
    cat > "$TT/roll" <<'X'
#!/usr/bin/env bash
echo ROLLED >> "$TT/rolls"; [ -e "$TT/rollfail" ] && exit 1; echo off > "$TT/ufw"; exit 0
X
    chmod 755 "$TT"/bin/* "$TT/roll"
}
F='export PATH="$TT/bin:$PATH" LANGUAGE=fr; PROC_DIR="$TT/proc"; FW_ROLLBACK_SCRIPT="$TT/roll"; FW_ROLLBACK_LOCK="$TT/roll.lock"; FW_DEADMAN_SCRIPT="$TT/job"
FW_DEADMAN_SERVICE="$TT/sd/izz-rollback.service"; FW_DEADMAN_TIMER="$TT/sd/izz-rollback.timer"; FW_TXN_ACTIVE=true
port_local_addrs(){ cat "$TT/addrs"; }; install_fw_subnet_sync(){ :; }; fw_verify_restored(){ [ ! -e "$TT/differs" ]; }
'
job() { run "$F"' bash "$TT/job"; echo rc=$?'; }
rolls() { cat "$TT/rolls" 2>/dev/null | wc -l; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want $2, got $3)" "${4:-}"; fi; }

fw; o=$(run "$F arm_deadman; echo rc=\$?"); has "arming succeeds" rc=0 "$o"
[ -s "$TT/state/fw-deadman" ] && [ -x "$TT/job" ] && ok "deadline and job are on disk" || bad "not on disk" "$o"
has "the timer starts at boot too" "WantedBy=timers.target" "$(cat "$TT/sd/izz-rollback.timer")"
hasnt "no transient timer" systemd-run "$(sed -n '/^deadman_setup()/,/^}/p' "$T/lib.sh")"
command -v systemd-analyze >/dev/null && { o=$(systemd-analyze verify "$TT/sd/izz-rollback.timer" "$TT/sd/izz-rollback.service" 2>&1 | grep -F "$TT/sd"); eq "systemd accepts the units" "" "$o"; }
job >/dev/null; eq "before the deadline nothing happens" 0 "$(rolls)"
echo '1700.00 1' > "$TT/proc/uptime"; job >/dev/null; eq "at the deadline it rolls back" 1 "$(rolls)"
[ ! -e "$TT/state/fw-deadman" ] && [ ! -e "$TT/timer" ] && [ ! -e "$TT/state/fw-snapshot" ] && ok "then it is disarmed and the snapshot retired" || bad "leftovers"
has "the reason is recorded" reason=timeout "$(cat "$TT/state/fw-deadman.last")"
job >/dev/null; eq "a second run does nothing" 1 "$(rolls)"
o=$(run "$F fw_confirm_keep 2283; echo rc=\$?; echo txn=\$FW_TXN_ACTIVE"); has "late Yes is not kept" rc=1 "$o"; has "late Yes says so" "TỰ HOÀN TÁC" "$o"; has "nothing left to undo at exit" txn=false "$o"
eq "late Yes does not roll back twice" 1 "$(rolls)"; hasnt "late Yes does not set the mode" FW_MODE=tailscale-only "$(cat "$TT/state/state")"
o=$(run "$F fw_rollback_now; echo rc=\$?"); has "late No reports the truth" rc=0 "$o"; eq "late No does not roll back twice" 1 "$(rolls)"
: > "$TT/differs"; o=$(run "$F fw_rollback_now; echo rc=\$?"); has "a state that differs is not called restored" rc=1 "$o"

fw; run "$F arm_deadman" >/dev/null; echo boot-B > "$TT/proc/sys/kernel/random/boot_id"; echo '20.00 1' > "$TT/proc/uptime"; echo FW_MODE=tailscale-only >> "$TT/state/state"
job >/dev/null; eq "a reboot before the deadline rolls back" 1 "$(rolls)"; has "reason: reboot" reason=reboot "$(cat "$TT/state/fw-deadman.last")"; hasnt "a stale mode flag is cleared" FW_MODE=tailscale-only "$(cat "$TT/state/state")"
fw; run "$F arm_deadman" >/dev/null; : > "$TT/rollfail"; echo '1700.00 1' > "$TT/proc/uptime"
job >/dev/null; [ -e "$TT/state/fw-deadman" ] && ok "a failed rollback stays armed" || bad "failed rollback was disarmed"
for _ in 1 2 3 4 5; do job >/dev/null; done; eq "it gives up after 5 tries" 5 "$(rolls)"; [ -e "$TT/state/fw-snapshot/incomplete" ] && ok "and marks the snapshot" || bad "no marker"
o=$(run "$F $dash"); has "the dashboard shows the unfinished change" "DỞ DANG" "$o"
o=$(run "$F"' TS_HOST=b.ts.net; ts_require(){ :; }; ssh_origin(){ echo local; }; fw_snapshot(){ echo SNAPSHOT; return 1; }; security_tailscale_only; echo rc=$?'); has "a new change is refused meanwhile" rc=1 "$o"; hasnt "and takes no snapshot" SNAPSHOT "$o"
fw; : > "$TT/noarm"; o=$(run "$F arm_deadman; echo rc=\$?"); has "a timer that does not start is not armed" rc=1 "$o"; [ ! -e "$TT/state/fw-deadman" ] && ok "nothing stays pending" || bad "still pending"

keep() { run "$F arm_deadman >/dev/null; ${1:-} fw_confirm_keep 2283; echo rc=\$?"; }
fw; o=$(keep); has "Yes in time is kept" rc=0 "$o"; has "the mode is stored" FW_MODE=tailscale-only "$(cat "$TT/state/state")"; eq "nothing rolled back" 0 "$(rolls)"; [ ! -e "$TT/state/fw-deadman" ] && ok "the switch is off" || bad "still armed"
[ -e "$TT/state/fw-snapshot/compose.yml" ] && ok "the snapshot stays for a later undo" || bad "snapshot gone"
for c in 'rm "$TT/timer";' 'echo off > "$TT/ufw";' 'echo open > "$TT/ufw";' ': > "$TT/nochain";' 'echo 0.0.0.0:2283 > "$TT/addrs";' ': > "$TT/addrs";' 'install_fw_subnet_sync(){ return 1; };'; do
    fw; o=$(keep "$c"); has "not kept after: $c" rc=1 "$o"; eq "  rolled back" 1 "$(rolls)" "$o"; hasnt "  mode not stored" FW_MODE=tailscale-only "$(cat "$TT/state/state")"; done

live() { fw; echo FW_MODE=tailscale-only >> "$TT/state/state"; run "$F docker_subnet_hash(){ :; }; ${1:-} $dash"; }
o=$(live); hasnt "firewall in order: no complaint" "ường lửa" "$o"
for c in 'echo off > "$TT/ufw";' 'echo open > "$TT/ufw";' ': > "$TT/nochain";'; do o=$(live "$c"); has "dashboard sees the real firewall: $c" "KHÔNG còn đúng" "$o"; hasnt "  not healthy" "$HEALTHY" "$o"; done
o=$(live 'echo broken > "$TT/ufw";'); has "unreadable is said to be unknown" "Không kiểm được tường lửa" "$o"
for c in "on active rc=0" "off inactive rc=0" "broken rc=1"; do fw; echo "${c%% *}" > "$TT/ufw"; o=$(run "$F ufw_state_word; echo rc=\$?"); eq "snapshot reads '${c%% *}' as '${c#* }', whatever the language" "${c#* }" "$(xargs <<< "$o")"; done

echo "== pinned downloads (04)"
P2='export PATH="$TT/bin:$PATH"; UFW_DOCKER_BIN="$TT/ufw-docker"; curl(){ local o; while [ $# -gt 0 ]; do [ "$1" = -o ] && o="$2"; shift; done; printf "#!/bin/sh\necho RAN >> $TT/ran\n" > "$o"; }
'
fw; o=$(run "$P2 install_ufw_docker; echo rc=\$?"); has "a different ufw-docker is refused" rc=1 "$o"; [ ! -e "$TT/ran" ] && [ ! -e "$TT/ufw-docker" ] && ok "and neither installed nor run" || bad "it was used"
fw; o=$(run "$P2"'UFW_DOCKER_SHA256=$(printf "#!/bin/sh\necho RAN >> $TT/ran\n" | sha256sum | cut -d" " -f1); install_ufw_docker; echo rc=$?'); has "the pinned one is used" rc=0 "$o"; [ -e "$TT/ran" ] && ok "and run" || bad "not run" "$o"
if command -v gpg >/dev/null; then
    fresh; export GNUPGHOME="$TT/g"; mkdir -m 700 "$GNUPGHOME"
    for u in a b; do gpg --batch --quiet --passphrase '' --quick-gen-key "$u@example.invalid" ed25519 sign never 2>/dev/null; done
    FA=$(gpg --list-keys --with-colons a@example.invalid | awk -F: '$1=="fpr"{print $10; exit}')
    gpg --armor --export a@example.invalid > "$TT/a.asc"; gpg --armor --export > "$TT/ab.asc"; gpgconf --kill gpg-agent; unset GNUPGHOME; echo junk > "$TT/j.asc"
    for c in "a.asc $FA 0" "a.asc $(sed 's/./0/' <<< "$FA")F 1" "ab.asc $FA 1" "j.asc $FA 1"; do set -- $c; o=$(run "apt_key_is '$TT/$1' $2; echo rc=\$?"); has "repository key $1 -> rc=$3" "rc=$3" "$o"; done
fi
