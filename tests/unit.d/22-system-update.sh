# shellcheck shell=bash
# system.update (lib/25-system-update.sh), driven through api_main like the web does.
# Uses the sandbox of 15-actions.sh; apt-get and dpkg below have a memory: what
# was installed is no longer pending.
echo "== system updates"
declare -F a15_new >/dev/null || { echo "  needs 15-actions.sh"; return 0; }
s22_new() {
    a15_new; touch "$TT/d/running"; mkdir -p "$TT/root/run/izz-immich" "$TT/root/boot" "$TT/run"; : > "$TT/root/boot/vmlinuz-6.8.0-100-generic"
    # A kept answer that is wrong: whoever reads it instead of asking apt again is found out.
    echo "Inst stale [1] (2 Ubuntu:24.04/noble [amd64])" > "$TT/root/run/izz-immich/apt-sim"; echo old > "$TT/run/packages"
    printf '%s\n' "Inst libc6 [2.39-1] (2.39-2 Ubuntu:24.04/noble-updates, Ubuntu:24.04/noble-security [amd64]) []" \
                  "Inst jq [1.7] (1.7.1 Ubuntu:24.04/noble-updates [amd64])" > "$TT/pending"
    cat > "$TT/bin/apt-get" <<'D'
#!/usr/bin/env bash
a=" $* "; echo "apt-get $* [$DEBIAN_FRONTEND $NEEDRESTART_SUSPEND]" >> "$TT/apt.log"
pick() {   # the pending lines this command is about
    case "$a" in *" install "*) for p in "$@"; do awk -v p="$p" '$2 == p' "$TT/pending"; done ;; *) cat "$TT/pending" ;; esac; }
[ -e "/proc/$$/fd/7" ] && ! [[ "$a" == *" -s "* || "$a" == *print-uris* ]] && echo leak >> "$TT/leak"
case "$a" in
  *" -s "*) [ -f "$TT/simfail" ] && exit 100
            [ -f "$TT/simfail-after" ] && [ -f "$TT/installed" ] && exit 100
            pick "$@"; [ -f "$TT/remv" ] && echo "Remv postfix [3.8]"; exit 0 ;;
  *print-uris*) [ -f "$TT/dllie" ] && echo "'http://archive.ubuntu.com/x.deb' x.deb 1 MD5Sum:0"; exit 0 ;;
  *" update "*) [ -f "$TT/updfail" ] && { echo "E: The repository is broken"; exit 100; }
            [ -f "$TT/updwarn" ] && echo "W: Some index files failed to download. They have been ignored, or old ones used instead."
            [ -f "$TT/newpending" ] && cat "$TT/newpending" >> "$TT/pending"; exit 0 ;;
  *--download-only*) [ -f "$TT/dlfail" ] && { echo "E: Unable to fetch some archives"; exit 100; }; exit 0 ;;
esac
touch "$TT/installed"
pick "$@" | awk '{ print "Unpacking " $2 " ..." } END { print "" }'
[ -f "$TT/half" ] && { echo "dpkg: error processing package jq"; touch "$TT/audit"; echo "Setting up libc6 (2) ..."; echo "E: Sub-process /usr/bin/dpkg returned an error code (1)"; exit 100; }
[ -f "$TT/slow" ] && /usr/bin/sleep 1
pick "$@" | awk '{ print "Setting up " $2 " (" $4 ") ..." }'
if grep -qE '^Inst (docker|containerd)' <<< "$(pick "$@")"; then [ -f "$TT/dockerdead" ] && rm -f "$TT/d/up"; [ -f "$TT/immichdead" ] && rm -f "$TT/d/running"; fi
grep -q '^Inst tailscale ' <<< "$(pick "$@")" && [ -f "$TT/tsdead" ] && echo Stopped > "$TT/ts/state"
[ -f "$TT/kernel" ] && : > "$TT/root/boot/vmlinuz-6.8.0-200-generic"
[ -f "$TT/lie" ] || { pick "$@" > "$TT/gone"; grep -Fxv -f "$TT/gone" "$TT/pending" > "$TT/p2"; mv "$TT/p2" "$TT/pending"; }
[ -f "$TT/auditafter" ] && touch "$TT/audit"
exit 0
D
    printf '#!/usr/bin/env bash\n[ -f "$TT/audit" ] && echo "The following packages are only half configured: jq"\nexit 0\n' > "$TT/bin/dpkg"
    printf '#!/usr/bin/env bash\ngrep -qx "${!#}" "$TT/absent" 2>/dev/null && exit 1\necho "install ok installed"\n' > "$TT/bin/dpkg-query"
    printf '#!/usr/bin/env bash\n[ -f "$TT/aptbusy" ]\n' > "$TT/bin/fuser"
    printf '#!/usr/bin/env bash\necho 6.8.0-100-generic\n' > "$TT/bin/uname"
    cat > "$TT/bin/df" <<'D'
#!/usr/bin/env bash
[ -f "$TT/dffail" ] && exit 1
case "$*" in *avail,target*/boot) [ -f "$TT/boot" ] && printf 'A M\n %sM /boot\n' "$(cat "$TT/boot")" || printf 'A M\n 90000M /\n' ;;
  *avail,target*) printf 'A M\n %s /\n' "$(cat "$TT/free" 2>/dev/null || echo 90000M)" ;; *) exec /usr/bin/df "$@" ;; esac
D
    chmod 755 "$TT/bin/"*
}
DK22='Inst docker-ce [5:29.5.0-1~ubuntu.24.04~noble] (5:29.10.2-1~ubuntu.24.04~noble Docker CE:noble [amd64])
Inst containerd.io [2.1.0-1] (2.2.0-1~ubuntu.24.04~noble Docker CE:noble [amd64])'
TS22='Inst tailscale [1.98.8] (1.104.4 Tailscale:noble [amd64])'
KR22='Inst linux-image-6.8.0-200-generic (6.8.0-200.200 Ubuntu:24.04/noble-updates, Ubuntu:24.04/noble-security [amd64])'
s22() {   # s22 <plan|run> [what=...] ; extra bash in $S22_PRE
    local verb="$1"; shift
    run 'PATH="$TT/bin:$PATH"; for m in 00-api 20-actions 25-system-update 30-flows 70-security-check; do . "'"$HERE"'/../lib/$m.sh"; done
sleep() { command sleep 0.02; }; ACT_VOLUMES="$TT/volumes"; ACT_BY_UUID="$TT/uuid"; SEC_ROOT="$TT/root"; ISS_RUN_DIR="$TT/run"; FLOW_POLL_SEC=0.1; SYSUP_TRIES=3
eval "$(declare -f scan_hardware | sed "1s/scan_hardware/scan22/")"; scan_hardware() { scan22; PLATFORM_CAN_MUTATE=${S22_UBUNTU:-true}; }
'"${S22_PRE:-}"'
api_main '"$verb"' system.update '"$*"'; echo "rc=$?" >&3'
}
s22_none() { if grep -vE ' -s |print-uris| update |--download-only' "$TT/apt.log" 2>/dev/null | grep -q .; then bad "$1: something was installed" "$(cat "$TT/apt.log")"; else ok "$1: nothing was installed"; fi; }
s22_fits() { if grep -v '^rc=' <<< "$2" | python3 -I -c 'import json,sys; p=json.loads(sys.stdin.read()); assert p["action"]=="system.update" and p["risk"]=="high" and p["changes"] and p["minutes"] and all(set(c)=={"vi","en"} and c["vi"] and c["en"] for c in p["changes"]+p["warnings"])' 2>/dev/null; then ok "$1: valid plan"; else bad "$1: plan" "$2"; fi; }

# plan
s22_new; o=$(s22 plan what=ubuntu); s22_fits "ubuntu" "$o"; has "how many, how many security" "Install 2 packages, 1 of them security fixes" "$o"; hasnt "no word of Docker when it does not change" "Docker restarts" "$o"
has "a restart is announced" "The machine may need a restart" "$o"; has "edited configuration stays" "Configuration files you edited are kept" "$o"; hasnt "a fresh backup gives no warning" "back up first" "$o"
s22_none "plan"; if grep -v ' -s ' "$TT/apt.log" | grep -q .; then bad "a plan only simulates" "$(cat "$TT/apt.log")"; else ok "a plan only simulates"; fi
s22_new; printf '%s\n%s\n%s\n' "$DK22" "$TS22" "$KR22" >> "$TT/pending"; o=$(s22 plan what=ubuntu); s22_fits "ubuntu with Docker" "$o"
for x in "Includes Docker 29.10.2" "Docker restarts, so Immich is offline" "Includes Tailscale 1.104.4" "Linux kernel: 6.8.0-200-generic" "Install 6 packages, 2 of them"; do has "plan says: $x" "$x" "$o"; done
o=$(s22 plan what=docker); s22_fits "docker" "$o"; has "only the Docker packages" "Install 2 packages, 0 of them" "$o"; hasnt "docker: no kernel" "kernel" "$o"
o=$(s22 plan what=tailscale); s22_fits "tailscale" "$o"; has "only Tailscale" "Install 1 packages" "$o"; hasnt "tailscale: Immich stays online" "offline" "$o"
s22_new; sed -i "s/^time=.*/time=$(($(date +%s) - 200000))/" "$TT/bk/.izz-last-status"; o=$(s22 plan what=ubuntu); has "an old backup is a warning" "more than 48 hours ago" "$o"
s22_new; rm "$TT/bk/.izz-last-status"; o=$(s22 plan what=ubuntu); has "no backup is a warning" "No good backup was found" "$o"; s22_fits "without a backup" "$o"
s22_new; sed -i 's/^result=.*/result=failed/' "$TT/bk/.izz-last-status"; d=$(date -d '-5 hours' +%Y%m%d-%H%M%S); mkdir -p "$TT/bk/sets/$d"; printf 'db=ok\nlibrary=ok\nconfig=ok\n' > "$TT/bk/sets/$d/manifest"; o=$(s22 plan what=ubuntu); hasnt "a good set behind a failed run counts" "back up first" "$o"
s22_new; : > "$TT/mounts"; o=$(s22 plan what=ubuntu); has "backup disk away: not called good" "No good backup was found" "$o"
s22_new; t0=$SECONDS; printf '#!/usr/bin/env bash\nexec /usr/bin/sleep 300\n' > "$TT/bin/apt-get"; o=$(S22_PRE='ACT_PLAN_SECONDS=4' s22 plan what=ubuntu); has "apt hangs: refused" APT_NO_ANSWER "$o"; [ $((SECONDS - t0)) -lt 20 ] && ok "apt hangs: the plan is in time" || bad "plan took $((SECONDS - t0)) s"

# refused by plan and by run, with nothing installed
s22_no() {   # s22_no <name> <code> [what=...]
    local o; o=$(s22 plan "${3-what=ubuntu}"); has "$1: plan refuses" "\"error\":\"$2\"" "$o"
    o=$(s22 run "${3-what=ubuntu}"); a15_is "$1" failed "$o"; has "$1: named" "$2" "$o"; s22_none "$1"; }
s22_new; s22_no "unknown word" BAD_ARGUMENT what=kernel
s22_new; s22_no "no argument" BAD_ARGUMENT ""
s22_new; s22_no "extra argument" BAD_ARGUMENT "what=ubuntu force=1"
s22_new; : > "$TT/pending"; s22_no "nothing pending" NOTHING_TO_UPDATE
s22_new; s22_no "docker is current" NOTHING_TO_UPDATE what=docker
s22_new; echo "$TS22" >> "$TT/pending"; echo tailscale > "$TT/absent"; s22_no "never installs what is not there" NOTHING_TO_UPDATE what=tailscale
s22_new; touch "$TT/audit"; s22_no "broken dpkg" DPKG_BROKEN; o=$(s22 plan what=ubuntu); has "broken dpkg: the command" "sudo dpkg --configure -a" "$o"
s22_new; touch "$TT/simfail"; s22_no "apt has no answer" APT_NO_ANSWER
s22_new; touch "$TT/remv"; s22_no "would remove a package" WOULD_REMOVE
s22_new; echo 2900M > "$TT/free"; s22_no "low space" DISK_FULL
s22_new; touch "$TT/dffail"; s22_no "space not measurable" DISK_UNKNOWN
s22_new; echo "$KR22" >> "$TT/pending"; echo 200 > "$TT/boot"; s22_no "small /boot" BOOT_FULL
s22_new; echo 200 > "$TT/boot"; o=$(s22 plan what=ubuntu); s22_fits "small /boot without a kernel" "$o"
s22_new; S22_UBUNTU=false; export S22_UBUNTU; s22_no "another system" NOT_SUPPORTED; unset S22_UBUNTU
s22_new; echo RESTORE_IN_PROGRESS=1 >> "$TT/state/state"; s22_no "unfinished restore" RESTORE_INTERRUPTED
s22_new; echo UPDATE_IN_PROGRESS=1 >> "$TT/state/state"; s22_no "unfinished update" UPDATE_UNVERIFIED
s22_new; echo PG19_IN_PROGRESS=1 >> "$TT/state/state"; s22_no "unfinished PostgreSQL 19" PG19_UNFINISHED
s22_new; echo "$DK22" >> "$TT/pending"; rm "$TT/app/postgres/PG_VERSION"; s22_no "Docker would start an empty database" DB_MISSING; o=$(s22 plan what=docker); has "the same for docker alone" DB_MISSING "$o"
s22_new; touch "$TT/aptbusy"; o=$(s22 plan what=ubuntu); has "another apt: plan refuses" APT_BUSY "$o"
s22_new; o=$(S22_PRE="$a15_busy" s22 run what=ubuntu); a15_is "busy" failed "$o"; s22_none "busy"

# run
s22_new; touch "$TT/slow"; o=$(s22 run what=ubuntu); a15_is "ubuntu" succeeded "$o"; has "ubuntu: all counted" '"id":"install","done":2,"total":2,"unit":"packages"' "$o"; has "ubuntu: waiting before and after" '"before":"2","after":"0"' "$o"; hasnt "ubuntu: no word of a restart" "reboot" "$(tail -2 <<< "$o")"
i=$(grep -vE ' -s |print-uris| update |--download-only' "$TT/apt.log"); has "the command is an upgrade" "upgrade --with-new-pkgs" "$i"; for x in "-y" "--no-remove" "Dpkg::Options::=--force-confdef" "Dpkg::Options::=--force-confold" "[noninteractive 1]"; do has "with $x" "$x" "$i"; done
hasnt "never dist-upgrade" "dist-upgrade" "$(cat "$TT/apt.log")"; [ ! -e "$TT/leak" ] && ok "apt does not inherit the operation lock" || bad "apt holds the lock"
[ ! -e "$TT/root/run/izz-immich/apt-sim" ] && [ ! -e "$TT/run/packages" ] && ok "kept answers are dropped" || bad "an old answer is still kept"
s22_new; touch "$TT/kernel"; echo "$KR22" >> "$TT/pending"; o=$(s22 run what=ubuntu); a15_is "new kernel" succeeded "$o"; has "new kernel: the result asks for a restart" "sudo reboot" "$(tail -2 <<< "$o")"
s22_new; printf '%s\n%s\n' "$DK22" "$TS22" >> "$TT/pending"; o=$(s22 run what=docker); a15_is "docker" succeeded "$o"; i=$(grep -vE ' -s |print-uris| update |--download-only' "$TT/apt.log"); has "docker: only its own packages" "install --only-upgrade docker-ce containerd.io [" "$i"; has "docker: the rest still waits" "Inst libc6" "$(cat "$TT/pending")"; has "docker: before and after" '"before":"5","after":"3"' "$o"
o=$(s22 run what=tailscale); a15_is "tailscale" succeeded "$o"; has "tailscale: only itself" "install --only-upgrade tailscale [" "$(cat "$TT/apt.log")"
s22_new; touch "$TT/updfail"; o=$(s22 run what=ubuntu); a15_is "lists fail" failed "$o"; s22_none "lists fail"
s22_new; touch "$TT/updwarn"; o=$(s22 run what=ubuntu); a15_is "an old list was kept" succeeded "$o"; has "and the result says so" "One package source did not answer" "$o"
s22_new; echo "$DK22" > "$TT/newpending"; o=$(s22 run what=ubuntu); a15_is "Docker appears after the plan" failed "$o"; has "and is asked again" LIST_CHANGED "$o"; s22_none "Docker appears after the plan"
s22_new; touch "$TT/dlfail"; o=$(s22 run what=ubuntu); a15_is "download fails" failed "$o"; s22_none "download fails"
s22_new; touch "$TT/dllie"; o=$(s22 run what=ubuntu); a15_is "download says ok but files lack" failed "$o"; s22_none "download says ok but files lack"
s22_new; touch "$TT/half"; o=$(s22 run what=ubuntu); a15_is "apt fails half-way" failed "$o"; has "half-way: what to do" "sudo dpkg --configure -a" "$(tail -2 <<< "$o")"; has "half-way: the last lines are shown" "returned an error code" "$o"; has "half-way: counted what is done" '"done":1,"total":2' "$o"
[ ! -e "$TT/root/run/izz-immich/apt-sim" ] && ok "half-way: kept answers are dropped too" || bad "half-way: old answer kept"
s22_new; touch "$TT/lie"; o=$(s22 run what=ubuntu); a15_is "apt says 0 but packages still wait" verify_failed "$o"; has "and they are named" "Still waiting: jq libc6" "$o"
s22_new; touch "$TT/auditafter"; o=$(s22 run what=ubuntu); a15_is "half-installed after a 0" verify_failed "$o"
s22_new; touch "$TT/simfail-after"; o=$(s22 run what=ubuntu); a15_is "no answer afterwards" verify_failed "$o"
s22_new; echo "$DK22" >> "$TT/pending"; touch "$TT/immichdead"; o=$(s22 run what=ubuntu); a15_is "Immich does not come back" verify_failed "$o"; has "Immich does not come back: what to press" "Press Start Immich" "$o"
s22_new; echo "$DK22" >> "$TT/pending"; touch "$TT/dockerdead"; o=$(s22 run what=docker); a15_is "Docker does not come back" verify_failed "$o"; has "Docker does not come back: what to press" "Press Start Docker" "$o"
s22_new; echo "$TS22" >> "$TT/pending"; touch "$TT/tsdead"; o=$(s22 run what=tailscale); a15_is "Tailscale does not come back" verify_failed "$o"
s22_new; rm "$TT/d/running"; o=$(s22 run what=ubuntu); a15_is "Immich was off before: not blamed on the update" succeeded "$o"
s22_new; rm -r "$TT/app"; sed -i /APP_DIR/d "$TT/state/state"; echo "$DK22" >> "$TT/pending"; o=$(s22 plan what=ubuntu); s22_fits "without Immich" "$o"; hasnt "without Immich: not mentioned" "Immich" "$o"; o=$(s22 run what=ubuntu); a15_is "without Immich" succeeded "$o"
