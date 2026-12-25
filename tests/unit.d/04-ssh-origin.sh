# shellcheck shell=bash
# Where the administrator connects from: an address, "local" only when proven,
# otherwise "unknown". A wrong "local" lets somebody lock himself out.
echo "== where the admin connects from (04)"
# P <pid> <ppid> <name> [tty]: one process of the pretended machine
P() { mkdir -p "$TT/proc/$1/fd"; printf 'Name:\t%s\nPPid:\t%s\nUid:\t1000\t1000\t1000\t1000\n' "$3" "$2" > "$TT/proc/$1/status"
      : > "$TT/proc/$1/environ"; : > "$TT/proc/$1/cmdline"; [ -z "${4:-}" ] || echo "$4 $1" >> "$TT/ttys"; }
SS() { printf '0 0 %s %s users:(("sshd",pid=%s,fd=4))\n' "$2" "$3" "$1" >> "$TT/ss"; }
origin() { run 'PROC_DIR="$TT/proc"
ss(){ cat "$TT/ss" 2>/dev/null; }; who(){ cat "$TT/who" 2>/dev/null; }
ps(){ case "$*" in *"-t "*) awk -v t="$2" "\$1==t{print \$2}" "$TT/ttys";; *"-p "*) awk -v p="${@: -1}" "\$2==p{print \$1}" "$TT/ttys";; esac; }
loginctl(){ case "$*" in show-user*) cat "$TT/sessions" 2>/dev/null;; show-session*) cat "$TT/session-$2" 2>/dev/null;; esac; }
'"${1:-}"' origin_of_pid 100'; }
is_o() { if [ "$2" = "$3" ]; then ok "$1 -> $2"; else bad "$1 (want $2)" "$3"; fi; }
sshbox() { fresh; : > "$TT/ttys"; P 100 99 izz pts/9; P 99 50 sudo pts/3; P 50 40 bash pts/3; P 40 30 sshd; P 30 20 sshd; P 20 1 sshd; }

sshbox; SS 40 192.168.1.2:22 192.168.1.50:5555; SS 30 192.168.1.2:22 192.168.1.50:5555; is_o "ssh from the LAN through sudo" 192.168.1.50 "$(origin)"
sshbox; SS 30 100.90.1.1:22 100.101.2.3:5555; is_o "ssh over Tailscale through sudo" 100.101.2.3 "$(origin)"
sshbox; SS 30 '[::ffff:192.168.1.2]:22' '[::ffff:192.168.1.50]:5555'; is_o "mapped IPv4" 192.168.1.50 "$(origin)"
sshbox; SS 30 '[fe80::2]%eth0:22' '[fe80::9]%eth0:5555'; is_o "link-local IPv6" fe80::9 "$(origin)"
sshbox; is_o "sshd without a visible socket" unknown "$(origin)"
sshbox; printf 'SSH_CONNECTION=100.101.2.3 5 100.90.1.1 22\0' > "$TT/proc/50/environ"; is_o "the environment alone is not believed" unknown "$(origin)"
sshbox; echo 'u pts/3 2026-12-23 10:00 (192.168.1.60)' > "$TT/who"; is_o "who is the fallback" 192.168.1.60 "$(origin)"
sshbox; SS 30 127.0.0.1:22 127.0.0.1:5555; is_o "a tunnel ending on loopback" unknown "$(origin)"
sshbox; SS 30 100.90.1.1:22 100.101.2.3:5555; SS 30 192.168.1.2:4444 192.168.1.9:80
is_o "two sockets, nothing to choose by" unknown "$(origin)"
printf 'A=1\0SSH_CONNECTION=100.101.2.3 5555 100.90.1.1 22\0' > "$TT/proc/50/environ"; is_o "two sockets, chosen by the matching one" 100.101.2.3 "$(origin)"
fresh; : > "$TT/ttys"; P 100 60 bash pts/3; P 60 50 login pts/3; P 50 1 tailscaled; printf 'login\0-f\0-h\000100.101.2.3\0' > "$TT/proc/60/cmdline"; is_o "Tailscale SSH through login" 100.101.2.3 "$(origin)"
fresh; : > "$TT/ttys"; P 100 60 bash pts/3; P 60 50 tailscaled; P 50 1 tailscaled; printf 'tailscaled\0be-child\0ssh\0--remote-ip=100.101.2.4\0' > "$TT/proc/60/cmdline"; is_o "Tailscale SSH, own child" 100.101.2.4 "$(origin)"
# tmux and screen: the clients decide, not the server
tmuxbox() { sshbox; P 100 70 bash pts/7; P 70 1 "tmux: server"; ln -s /dev/null "$TT/proc/70/fd/0"; ln -s /dev/ptmx "$TT/proc/70/fd/5"; }
tmuxbox; is_o "tmux with nobody attached" unknown "$(origin)"
tmuxbox; ln -s /dev/pts/3 "$TT/proc/70/fd/7"; SS 30 100.90.1.1:22 100.101.2.3:5555; is_o "tmux attached over Tailscale" 100.101.2.3 "$(origin)"
P 150 140 bash pts/4; P 140 20 sshd; SS 140 192.168.1.2:22 192.168.1.50:6666; ln -s /dev/pts/4 "$TT/proc/70/fd/8"; is_o "a second tmux client from the LAN wins" 192.168.1.50 "$(origin)"
fresh; : > "$TT/ttys"; P 100 70 bash pts/7; P 70 1 screen; printf 'SCREEN\0-S\0x\0' > "$TT/proc/70/cmdline"
ln -s /dev/tty1 "$TT/proc/70/fd/7"; P 90 80 screen tty1; echo screen > "$TT/proc/90/cmdline"; P 80 1 login tty1; is_o "screen on the console" local "$(origin)"
# console and desktop
fresh; : > "$TT/ttys"; P 100 90 bash tty1; P 90 1 login tty1; is_o "text console" local "$(origin)"
desk() { fresh; : > "$TT/ttys"; : > "$TT/ss"; P 100 95 bash pts/1; P 95 94 gnome-terminal-; P 94 1 systemd; echo 2 > "$TT/sessions"; printf 'Remote=no\nSeat=seat0\nType=wayland\nClass=user\nState=active\n' > "$TT/session-2"; }
desk; is_o "terminal on the desktop" local "$(origin)"
desk; echo "2 5" > "$TT/sessions"; printf 'Remote=yes\nSeat=\nType=tty\nClass=user\nState=active\n' > "$TT/session-5"; is_o "desktop plus a remote session" unknown "$(origin)"
desk; echo '0 0 192.168.1.2:3389 192.168.1.50:7777' > "$TT/ss"; is_o "desktop watched over RDP" unknown "$(origin)"
desk; sed -i 's/^Seat=.*/Seat=/' "$TT/session-2"; is_o "desktop without a seat (xrdp, VNC)" unknown "$(origin)"
fresh; : > "$TT/ttys"; P 100 95 bash; P 95 1 cockpit-bridge; is_o "web terminal" unknown "$(origin)"
fresh; : > "$TT/ttys"; P 100 1 izz; is_o "service without a terminal" unknown "$(origin 'export SSH_CONNECTION="100.101.2.3 1 2 3";')"

for a in 100.64.0.1 100.127.255.254 fd7a:115c:a1e0::1; do fresh; has "$a is Tailscale" rc=0 "$(run "is_tailnet_addr $a; echo rc=\$?")"; done
for a in 100.1.2.3 100.63.0.1 100.128.0.1 100.200.1.1 192.168.1.1 fd7a:115c::1 unknown 100.64.evil.com; do fresh; has "$a is not Tailscale" rc=1 "$(run "is_tailnet_addr $a; echo rc=\$?")"; done

tsonly='TS_HOST=box.ts.net; ts_require(){ :; }; foreign_firewall(){ echo REACHED >> "$TT/wt.log"; echo firewalld; }; ssh_origin(){ echo "$O"; }; security_tailscale_only; true'
for a in unknown "" 100.1.2.3 192.168.1.5; do fresh; run "O='$a'; $tsonly" >/dev/null; hasnt "Tailscale-only refuses origin '$a'" REACHED "$(cat "$TT/wt.log")"; done
for a in local 100.101.2.3; do fresh; run "O='$a'; $tsonly" >/dev/null; has "Tailscale-only accepts origin '$a'" REACHED "$(cat "$TT/wt.log")"; done

# The same with real processes: a real tmux client below a process named sshd.
if command -v tmux >/dev/null && command -v script >/dev/null; then
    fresh; SK="o4$$"; cp "$(command -v bash)" "$TT/sshd"
    cat > "$TT/in.sh" <<X
source "$T/lib.sh"; ss(){ awk '{print "0 0 100.90.1.1:22 100.101.2.3:5 users:((\"sshd\",pid=" \$1 ",fd=4))"}' "$TT/pid"; }
until [ -s "$TT/pid" ] && [ -e "$TT/go" ]; do sleep 0.1; done; ssh_origin > "$TT/o1"; mv "$TT/o1" "$TT/out"; sleep 5
X
    tmux -L "$SK" new-session -d "TT='$TT' bash '$TT/in.sh'" </dev/null
    TERM=xterm timeout 15 "$TT/sshd" -c "echo \$\$ > '$TT/pid'; script -qc 'tmux -L $SK attach' /dev/null; true" >/dev/null 2>&1 </dev/null &
    for _ in $(seq 50); do [ -n "$(tmux -L "$SK" list-clients 2>/dev/null)" ] && break; sleep 0.1; done; : > "$TT/go"
    for _ in $(seq 60); do [ -s "$TT/out" ] && break; sleep 0.1; done
    is_o "real tmux client under sshd" 100.101.2.3 "$(cat "$TT/out" 2>/dev/null)"
    tmux -L "$SK" kill-server 2>/dev/null; wait $! 2>/dev/null
fi

echo "== the address printed for ssh is one that works (04)"
# A machine with two cards, Docker, a VM bridge and Tailscale. hostname -I names
# the wrong one first, as on the machine where this was found.
NIC='hostname(){ echo "10.10.5.10 10.10.10.45 172.17.0.1"; }
ip(){ case "$*" in *"route show default"*) echo "default via 10.10.5.1 dev enp1s0";;
  *"addr show dev"*) echo "2: enp1s0    inet 10.10.5.10/24 scope global enp1s0";;
  *) printf "%s\n" "3: enp2s0    inet 10.10.10.45/24 scope global enp2s0" "4: docker0    inet 172.17.0.1/16 scope global docker0" \
       "5: br-1a2b    inet 172.18.0.1/16 scope global br-1a2b" "6: veth9@if2    inet 172.19.0.1/16 scope global veth9" "7: virbr0    inet 192.168.122.1/24 scope global virbr0" \
       "8: tailscale0    inet 100.101.2.3/32 scope global tailscale0" "2: enp1s0    inet 10.10.5.10/24 scope global enp1s0";; esac; }
'
W04="$HERE/../lib/50-web.sh"
access() { run 'PROC_DIR="$TT/proc"; timeout(){ shift; "$@"; }; ss(){ cat "$TT/ss" 2>/dev/null; }; who(){ :; }
tailscale(){ case "$*" in "ip -4") [ -n "${TSIP:-}" ] && echo "$TSIP";; "serve status --json") cat "$TT/serve.json" 2>/dev/null || echo "{}";; "status --json") return 1;; esac; }
'"$NIC"'source "'"$W04"'"; '"${1:-}"' web_print_access 8686'; }
# sudo -> login shell: only a parent still has SSH_CONNECTION.
parent() { fresh; : > "$TT/ttys"; : > "$TT/ss"; P '$$' 99 izz; P 99 50 sudo; P 50 1 bash; printf 'A=1\0SSH_CONNECTION=%s\0' "$1" > "$TT/proc/50/environ"; }
addr() { run 'PROC_DIR="$TT/proc"; mkdir -p "$TT/proc/$$"; printf "PPid:\t99\n" > "$TT/proc/$$/status"; '"${1:-}"' a=$(ssh_server_addr); echo "rc=$? a=$a"'; }
behind() { fresh; mkdir -p "$TT/proc/99" "$TT/proc/50"; printf 'PPid:\t50\n' > "$TT/proc/99/status"; printf 'PPid:\t1\n' > "$TT/proc/50/status"; printf 'A=1\0SSH_CONNECTION=%s\0' "$1" > "$TT/proc/50/environ"; }
unset SSH_CONNECTION
behind "10.10.10.9 5000 10.10.10.45 22"; is_o "session address through sudo" "rc=0 a=10.10.10.45" "$(addr)"
behind "10.10.10.9 5000 10.10.10.45 22"; is_o "own SSH_CONNECTION comes first" "rc=0 a=10.0.0.7" "$(addr 'SSH_CONNECTION="1.2.3.4 1 10.0.0.7 22";')"
behind "::ffff:10.0.0.9 5 ::ffff:10.10.10.45 22"; is_o "IPv4-mapped session address" "rc=0 a=10.10.10.45" "$(addr)"
for x in 127.0.0.1 ::1 server.local '$(id)'; do behind "10.0.0.9 5 $x 22"; is_o "refused session address $x" "rc=1 a=" "$(addr)"; done
fresh; mkdir -p "$TT/proc"; is_o "no ssh session" "rc=1 a=" "$(addr)"

fresh; o=$(run "$NIC"'own_ipv4s'); is_o "real cards only, default route first" "10.10.5.10 10.10.10.45" "$(paste -sd' ' - <<< "$o")"

behind "10.10.10.9 5000 10.10.10.45 22"; printf 'PPid:\t99\n' > "$TT/self"
o=$(SUDO_USER=dhd access 'mkdir -p "$TT/proc/$$"; cp "$TT/self" "$TT/proc/$$/status";')
has "session address wins over the first of hostname -I" "dhd@10.10.10.45" "$o"; hasnt "and the other one is not offered" "10.10.5.10" "$o"; hasnt "nor a list" "nhiều địa chỉ" "$o"
hasnt "no Tailscale, no Tailscale line" "web tailscale" "$o"
fresh; o=$(SUDO_USER=dhd access)
has "without a session: the default route" "dhd@10.10.5.10" "$o"; has "and the others are listed" "thay bằng: 10.10.10.45" "$o"
for x in 172.17 172.18 172.19 192.168.122; do hasnt "bridge $x never appears" "$x" "$o"; done
fresh; o=$(TSIP=100.101.2.3 access); has "Tailscale connected: the command is offered" "sudo izz-immich web tailscale" "$o"; hasnt "but no https address" "https://" "$o"
served='{"TCP":{"10443":{"HTTPS":true}},"Web":{"box.tail1.ts.net:10443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8686"}}}}}'
fresh; echo "WEB_TAILNET=box.tail1.ts.net" >> "$TT/state/state"; echo "$served" > "$TT/serve.json"; o=$(TSIP=100.101.2.3 access)
has "published: the tailnet address is printed" "https://box.tail1.ts.net:10443" "$o"; hasnt "and publishing is not offered again" "sudo izz-immich web tailscale" "$o"
n1=$(grep -n 'https://box' <<< "$o" | cut -d: -f1); n2=$(grep -n 'ssh -N' <<< "$o" | cut -d: -f1)
[ "${n1:-99}" -lt "${n2:-0}" ] && ok "published: it comes first" || bad "order" "$o"
fresh; echo "WEB_TAILNET=box.tail1.ts.net" >> "$TT/state/state"; o=$(TSIP=100.101.2.3 access); hasnt "remembered but not published: no dead address" "https://box" "$o"
