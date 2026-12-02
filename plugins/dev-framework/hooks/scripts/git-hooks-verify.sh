#!/bin/bash
# git-hooks-verify.sh (PreToolUse Bash, v6 Plan 3b Task 7): every Bash call that mentions git checks that this
# session's git hooks are still installed and still reach git. No network.
# Allows (exit 0): DEVFW_CORE_DIR unset; a command with no `git` word ((^|[^a-z0-9_-])git([^a-z0-9_-]|$),
# case-insensitive). Otherwise blocks (`devfw git-hooks-verify: <reason>`, exit 2) on the first of:
#   1. no session record <state>/sessions/<session_id>.json (git-hooks-session.sh writes it)
#   2. the record's delivery is not env-file (broken) -> its reason
#   3. `bin/git-hooks verify --dir <dir>` fails -> its reason (`config changed` -> orchestrator.json changed ...)
#   4. the env file lacks any of the record's envLines (the LATEST block; earlier blocks are ignored)
#   5. HOOK_CWD is inside a git work tree and the effective `git config --get core.hooksPath` there is not <dir>.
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
SID=$(hook_field .session_id)
[[ "$SID" =~ ^[A-Za-z0-9_-]{1,64}$ ]] || SID=""
STATE=$(devfw_path "${DEVFW_STATE_DIR:-$HOME/.devfw}")
REC="$STATE/sessions/$SID.json"
# 1.
[ -n "$SID" ] && [ -f "$REC" ] || hook_block "git hooks not installed for this session; start a new session"
FIELDS=$(jq -r '. as $r | ([$r.delivery, $r.reason, $r.dir, $r.envFile] | map(. // "" | tostring | gsub("[\r\n]"; " ")) | .[]),
                ($r.envLines // [] | length), ($r.envLines // [])[]' "$REC" 2>/dev/null | tr -d '\r') \
  || hook_block "the session record $REC is unreadable; start a new session"
mapfile -t F <<<"$FIELDS"
DELIV="${F[0]:-}"; REASON="${F[1]:-}"; HDIR="${F[2]:-}"; ENVF="${F[3]:-}"; NL="${F[4]:-0}"
ENVLINES=("${F[@]:5}")
# 2.
[ "$DELIV" = env-file ] || hook_block "${REASON:-the session record has delivery '$DELIV'; start a new session}"
[ -n "$HDIR" ] && [ "$NL" -gt 0 ] && [ "${#ENVLINES[@]}" -eq "$NL" ] \
  || hook_block "the session record $REC is incomplete; start a new session"
# 3.
VRC=0
VOUT=$("$PLUGIN/bin/git-hooks" verify --dir "$HDIR" 2>/dev/null) || VRC=$?
if [ "$VRC" -ne 0 ]; then
  VR=$(jq -r '.reason // empty' <<<"$VOUT" 2>/dev/null | tr -d '\r') || VR=""
  [ "$VR" != "config changed" ] || hook_block "orchestrator.json changed since session start; start a new session"
  [ -n "$VR" ] || VR="git-hooks verify failed (exit $VRC)"
  hook_block "the git hook install $HDIR: $VR; start a new session"
fi
# 4.
[ -n "$ENVF" ] && [ -f "$ENVF" ] || hook_block "delivery env changed (env file $ENVF is gone); start a new session"
ENVTXT=$(tr -d '\r' < "$ENVF")
for l in "${ENVLINES[@]}"; do
  grep -Fxq -- "$l" <<<"$ENVTXT" || hook_block "delivery env changed (the env file lost: $l); start a new session"
done
# 5.
[ -n "$HOOK_CWD" ] || exit 0
CWD=$(devfw_path "$HOOK_CWD")
WT=$(git -C "$CWD" rev-parse --is-inside-work-tree 2>/dev/null | tr -d '\r') || WT=""
[ "$WT" = true ] || exit 0
ASSIGN=()
while IFS=$'\t' read -r k v; do
  [ -n "$k" ] || continue
  if [ "${#v}" -ge 2 ]; then case "$v" in \'*\'|\"*\") v="${v:1:${#v}-2}" ;; esac; fi
  ASSIGN+=("$k=$v")
done < <(sed -n 's/^[[:space:]]*\(export[[:space:]]\{1,\}\)\{0,1\}\(GIT_CONFIG_[A-Za-z0-9_]*\)=\(.*\)$/\2\t\3/p' <<<"$ENVTXT")
EFF=$(env "${ASSIGN[@]}" git -C "$CWD" config --get core.hooksPath 2>/dev/null | tr -d '\r') || EFF=""
if [ -z "$EFF" ] || ! [ "$EFF" -ef "$HDIR" ]; then
  hook_block "effective core.hooksPath is ${EFF:-(unset)}, expected $HDIR" \
    "(a GIT_CONFIG_PARAMETERS / git -c / GIT_CONFIG_* setting in this environment overrides the session's hook dir; remove it or start a new session)"
fi
exit 0
