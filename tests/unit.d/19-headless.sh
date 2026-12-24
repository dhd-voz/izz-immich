# Headless server: LVM free-space issue and the scripts the client blocks send
# to the server. Everything runs against fakes inside $TT.
CL="$HERE/../client"
echo "== headless: unused LVM space is reported, never grown"
lvmrun() {   # lvmrun <fake definitions>
    run "source '$HERE/../lib/00-api.sh'; source '$HERE/../lib/80-headless.sh'
findmnt(){ echo /dev/mapper/ubuntu--vg-ubuntu--lv; }; lsblk(){ echo lvm; }
lvs(){ echo '  ubuntu-vg ubuntu-lv'; }; vgs(){ echo '  429496729600'; }
lvextend(){ echo GREW; }; timeout(){ shift; \"\$@\"; }
$1
headless_issues_json"
}
fresh; o=$(lvmrun '');                                   has "400 GB left in the volume group is reported" '"code":"DISK_LOW"' "$o"
has "the guide shows the command" 'sudo lvextend -r -l +100%FREE /dev/ubuntu-vg/ubuntu-lv' "$o"; hasnt "nothing is grown" "GREW" "$o"
if python3 -c 'import json,sys; [json.loads(l) for l in sys.stdin if l.strip()]' <<< "$o"; then ok "issue is valid JSON"; else bad "issue is not JSON" "$o"; fi
fresh; o=$(lvmrun 'vgs(){ echo "  0"; }');               [ -z "$o" ] && ok "no free space, no issue" || bad "no free space" "$o"
fresh; o=$(lvmrun 'lsblk(){ echo part; }');              [ -z "$o" ] && ok "root without LVM, no issue" || bad "no LVM" "$o"
fresh; o=$(lvmrun 'vgs(){ return 5; }');                 has "unmeasurable is said, not silent" '"code":"DISK_LOW_UNKNOWN"' "$o"
fresh; o=$(lvmrun 'findmnt(){ return 1; }');             has "unknown root device is said" '"code":"DISK_LOW_UNKNOWN"' "$o"

echo "== headless: client blocks"
o=$(HOME="$T" bash "$CL/connect.sh" </dev/null 2>&1); rc=$?
{ [ "$rc" -ne 0 ] && grep -q 'Unbuilt script\|chưa được dựng' <<< "$o"; } && ok "an unbuilt connect.sh refuses to run" || bad "unbuilt connect.sh" "$o"
[ ! -e "$T/.ssh/izz-immich.conf" ] && ok "and writes no SSH configuration" || bad "config written by unbuilt script"
sh_block()  { sed -n "/<<'$2'\$/,/^$2\$/p" "$1" | sed '1d;$d'; }
ps1_block() { tr -d '\r' < "$1" | sed -n "/^ *\$$2 = @'\$/,/^'@\$/p" | sed '1d;$d'; }
for pair in "connect remote IZZ_REMOTE" "disable-password remote IZZ_REMOTE" "copy-photos remote IZZ_REMOTE"; do
    set -- $pair
    a=$(sh_block "$CL/$1.sh" "$3"); b=$(ps1_block "$CL/$1.ps1" "$2")
    { [ -n "$a" ] && [ "$a" = "$b" ]; } && ok "$1: Windows and macOS send the same server script" || bad "$1: server scripts differ" "$(diff <(echo "$a") <(echo "$b"))"
done

fakes() {    # fake server tools in $TT/fake; every sudo is recorded
    mkdir -p "$TT/fake" "$TT/root/usr/local/bin" "$TT/home" "$TT/root/etc/ssh/sshd_config.d" "$TT/root/etc/systemd/system" "$TT/root/usr/local/sbin"
    echo "Include /etc/ssh/sshd_config.d/*.conf" > "$TT/root/etc/ssh/sshd_config"
    printf '#!/bin/sh\necho "$*" >> "%s/sudo.log"\nif [ "$1" = install ]; then shift 7; exec install -m 755 "$@"; fi\nexec "$@"\n' "$TT" > "$TT/fake/sudo"
    cat > "$TT/fake/curl" <<X
#!/bin/sh
out=; url=
while [ \$# -gt 0 ]; do case "\$1" in -o) out=\$2; shift ;; --max-time) shift ;; http*|file*) url=\$1 ;; esac; shift; done
case "\$url" in http://127.0.0.1:8686/) [ -e "$TT/panel.up" ]; exit ;; esac
cp "$TT/release" "\$out"
X
    printf '#!/bin/sh\nVERSION="4.0.0"\n[ "$1 $2" = "web install" ] && { echo WEB-INSTALL; : > "%s/panel.up"; }\n' "$TT" > "$TT/release"
    sed -i 's/^VERSION=.*/VERSION="4.0.0"/' "$TT/release"
    chmod +x "$TT/fake/"*
}
inst() {     # inst <wanted sha> : run the install script as the server would
    { printf "WANT='%s'\nVER='4.0.0'\nURL='https://example.invalid/izz'\n" "$1"; sh_block "$CL/connect.sh" IZZ_REMOTE; } > "$TT/inst.sh"
    HOME="$TT/home" IZZ_BIN="$TT/root/usr/local/bin/izz-immich" PATH="$TT/fake:$PATH" timeout 60 bash "$TT/inst.sh" 2>&1
}
fresh; fakes; o=$(inst "$(printf '0%.0s' $(seq 64))"); rc=$?
[ "$rc" = 21 ] && ok "wrong SHA-256 stops with its own code" || bad "wrong SHA rc=$rc" "$o"
[ ! -e "$TT/root/usr/local/bin/izz-immich" ] && [ ! -e "$TT/sudo.log" ] && ok "wrong SHA-256: nothing installed, sudo never used" || bad "wrong SHA installed something" "$o"
fresh; fakes; want=$(sha256sum "$TT/release" | cut -c1-64)
o=$(inst "$want"); rc=$?; [ "$rc" = 0 ] && ok "a verified release installs" || bad "install rc=$rc" "$o"
has "web install runs after installing" "WEB-INSTALL" "$o"
: > "$TT/sudo.log"; o=$(inst "$want"); rc=$?; { [ "$rc" = 0 ] && [ ! -s "$TT/sudo.log" ]; } && ok "second run needs no sudo" || bad "second run rc=$rc" "$o $(cat "$TT/sudo.log")"
rm "$TT/panel.up"; o=$(inst "$want"); has "a stopped panel is installed again" "WEB-INSTALL" "$o"
printf '#!/bin/sh\nVERSION="4.10.0"\n' > "$TT/root/usr/local/bin/izz-immich"; chmod +x "$TT/root/usr/local/bin/izz-immich"; : > "$TT/panel.up"
printf 'x\n' > "$TT/home/.izz-immich-web-sha"
o=$(inst "$want"); has "a newer installed version is kept" 'VERSION="4.10.0"' "$(cat "$TT/root/usr/local/bin/izz-immich")"

lockfakes() {
    fakes; echo yes > "$TT/pw"
    cat > "$TT/fake/systemctl" <<X
#!/bin/sh
echo "\$*" >> "$TT/systemctl.log"
[ "\$1 \$2" = "is-active --quiet" ] && [ -e "$TT/no-timer" ] && exit 3
exit 0
X
    cat > "$TT/fake/sshd" <<X
#!/bin/sh
if [ "\$1" = -T ]; then
  if [ -f "$TT/root/etc/ssh/sshd_config.d/10-izz-immich.conf" ] && [ ! -e "$TT/override" ]; then v=no; else v=\$(cat "$TT/pw"); fi
  printf 'passwordauthentication %s\nkbdinteractiveauthentication %s\n' \$v \$v
fi
exit 0
X
    chmod +x "$TT/fake/"*
}
lock() { sh_block "$CL/disable-password.sh" IZZ_REMOTE > "$TT/lock.sh"; IZZ_ROOT="$TT/root" PATH="$TT/fake:$PATH" timeout 60 bash "$TT/lock.sh" "$@" 2>&1; }
D() { echo "$TT/root/etc/ssh/sshd_config.d/10-izz-immich.conf"; }
U() { echo "$TT/root/etc/systemd/system/izz-ssh-rollback.$1"; }
fresh; lockfakes; o=$(lock apply 10); rc=$?
{ [ "$rc" = 0 ] && [ -f "$(D)" ] && [ -f "$(U service)" ] && [ -f "$(U timer)" ]; } && ok "apply turns passwords off with a rollback armed" || bad "apply rc=$rc" "$o"
has "rollback survives a reboot: the service is enabled" "enable izz-ssh-rollback.service" "$(cat "$TT/systemctl.log")"
o=$(PATH="$TT/fake:$PATH" sh "$TT/root/usr/local/sbin/izz-ssh-rollback.sh" 2>&1); rc=$?
{ [ "$rc" = 0 ] && [ ! -e "$(D)" ] && [ ! -e "$(U service)" ]; } && ok "the rollback restores password login and removes itself" || bad "rollback rc=$rc" "$o"
fresh; lockfakes; lock apply 10 >/dev/null; o=$(lock confirm); rc=$?
{ [ "$rc" = 0 ] && [ -f "$(D)" ] && [ ! -e "$(U service)" ] && [ ! -e "$(U timer)" ]; } && ok "confirm keeps the setting and removes the rollback" || bad "confirm rc=$rc" "$o"
fresh; lockfakes; o=$(lock confirm); [ $? -ne 0 ] && ok "confirm after a rollback is not reported as success" || bad "confirm without setting" "$o"
fresh; lockfakes; : > "$TT/no-timer"; o=$(lock apply 10); rc=$?
{ [ "$rc" -ne 0 ] && [ ! -e "$(D)" ]; } && ok "no timer, no change" || bad "changed without a timer rc=$rc" "$o"
fresh; lockfakes; : > "$TT/override"; o=$(lock apply 10); rc=$?
{ [ "$rc" -ne 0 ] && [ ! -e "$(D)" ]; } && ok "if sshd still allows passwords the change is undone" || bad "override rc=$rc" "$o"
fresh; lockfakes; echo no > "$TT/pw"; o=$(lock apply 10); rc=$?
{ [ "$rc" = 10 ] && [ ! -e "$(U timer)" ]; } && ok "already off: nothing is touched" || bad "already off rc=$rc" "$o"
