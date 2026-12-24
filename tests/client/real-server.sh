#!/usr/bin/env bash
# THROW-AWAY CI RUNNER ONLY: changes sshd and systemd of this machine.
#   sudo tests/client/real-server.sh <user>
set -uo pipefail
[ "${GITHUB_ACTIONS:-}" = true ] || [ "${IZZ_THROWAWAY_VM:-}" = 1 ] || { echo "refusing to run outside CI"; exit 2; }
U=$1
HERE=$(cd "$(dirname "$0")" && pwd)
H=$(getent passwd "$U" | cut -d: -f6)
T=$(mktemp -d); chmod 755 "$T"
LOG=$T/all.log
FAIL=0
ok()  { echo "  ok   $1" | tee -a "$LOG"; }
bad() { echo "  FAIL $1" | tee -a "$LOG"; FAIL=1; }
as()  { sudo -u "$U" env HOME="$H" "$@"; }
pw()  { sshd -T | awk '$1=="passwordauthentication"{print $2}'; }

apt-get install -y -qq openssh-server >/dev/null 2>&1
chmod go-w "$H"
rm -f /etc/ssh/sshd_config.d/*.conf
echo 'PasswordAuthentication yes' > /etc/ssh/sshd_config.d/50-cloud-init.conf
mkdir -p /run/sshd && systemctl restart ssh || { echo "cannot start ssh"; exit 1; }
[ "$(pw)" = yes ] && ok "start: passwords allowed" || bad "setup: passwords not allowed"

as mkdir -p "$H/.ssh"
as ssh-keygen -q -t ed25519 -N '' -C izz-immich -f "$H/.ssh/izz_immich_ed25519"
as sh -c "cat '$H/.ssh/izz_immich_ed25519.pub' >> '$H/.ssh/authorized_keys'; chmod 600 '$H/.ssh/authorized_keys'"
mkdir -p "$T/www"; echo ok > "$T/www/index.html"
cat > "$T/release" <<X
#!/bin/sh
VERSION="4.0.0"
[ "\$1 \$2" = "web install" ] || exit 0
systemd-run --unit=izz-fake-panel python3 -m http.server 8686 --bind 127.0.0.1 --directory $T/www
X
chmod 644 "$T/release"
FP=$(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2}')
sed -e "s|@@VERSION@@|4.0.0|g" -e "s|@@SHA256@@|$(sha256sum "$T/release" | cut -c1-64)|g" \
    -e "s|@@URL@@|file://$T/release|g" "$HERE/../../client/connect.sh" > "$T/connect.sh"
chmod 644 "$T/connect.sh"
export_env="IZZ_LOCAL_PANEL=18686 IZZ_LOCAL_PHOTO=12283 IZZ_BROWSER=true"
printf '127.0.0.1\n%s\n%s\n' "$U" "$FP" > "$T/answers"
# shellcheck disable=SC2086
as env $export_env timeout 40 bash "$T/connect.sh" < "$T/answers" > "$T/connect.log" 2>&1
cat "$T/connect.log" | tee -a "$LOG"
grep -q 'connected: http://127.0.0.1:18686/' "$T/connect.log" && ok "connect: installed and tunnelled" || bad "connect"
[ -x /usr/local/bin/izz-immich ] && [ "$(stat -c %U /usr/local/bin/izz-immich)" = root ] && ok "tool installed, owned by root" || bad "tool not installed as root"

as timeout 60 bash "$HERE/../../client/disable-password.sh" > "$T/lock.log" 2>&1; rc=$?
cat "$T/lock.log" | tee -a "$LOG"
[ "$rc" = 0 ] && [ "$(pw)" = no ] && ok "disable-password: applied and confirmed" || bad "disable-password rc=$rc pw=$(pw)"
[ ! -e /etc/systemd/system/izz-ssh-rollback.timer ] && ! systemctl is-active --quiet izz-ssh-rollback.timer && ok "rollback removed after confirm" || bad "rollback still armed"

printf 'PasswordAuthentication yes\nMatch User %s\n  PasswordAuthentication yes\n' "$U" > /etc/ssh/sshd_config.d/50-cloud-init.conf
rm -f /etc/ssh/sshd_config.d/10-izz-immich.conf; systemctl restart ssh
as timeout 60 bash "$HERE/../../client/disable-password.sh" > "$T/match.log" 2>&1; rc=$?
cat "$T/match.log" | tee -a "$LOG"
[ "$rc" != 0 ] && grep -q 'NOT fully off' "$T/match.log" && grep -q '50-cloud-init.conf:3' "$T/match.log" && ok "a Match block that allows passwords is reported" || bad "Match block not noticed rc=$rc"
echo 'PasswordAuthentication yes' > /etc/ssh/sshd_config.d/50-cloud-init.conf

sed -n "/<<'IZZ_REMOTE'\$/,/^IZZ_REMOTE\$/p" "$HERE/../../client/disable-password.sh" | sed '1d;$d' > "$T/remote.sh"
reset() { rm -f /etc/ssh/sshd_config.d/10-izz-immich.conf; systemctl restart ssh; }

reset; bash "$T/remote.sh" apply 1 | tee -a "$LOG"
[ "$(pw)" = no ] && ok "applied without confirm" || bad "apply"
sleep 75
[ "$(pw)" = yes ] && ok "the real timer put passwords back" || bad "timer did not roll back"
[ ! -e /etc/systemd/system/izz-ssh-rollback.service ] && ok "rollback units removed themselves" || bad "units left"

reset; bash "$T/remote.sh" apply 10 | tee -a "$LOG"
systemctl is-enabled --quiet izz-ssh-rollback.service && ok "rollback is enabled for the next boot" || bad "not enabled"
[ -L /etc/systemd/system/multi-user.target.wants/izz-ssh-rollback.service ] && ok "linked into multi-user.target" || bad "no boot link"
# A reboot cannot be done here: start what the boot would start.
systemctl start izz-ssh-rollback.service; sleep 3
[ "$(pw)" = yes ] && ok "starting the boot unit restores passwords" || bad "boot unit did not roll back"
systemctl stop izz-ssh-rollback.timer 2>/dev/null

if [ "$FAIL" != 0 ]; then
    printf '::error title=ubuntu-real::%s\n' "$(tail -c 3500 "$LOG" | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')"
    exit 1
fi
echo "::notice title=ubuntu-real::all real sshd and systemd checks passed"
