# shellcheck shell=bash
# lib/70-security-check.sh: read-only patch and intrusion-sign detectors.
echo "== security check: patches and signs"

SEC_LOAD='. "'"$HERE"'/../lib/00-api.sh"; . "'"$HERE"'/../lib/70-security-check.sh"
SEC_ROOT="$TT/root"; PATH="$TT/bin:$PATH"
'
sec_run() { run "$SEC_LOAD$1"; }
sec_fake() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$TT/bin/$1"; chmod +x "$TT/bin/$1"; }
# A quiet machine: one root account, Immich + Beszel + Dockhand, sshd only.
sec_fresh() {
    fresh; local r="$TT/root"
    mkdir -p "$TT/bin" "$r/etc/systemd/system" "$r/etc/cron.d" "$r/root/.ssh" "$r/home/an/.ssh" "$r/proc/10" \
             "$r/run/izz-immich" "$r/boot" "$r/var/lib/apt/periodic"
    printf 'root:x:0:0::/root:/bin/bash\nan:x:1000:1000::/home/an:/bin/bash\n' > "$r/etc/passwd"
    echo "ssh-ed25519 AAAA owner" > "$r/root/.ssh/authorized_keys"
    echo "[Unit]" > "$r/etc/systemd/system/izz.service"
    ln -s /usr/sbin/sshd "$r/proc/10/exe"
    : > "$r/var/lib/apt/periodic/update-success-stamp"
    : > "$r/boot/vmlinuz-6.8.0-100-generic"
    printf 'tcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:(("sshd",pid=10,fd=3))\n' > "$TT/ss.txt"
    printf '%s\n' '/immich_server|ghcr.io/immich-app/immich-server:v3.4.3|false|/opt/immich-app/library,' \
                  '/beszel-agent|henrygd/beszel-agent:latest|false|/var/run/docker.sock,' \
                  '/dockhand|fnsys/dockhand:latest|false|/var/run/docker.sock,/opt/dockhand,' > "$TT/ctr.txt"
    sec_fake ss 'cat "$TT/ss.txt"'
    sec_fake uname 'echo 6.8.0-100-generic'
    sec_fake dpkg-query 'case "$*" in *docker.io*) exit 1;; esac; echo "install ok installed"'
    sec_fake apt-get 'cat "$TT/apt.txt" 2>/dev/null; exit 0'
    sec_fake tailscale '[ "$1" = version ] && echo "${FAKE_TS:-1.104.4}"'
    sec_fake docker 'case "$*" in info*) [ "${FAKE_DOCKER:-up}" = up ];; version*) echo "${FAKE_ENGINE:-29.10.2}";;
      "ps -q") [ "${FAKE_DOCKER:-up}" = up ] || exit 1; seq 1 "$(wc -l < "$TT/ctr.txt")";;
      inspect*) cat "$TT/ctr.txt";; *) exit 1;; esac'
}
sec_base() { sec_run 'sec_baseline_save' >/dev/null; }
sec_json_ok() { if python3 -c 'import json,sys; assert isinstance(json.loads(sys.argv[1]),list)' "$2" 2>/dev/null; then ok "$1"; else bad "$1" "$2"; fi; }

sec_fresh; o=$(sec_run 'sec_baseline_save; echo rc=$?'); has "baseline is saved" "rc=0" "$o"; has "baseline warns it is worthless on a suspect machine" "vô giá trị" "$o"
o=$(sec_run 'sec_signs_json'); [ "$o" = "[]" ] && ok "quiet machine with Beszel and Dockhand raises nothing" || bad "quiet machine raised" "$o"
o=$(sec_run 'sec_report'); hasnt "never says the machine is clean" "máy sạch." "$o"; has "report says this is no proof of a clean machine" "không chứng minh máy sạch" "$o"
o=$(sec_run 'sec_verdict "$(sec_signs_json)"'); [ "$o" = normal ] && ok "verdict normal" || bad "verdict" "$o"

sec_fresh; o=$(sec_run 'sec_signs_json'); has "no baseline is unknown, not silent" "SIGNS_OF_INTRUSION_UNKNOWN" "$o"; sec_json_ok "no-baseline JSON" "$o"
o=$(sec_run 'sec_verdict "$(sec_signs_json)"'); [ "$o" = review ] && ok "unknown is not 'normal'" || bad "verdict unknown" "$o"

sec_sign() { # <name> <severity> <needle> <setup code>
    sec_fresh; sec_base; eval "$4"
    local j; j=$(sec_run 'sec_signs_json')
    sec_json_ok "$1: valid JSON" "$j"; has "$1: flagged" "$3" "$j"; has "$1: severity $2" "\"severity\":\"$2\"" "$j"
}
sec_sign "second UID 0" critical "toor" 'echo "toor:x:0:0::/root:/bin/sh" >> "$TT/root/etc/passwd"'
sec_sign "ld.so.preload" critical "ld.so.preload" 'echo /tmp/x.so > "$TT/root/etc/ld.so.preload"'
sec_sign "new ssh key" warning "authorized_keys" 'echo "ssh-ed25519 BBBB x" >> "$TT/root/root/.ssh/authorized_keys"'
sec_sign "new user key file" warning "/home/an/.ssh/authorized_keys" 'echo "ssh-ed25519 C y" > "$TT/root/home/an/.ssh/authorized_keys"'
sec_sign "new timer" warning "evil.timer" 'echo "[Timer]" > "$TT/root/etc/systemd/system/evil.timer"'
sec_sign "new cron" warning "cron.d/upd" 'echo "* * * * * root x \"q\"" > "$TT/root/etc/cron.d/upd"'
sec_sign "program in /tmp" critical "/tmp/.x/miner" 'mkdir "$TT/root/proc/11"; ln -s /tmp/.x/miner "$TT/root/proc/11/exe"'
sec_sign "deleted program" warning "(deleted)" 'mkdir "$TT/root/proc/12"; ln -s "/usr/bin/a (deleted)" "$TT/root/proc/12/exe"'
sec_sign "Docker API open" critical "2375" 'echo "tcp LISTEN 0 1 0.0.0.0:2375 0.0.0.0:* users:((\"dockerd\",pid=1,fd=1))" >> "$TT/ss.txt"'
sec_sign "privileged container" critical "/bad" 'echo "/bad|evil/img:1|true|/x," >> "$TT/ctr.txt"'
sec_sign "host root mount" critical "/bad2" 'echo "/bad2|evil/img:1|false|/," >> "$TT/ctr.txt"'
sec_sign "unknown listening port" warning "4444" 'echo "tcp LISTEN 0 1 0.0.0.0:4444 0.0.0.0:* users:((\"nc\",pid=9,fd=1))" >> "$TT/ss.txt"'

sec_fresh; sec_base
echo 'tcp LISTEN 0 1 100.101.2.3:41234 0.0.0.0:* users:(("tailscaled",pid=9,fd=1))' >> "$TT/ss.txt"
o=$(sec_run 'sec_signs_json'); [ "$o" = "[]" ] && ok "random tailnet port is not a sign" || bad "tailnet port" "$o"
sec_fresh; sec_base; sec_fake ss 'exit 1'; o=$(sec_run 'sec_signs_json'); has "unmeasurable ports are unknown" "SIGNS_OF_INTRUSION_UNKNOWN" "$o"
sec_fresh; sec_base; o=$(FAKE_DOCKER=down sec_run 'sec_signs_json'); has "docker down is unknown" "SIGNS_OF_INTRUSION_UNKNOWN" "$o"
sec_fresh; sec_base; rm "$TT/root/etc/passwd"; o=$(sec_run 'sec_signs_json'); has "unreadable accounts are unknown" "SIGNS_OF_INTRUSION_UNKNOWN" "$o"
sec_fresh; echo "toor:x:0:0::/root:/bin/sh" >> "$TT/root/etc/passwd"
o=$(sec_run 'sec_baseline_save; echo rc=$?'); has "baseline refused on a suspicious machine" "rc=1" "$o"
[ -e "$TT/state/security-baseline" ] && bad "baseline written anyway" || ok "no baseline written"
sec_fresh; sec_fake ss 'exit 1'; o=$(sec_run 'sec_baseline_save; echo rc=$?'); has "partial baseline is refused" "rc=1" "$o"

echo "== security check: patches"
sec_fresh; o=$(sec_run 'sec_patch_json'); [ "$o" = "[]" ] && ok "patched machine: nothing pending" || bad "patched" "$o"
sec_fresh; o=$(FAKE_ENGINE=29.5.0 sec_run 'sec_patch_json'); has "old Docker is pending" "PATCHES_PENDING" "$o"; has "shows the version" "29.5.0" "$o"; sec_json_ok "patch JSON" "$o"
sec_fresh; o=$(FAKE_TS=1.98.8 sec_run 'sec_patch_json'); has "old Tailscale is pending" "1.98.8" "$o"
sec_fresh; echo 'Inst sudo [1.9] (1.10 Ubuntu:24.04/noble-security [amd64])' > "$TT/apt.txt"
o=$(sec_run 'sec_patch_json'); has "Ubuntu security package is pending" "PATCHES_PENDING" "$o"; has "marked security" '"security":true' "$o"
sec_fresh; o=$(sec_run 'SEC_FLOOR_EXPIRES=2000-01-01; sec_patch_json'); has "expired table says unknown" "PATCHES_PENDING_UNKNOWN" "$o"
sec_fresh; touch -d '30 days ago' "$TT/root/var/lib/apt/periodic/update-success-stamp"; o=$(sec_run 'sec_patch_json'); has "stale package lists are unknown" "PATCHES_PENDING_UNKNOWN" "$o"
sec_fresh; sec_fake apt-get 'exit 100'; o=$(sec_run 'sec_patch_json'); has "failing apt is unknown" "PATCHES_PENDING_UNKNOWN" "$o"
sec_fresh; : > "$TT/root/run/reboot-required"; o=$(sec_run 'sec_patch_json'); has "reboot flag" "REBOOT_REQUIRED" "$o"
sec_fresh; : > "$TT/root/boot/vmlinuz-6.8.0-155-generic"; o=$(sec_run 'sec_patch_json'); has "newer installed kernel needs reboot" "REBOOT_REQUIRED" "$o"
sec_fresh; rm "$TT/root/boot"/*; o=$(sec_run 'sec_patch_json'); has "no way to tell about reboot is unknown" "REBOOT_REQUIRED_UNKNOWN" "$o"
