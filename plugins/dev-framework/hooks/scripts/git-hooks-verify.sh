#!/bin/bash
# git-hooks-verify.sh (PreToolUse Bash and PowerShell, v6 Plan 3b Task 7): every Bash call that mentions git checks
# that this session's git hooks are still installed and still reach git. No network.
# Allows (exit 0): DEVFW_CORE_DIR unset; a tool other than Bash / PowerShell; a command with no `git` word
# ((^|[^a-z0-9_-])git([^a-z0-9_-]|$), case-insensitive). A PowerShell call with a git word always blocks (see below).
# Otherwise blocks (`devfw git-hooks-verify: <reason>`, exit 2) on the first of:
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
hook_init git-hooks-verify 7
[ -n "$HOOK_CORE" ] || exit 0
GITWORD='(^|[^a-z0-9_-])git([^a-z0-9_-]|$)'
hook_need_jq "$GITWORD"
case "$HOOK_TOOL" in Bash|PowerShell) ;; *) exit 0 ;; esac
CMD=$(hook_field .tool_input.command)
[[ "${CMD,,}" =~ $GITWORD ]] || exit 0

hook_fail_closed
# PowerShell tool (final review C1): Claude Code delivers only the env-file values with no `/` or `\` to that tool
# (measured 2026-12-02, Claude Code 2.1.334: GIT_CONFIG_COUNT and GIT_CONFIG_KEY_<k> arrive, GIT_CONFIG_VALUE_<k> =
# the hook dir does not), so git there either fails ("missing config value", exit 128) or, once the agent drops the
# count, runs with no devfw hooks. Checks 1-5 would layer the env file in by hand and pass for a tool that never sees
# it, so a git word on this tool blocks outright.
[ "$HOOK_TOOL" = Bash ] \
  || hook_block "git through the PowerShell tool runs without this session's git hooks (Claude Code does not pass the hook dir to PowerShell); run git with the Bash tool"
# Run budget (fix round 1, I-1). A hooks.json timeout (12 s) ALLOWS the call, so this hook enforces its own total of
# VF_BUDGET_MS from the moment _v6-hook.sh was sourced, and fails CLOSED: `bin/git-hooks verify` runs through hook_net,
# bounded by the time left (a timeout blocks), and every allow exit after it checks the elapsed time first.
# DEVFW_TEST_VERIFY_BUDGET_MS (tests) can only LOWER the budget; nothing raises it (DEVFW_HOOK_BUDGET is ignored here).
# 7 s: on a busy machine (other test suites running) a healthy run took over 5 s, and 6 s still gave spurious blocks.
# A run stopped at the limit measured 6-7 s of hook-process time (startup, which nothing here can bound, included).
# Declared = enforced (fix round 2): `hook_init git-hooks-verify 7` above and this line are the same number, and the
# hooks.json timeout is 12 (budget + the 5 s margin of ruling 8; controller ruling, Task 7 fix round 2).
# tests/v6/hooks/hooks-json.test.sh `budget_declared_is_enforced` fences the two literals against each other.
VF_BUDGET_MS=7000
if [[ "${DEVFW_TEST_VERIFY_BUDGET_MS:-}" =~ ^[0-9]+$ ]] && [ "$DEVFW_TEST_VERIFY_BUDGET_MS" -lt "$VF_BUDGET_MS" ]; then
  VF_BUDGET_MS=$DEVFW_TEST_VERIFY_BUDGET_MS
fi
HOOK_DEADLINE_MS=$(( HOOK_START_MS + VF_BUDGET_MS ))
VF_SLOW="(the machine may be busy; nothing was changed, retrying is safe)"
# _vf_allow: exit 0 only inside the budget. (Since fix round 2 every call before an allow is bounded, so this check
# cannot fire in a run that reaches it; it stays as a guard should an unbounded step be added later.)
_vf_allow() {
  _hook_now_ms
  [ $(( HOOK_NOW_MS - HOOK_START_MS )) -le "$VF_BUDGET_MS" ] \
    || hook_block "checking the git hooks took longer than $(( VF_BUDGET_MS / 1000 )).$(( VF_BUDGET_MS % 1000 / 100 )) s, so it is not allowed unchecked $VF_SLOW"
  exit 0
}
# _vf_bounded <out-var> <rc-var> <what> <cmd...> (fix rounds 1-2): every external call after the record read (the
# install verify and check 5's two git calls) runs through hook_net, bounded by the run deadline moved VF_EARLY_MS
# earlier: Windows `timeout` stops a child ~0.5-0.8 s late (measured), and work still follows each call. It needs
# 1 s of that early deadline left to start (hook_net's own floor). Out of time -> "ran out of time before <what>";
# stopped at the limit (rc 124) -> "<what> took too long (... N.N s into the B.B s budget)"; both block. Otherwise
# <rc-var> gets the command's exit code.
VF_EARLY_MS=1000
_vf_secs() { printf '%d.%d' $(( $1 / 1000 )) $(( $1 % 1000 / 100 )); }
_vf_bounded() {
  local __vb_o="$1" __vb_r="$2" __vb_w="$3" __vb_rc=0
  shift 3
  _hook_now_ms
  [ $(( HOOK_DEADLINE_MS - VF_EARLY_MS - HOOK_NOW_MS )) -ge 1000 ] \
    || hook_block "ran out of time before $__vb_w $VF_SLOW"
  HOOK_DEADLINE_MS=$(( HOOK_DEADLINE_MS - VF_EARLY_MS ))
  hook_net "$__vb_o" null 60 "$@" || __vb_rc=$?
  HOOK_DEADLINE_MS=$(( HOOK_DEADLINE_MS + VF_EARLY_MS ))
  if [ "$__vb_rc" -eq 124 ]; then
    _hook_now_ms
    hook_block "$__vb_w took too long (stopped at the time limit, $(_vf_secs $(( HOOK_NOW_MS - HOOK_START_MS ))) s into the $(_vf_secs "$VF_BUDGET_MS") s check budget) $VF_SLOW"
  fi
  printf -v "$__vb_r" '%s' "$__vb_rc"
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
_vf_bounded VOUT VRC "checking the git hook install" "$PLUGIN/bin/git-hooks" verify --dir "$HDIR"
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
WRC=0
_vf_bounded WT WRC "checking the effective core.hooksPath (git rev-parse)" git -C "$CWD" rev-parse --is-inside-work-tree
# rc 125 is hook_net's own infrastructure failure (no temp file): the question was never asked, so it must not read as
# "no work tree" and skip check 5 (final review M3, carried Task 7)
[ "$WRC" -ne 125 ] || hook_block "cannot check the effective core.hooksPath (git rev-parse could not run: no temp file) $VF_SLOW"
WT="${WT%%[$'\r\n']*}"
[ "$WT" = true ] || _vf_allow
ASSIGN=()
VF_ENVRE='^[[:space:]]*(export[[:space:]]+)?(GIT_CONFIG_[A-Za-z0-9_]*)=(.*)$'
while IFS= read -r line; do
  [[ "$line" =~ $VF_ENVRE ]] || continue
  k="${BASH_REMATCH[2]}"; v="${BASH_REMATCH[3]}"
  if [ "${#v}" -ge 2 ]; then case "$v" in \'*\'|\"*\") v="${v:1:${#v}-2}" ;; esac; fi
  ASSIGN+=("$k=$v")
done <<<"$ENVTXT"
ERC=0
_vf_bounded EFF ERC "checking the effective core.hooksPath (git config)" env "${ASSIGN[@]}" git -C "$CWD" config --get core.hooksPath
EFF="${EFF%%[$'\r\n']*}"
if [ -z "$EFF" ] || ! [ "$EFF" -ef "$HDIR" ]; then
  hook_block "effective core.hooksPath is ${EFF:-(unset)}, expected $HDIR" \
    "(a GIT_CONFIG_PARAMETERS / git -c / GIT_CONFIG_* setting in this environment overrides the session's hook dir; remove it or start a new session)"
fi
_vf_allow
