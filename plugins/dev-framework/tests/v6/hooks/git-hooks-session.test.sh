#!/bin/bash
# git-hooks-session.sh (SessionStart): installs the git hooks, appends the core.hooksPath block to $CLAUDE_ENV_FILE,
# writes the session record; always exits 0.
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS DEVFW_SESSION_ID DEVFW_CONFIG DEVFW_CORE_DIR CDPATH
for v in $(compgen -e | grep -E '^GIT_CONFIG_(KEY|VALUE)_'); do unset "$v"; done
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/git-hooks-fx.sh"
STATE_M=$(mp "$DEVFW_STATE_DIR")

# ss_unadopted_noop: DEVFW_CORE_DIR unset -> one inactive line, no env lines, no state
SRC=0
jq -cn '{hook_event_name:"SessionStart",session_id:"s0",source:"startup"}' \
  | env CLAUDE_ENV_FILE="$ENVF" bash "$SS" >"$TMP/.sout" 2>"$TMP/.serr" || SRC=$?
SOUT=$(tr -d '\r' < "$TMP/.sout")
if [ "$SRC" -eq 0 ] && [ "$SOUT" = "dev-framework v6: git hooks inactive (DEVFW_CORE_DIR not set)" ] && [ ! -s "$ENVF" ] \
   && [ ! -e "$DEVFW_STATE_DIR" ]; then ok ss_unadopted_noop
else fail "ss_unadopted_noop: rc=$SRC out='$SOUT' env='$(cat "$ENVF")'"; fi

# ss_writes_env_lines: exactly the five lines, k = 0; the record matches
ss s1
HD=$(rec s1 .dir); HASH=$(rec s1 .hash)
WANT="export GIT_CONFIG_KEY_0=core.hooksPath
export GIT_CONFIG_VALUE_0=$HD
export GIT_CONFIG_COUNT=1
export DEVFW_SESSION_ID=s1
export DEVFW_STATE_DIR=$STATE_M"
GOT=$(tr -d '\r' < "$ENVF")
r=0
[ "$SRC" -eq 0 ] || { fail "ss_writes_env_lines: rc=$SRC ($SERR)"; r=1; }
[ "$GOT" = "$WANT" ] || { fail "ss_writes_env_lines: env file
$GOT
want
$WANT"; r=1; }
[ "$HD" = "$STATE_M/git-hooks/$HASH" ] && [ -d "$HD" ] && [[ "$HASH" =~ ^[0-9a-f]{16}$ ]] \
  || { fail "ss_writes_env_lines: dir '$HD' hash '$HASH'"; r=1; }
[ "$(rec s1 '.envLines | join("\n")')" = "$WANT" ] || { fail "ss_writes_env_lines: record envLines $(rec s1 .envLines)"; r=1; }
[ "$(rec s1 .delivery)|$(rec s1 .reason)|$(rec s1 .envFile)" = "env-file||$(mp "$ENVF")" ] \
  || { fail "ss_writes_env_lines: record $(cat "$DEVFW_STATE_DIR/sessions/s1.json")"; r=1; }
[ "$(rec s1 .configHash)" = "$(git hash-object --no-filters "$(mp "$CORE/orchestrator.json")" | tr -d '\r')" ] \
  || { fail "ss_writes_env_lines: configHash $(rec s1 .configHash)"; r=1; }
[ "$(head -1 <<<"$SOUT")" = "dev-framework v6: git hooks $HASH active (env-file)" ] || { fail "ss_writes_env_lines: stdout $SOUT"; r=1; }
[ -z "$SERR" ] || { fail "ss_writes_env_lines: stderr $SERR"; r=1; }
[ "$r" -eq 1 ] || ok ss_writes_env_lines

# ss_env_lines_two_readers (final review C1): the five lines through two readers.
# - bash: the file sourced (what Claude Code does for the Bash tool): git sees our hook dir in the command scope.
# - PowerShell: a MODEL of what Claude Code 2.1.334 delivered to its PowerShell tool when measured (2026-12-02, a
#   headless probe with 14 candidate lines): every line whose value holds a `/` or `\` never arrived, whatever the
#   quoting; the others did. This is not Claude Code's reader, only the measured rule. Under it GIT_CONFIG_COUNT and
#   the key arrive without the value, so git fails closed ("missing config value", exit 128) instead of running with
#   no hooks. If a Claude Code release changes the rule, the probe has to be rerun; this row cannot see that.
BR=$(env -u GIT_CONFIG_COUNT bash -c 'set -a; . "$1" || exit 9; git -C "$2" config --show-scope --get core.hooksPath' _ "$ENVF" "$W" 2>&1 | tr -d '\r')
PSA=()
while IFS= read -r l; do
  l="${l%$'\r'}"; l="${l#export }"; k="${l%%=*}"; v="${l#*=}"
  case "$v" in \'*\'|\"*\") v="${v:1:${#v}-2}" ;; esac
  case "$v" in */*|*\\*) continue ;; esac
  PSA+=("$k=$v")
done < "$ENVF"
PRC=0; PERR=$(env "${PSA[@]}" git -C "$W" status 2>&1) || PRC=$?
if [ "$BR" = "command	$HD" ] && [ "$PRC" -eq 128 ] && [[ "$PERR" == *"missing config value GIT_CONFIG_VALUE_0"* ]] \
   && [[ " ${PSA[*]} " == *" GIT_CONFIG_COUNT=1 "* ]]; then ok ss_env_lines_two_readers
else fail "ss_env_lines_two_readers: bash reader '$BR' (want 'command<TAB>$HD'); PowerShell model ${PSA[*]}: rc=$PRC '$PERR' (want 128, missing config value)"; fi

# ss_prints_merge_line: merge with: <P>/bin/merge, <P> = the plugin root, cygpath -m (C:/ form on Windows)
P=$(mp "$PLUGIN")
if grep -qxF "merge with: $P/bin/merge <pr> --repo <owner/name>" <<<"$SOUT" \
   && { ! command -v cygpath >/dev/null 2>&1 || [[ "$P" =~ ^[A-Za-z]:/ ]]; }; then ok ss_prints_merge_line
else fail "ss_prints_merge_line: '$SOUT' (P=$P)"; fi

# ss_detect_line: without <state>/detect/last.json -> "detect: never run"; with it -> findings count and whole hours
# since `at`; an unreadable file says so; a broken install still prints the line. Reads a local file only.
ss s40
grep -qxF "detect: never run" <<<"$SOUT" && [ "$SRC" -eq 0 ] && ok ss_detect_line_never_run \
  || fail "ss_detect_line_never_run: rc=$SRC '$SOUT'"
mkdir -p "$DEVFW_STATE_DIR/detect"
AT3=$(date -u -d "@$(( $(date +%s) - 11400 ))" +%Y-%m-%dT%H:%M:%SZ)
printf '{"findings":[{"kind":"unclaimed-branch"},{"kind":"direct-default-commit"}],"at":"%s"}\n' "$AT3" > "$DEVFW_STATE_DIR/detect/last.json"
ss s41
grep -qxF "detect: 2 findings, 3 h ago (bin/reconcile --detect)" <<<"$SOUT" && [ "$SRC" -eq 0 ] && ok ss_detect_line_with_last \
  || fail "ss_detect_line_with_last: rc=$SRC '$SOUT'"
ss s42 CLAUDE_ENV_FILE=
grep -qxF "detect: 2 findings, 3 h ago (bin/reconcile --detect)" <<<"$SOUT" && grep -q 'NOT installed' <<<"$SOUT" \
  && ok ss_detect_line_when_broken || fail "ss_detect_line_when_broken: '$SOUT'"
printf 'not json' > "$DEVFW_STATE_DIR/detect/last.json"
ss s43
grep -qxF "detect: last result unreadable" <<<"$SOUT" && [ "$SRC" -eq 0 ] && ok ss_detect_line_unreadable \
  || fail "ss_detect_line_unreadable: rc=$SRC '$SOUT'"
rm -rf "$DEVFW_STATE_DIR/detect"

# ss_appends_after_existing_count: the user's GIT_CONFIG_COUNT=2 keeps slots 0-1; ours is slot 2
: > "$ENVF"
ss s3 GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=user.a GIT_CONFIG_VALUE_0=x GIT_CONFIG_KEY_1=user.b GIT_CONFIG_VALUE_1=y
GOT=$(tr -d '\r' < "$ENVF" | head -3)
if [ "$SRC" -eq 0 ] && [ "$GOT" = "export GIT_CONFIG_KEY_2=core.hooksPath
export GIT_CONFIG_VALUE_2=$(rec s3 .dir)
export GIT_CONFIG_COUNT=3" ]; then ok ss_appends_after_existing_count
else fail "ss_appends_after_existing_count: $(cat "$ENVF")"; fi

# ss_second_start_latest_block: two SessionStarts for one session (startup, then resume with GIT_CONFIG_COUNT=1):
# the env file holds both blocks, the record holds the second, and verify passes
: > "$ENVF"
ss s4
FIRST=$(tr -d '\r' < "$ENVF")
SS_SOURCE=resume ss s4 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath "GIT_CONFIG_VALUE_0=$(rec s4 .dir)"
HD=$(rec s4 .dir)
SECOND="export GIT_CONFIG_KEY_1=core.hooksPath
export GIT_CONFIG_VALUE_1=$HD
export GIT_CONFIG_COUNT=2
export DEVFW_SESSION_ID=s4
export DEVFW_STATE_DIR=$STATE_M"
vf s4 "$W" "git status"
if [ "$SRC" -eq 0 ] && [ "$(tr -d '\r' < "$ENVF")" = "$FIRST
$SECOND" ] && [ "$(rec s4 '.envLines | join("\n")')" = "$SECOND" ] && [ "$VRC" -eq 0 ]; then ok ss_second_start_latest_block
else fail "ss_second_start_latest_block: rc=$SRC vf=$VRC ($VERR) record $(rec s4 .envLines) env $(cat "$ENVF")"; fi

# ss_env_file_no_trailing_newline: a file whose last line has no newline keeps that line intact
printf 'export OTHER=1' > "$ENVF"
ss s5
if [ "$SRC" -eq 0 ] && [ "$(tr -d '\r' < "$ENVF" | head -2)" = "export OTHER=1
export GIT_CONFIG_KEY_0=core.hooksPath" ]; then ok ss_env_file_no_trailing_newline
else fail "ss_env_file_no_trailing_newline: $(cat "$ENVF")"; fi

# broken_row <name> <sid> <reason-substr> [VAR=value...]: NOT installed, exit 0, env file untouched, the record
# (when its state dir is writable) says broken with that reason, and verify then blocks with it
broken_row() {
  local name="$1" sid="$2" sub="$3"; shift 3
  printf 'export KEEP=1\n' > "$ENVF"
  ss "$sid" "$@"
  local r=0
  [ "$SRC" -eq 0 ] || { fail "$name: rc=$SRC"; r=1; }
  [[ "$(head -1 <<<"$SOUT")" == "dev-framework v6: git hooks NOT installed: "*"$sub"*"; git work is blocked" ]] \
    || { fail "$name: stdout '$SOUT'"; r=1; }
  grep -q '^merge with: ' <<<"$SOUT" || { fail "$name: no merge line"; r=1; }
  [ "$(tr -d '\r' < "$ENVF")" = "export KEEP=1" ] || { fail "$name: env file changed: $(cat "$ENVF")"; r=1; }
  if [ -z "${NO_RECORD:-}" ]; then
    [ "$(rec "$sid" .delivery)" = broken ] && [[ "$(rec "$sid" .reason)" == *"$sub"* ]] \
      || { fail "$name: record $(cat "${REC_STATE:-$DEVFW_STATE_DIR}/sessions/$sid.json" 2>&1)"; r=1; }
    vf "$sid" "$W" "git status" "DEVFW_STATE_DIR=${REC_STATE:-$DEVFW_STATE_DIR}"
    { [ "$VRC" -eq 2 ] && [[ "$(head -1 <<<"$VERR")" == "devfw git-hooks-verify: "*"$sub"* ]]; } \
      || { fail "$name: verify rc=$VRC ($VERR)"; r=1; }
  fi
  [ "$r" -eq 1 ] || ok "$name"
}

# ss_install_failure_broken: the state dir path is a regular file -> NOT installed, exit 0, and verify then blocks
printf x > "$TMP/statefile"
NO_RECORD=1 broken_row ss_install_failure_broken s6 "bin/git-hooks install failed" "DEVFW_STATE_DIR=$TMP/statefile"
vf s6 "$W" "git status" "DEVFW_STATE_DIR=$TMP/statefile"
want_block ss_install_failure_broken_verify "git hooks not installed for this session"
# install fails with a writable state dir -> the record carries the reason (verify check 2)
broken_row ss_install_failure_record_broken s7 "config not found" "DEVFW_CONFIG=$TMP/nope.json"
broken_row ss_no_env_file_broken s8 "CLAUDE_ENV_FILE is not set" CLAUDE_ENV_FILE=
broken_row ss_bad_count_broken s9 "GIT_CONFIG_COUNT is not a number: abc" GIT_CONFIG_COUNT=abc
mkdir -p "$TMP/st ate"
REC_STATE="$TMP/st ate" broken_row ss_unsafe_state_broken s10 "has a space or shell character" "DEVFW_STATE_DIR=$TMP/st ate"
mkdir -p "$TMP/envdir"
broken_row ss_env_write_fail_broken s11 "cannot write the env file" "CLAUDE_ENV_FILE=$TMP/envdir"
NO_RECORD=1 broken_row ss_bad_session_id ../s1 "no valid session_id"
[ ! -e "$DEVFW_STATE_DIR/s1.json" ] || fail "ss_bad_session_id: wrote a record outside sessions/"
# the record cannot be written (sessions/ is a regular file): NOT installed, and verify blocks
mkdir -p "$TMP/st2"; printf x > "$TMP/st2/sessions"
ss s12 "DEVFW_STATE_DIR=$TMP/st2"
vf s12 "$W" "git status" "DEVFW_STATE_DIR=$TMP/st2"
if [ "$SRC" -eq 0 ] && [[ "$(head -1 <<<"$SOUT")" == *"NOT installed: cannot write the session record"* ]] && [ "$VRC" -eq 2 ]; then
  ok ss_record_write_fail_broken
else fail "ss_record_write_fail_broken: rc=$SRC '$SOUT' vf=$VRC"; fi

# ss_no_jq: without jq -> NOT installed: jq not found, exit 0
. "$FX_DIR/nojq-path.sh"; NOJQ_PATH=$(nojq_path "$TMP/nojq") || fail "setup: a PATH without jq"
: > "$ENVF"
OUT=$(printf '{"session_id":"s13"}' | env DEVFW_CORE_DIR="$CORE" CLAUDE_ENV_FILE="$ENVF" PATH="$NOJQ_PATH" bash "$SS" 2>&1); RC=$?
OUT="${OUT//$'\r'/}"
if [ "$RC" -eq 0 ] && [ "$(head -1 <<<"$OUT")" = "dev-framework v6: git hooks NOT installed: jq not found; git work is blocked" ] \
   && [ ! -s "$ENVF" ]; then ok ss_no_jq
else fail "ss_no_jq: rc=$RC '$OUT'"; fi

fx_done
