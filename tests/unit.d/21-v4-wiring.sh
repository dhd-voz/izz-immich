# shellcheck shell=bash
echo "== Immich v4 and PostgreSQL 19 in the main program"
W21='for m in 00-api 30-flows 35-immich-v4; do source "'"$HERE"'/../lib/$m.sh"; done; '
# A PostgreSQL 19 cluster as the Immich image leaves it: <folder>/19, old copy beside it.
to19() { mkdir -p "$1/19"; mv "$1/PG_VERSION" "$1/global" "$1/19/"; echo 19 > "$1/19/PG_VERSION"; mkdir -p "$1/14.bak"; echo 14 > "$1/14.bak/PG_VERSION"; }
fresh; to19 "$TT/app/postgres"
o=$(run 'refuse_unsafe_db_start "$TT/app"; echo rc=$?'); has "pg19: the start guard accepts the database" "rc=0" "$o"
o=$(run 'echo "id=$(restore_db_id "$TT/app/postgres")"'); has "pg19: identity is read" "id=4944454e54495459" "$o"
o=$(run 'validate_data_path db "$TT/app/postgres"; echo rc=$?'); hasnt "pg19: restore recognises the folder" "thiếu PG_VERSION" "$o"
o=$(run 'mv "$TT/app/postgres" "$TT/old"; restore_put_db_back "$TT/app/postgres" "$TT/old"; echo rc=$?'); has "pg19: the old database can be put back" "rc=0" "$o"
o=$(run '(cd "$TT/app/postgres/19" && exec sleep 5) & sleep 1; restore_dir_in_use "$TT/app/postgres" && echo used || echo free; kill %1'); has "pg19: a working PostgreSQL is noticed" "used" "$o"
fresh; to19 "$TT/app/postgres"; mv "$TT/app/postgres" "$TT/app/postgres.rollback-20261201-010101"; o=$(run 'restore_interrupted && echo "old=$RI_DBOLD"'); has "pg19: an interrupted restore is recognised" "old=$TT/app/postgres.rollback-20261201-010101" "$o"
fresh; rm -r "$TT/app/postgres"; mkdir -p "$TT/app/postgres/14.bak"; echo 14 > "$TT/app/postgres/14.bak/PG_VERSION"; o=$(run 'db_dir_has_cluster "$TT/app/postgres"; echo rc=$?'); has "only the old copy: no live database" "rc=1" "$o"

# Which road an update takes.
road='refuse_unsafe_db_start(){ :; }; verify_docker(){ :; }; immich_service_state(){ :; }; immich_http_ok(){ :; }; immich_release_exists(){ :; }; immich_latest_in_major(){ echo "v$1.9.9"; }
v4_pg_major(){ echo "${PGM:-14}"; }; v4_upgrade(){ echo "ROAD-V4 $*"; }; pg19_upgrade(){ echo ROAD-PG19; }; update_preupgrade_backup(){ echo ROAD-PLAIN; return 1; }; get_running_version(){ echo "$RV"; }
export WT_ANS="$TT/ans" WT_LOG="$TT/wt.log"; '
up() { fresh; printf '%b' "$2" > "$TT/ans"; o=$(run "$1$W21$road module_update"); }
up "RV=v3.4.3; " '0|2\n0|v5.0.0\n'; hasnt "v5 is refused" "ROAD" "$o"; has "and the menu says so" "Chưa hỗ trợ lên v5.0.0" "$(cat "$TT/wt.log")"
up "RV=v2.7.5; " '0|3\n'; has "from v2 the next generation is v3" "v3.9.9" "$(cat "$TT/wt.log")"; hasnt "v2 never takes the v4 road" "ROAD-V4" "$o"; has "but the plain one" "ROAD-PLAIN" "$o"
up "RV=v3.4.3; " '0|3\n'; has "v3 to v4 takes the v4 road" "ROAD-V4 v3.4.3 v4.9.9" "$o"; hasnt "and never the plain one" "ROAD-PLAIN" "$o"
up "RV=v3.4.3; " '0|2\n0|v4.0.1\n'; has "a typed v4 takes the v4 road" "ROAD-V4 v3.4.3 v4.0.1" "$o"
up "RV=v3.4.3; " '0|1\n'; has "the recommended choice stays on v3" "ROAD-PLAIN" "$o"; hasnt "and is not v4" "ROAD-V4" "$o"
up "RV=v3.4.3; " ''; hasnt "closing the menu does nothing" "ROAD" "$o"
up "RV=v4.0.1; " '0|1\n'; has "v4 to v4 is a plain update" "ROAD-PLAIN" "$o"
up "RV=v4.0.1; " '0|4\n'; has "PostgreSQL 19 is offered on v4" "ROAD-PG19" "$o"
up "RV=v4.0.1; PGM=19; " ''; hasnt "PostgreSQL 19 is not offered twice" "PostgreSQL 19" "$(cat "$TT/wt.log")"
fresh; echo PG19_IN_PROGRESS=1 >> "$TT/state/state"; o=$(run "RV=v4.0.1; $W21$road module_update"); has "a cut-off database move comes first" "ROAD-PG19" "$o"
fresh; o=$(run 'echo max=$IMMICH_MAX_MAJOR install=$IMMICH_INSTALL_MAJOR'); has "v4 is on, a new installation starts on v3" "max=4 install=3" "$o"
o=$(FAKE_TAGS="v3.4.3 v4.0.1" run 'immich_install_version'); has "a new installation gets v3" "v3.4.3" "$o"
o=$(grep -rlE 'IZZ_ENABLE_V4|v4_enabled' "$HERE/../izz-immich.sh" "$HERE/../lib" "$HERE/../web" 2>/dev/null); [ -z "$o" ] && ok "the old switch is gone" || bad "the old switch is still there" "$o"
api21='flow_update_check(){ FU_CURRENT="$RV"; }; flow_update_mode(){ echo full; }; get_running_version(){ echo "$RV"; }; v4_api_plan(){ echo "PLAN-V4 $1"; }; v4_api_run(){ echo "RUN-V4 $1"; }; flow_assets(){ :; }; API_OUT=1; flow_begin(){ :; }; flow_args_only(){ return 1; }; flow_stop(){ echo PLAIN; }; API_ARG[version]='
fresh; o=$(run "$W21 RV=v3.4.3; ${api21}v4.0.1; api_run_immich_update"); has "web: v3 to v4 takes the v4 road" "RUN-V4 v4.0.1" "$o"
o=$(run "$W21 RV=v3.4.3; ${api21}v3.4.4; api_run_immich_update"); hasnt "web: v3 to v3 does not" "RUN-V4" "$o"
o=$(run "$W21 RV=v3.4.3; ${api21}v4.0.1; flow_args_only(){ :; }; api_plan_immich_update"); has "web: the plan is the v4 plan" "PLAN-V4 v4.0.1" "$o"
