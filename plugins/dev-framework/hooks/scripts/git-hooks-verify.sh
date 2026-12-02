#!/bin/bash
# git-hooks-verify.sh (PreToolUse Bash, v6 Plan 3b Task 7): every Bash call that mentions git checks that this
# session's git hooks are still installed and still reach git. No network.
# Allows (exit 0): DEVFW_CORE_DIR unset; a command with no `git` word ((^|[^a-z0-9_-])git([^a-z0-9_-]|$),
# case-insensitive). Otherwise blocks (`devfw git-hooks-verify: <reason>`, exit 2) on the first of:
#   1. no session record <state>/sessions/<session_id>.json (git-hooks-session.sh writes it)
#   2. the record's delivery is not env-file (broken) -> its reason
#   3. `bin/git-hooks verify --dir <dir>` fails -> its reason (`config changed` -> orchestrator.json changed ...)
#   4. the env file lacks any of the record's envLines (the LATEST block; earlier blocks are ignored)
#   5. HOOK_CWD (no cwd in the input: the hook's own pwd) is inside a git work tree and the effective `git config --get core.hooksPath` there is not <dir>.
# Effective value (Task 1 P6 = no: hook processes do not see env-file vars): this hook's own env, then every
# `[export ]GIT_CONFIG_*=` line of the env file in file order (later lines win, as when the file is sourced), read
# with sed, never sourced. git applies GIT_CONFIG_PARAMETERS after the GIT_CONFIG_COUNT entries, so a
# GIT_CONFIG_PARAMETERS core.hooksPath beats ours and blocks here.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN="$(cd "$DIR/../.." && pwd)"
. "$DIR/_v6-hook.sh"
hook_init git-hooks-verify 5
[ -n "$HOOK_CORE" ] || exit 0
GITWORD='(^|[^a-z0-9_-])git([^a-z0-9_-]|$)'
hook_need_jq "$GITWORD"
[ "$HOOK_TOOL" = Bash ] || exit 0
CMD=$(hook_field .tool_input.command)
[[ "${CMD,,}" =~ $GITWORD ]] || exit 0

hook_fail_closed
# Run budget (fix round 1, I-1). A hooks.json timeout (10 s) ALLOWS the call, so this hook enforces its own total of
# VF_BUDGET_MS from the moment _v6-hook.sh was sourced, and fails CLOSED: `bin/git-hooks verify` runs through hook_net,
# bounded by the time left (a timeout blocks), and every allow exit after it checks the elapsed time first.
# DEVFW_TEST_VERIFY_BUDGET_MS (tests) can only LOWER the budget; nothing raises it (DEVFW_HOOK_BUDGET is ignored here).
# 7 s, not hook_init's 5: on a busy machine (other test suites running) a healthy run took over 5 s, and 6 s still gave
# spurious blocks. A run stopped at the limit measured ~5-6 s of hook-process time (startup, which nothing here can
# bound, included), well inside the 10 s hooks.json timeout.
VF_BUDGET_MS=7000
if [[ "${DEVFW_TEST_VERIFY_BUDGET_MS:-}" =~ ^[0-9]+$ ]] && [ "$DEVFW_TEST_VERIFY_BUDGET_MS" -lt "$VF_BUDGET_MS" ]; then
  VF_BUDGET_MS=$DEVFW_TEST_VERIFY_BUDGET_MS
fi
HOOK_DEADLINE_MS=$(( HOOK_START_MS + VF_BUDGET_MS ))
VF_SLOW="(the machine may be busy; nothing was changed, retrying is safe)"
# _vf_allow: exit 0 only inside the budget.
_vf_allow() {
  _hook_now_ms
  [ $(( HOOK_NOW_MS - HOOK_START_MS )) -le "$VF_BUDGET_MS" ] \
    || hook_block "checking the git hooks took longer than $(( VF_BUDGET_MS / 1000 )).$(( VF_BUDGET_MS % 1000 / 100 )) s, so it is not allowed unchecked $VF_SLOW"
  exit 0
}
SID=$(hook_field .session_id)
[[ "$SID" =~ ^[A-Za-z0-9_-]{1,64}$ ]] || SID=""
STATE=$(devfw_path "${DEVFW_STATE_DIR:-$HOME/.devfw}")
REC="$STATE/sessions/$SID.json"
# 1.
[ -n "$SID" ] && [ -f "$REC" ] || hook_block "git hooks not installed for this session; start a new session"
FIELDS=$(jq -r '. as $r | ([$r.delivery, $r.reason, $r.dir, $r.envFile] | map(. // "" | tostring | gsub("[\r\n]"; " ")) | .[]),
                ($r.envLines // [] | length), ($r.envLines // [])[]' "$REC" 2>/dev/null) \
  || hook_block "the session record $REC is unreadable; start a new session"
FIELDS="${FIELDS//$'\r'/}"
mapfile -t F <<<"$FIELDS"
DELIV="${F[0]:-}"; REASON="${F[1]:-}"; HDIR="${F[2]:-}"; ENVF="${F[3]:-}"; NL="${F[4]:-0}"
ENVLINES=("${F[@]:5}")
# 2.
[ "$DELIV" = env-file ] || hook_block "${REASON:-the session record has delivery '$DELIV'; start a new session}"
[ -n "$HDIR" ] && [ "$NL" -gt 0 ] && [ "${#ENVLINES[@]}" -eq "$NL" ] \
  || hook_block "the session record $REC is incomplete; start a new session"
# 3.
VRC=0
# The verify call must END 1.5 s before the budget does: `timeout` on Windows stops a child ~0.5-0.8 s late (measured),
# and checks 4-5 still follow. So hook_net runs against a deadline 1.5 s early, and needs 1.2 s of it left to start.
_hook_now_ms
[ $(( HOOK_DEADLINE_MS - 1500 - HOOK_NOW_MS )) -ge 1200 ] \
  || hook_block "ran out of time before checking the git hook install $VF_SLOW"
HOOK_DEADLINE_MS=$(( HOOK_DEADLINE_MS - 1500 ))
hook_net VOUT null 60 "$PLUGIN/bin/git-hooks" verify --dir "$HDIR" || VRC=$?
HOOK_DEADLINE_MS=$(( HOOK_DEADLINE_MS + 1500 ))
[ "$VRC" -ne 124 ] || hook_block "checking the git hook install took too long (bin/git-hooks verify was stopped at the time limit) $VF_SLOW"
if [ "$VRC" -ne 0 ]; then
  VR=$(jq -r '.reason // empty' <<<"$VOUT" 2>/dev/null | tr -d '\r') || VR=""
  [ "$VR" != "config changed" ] || hook_block "orchestrator.json changed since session start; start a new session"
  [ -n "$VR" ] || VR="git-hooks verify failed (exit $VRC)"
  hook_block "the git hook install $HDIR: $VR; start a new session"
fi
# 4.
[ -n "$ENVF" ] && [ -f "$ENVF" ] || hook_block "delivery env changed (env file $ENVF is gone); start a new session"
# checks 4-5 read the env file with bash only (no tr/grep/sed forks: under load each fork costs the run budget)
{ ENVTXT=$(<"$ENVF"); } 2>/dev/null || ENVTXT=""
ENVTXT="${ENVTXT//$'\r'/}"
NLTXT=$'\n'"$ENVTXT"$'\n'
for l in "${ENVLINES[@]}"; do
  [[ "$NLTXT" == *$'\n'"$l"$'\n'* ]] || hook_block "delivery env changed (the env file lost: $l); start a new session"
done
# 5.
# No `cwd` in the input (fix round 1, I-2): check the hook's own working directory instead (Claude Code starts hooks
# in the session's project dir), rather than skipping check 5.
if [ -n "$HOOK_CWD" ]; then CWD=$(devfw_path "$HOOK_CWD"); else CWD=$(devfw_path "$PWD"); fi
WT=$(git -C "$CWD" rev-parse --is-inside-work-tree 2>/dev/null) || WT=""
WT="${WT%$'\r'}"
[ "$WT" = true ] || _vf_allow
ASSIGN=()
VF_ENVRE='^[[:space:]]*(export[[:space:]]+)?(GIT_CONFIG_[A-Za-z0-9_]*)=(.*)$'
while IFS= read -r line; do
  [[ "$line" =~ $VF_ENVRE ]] || continue
  k="${BASH_REMATCH[2]}"; v="${BASH_REMATCH[3]}"
  if [ "${#v}" -ge 2 ]; then case "$v" in \'*\'|\"*\") v="${v:1:${#v}-2}" ;; esac; fi
  ASSIGN+=("$k=$v")
done <<<"$ENVTXT"
EFF=$(env "${ASSIGN[@]}" git -C "$CWD" config --get core.hooksPath 2>/dev/null) || EFF=""
EFF="${EFF%$'\r'}"
if [ -z "$EFF" ] || ! [ "$EFF" -ef "$HDIR" ]; then
  hook_block "effective core.hooksPath is ${EFF:-(unset)}, expected $HDIR" \
    "(a GIT_CONFIG_PARAMETERS / git -c / GIT_CONFIG_* setting in this environment overrides the session's hook dir; remove it or start a new session)"
fi
_vf_allow
