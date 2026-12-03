#!/bin/bash
# Sourced by git-hooks-session.test.sh and git-hooks-verify.test.sh (not a test itself: no .test.sh suffix), AFTER
# the test file's own `unset GIT_CONFIG_COUNT ...` line. Scratch dirs only; no network, no gh.
#
#   CORE   a plain dir holding orchestrator.json (bin/git-hooks install reads nothing else from it)
#   W      a git work tree (no remote);  NR  a dir outside any repo
#   ss <sid> [VAR=value...]       run git-hooks-session.sh as a SessionStart (source ${SS_SOURCE:-startup}) with
#                                 DEVFW_CORE_DIR=$CORE CLAUDE_ENV_FILE=$ENVF plus the assignments; sets SRC, SOUT, SERR
#   vf <sid> <cwd> <cmd> [VAR=value...]
#                                 run git-hooks-verify.sh as a PreToolUse Bash call with DEVFW_CORE_DIR=$CORE plus the
#                                 assignments (VF_TOOL=PowerShell: as that tool), and NONE of the env file's vars (Task 1 P6 = no); sets VRC, VERR
#   rec <sid> <jq>                a field of <state>/sessions/<sid>.json
#   want_block <name> <substr>    VRC = 2 and stderr line 1 = "devfw git-hooks-verify: ..." holding <substr>
#   want_allow <name>             VRC = 0 and stderr empty
set -uo pipefail
FX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# FX_PLUGIN_SRC (mutation runs only): copy the plugin from that tree instead of this checkout.
REAL_PLUGIN="${FX_PLUGIN_SRC:-$(cd "$FX_DIR/../../.." && pwd)}"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
# The hooks run from a scratch COPY of the plugin (bin/, hooks/scripts/, hooks/git/), taken once here: the install
# manifest covers the plugin's files, so an edit made to the real tree while this suite runs (another task's work in
# the same worktree) would otherwise turn rows into "plugin changed since session start".
PLUGIN="$TMP/plugin"
mkdir -p "$PLUGIN/hooks" && cp -r "$REAL_PLUGIN/bin" "$PLUGIN/bin" && cp -r "$REAL_PLUGIN/hooks/scripts" "$PLUGIN/hooks/scripts" \
  && cp -r "$REAL_PLUGIN/hooks/git" "$PLUGIN/hooks/git" || { echo "FAIL: copy the plugin"; exit 1; }
SS="$PLUGIN/hooks/scripts/git-hooks-session.sh"
VF="$PLUGIN/hooks/scripts/git-hooks-verify.sh"
[ -f "$SS" ] || { echo "FAIL: $SS missing"; exit 1; }
[ -f "$VF" ] || { echo "FAIL: $VF missing"; exit 1; }
mp() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }
export HOME="$TMP/home"; mkdir -p "$HOME"
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_DIR GIT_WORK_TREE DEVFW_HOOK_BUDGET CLAUDE_ENV_FILE
export DEVFW_STATE_DIR="$TMP/state"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

fails=0
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }
ok() { echo "ok $1"; }
# FX_UNTIL=<row> (mutation runs only): stop right after that row reports. A stopped run prints `PARTIAL: ...` and
# exits 3, never `ok <file>` and never 0 (a run that did not finish green is a failure). Judge a mutation by the
# targeted row's own `ok`/`FAIL:` line.
if [ -n "${FX_UNTIL:-}" ]; then
  fx_partial() { echo "PARTIAL: stopped after $1 by FX_UNTIL ($fails failure(s)); not a full run"; exit 3; }
  ok() { echo "ok $1"; [ "$1" != "$FX_UNTIL" ] || fx_partial "$1"; }
  fail() { echo "FAIL: $*"; fails=$((fails + 1)); [ "${1%%:*}" != "$FX_UNTIL" ] || fx_partial "${1%%:*}"; }
fi
fx_done() { [ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }; echo "ok $(basename "$0")"; exit 0; }

CORE="$TMP/core"; mkdir -p "$CORE"
printf '%s\n' '{"plan":{"repo":"acme/core"},"repos":{"api":{"github":"acme/api","default":"main"}}}' > "$CORE/orchestrator.json"
W="$TMP/W"; git init -q "$W" || { echo "FAIL: git init W"; exit 1; }
NR="$TMP/nr"; mkdir -p "$NR"
ENVF="$TMP/envfile"; : > "$ENVF"

ss() {  # ss <sid> [VAR=value...]
  local sid="$1"; shift
  SRC=0
  jq -cn --arg s "$sid" --arg src "${SS_SOURCE:-startup}" '{hook_event_name:"SessionStart",session_id:$s,source:$src}' \
    | env DEVFW_CORE_DIR="$CORE" CLAUDE_ENV_FILE="$ENVF" "$@" bash "$SS" >"$TMP/.sout" 2>"$TMP/.serr" || SRC=$?
  SOUT=$(tr -d '\r' < "$TMP/.sout"); SERR=$(tr -d '\r' < "$TMP/.serr")
}
vf() {  # vf <sid> <cwd> <cmd> [VAR=value...]
  local sid="$1" cwd="$2" cmd="$3"; shift 3
  VRC=0
  # the hook process runs in ${VF_PWD:-$NR} (outside any repo), so a row's `cwd` field, not the runner's own pwd,
  # decides check 5; VF_NOCWD=1 leaves `cwd` out of the input
  ( cd "${VF_PWD:-$NR}" && jq -cn --arg s "$sid" --arg c "$cmd" --arg d "$(mp "$cwd")" --arg nc "${VF_NOCWD:-}" --arg t "${VF_TOOL:-Bash}" \
      '{hook_event_name:"PreToolUse",session_id:$s,cwd:$d,tool_name:$t,tool_input:{command:$c}}
       | if $nc == "1" then del(.cwd) else . end' \
    | env DEVFW_CORE_DIR="$CORE" "$@" bash -c 't0=$EPOCHREALTIME; bash "$0"; rc=$?; echo "$t0 $EPOCHREALTIME" > "$1"; exit $rc' \
        "$VF" "$TMP/.vtime" ) >"$TMP/.vout" 2>"$TMP/.verr" || VRC=$?
  # VMS: the hook process's own wall time in ms (from its exec to its exit; excludes this harness)
  local a b; read -r a b < "$TMP/.vtime" 2>/dev/null || { a=0; b=0; }
  VMS=$(( (${b/[.,]/} - ${a/[.,]/}) / 1000 ))
  VERR=$(tr -d '\r' < "$TMP/.verr")
}
rec() { jq -r "$2" "${REC_STATE:-$DEVFW_STATE_DIR}/sessions/$1.json" 2>/dev/null | tr -d '\r'; }
want_block() {  # want_block <name> <substr>
  if [ "$VRC" -eq 2 ] && [[ "$(head -1 <<<"$VERR")" == "devfw git-hooks-verify: "*"$2"* ]]; then ok "$1"; return 0; fi
  fail "$1: rc=$VRC, want 2 with '$2' (stderr: $VERR)"; return 1
}
want_allow() {  # want_allow <name>
  if [ "$VRC" -eq 0 ] && [ -z "$VERR" ]; then ok "$1"; return 0; fi
  fail "$1: rc=$VRC, want 0 (stderr: $VERR)"; return 1
}
