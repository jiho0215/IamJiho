#!/bin/bash
# git-hooks-session.sh (SessionStart, v6 Plan 3b Task 7): installs the git hooks (bin/git-hooks install) and
# delivers core.hooksPath to every agent git call through Claude Code's env file ($CLAUDE_ENV_FILE; Task 1 outcome
# A). ALWAYS exits 0. No network.
#
# With DEVFW_CORE_DIR set, it appends to $CLAUDE_ENV_FILE, where k = the GIT_CONFIG_COUNT this process inherited
# (default 0; the user's own GIT_CONFIG_* entries keep their slots):
#   export GIT_CONFIG_KEY_<k>=core.hooksPath
#   export GIT_CONFIG_VALUE_<k>=<dir>
#   export GIT_CONFIG_COUNT=<k+1>
#   export DEVFW_SESSION_ID=<session_id>
#   export DEVFW_STATE_DIR=<state>
# and (over)writes <state>/sessions/<session_id>.json =
#   {"dir","hash","envFile","envLines":[the five lines],"configHash","delivery":"env-file"|"broken","reason"}
# on every SessionStart (startup / clear / compact / resume), so the record always holds the LATEST block (a resume
# appends a second block; git-hooks-verify.sh checks only the record's). Any failure writes delivery "broken" with
# its reason (best effort: an unwritable state dir leaves no record, which verify blocks on too) and prints
#   dev-framework v6: git hooks NOT installed: <reason>; git work is blocked
# Success prints `dev-framework v6: git hooks <hash> active (env-file)`. Both then print the merge line.
# Hook processes do NOT see env-file vars (Task 1 P6 = no): nothing here relies on an earlier SessionStart's block.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN="$(cd "$DIR/../.." && pwd)"
. "$DIR/_v6-hook.sh"
HOOK_BUDGET_SOFT=1   # always exits 0
hook_init git-hooks-session 10
if [ -z "$HOOK_CORE" ]; then echo "dev-framework v6: git hooks inactive (DEVFW_CORE_DIR not set)"; exit 0; fi

P=$(devfw_path "$PLUGIN")
MERGE_LINE="merge with: $P/bin/merge <pr> --repo <owner/name>"
REC=""
# detect_line: the last bin/reconcile --detect --write-last result, from a local file only (no network), so it prints
# even when the digest's plan fetch fails. Never fails the hook.
detect_line() {
  local f age
  f="$(devfw_path "${DEVFW_STATE_DIR:-$HOME/.devfw}")/detect/last.json"
  if [ ! -f "$f" ]; then echo "detect: never run"; return 0; fi
  age=$(jq -r '[(.findings | length), (((now - (.at | fromdateiso8601)) / 3600) | floor | if . < 0 then 0 else . end)] | join(" ")' "$f" 2>/dev/null | tr -d '\r')
  if [[ "$age" =~ ^[0-9]+\ [0-9]+$ ]]; then echo "detect: ${age% *} findings, ${age#* } h ago (bin/reconcile --detect)"
  else echo "detect: last result unreadable"; fi
  return 0
}
# _write_record <delivery> <reason>: the session record, written through a temp file and renamed. Best effort.
_write_record() {
  [ -n "$REC" ] || return 1
  local tmp
  mkdir -p "${REC%/*}" 2>/dev/null || return 1
  tmp=$(mktemp "$REC.XXXXXX" 2>/dev/null) || return 1
  if jq -n --arg dir "${HDIR:-}" --arg hash "${HASH:-}" --arg envFile "${ENVF:-}" --arg configHash "${CHASH:-}" \
       --arg delivery "$1" --arg reason "$2" \
       '{dir:$dir, hash:$hash, envFile:$envFile, envLines:$ARGS.positional, configHash:$configHash,
         delivery:$delivery, reason:$reason}' --args "${LINES[@]}" 2>/dev/null | tr -d '\r' > "$tmp" \
     && mv -f "$tmp" "$REC" 2>/dev/null; then return 0; fi
  rm -f "$tmp" 2>/dev/null
  return 1
}
# broken <reason>: record it, print the NOT installed line, exit 0.
broken() {
  LINES=()
  _write_record broken "$1" || true
  echo "dev-framework v6: git hooks NOT installed: $1; git work is blocked"
  echo "$MERGE_LINE"
  detect_line
  exit 0
}
LINES=()

command -v jq >/dev/null 2>&1 || broken "jq not found"
SID=$(hook_field .session_id)
[[ "$SID" =~ ^[A-Za-z0-9_-]{1,64}$ ]] || broken "no valid session_id in the SessionStart input"
STATE=$(devfw_path "${DEVFW_STATE_DIR:-$HOME/.devfw}")
REC="$STATE/sessions/$SID.json"

[ -n "${CLAUDE_ENV_FILE:-}" ] || broken "CLAUDE_ENV_FILE is not set, so core.hooksPath cannot reach git calls"
ENVF=$(devfw_path "$CLAUDE_ENV_FILE")
K="${GIT_CONFIG_COUNT:-0}"
[[ "$K" =~ ^[0-9]+$ ]] || broken "GIT_CONFIG_COUNT is not a number: $K"
K=$((10#$K))

IARGS=(install --core-dir "$HOOK_CORE" --state-dir "$STATE")
[ -z "${DEVFW_CONFIG:-}" ] || IARGS+=(--config "$DEVFW_CONFIG")
IERR=$(mktemp 2>/dev/null) || broken "no temp file"
IRC=0
IOUT=$("$PLUGIN/bin/git-hooks" "${IARGS[@]}" 2>"$IERR") || IRC=$?
IMSG=$(tr -d '\r' < "$IERR" | head -1); rm -f "$IERR"
[ "$IRC" -eq 0 ] || broken "bin/git-hooks install failed (exit $IRC): ${IMSG#git-hooks: }"
HDIR=$(jq -r '.dir // empty' <<<"$IOUT" 2>/dev/null | tr -d '\r')
HASH=$(jq -r '.hash // empty' <<<"$IOUT" 2>/dev/null | tr -d '\r')
[ -n "$HDIR" ] && [ -d "$HDIR" ] && [ -n "$HASH" ] || broken "bin/git-hooks install returned no dir"
# a value written unquoted into the env file must survive `source` unchanged: plain path characters only. The dir
# is <state>/git-hooks/<hash>, so this also covers the DEVFW_STATE_DIR line.
SAFE='^[A-Za-z0-9_./:@+-]+$'
[[ "$HDIR" =~ $SAFE ]] || broken "hook dir path '$HDIR' has a space or shell character; set DEVFW_STATE_DIR to a plain path"
CHASH=$(sed -n 's/^DEVFW_HK_CONFIG_HASH=//p' "$HDIR/scope.env" 2>/dev/null | tr -d '\r' | head -1)

NEW=("export GIT_CONFIG_KEY_$K=core.hooksPath" "export GIT_CONFIG_VALUE_$K=$HDIR" "export GIT_CONFIG_COUNT=$((K + 1))"
     "export DEVFW_SESSION_ID=$SID" "export DEVFW_STATE_DIR=$STATE")
# a file not ending in a newline would glue our first line onto its last one
if [ -s "$CLAUDE_ENV_FILE" ] && [ -n "$(tail -c1 "$CLAUDE_ENV_FILE" 2>/dev/null)" ]; then
  printf '\n' >> "$CLAUDE_ENV_FILE" 2>/dev/null || broken "cannot write the env file $ENVF"
fi
printf '%s\n' "${NEW[@]}" >> "$CLAUDE_ENV_FILE" 2>/dev/null || broken "cannot write the env file $ENVF"
LINES=("${NEW[@]}")
_write_record env-file "" || { LINES=(); broken "cannot write the session record $REC"; }
echo "dev-framework v6: git hooks $HASH active (env-file)"
echo "$MERGE_LINE"
detect_line
exit 0
