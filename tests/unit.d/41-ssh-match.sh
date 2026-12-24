# shellcheck shell=bash
# client/disable-password.sh, server part, asked with the real sshd (security review 2, N3).
echo "== SSH passwords left on by a Match block"
SSHD41=$(command -v sshd || true)
if [ -n "$SSHD41" ]; then
fresh; E41="$TT/root/etc/ssh"; mkdir -p "$E41/sshd_config.d" "$TT/b41"
sed -n "/<<'IZZ_REMOTE'\$/,/^IZZ_REMOTE\$/p" "$HERE/../client/disable-password.sh" | sed '1d;$d' > "$TT/remote.sh"
awk "/@'\$/{on=1;next} /^'@/{on=0} on" "$HERE/../client/disable-password.ps1" | tr -d '\r' | cmp -s - "$TT/remote.sh" && ok "Windows and Linux send the same server part" || bad "the two server parts differ"
ssh-keygen -q -t ed25519 -N '' -f "$TT/hk"
# sshd stops without this folder, which exists only while the SSH service has run.
RUN41=; [ -d /run/sshd ] || { mkdir -m 755 /run/sshd && RUN41=1; }
printf '#!/bin/sh\nexec %s "$@" -f %s/sshd_config -h %s/hk\n' "$SSHD41" "$E41" "$TT" > "$TT/b41/sshd"
printf '#!/bin/sh\nprintf "root:x:0:0::/root:/bin/bash\\ndaemon:x:1:1::/:/usr/sbin/nologin\\n"\n' > "$TT/b41/getent"
printf '#!/bin/sh\nexit 0\n' > "$TT/b41/systemctl"; chmod 755 "$TT"/b41/*
printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' > "$E41/sshd_config.d/10-izz-immich.conf"
m41() {   # <name> <expected exit> <needle> <text of the other file>
    # The real sshd reads the real path of an Include, the script adds the test root.
    printf 'Include %s\n' "$TT/root/etc/ssh/sshd_config.d/*.conf" > "$E41/sshd_config"; printf "$4" > "$E41/sshd_config.d/50-x.conf"
    local o rc; "$TT/b41/sshd" -T >/dev/null 2>"$TT/e41" || { bad "$1: sshd refuses the example" "$(cat "$TT/e41")"; return; }
    sed "s#case \$p in /\*) p=\$R\$p#case \$p in /*) p=\$p#" "$TT/remote.sh" > "$TT/r.sh"
    o=$(PATH="$TT/b41:$PATH" IZZ_ROOT="$TT/root" bash "$TT/r.sh" apply 2>&1); rc=$?
    [ "$rc" = "$2" ] && ok "$1" || bad "$1 (exit $rc)" "$o"; [ -z "$3" ] || has "$1: named" "$3" "$o"
}
m41 "no Match block: off" 10 "" ''
m41 "a later global yes changes nothing" 10 "" 'PasswordAuthentication yes\n'
m41 "Match User" 16 "  root" 'Match User root\n PasswordAuthentication yes\n'
m41 "Match Address is found in the file" 16 "50-x.conf:2" 'match address 192.168.0.0/16\n\tpasswordauthentication yes\n'
m41 "other spellings" 16 "50-x.conf:3" 'Match Group family\n X11Forwarding no\n  KbdInteractiveAuthentication="yes" # home\n'
m41 "Match that says no" 10 "" 'Match User root\n PasswordAuthentication no\n#PasswordAuthentication yes\n'
echo 'PasswordAuthentication yes' > "$E41/family.inc"
m41 "a file included inside a Match block" 16 "family.inc:1" "Match Address 10.0.0.0/8\n Include $TT/root/etc/ssh/family.inc\n"
printf '#!/bin/sh\nexit 1\n' > "$TT/b41/getent"; m41 "accounts that cannot be listed are not called fine" 16 "?" ''
[ -z "$RUN41" ] || rmdir /run/sshd
else echo "  skip: no sshd here"; fi
