# shellcheck shell=bash
# A program that never answers must not freeze the tool before anything started.
echo "== hanging programs"
hang71() { fresh; mkdir -p "$TT/bin"; for c in "$@"; do printf '#!/usr/bin/env bash\ncase "%s $*" in "tailscale ip"*) [ -e "$TT/ipok" ] && { echo 100.64.0.9; exit; };; esac\nexec sleep 50\n' "$c" > "$TT/bin/$c"; chmod +x "$TT/bin/$c"; done; }
run71() { local s=$SECONDS; o=$(run 'PATH="$TT/bin:$PATH"; '"$1"); W71=$((SECONDS - s)); }
quick71() { if [ "$W71" -le "$2" ]; then ok "$1 (${W71}s)"; else bad "$1: took ${W71}s"; fi; }
hang71 lspci; run71 'scan_hardware; echo "gpu=$GPU_TYPE end"'; quick71 "lspci hangs" 8; has "lspci hangs: the scan ends" "gpu=NONE end" "$o"
hang71 lsblk; run71 'scan_hardware; echo end'; quick71 "lsblk hangs" 8; has "lsblk hangs: the scan ends" "end" "$o"
hang71 nvidia-smi; run71 'lspci(){ echo "01:00.0 VGA compatible controller: NVIDIA"; }; scan_hardware; echo "$GPU_TYPE $GPU_READY"'; quick71 "nvidia-smi hangs" 14; has "nvidia-smi hangs: not ready" "NVIDIA false" "$o"
hang71 tailscale; run71 'scan_hardware; echo "ok=$TS_OK ip=$TS_IP"'; quick71 "tailscale hangs" 9; has "tailscale hangs: said to be unknown" "ok=false ip=Không rõ" "$o"
hang71 tailscale; : > "$TT/ipok"; run71 'ip(){ :; }; scan_hardware; echo "ok=$TS_OK host=$TS_HOST."'; quick71 "tailscale status hangs" 9; has "tailscale status hangs: no name" "ok=true host=." "$o"
hang71 tailscale; run71 'TS_OK=true; TS_HOST=""; LISTEN=x; port_local_addrs(){ :; }; immich_tailscale_url 2283; echo "url rc=$?"'; quick71 "link: tailscale hangs" 9; has "link: none" "url rc=1" "$o"
hang71 tailscale; run71 'serve_root_target; echo "rc=$?"'; quick71 "serve: tailscale hangs" 13; has "serve: not measured is not 'nothing there'" "rc=1" "$o"
fresh; o=$(run 'tailscale(){ echo "No serve config"; }; serve_root_target; echo "rc=$?"'); has "serve: nothing published" "rc=0" "$o"
# Not knowing who has the address, the tool must not take it.
fresh; printf '0|4\n' > "$TT/ans"; o=$(run 'ts_require(){ :; }; TS_HOST=box.ts.net; tailscale(){ echo "TS $*" >> "$TT/ts"; [ "$1 $2" != "serve status" ]; }; module_remote; echo rc=$?'); hasnt "remote access: nothing is overwritten blindly" "--bg" "$(cat "$TT/ts")"; has "remote access: says so" "Không rõ" "$(cat "$TT/wt.log")"
