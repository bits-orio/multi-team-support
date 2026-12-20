#!/usr/bin/env bash
# MTS scenario tests in the real engine, with a real client. A headless server
# runs a fresh map with this mod and dev/mods/mts-scenario-test; one graphical
# client (private X display, dev/vdisplay.sh) joins, claims a team through the
# landing pen and types the admin commands (/mts-pause, /mts-resume) into its
# console through dev/gui-drive.sh. The test mod runs the script side
# (mts-v1 calls, builds, checks) from /mtst steps sent to the server console.
#
# Sessions:
#   main       scenarios 1, 2, 3 (hand, robot, script, revive) and 5    [base]
#   update     scenario 4: a team paused under MTS 4d58890, saved, loaded with
#              committed master as a mod update (staged copy, version bumped) [base]
#   dangoreus  scenario 6, with the dangOreus zip copied from ~/.factorio/mods [base]
#   platform   scenario 3 on a space platform the team owns              [space-age]
#   respawn    scenario 7: the pistol on respawn, and a player who opted out [base]
#   kit        scenario 8: the starter kit's armor arrives loaded for a player
#              who has the map open                                       [base]
#   labels     scenario 9: the team name at the spawn follows the admin's size
#              and the player's own checkbox                          [base]
#   calibrate  join, screenshot, quit (to find the pen button)
#
#   usage: dev/run-scenarios.sh [main update dangoreus platform respawn kit labels]   (default: all seven)
#   HARNESS_PORT=<port>   server port (default: a free port the game picks)
#
# Exit status is non-zero on any MTS_TEST FAIL, a missing MTS_TEST DONE, a Lua
# or engine error, a desync or a failed step. Everything it started (client,
# server, display) is stopped on exit, also on failure. Logs and screenshots:
# .run/scen/<session>/.
set -uo pipefail
DEV="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=harness-lib.sh
. "$DEV/harness-lib.sh"
# shellcheck source=vdisplay.sh
. "$DEV/vdisplay.sh"
# shellcheck source=scenario-lib.sh
. "$DEV/scenario-lib.sh"
PORT=""   # set by scen_server_start
TEST_MOD_DIR="$DEV/mods/mts-scenario-test"
OLD_MTS="4d58890"                                   # the release before pause holders
DANGOREUS_ZIP="${DANGOREUS_ZIP:-$HOME/.factorio/mods/dangOreus_2.0.6.zip}"
PEN_BUTTON=(185 139)                                # "Start a new team" at 1280x720, UI scale 1
WELCOME_CLOSE=(846 53)                              # the welcome window's close button
TEAM=""
trap scen_cleanup EXIT
trap 'exit 130' INT TERM

session() { # <name> <set>
  RUN="$REPO/.run/scen/$1"; SET="$2"; SCEN_MODS="$RUN/mods"; CLIENT_N=0
  rm -rf "$RUN"; mkdir -p "$RUN/server" "$RUN/shots"
  echo "== $1 ($2)"
}

# Stage this mod, the test mod and any extra folders, then make the map.
stage_and_create() { # [extra mod folders...]
  harness_stage "$RUN" "$SET" "$TEST_MOD_DIR" "$@" || return 1
  scen_create "$RUN/world.zip"
}

# Replace the staged MTS with the committed tree at <rev>, optionally with a
# different version in its info.json (the staged copy only).
stage_mts_rev() { # <rev> [version]
  rm -rf "${SCEN_MODS:?}/$MOD"; mkdir -p "$SCEN_MODS/$MOD"
  git -C "$REPO" archive "$1" | tar -x -C "$SCEN_MODS/$MOD" || return 1
  [ -n "${2:-}" ] && sed -i -E "s/(\"version\": *\")[^\"]+\"/\1$2\"/" "$SCEN_MODS/$MOD/info.json"
  echo "  staged $MOD from $1 (version $(harness_json "$SCEN_MODS/$MOD/info.json" version))"
}

# Click the landing pen's "Start a new team" and wait for the test mod's
# fixtures on the new team's surface; sets TEAM.
claim_team() {
  local attempt line
  "$DEV/gui-drive.sh" click "${WELCOME_CLOSE[@]}"; sleep 0.5   # the first join opens the welcome window
  for attempt in 1 2 3; do
    scen_mark
    "$DEV/gui-drive.sh" click "${PEN_BUTTON[@]}"
    if scen_wait "MTS_TEST STEP fixtures: " 20; then
      line=$(scen_line "MTS_TEST STEP fixtures: ")
      TEAM=$(sed -nE 's/.*team=(team-[0-9]+).*/\1/p' <<< "$line")
      echo "  claimed $TEAM through the pen (${line##*fixtures: })"
      [ -n "$TEAM" ] && return 0
    fi
    scen_shot "claim-attempt-$attempt"
  done
  return 1
}

hand_build() { # left-click four tiles right of the player (zoom 1: 32 px a tile)
  local attempt
  for attempt in 1 2; do
    scen_mark
    "$DEV/gui-drive.sh" click 768 360
    scen_wait "MTS_TEST STEP built-hand" 6 && return 0
    scen_shot "hand-build-attempt-$attempt"
  done
  return 1
}

# Lua on the server console, waited for: the server can take a console command
# a tick after the next one sent, so a step that depends on it must not be sent
# before the test mod has echoed it. The first Lua command of a save only asks
# to be repeated (it disables achievements), so lua_confirm goes ahead of the
# one that matters. mts_lua runs in MTS's own context.
lua_confirm() {
  scen_mark; scen_cmd '/sc local confirmed = true'
  scen_wait "${ABBR}_TEST CMD sc: local confirmed" 10
}
mts_lua() { # <lua>
  scen_mark; scen_cmd "/sc __multi-team-support__ $1"
  scen_wait "${ABBR}_TEST CMD sc: __multi-team-support__ " 10
}

run_calibrate() {
  session calibrate base
  stage_and_create || return 1
  scen_server_start "$RUN/world.zip" || return 1
  scen_client_setup; scen_client_start || return 1
  sleep 3; scen_shot pen
  scen_cmd "/mtst done"; sleep 1
  scen_client_stop; scen_server_stop
}

run_main() {
  session main base
  stage_and_create || return 1
  scen_server_start "$RUN/world.zip" || return 1
  scen_client_setup; scen_client_start || return 1
  claim_team || return 1
  # 1: typed /mts-resume on a team that is not paused, then /mts-pause, /mts-resume
  scen_step "/mtst s1-notpaused" s1-notpaused || return 1
  scen_type "/mts-resume $TEAM" || return 1
  scen_step "/mtst s1-notpaused-check" s1-notpaused-check || return 1
  scen_type "/mts-pause $TEAM" || return 1
  scen_step "/mtst s1-paused-check" s1-paused-check || return 1
  scen_type "/mts-resume $TEAM" || return 1
  scen_step "/mtst s1-resumed-check" s1-resumed-check || return 1
  # 2: holders
  scen_step "/mtst s2a-script-pause" s2a-script-pause || return 1
  scen_type "/mts-pause $TEAM" || return 1
  scen_step "/mtst s2a-script-release" s2a-script-release || return 1
  scen_type "/mts-resume $TEAM" || return 1
  scen_step "/mtst s2a-check" s2a-check || return 1
  scen_step "/mtst mark" mark || return 1
  scen_type "/mts-pause $TEAM" || return 1
  scen_step "/mtst s2b-script-release" s2b-script-release || return 1
  scen_type "/mts-resume $TEAM" || return 1
  scen_step "/mtst s2b-check" s2b-check || return 1
  scen_step "/mtst s2c-holders" s2c-holders || return 1
  # 3: built while paused: by hand, by a robot, by script, revived; plus a
  # surface registered to the paused team
  scen_type "/mts-pause $TEAM" || return 1
  scen_step "/mtst s3-arm-hand" s3-arm-hand || return 1
  sleep 1; hand_build || echo "  the hand build never happened"
  scen_step "/mtst s3-robot" s3-robot-armed || return 1
  scen_mark; scen_wait "MTS_TEST STEP built-robot" 45
  scen_step "/mtst s3-script" s3-script || return 1
  scen_step "/mtst x-register-paused" x-register-paused || return 1
  scen_step "/mtst s3-paused-check" s3-paused-check || return 1
  scen_type "/mts-resume $TEAM" || return 1
  scen_step "/mtst s3-resumed-check" s3-resumed-check || return 1
  # Observation only: a source disabled by another script before a pause
  scen_step "/mtst obs-predisabled" obs-predisabled || return 1
  scen_type "/mts-pause $TEAM" || return 1
  scen_type "/mts-resume $TEAM" || return 1
  scen_step "/mtst obs-predisabled-check" obs-predisabled-check || return 1
  # 5: quiet disband, then a plain one as the control; chat by screenshot
  scen_console_shot s5-before-quiet
  scen_step "/mtst s5-quiet" s5-quiet-checked || return 1
  scen_shot s5-quiet-chat; scen_console_shot s5-quiet-console
  sleep 2; claim_team || return 1
  scen_step "/mtst s5-plain" s5-plain-checked || return 1
  scen_shot s5-plain-chat; scen_console_shot s5-plain-console
  scen_mark; scen_cmd "/mtst done"; scen_wait "MTS_TEST DONE" 10
  scen_client_stop; scen_server_stop
}

run_update() {
  session update base
  harness_stage "$RUN" "$SET" "$TEST_MOD_DIR" || return 1
  stage_mts_rev "$OLD_MTS" || return 1
  scen_create "$RUN/world.zip" || return 1
  scen_server_start "$RUN/world.zip" || return 1
  scen_client_setup; scen_client_start || return 1
  claim_team || return 1
  scen_step "/mtst s4-pause" s4-pause || return 1
  scen_client_stop
  scen_server_stop
  grep -q "Saving map as $RUN/world.zip" "$RUN/server.log" || { echo "  the server did not save on SIGTERM"; return 1; }
  # The mod update: committed master, as a release would ship it (one version up).
  local v; v=$(git -C "$REPO" show master:info.json | python3 -c 'import json,sys; v=json.load(sys.stdin)["version"].split("."); v[-1]=str(int(v[-1])+1); print(".".join(v))')
  stage_mts_rev master "$v" || return 1
  "$FACTORIO" --config "$RUN/server/config.ini" --benchmark "$RUN/world.zip" --benchmark-ticks 300 \
    --mod-directory "$SCEN_MODS" > "$RUN/bench.log" 2>&1 || { echo "  --benchmark failed"; tail -20 "$RUN/bench.log"; return 1; }
}

run_dangoreus() {
  session dangoreus base
  [ -f "$DANGOREUS_ZIP" ] || { echo "  no dangOreus zip at $DANGOREUS_ZIP: skipped"; SKIPPED+=(dangoreus); return 0; }
  harness_stage "$RUN" "$SET" "$TEST_MOD_DIR" || return 1
  cp "$DANGOREUS_ZIP" "$SCEN_MODS/"
  python3 - "$SCEN_MODS/mod-list.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["mods"].append({"name": "dangOreus", "enabled": True})
json.dump(d, open(sys.argv[1], "w"), indent=1)
PY
  scen_create "$RUN/world.zip" || return 1
  scen_server_start "$RUN/world.zip" || return 1
  scen_client_setup; scen_client_start || return 1
  claim_team || return 1
  scen_step "/mtst s6-dangoreus" s6-dangoreus 60 || return 1
  scen_step "/mtst mark" mark || return 1
  scen_type "/mts-pause $TEAM" || return 1
  scen_step "/mtst s1-paused-check" s1-paused-check || return 1
  scen_step "/mtst s3-arm-hand" s3-arm-hand || return 1
  sleep 1; hand_build || echo "  the hand build never happened"
  scen_step "/mtst s3-script" s3-script || return 1
  scen_type "/mts-resume $TEAM" || return 1
  scen_step "/mtst s3-resumed-check" s3-resumed-check || return 1
  scen_mark; scen_cmd "/mtst done"; scen_wait "MTS_TEST DONE" 10
  scen_client_stop; scen_server_stop
}

run_platform() {
  session platform space-age
  stage_and_create || return 1
  scen_server_start "$RUN/world.zip" || return 1
  scen_client_setup; scen_client_start || return 1
  claim_team || return 1
  scen_step "/mtst s3-platform-setup" s3-platform-ready || return 1
  scen_step "/mtst mark" mark || return 1
  scen_type "/mts-pause $TEAM" || return 1
  scen_step "/mtst s1-paused-check" s1-paused-check || return 1
  scen_step "/mtst s3-platform-build" s3-platform-build || return 1
  scen_mark; scen_wait "MTS_TEST STEP built-platform" 45
  scen_step "/mtst s3-script" s3-script || return 1
  scen_type "/mts-resume $TEAM" || return 1
  scen_step "/mtst s3-resumed-check" s3-resumed-check || return 1
  scen_mark; scen_cmd "/mtst done"; scen_wait "MTS_TEST DONE" 10
  scen_client_stop; scen_server_stop
}

# 7: a respawn hands out the scenario's pistol and ten magazines once; a player
# who turned on "Disable pistol on respawn" gets neither. The setting is the
# player's own and only MTS may write it, so it is set from MTS's context, as
# the settings window does.
run_respawn() {
  session respawn base
  stage_and_create || return 1
  scen_server_start "$RUN/world.zip" || return 1
  scen_client_setup; scen_client_start || return 1
  claim_team || return 1
  scen_step "/mtst respawn-die default" respawn-check 30 || return 1
  scen_step "/mtst respawn-die default" respawn-check 30 || return 1
  lua_confirm || return 1
  mts_lua 'for _, p in pairs(game.connected_players) do settings.get_player_settings(p)["mts_no_respawn_pistol"] = {value = true} end' || return 1
  scen_step "/mtst respawn-die opted-out" respawn-check 30 || return 1
  scen_step "/mtst respawn-die opted-out" respawn-check 30 || return 1
  scen_shot respawn-opted-out
  scen_mark; scen_cmd "/mtst done"; scen_wait "MTS_TEST DONE" 10
  scen_client_stop; scen_server_stop
}

# 8: the starter kit's armor arrives with its equipment for a player who has
# the map open when the kit is handed over. The kit list is the host's and
# lives in MTS's storage, so it is set from MTS's context, in the shape "Copy
# from my inventory" stores it.
KIT_LIST='{{name = "power-armor", count = 1, grid = {{name = "fission-reactor-equipment", position = {x = 0, y = 0}}, {name = "personal-roboport-equipment", position = {x = 4, y = 0}}, {name = "battery-equipment", position = {x = 4, y = 2}}}}, {name = "iron-plate", count = 8}}'
run_kit() {
  session kit base
  stage_and_create || return 1
  scen_server_start "$RUN/world.zip" || return 1
  lua_confirm || return 1
  mts_lua "storage.starter_items = $KIT_LIST" || return 1
  scen_client_setup; scen_client_start || return 1
  "$DEV/gui-drive.sh" click "${WELCOME_CLOSE[@]}"; sleep 0.5
  "$DEV/gui-drive.sh" key m; sleep 1.5              # the map: the player's view is the remote one from here on
  scen_step "/mtst kit-view map" kit-view || return 1
  scen_shot kit-map
  claim_team || return 1                            # "Start a new team", clicked with the map open
  scen_step "/mtst kit-check map" kit-check || return 1
  scen_shot kit-claimed
  scen_mark; scen_cmd "/mtst done"; scen_wait "MTS_TEST DONE" 10
  scen_client_stop; scen_server_stop
}

# 9: the team name at the spawn. The admin's size (Normal, Small, Hidden) and
# the player's own "Show team names at spawns" are MTS's settings, so they are
# set from MTS's context; the label must follow each change at once.
LABEL_SHOT=0
label_setting() { # <lua run in MTS's context> <size> <who>
  mts_lua "$1" || return 1
  scen_step "/mtst labels-check $2 $3" labels-check || return 1
  LABEL_SHOT=$((LABEL_SHOT + 1)); sleep 0.5; scen_shot "labels-$LABEL_SHOT-$2-$3"
}
LABEL_SIZE='settings.global["mts_spawn_label_size"] = {value = "%s"}'
LABEL_SHOW='for _, p in pairs(game.connected_players) do settings.get_player_settings(p)["mts_show_spawn_labels"] = {value = %s} end'
# The admin's console command that takes the labels off every surface; true puts them back.
LABEL_ENABLE='for _, s in pairs(game.surfaces) do remote.call("mts-v1", "set_spawn_label_enabled", s.name, %s) end'
run_labels() {
  session labels base
  stage_and_create || return 1
  scen_server_start "$RUN/world.zip" || return 1
  scen_client_setup; scen_client_start || return 1
  claim_team || return 1
  scen_step "/mtst labels-setup" labels-setup || return 1
  scen_step "/mtst labels-check normal everyone" labels-check || return 1
  sleep 0.5; scen_shot labels-0-normal-everyone
  lua_confirm || return 1
  label_setting "$(printf "$LABEL_SIZE" small)" small everyone || return 1
  label_setting "$(printf "$LABEL_SHOW" false)" small nobody || return 1
  label_setting "$(printf "$LABEL_SHOW" true)" small everyone || return 1
  label_setting "$(printf "$LABEL_SIZE" hidden)" hidden everyone || return 1
  label_setting "$(printf "$LABEL_SIZE" normal)" normal everyone || return 1
  label_setting "$(printf "$LABEL_ENABLE" false)" removed everyone || return 1
  label_setting "$(printf "$LABEL_SIZE" small)" removed everyone || return 1
  label_setting "$(printf "$LABEL_ENABLE" true)" small everyone || return 1
  scen_mark; scen_cmd "/mtst done"; scen_wait "MTS_TEST DONE" 10
  scen_client_stop; scen_server_stop
}

WANT=("$@"); [ ${#WANT[@]} -eq 0 ] && WANT=(main update dangoreus platform respawn kit labels)
SKIPPED=()
scen_preflight || exit 1
echo "Factorio $ENGINE_VERSION: $FACTORIO"
overall=0
for s in "${WANT[@]}"; do
  case "$s" in
    calibrate|main|update|dangoreus|platform|respawn|kit|labels) ;;
    *) echo "unknown session: $s"; overall=1; continue ;;
  esac
  "run_$s" || { echo "  [$s] a step failed"; overall=1; }
  scen_cleanup
  [[ " ${SKIPPED[*]} " == *" $s "* ]] && continue
  [ "$s" = calibrate ] || scen_evaluate "$s" || overall=1
done
[ ${#SKIPPED[@]} -gt 0 ] && echo "skipped: ${SKIPPED[*]}"
if [ $overall -eq 0 ]; then echo "ALL PASS"; else echo "FAILED"; fi
exit $overall
