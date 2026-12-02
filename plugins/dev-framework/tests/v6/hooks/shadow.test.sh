#!/bin/bash
# shadow.test.sh (v6 Plan 3b Task 10): hook_block's shadow mode. With hooks.legacyGuards "shadow" (the default) the
# legacy Bash guards log to <state>/shadow/legacy.jsonl and exit 0; "block" keeps exit 2; every other hook, and
# plan-edit-guard's Edit path, keeps exit 2 in both modes. No network; gh is a stub that fails.
# (The four legacy suites run their whole row tables in both modes too: tests/v6/hooks/_legacy-modes.sh.)
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN="${SH_PLUGIN:-$(cd "$DIR/../../.." && pwd)}"
HOOKS="$PLUGIN/hooks/scripts"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@"; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
fails=0
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }
ok() { echo "ok $1"; }
unset DEVFW_CONFIG DEVFW_CORE_DIR CDPATH DEVFW_HOOK_BUDGET
export HOME="$TMP/home"; mkdir -p "$HOME" "$TMP/fakebin"
printf '#!/bin/bash\nexit 1\n' > "$TMP/fakebin/gh"; chmod +x "$TMP/fakebin/gh"
export PATH="$TMP/fakebin:$PATH"
export DEVFW_STATE_DIR="$TMP/state"
LOG="$DEVFW_STATE_DIR/shadow/legacy.jsonl"; NEWLOG="$DEVFW_STATE_DIR/shadow/new.jsonl"
lines() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' \r'; else echo 0; fi; }

# core with a managed repo; the default config has no hooks key at all
CORE="$TMP/core"; mkdir -p "$CORE"
cfg() { echo '{"plan":{"repo":"acme/core"},"repos":{"api":{"github":"acme/api","default":"main"}}}' > "$CORE/orchestrator.json"; }
cfg_block() { echo '{"plan":{"repo":"acme/core"},"repos":{"api":{"github":"acme/api","default":"main"}},"hooks":{"legacyGuards":"block"}}' > "$CORE/orchestrator.json"; }
cfg
g init -q --bare "$TMP/origin.git"
g clone -q "$TMP/origin.git" "$TMP/W" 2>/dev/null
echo x > "$TMP/W/f"; g -C "$TMP/W" add f; g -C "$TMP/W" commit -qm init; g -C "$TMP/W" push -q origin main
git -C "$TMP/W" remote set-url origin https://github.com/acme/api.git
W="$TMP/W"
export DEVFW_CORE_DIR="$CORE"

PUSH='git push origin main'
push_in() { jq -cn --arg c "$PUSH" --arg cwd "$W" '{hook_event_name:"PreToolUse",session_id:"sess-7",tool_use_id:"toolu_abc",cwd:$cwd,tool_name:"Bash",tool_input:{command:$c}}'; }
run_push() { push_in | bash "$HOOKS/push-guard.sh" >/dev/null 2>"$TMP/.err"; RC=$?; ERR=$(tr -d '\r' < "$TMP/.err"); }

# ---- sh_push_guard_logs_not_blocks ----
n0=$(lines "$LOG"); run_push; n1=$(lines "$LOG")
want_sha=$(printf '%s' "$PUSH" | sha256sum | cut -d' ' -f1)
last=$(tail -1 "$LOG" 2>/dev/null | tr -d '\r')
if [ "$RC" = 0 ] && [ $((n1 - n0)) = 1 ] && [ -z "$ERR" ] \
   && jq -e --arg sha "$want_sha" '.hook == "push-guard" and .session == "sess-7" and .toolUseId == "toolu_abc" and .commandSha == $sha
        and (.reason | contains("merge to main goes through the merge gate")) and (.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"))
        and ((keys | sort) == ["at","commandSha","hook","reason","session","toolUseId"])' <<<"$last" >/dev/null 2>&1
then ok sh_push_guard_logs_not_blocks; else fail "sh_push_guard_logs_not_blocks: rc=$RC new lines=$((n1 - n0)) stderr='$ERR' last=$last"; fi

# ---- sh_block_mode_still_blocks ----
cfg_block
n0=$(lines "$LOG"); run_push; n1=$(lines "$LOG")
if [ "$RC" = 2 ] && [ "$n1" = "$n0" ] && grep -q 'merge to main goes through the merge gate' <<<"$ERR"; then ok sh_block_mode_still_blocks
else fail "sh_block_mode_still_blocks: rc=$RC new lines=$((n1 - n0)) stderr=$ERR"; fi
# the config can only tighten: a value that is not "shadow" is a block too, and so is a config that cannot be read
for bad in '"banana"' '"Shadow"' '7'; do
  echo '{"plan":{"repo":"acme/core"},"repos":{"api":{"github":"acme/api","default":"main"}},"hooks":{"legacyGuards":'"$bad"'}}' > "$CORE/orchestrator.json"
  n0=$(lines "$LOG"); run_push; n1=$(lines "$LOG")
  if [ "$RC" = 2 ] && [ "$n1" = "$n0" ]; then ok "sh_unknown_mode_blocks[$bad]"; else fail "sh_unknown_mode_blocks[$bad]: rc=$RC"; fi
done
cfg

# ---- sh_unwritable_log_blocks: a shadow row that cannot be written must not become a silent allow ----
n0=$(lines "$LOG")
DEVFW_STATE_DIR="$TMP/state-is-a-file"; : > "$DEVFW_STATE_DIR"; run_push; DEVFW_STATE_DIR="$TMP/state"; export DEVFW_STATE_DIR
if [ "$RC" = 2 ] && [ "$(lines "$LOG")" = "$n0" ]; then ok sh_unwritable_log_blocks; else fail "sh_unwritable_log_blocks: rc=$RC"; fi

# ---- sh_claim_guard_and_merge_gate_hook_shadow: the other two Bash guards log under their own name ----
printf '%s' "$(jq -cn --arg cwd "$W" '{session_id:"sess-7",tool_use_id:"toolu_c",cwd:$cwd,tool_name:"Bash",tool_input:{command:"git switch -c t/41-x"}}')" > "$TMP/cg.json"
n0=$(lines "$LOG"); bash "$HOOKS/claim-guard.sh" < "$TMP/cg.json" >/dev/null 2>"$TMP/.err"; RC=$?; n1=$(lines "$LOG")
if [ "$RC" = 0 ] && [ $((n1 - n0)) = 1 ] && [ "$(tail -1 "$LOG" | jq -r .hook | tr -d '\r')" = claim-guard ]; then ok sh_claim_guard_logs_not_blocks
else fail "sh_claim_guard_logs_not_blocks: rc=$RC new=$((n1 - n0)) $(cat "$TMP/.err")"; fi
printf '%s' "$(jq -cn --arg cwd "$W" '{session_id:"sess-7",tool_use_id:"toolu_m",cwd:$cwd,tool_name:"Bash",tool_input:{command:"gh pr merge 5 --repo acme/api --squash"}}')" > "$TMP/mg.json"
n0=$(lines "$LOG"); bash "$HOOKS/merge-gate-hook.sh" < "$TMP/mg.json" >/dev/null 2>"$TMP/.err"; RC=$?; n1=$(lines "$LOG")
if [ "$RC" = 0 ] && [ $((n1 - n0)) = 1 ] && [ "$(tail -1 "$LOG" | jq -r .hook | tr -d '\r')" = merge-gate-hook ]; then ok sh_merge_gate_hook_logs_not_blocks
else fail "sh_merge_gate_hook_logs_not_blocks: rc=$RC new=$((n1 - n0)) $(cat "$TMP/.err")"; fi

# ---- plan-edit-guard: its Edit path stays a block, its Bash path shadows ----
PC="$TMP/pcore"
g init -q --bare "$TMP/porigin.git"
g clone -q "$TMP/porigin.git" "$PC" 2>/dev/null
mkdir -p "$PC/docs/plan" "$PC/.orchestrator"
printf 'orchestrator: 00000000000000aa · box1 · since 2026-11-16T00:00:00Z\n\n# Start here\n' > "$PC/docs/plan/START-HERE.md"
echo plan > "$PC/docs/plan/PLAN.md"
g -C "$PC" add -A; g -C "$PC" commit -qm init; g -C "$PC" push -q origin main
echo '{"plan":{"repo":"acme/core"}}' > "$PC/orchestrator.json"
echo ffffffffffffffff > "$PC/.orchestrator/lease"   # not the holder
run_pe() { DEVFW_CORE_DIR="$PC" bash "$HOOKS/plan-edit-guard.sh" < "$1" >/dev/null 2>"$TMP/.err"; RC=$?; ERR=$(tr -d '\r' < "$TMP/.err"); }
jq -cn --arg p "$PC/docs/plan/PLAN.md" --arg cwd "$PC" '{session_id:"sess-7",tool_use_id:"toolu_e",cwd:$cwd,tool_name:"Edit",tool_input:{file_path:$p}}' > "$TMP/pe-edit.json"
n0=$(lines "$LOG"); run_pe "$TMP/pe-edit.json"; n1=$(lines "$LOG")
if [ "$RC" = 2 ] && [ "$n1" = "$n0" ] && grep -q 'lease mismatch' <<<"$ERR"; then ok sh_edit_path_unaffected; else fail "sh_edit_path_unaffected: rc=$RC new=$((n1 - n0)) $ERR"; fi
echo more >> "$PC/docs/plan/PLAN.md"; g -C "$PC" add docs/plan/PLAN.md
jq -cn --arg cwd "$PC" '{session_id:"sess-7",tool_use_id:"toolu_b",cwd:$cwd,tool_name:"Bash",tool_input:{command:"git commit -m x"}}' > "$TMP/pe-bash.json"
n0=$(lines "$LOG"); run_pe "$TMP/pe-bash.json"; n1=$(lines "$LOG")
if [ "$RC" = 0 ] && [ $((n1 - n0)) = 1 ] && [ "$(tail -1 "$LOG" | jq -r .hook | tr -d '\r')" = plan-edit-guard ] \
   && tail -1 "$LOG" | jq -e '.reason | contains("lease")' >/dev/null 2>&1; then ok sh_plan_edit_guard_bash_shadows
else fail "sh_plan_edit_guard_bash_shadows: rc=$RC new=$((n1 - n0)) $ERR"; fi
for t in Write MultiEdit NotebookEdit; do   # every non-Bash tool is the Edit path
  jq -cn --arg p "$PC/docs/plan/PLAN.md" --arg cwd "$PC" --arg t "$t" '{session_id:"sess-7",cwd:$cwd,tool_name:$t,tool_input:{file_path:$p,notebook_path:$p}}' > "$TMP/pe-t.json"
  n0=$(lines "$LOG"); run_pe "$TMP/pe-t.json"; n1=$(lines "$LOG")
  if [ "$RC" = 2 ] && [ "$n1" = "$n0" ]; then ok "sh_edit_path_unaffected[$t]"; else fail "sh_edit_path_unaffected[$t]: rc=$RC new=$((n1 - n0))"; fi
done

# ---- sh_tripwire_still_exits_2: the tripwire calls hook_block too, and must not shadow (default config = shadow) ----
cfg
jq -cn --arg cwd "$W" '{session_id:"sess-t",tool_use_id:"toolu_t",cwd:$cwd,tool_name:"Bash",tool_input:{command:"gh pr merge 5 --repo acme/api --squash"}}' > "$TMP/tw.json"
l0=$(lines "$LOG"); n0=$(lines "$NEWLOG")
bash "$HOOKS/tripwire.sh" < "$TMP/tw.json" >/dev/null 2>"$TMP/.err"; RC=$?; ERR=$(tr -d '\r' < "$TMP/.err")
if [ "$RC" = 2 ] && grep -q '^devfw tripwire: ' <<<"$ERR" && [ "$(lines "$LOG")" = "$l0" ] && [ $(( $(lines "$NEWLOG") - n0 )) = 1 ]; then ok sh_tripwire_still_exits_2
else fail "sh_tripwire_still_exits_2: rc=$RC legacy +$(( $(lines "$LOG") - l0 )) new +$(( $(lines "$NEWLOG") - n0 )): $ERR"; fi

# ---- sh_command_sha_matches_tripwire: one multi-line (and one CR-bearing) command goes to a legacy guard and to the
# tripwire, as real hook runs; the two logged commandSha values must be equal, and equal sha256 of the raw command.
# (A Windows jq writes LF as CRLF unless given -b, which would make a multi-line command's two hashes differ.)
sha_pair() {  # sha_pair <label> <command> <session>
  local label="$1" cmd="$2" sid="$3" want lsha nsha
  want=$(printf '%s' "$cmd" | sha256sum | cut -d' ' -f1)
  jq -cn --arg c "$cmd" --arg cwd "$W" --arg s "$sid" '{session_id:$s,tool_use_id:"toolu_sha",cwd:$cwd,tool_name:"Bash",tool_input:{command:$c}}' > "$TMP/sha.json"
  l0=$(lines "$LOG"); n0=$(lines "$NEWLOG")
  bash "$HOOKS/push-guard.sh" < "$TMP/sha.json" >/dev/null 2>&1; lrc=$?
  bash "$HOOKS/tripwire.sh" < "$TMP/sha.json" >/dev/null 2>&1; nrc=$?
  lsha=$(tail -1 "$LOG" | jq -r .commandSha | tr -d '\r'); nsha=$(tail -1 "$NEWLOG" | jq -r .commandSha | tr -d '\r')
  if [ "$lrc" = 0 ] && [ "$nrc" = 2 ] && [ $(( $(lines "$LOG") - l0 )) = 1 ] && [ $(( $(lines "$NEWLOG") - n0 )) = 1 ] \
     && [ "$lsha" = "$nsha" ] && [ "$lsha" = "$want" ]; then ok "sh_command_sha_matches_tripwire[$label]"
  else fail "sh_command_sha_matches_tripwire[$label]: legacy rc=$lrc tripwire rc=$nrc legacy=$lsha tripwire=$nsha want=$want"; fi
}
sha_pair multi-line $'git push origin main\ngh pr merge 5 --repo acme/api --squash' sess-sha1
sha_pair carriage-return $'git push origin main\r\ngh pr merge 5 --repo acme/api --squash' sess-sha2

# ---- sh_shadow_reaches_only_the_legacy_set: hook_block itself, by hook name (the names the other hooks pass) ----
probe() {  # probe <hook-name> <tool> -> prints the exit code of hook_block
  ( . "$HOOKS/_v6-hook.sh"; HOOK_NAME="$1"; HOOK_TOOL="$2"; HOOK_JSON='{"tool_input":{"command":"x"}}'; HOOK_CORE=""; hook_block "r" ) >/dev/null 2>&1
  echo $?
}
for pair in push-guard:Bash claim-guard:Bash merge-gate-hook:Bash plan-edit-guard:Bash; do
  [ "$(probe "${pair%%:*}" "${pair##*:}")" = 0 ] && ok "sh_set_shadows[$pair]" || fail "sh_set_shadows[$pair]: not shadowed"
done
for pair in tripwire:Bash git-path-guard:Bash freeze-gate:Bash phase-gate:Bash stop-backstop:Bash plan-edit-guard:Edit plan-edit-guard:Write plan-edit-guard: pre-push:Bash :Bash; do
  [ "$(probe "${pair%%:*}" "${pair##*:}")" = 2 ] && ok "sh_set_blocks[$pair]" || fail "sh_set_blocks[$pair]: shadowed"
done

[ "$fails" -eq 0 ] || { echo "shadow: $fails FAILED"; exit 1; }
echo "shadow: all passed"
