#!/bin/bash
# git-hooks-verify.sh (PreToolUse Bash): a command with a git word passes only while this session's install and
# its delivery are intact (checks 1-5, in order). The hook runs WITHOUT the env file's vars (Task 1 P6 = no).
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS DEVFW_SESSION_ID DEVFW_CONFIG DEVFW_CORE_DIR CDPATH
for v in $(compgen -e | grep -E '^GIT_CONFIG_(KEY|VALUE)_'); do unset "$v"; done
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/git-hooks-fx.sh"

# fresh <sid>: a session with its OWN state dir and env file (rows that damage an install damage only theirs).
# Sets ST (state dir), EF (env file), HD (hook dir); runs vf with DEVFW_STATE_DIR=$ST via vfs.
fresh() {
  ST="$TMP/st-$1"; EF="$TMP/env-$1"; : > "$EF"
  ENVF="$EF" ss "$1" "DEVFW_STATE_DIR=$ST"
  HD=$(REC_STATE="$ST" rec "$1" .dir)
  [ "$SRC" -eq 0 ] && [ -n "$HD" ] && [ -d "$HD" ] || { fail "fresh $1: rc=$SRC dir='$HD' ($SOUT)"; return 1; }
}
vfs() { local sid="$1" cwd="$2" cmd="$3"; shift 3; vf "$sid" "$cwd" "$cmd" "DEVFW_STATE_DIR=$ST" "$@"; }

# VF_ONLY=fr1 (mutation runs only): skip to the fix-round-1 rows; such a run ends PARTIAL (exit 3), never green.
if [ -z "${VF_ONLY:-}" ]; then

# vf_ok_allows: the intact session -> 0 (hook env carries no GIT_CONFIG_*: the env file alone delivers the dir)
fresh ok1
vfs ok1 "$W" "git status"; want_allow vf_ok_allows
# vf_ok_within_budget: the full happy path (checks 1-5) takes under 5 s of hook-process time (the hook blocks past its 7 s
# budget, fix round 1, so a slow happy path means every git call blocked). A hooks.json timeout
# (12 s) ALLOWS the call, so a slow verify is a silent pass; measured 2026-12-01: ~1.6 s (was ~9 s before
# bin/git-hooks verify hashed every file in one git call). Best of three, to ride out a load spike.
best=999999
for _ in 1 2 3; do
  vfs ok1 "$W" "git status"
  [ "$VRC" -eq 0 ] || break
  ms=$VMS; [ "$ms" -lt "$best" ] && best=$ms
done
echo "  vf_ok_within_budget: best ${best} ms"
if [ "$VRC" -eq 0 ] && [ "$best" -lt 5000 ]; then ok vf_ok_within_budget
else fail "vf_ok_within_budget: rc=$VRC best ${best} ms, want < 5000 ms"; fi

# vf_no_git_word_fast: no git word -> 0 even with no session record at all
vfs nosuch "$W" "ls -la"; want_allow vf_no_git_word_fast
for c in "echo github.com" "legit stuff" "my-git-tool x" "git_x y" "gitk-ish"; do
  vfs nosuch "$W" "$c"; want_allow "vf_no_git_word ($c)"
done
# the git word, case-insensitive, at any word boundary -> checked (here: blocked by check 1)
for c in "GIT status" "cd x;git log" "/usr/bin/git log" "echo a | git hash-object --stdin" "git"; do
  vfs nosuch "$W" "$c"; want_block "vf_git_word ($c)" "git hooks not installed for this session; start a new session"
done

# vf_unadopted_allows: DEVFW_CORE_DIR unset -> 0 with no record
VRC=0
jq -cn '{session_id:"nosuch",cwd:"x",tool_name:"Bash",tool_input:{command:"git status"}}' | bash "$VF" >/dev/null 2>"$TMP/.verr" || VRC=$?
VERR=$(tr -d '\r' < "$TMP/.verr"); want_allow vf_unadopted_allows

# vf_not_bash_allows: another tool -> 0
VRC=0
jq -cn '{session_id:"nosuch",cwd:"x",tool_name:"Write",tool_input:{command:"git status"}}' \
  | env DEVFW_CORE_DIR="$CORE" bash "$VF" >/dev/null 2>"$TMP/.verr" || VRC=$?
VERR=$(tr -d '\r' < "$TMP/.verr"); want_allow vf_not_bash_allows

# the PowerShell tool (final review C1): Claude Code does not deliver the hook dir to it (measured: values with a `/`
# or `\` never arrive), so a git word there blocks even for an intact session (ok1 passes the same command as Bash);
# no git word still passes. Before the fix the hook exited 0 for any tool but Bash.
VF_TOOL=PowerShell vfs ok1 "$W" "git push origin HEAD:main"; want_block vf_powershell_git_blocks "git through the PowerShell tool runs without this session's git hooks"
VF_TOOL=PowerShell vfs ok1 "$W" "Get-ChildItem"; want_allow vf_powershell_no_git_allows
VF_TOOL=PowerShell vfs nosuch "$W" "GIT status"; want_block vf_powershell_git_blocks_before_record "run git with the Bash tool"

# vf_no_jq: without jq, a git word blocks (jq not found); no git word passes
. "$FX_DIR/nojq-path.sh"; NOJQ_PATH=$(nojq_path "$TMP/nojq") || fail "setup: a PATH without jq"
vfs ok1 "$W" "git status" "PATH=$NOJQ_PATH"; want_block vf_no_jq_blocks "jq not found"
vfs ok1 "$W" "ls" "PATH=$NOJQ_PATH"; want_allow vf_no_jq_no_git_allows

# 1. vf_missing_session_blocks
vfs nosuch "$W" "git status"; want_block vf_missing_session_blocks "git hooks not installed for this session; start a new session"
# a session id that is not ^[A-Za-z0-9_-]{1,64}$ is missing, even when it would resolve to a real record
vfs "../sessions/ok1" "$W" "git status"; want_block vf_bad_session_id_blocks "git hooks not installed for this session"

# 2. vf_broken_delivery_blocks: delivery broken -> its reason
fresh br1
jq '.delivery = "broken" | .reason = "install failed: sentinel-reason-42"' "$ST/sessions/br1.json" > "$TMP/r" && mv "$TMP/r" "$ST/sessions/br1.json"
vfs br1 "$W" "git status"; want_block vf_broken_delivery_blocks "install failed: sentinel-reason-42"
jq '.delivery = "updated-input" | .reason = ""' "$ST/sessions/br1.json" > "$TMP/r" && mv "$TMP/r" "$ST/sessions/br1.json"
vfs br1 "$W" "git status"; want_block vf_unknown_delivery_blocks "the session record has delivery 'updated-input'"
# an unreadable or incomplete record blocks
fresh rc1
printf 'not json' > "$ST/sessions/rc1.json"
vfs rc1 "$W" "git status"; want_block vf_record_unreadable_blocks "is unreadable; start a new session"
fresh rc2
jq '.envLines = []' "$ST/sessions/rc2.json" > "$TMP/r" && mv "$TMP/r" "$ST/sessions/rc2.json"
vfs rc2 "$W" "git status"; want_block vf_record_incomplete_blocks "is incomplete; start a new session"

# 3. vf_dir_deleted_blocks: the installed dir deleted (git would silently run no hooks) -> block
fresh dd1
rm -rf "$HD"; [ ! -e "$HD" ] || fail "vf_dir_deleted_blocks: setup: $HD still exists"
vfs dd1 "$W" "git status"; want_block vf_dir_deleted_blocks "missing dir; start a new session"
# vf_manifest_tamper_blocks: a hook-dir file edited
fresh mt1
printf 'evil/x\tmain\tsquash\n' >> "$HD/managed.tsv"
vfs mt1 "$W" "git status"; want_block vf_manifest_tamper_blocks "manifest mismatch: managed.tsv"
# vf_plugin_file_changed_blocks: the plugin copy's hooks/git/dispatch.sh edited after install
fresh pf1
printf '\n# edited\n' >> "$PLUGIN/hooks/git/dispatch.sh"
vfs pf1 "$W" "git status"; want_block vf_plugin_file_changed_blocks "plugin changed since session start: hooks/git/dispatch.sh"
cp "$REAL_PLUGIN/hooks/git/dispatch.sh" "$PLUGIN/hooks/git/dispatch.sh"
# vf_config_changed_blocks: orchestrator.json edited after install (its own core dir)
CORE_SAVE="$CORE"; CORE="$TMP/core-cc"; mkdir -p "$CORE"; cp "$CORE_SAVE/orchestrator.json" "$CORE/"
fresh cc1
printf '%s\n' '{"plan":{"repo":"acme/core"},"repos":{}}' > "$CORE/orchestrator.json"
vfs cc1 "$W" "git status"; want_block vf_config_changed_blocks "orchestrator.json changed since session start; start a new session"
CORE="$CORE_SAVE"

# 4. vf_env_file_edited_blocks: the VALUE line deleted from the env file
fresh ee1
sed -i '/^export GIT_CONFIG_VALUE_0=/d' "$EF"
vfs ee1 "$W" "git status"; want_block vf_env_file_edited_blocks "delivery env changed"
fresh ee2
rm -f "$EF"
vfs ee2 "$W" "git status"; want_block vf_env_file_gone_blocks "delivery env changed"
# the latest-block rule: an earlier block (KEY_0, from an earlier SessionStart) missing does not matter; the
# record's (latest) block missing does
fresh lb1
ENVF="$EF" ss lb1 "DEVFW_STATE_DIR=$ST" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.x GIT_CONFIG_VALUE_0=y
sed -i '1,5d' "$EF"   # drop the first block
vfs lb1 "$W" "git status" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.x GIT_CONFIG_VALUE_0=y; want_allow vf_earlier_block_ignored
fresh lb2
ENVF="$EF" ss lb2 "DEVFW_STATE_DIR=$ST" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.x GIT_CONFIG_VALUE_0=y
sed -i '6,10d' "$EF"  # drop the latest block, keep the first
vfs lb2 "$W" "git status" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.x GIT_CONFIG_VALUE_0=y
want_block vf_latest_block_required "delivery env changed"

# 5. vf_effective_mismatch_blocks: GIT_CONFIG_PARAMETERS in the hook env beats GIT_CONFIG_COUNT -> block naming /x
fresh em1
vfs em1 "$W" "git status" "GIT_CONFIG_PARAMETERS='core.hookspath'='/x'"
want_block vf_effective_mismatch_blocks "effective core.hooksPath is /x, expected $HD"
# P6 layering: the hook env alone holds a STALE value in our slot; the env file's lines, layered on top, win -> 0
vfs em1 "$W" "git status" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath "GIT_CONFIG_VALUE_0=$(mp "$TMP")"
want_allow vf_env_file_layered_over_hook_env
# file order: a later env-file line overriding our value wins (as when the file is sourced) -> block naming it
fresh em2
mkdir -p "$TMP/elsewhere"
printf 'export GIT_CONFIG_VALUE_0=%s\n' "$(mp "$TMP/elsewhere")" >> "$EF"
vfs em2 "$W" "git status"; want_block vf_later_env_line_wins_blocks "effective core.hooksPath is $(mp "$TMP/elsewhere"), expected"
fresh em3
printf 'export GIT_CONFIG_COUNT=0\n' >> "$EF"
vfs em3 "$W" "git status"; want_block vf_effective_unset_blocks "effective core.hooksPath is (unset), expected"
# a quoted env-file value is read without its quotes
fresh em4
printf "export GIT_CONFIG_VALUE_0='%s'\n" "$HD" >> "$EF"
vfs em4 "$W" "git status"; want_allow vf_quoted_env_value_allows
# a repo's own local core.hooksPath (husky) is beaten by the command-scope value -> 0
W2="$TMP/W2"; git init -q "$W2"; git -C "$W2" config core.hooksPath .husky/_
vfs em4 "$W2" "git status"; want_allow vf_local_hookspath_overridden_allows
# outside a work tree, check 5 does not run (even with an overriding GIT_CONFIG_PARAMETERS)
vfs em4 "$NR" "git status" "GIT_CONFIG_PARAMETERS='core.hookspath'='/x'"; want_allow vf_outside_worktree_skips_effective

fi  # VF_ONLY

# --- fix round 1, I-2: an input with no `cwd` runs check 5 in the hook's own working directory
fresh nc1
VF_NOCWD=1 VF_PWD="$W" vfs nc1 "$W" "git status" "GIT_CONFIG_PARAMETERS='core.hookspath'='/x'"
want_block vf_no_cwd_checks_hook_pwd_blocks "effective core.hooksPath is /x, expected $HD"
VF_NOCWD=1 VF_PWD="$W" vfs nc1 "$W" "git status"; want_allow vf_no_cwd_intact_allows
VF_NOCWD=1 VF_PWD="$NR" vfs nc1 "$W" "git status" "GIT_CONFIG_PARAMETERS='core.hookspath'='/x'"
want_allow vf_no_cwd_hook_pwd_outside_worktree_allows

# --- fix round 1, I-1: the hook enforces its own run budget (7 s) and fails CLOSED (a hooks.json timeout ALLOWS).
# These rows use the PRODUCTION budget wherever they can, so a busy machine does not change which check trips.
# A slow `bin/git-hooks verify`: the scratch plugin copy's bin/git-hooks sleeps $SLOW_VERIFY_S on `verify`.
fresh sv1
mv "$PLUGIN/bin/git-hooks" "$PLUGIN/bin/git-hooks.real"
printf '%s\n' '#!/bin/bash' '[ "${1:-}" != verify ] || sleep "${SLOW_VERIFY_S:-0}"' \
  'exec "$(dirname "$0")/git-hooks.real" "$@"' > "$PLUGIN/bin/git-hooks"; chmod +x "$PLUGIN/bin/git-hooks"
vfs sv1 "$W" "git status" SLOW_VERIFY_S=30
# in_time <row>: the block names how far into the budget the call was stopped; that must be inside the 7.0 s budget
# (the 1 s early deadline absorbs Windows `timeout` stopping a child ~0.5-0.8 s late), and the hook PROCESS (startup
# included) must end before the 12 s hooks.json timeout, which would ALLOW the call.
in_time() {
  local at
  at=$(sed -n 's/.*stopped at the time limit, \([0-9]*\.[0-9]\) s into the 7\.0 s check budget.*/\1/p' <<<"$VERR" | head -1)
  echo "  $1: stopped ${at:-?} s into the budget; hook process ${VMS} ms"
  [[ "$VERR" == *"retrying is safe"* ]] || { fail "$1: no 'retrying is safe': $VERR"; return; }
  [ -n "$at" ] && [ "${at%.*}${at#*.}" -lt 70 ] || fail "$1: stopped at '${at:-?}' s, not inside the 7.0 s budget: $VERR"
  [ "$VMS" -lt 12000 ] || fail "$1: hook process took ${VMS} ms, past the 12 s hooks.json timeout"
}
if want_block vf_verify_timeout_blocks "checking the git hook install took too long (stopped at the time limit,"; then in_time vf_verify_timeout_blocks; fi
# the test knob only LOWERS the budget, and the library's DEVFW_HOOK_BUDGET cannot raise it: still stopped inside the 7 s production budget
vfs sv1 "$W" "git status" SLOW_VERIFY_S=30 DEVFW_TEST_VERIFY_BUDGET_MS=999999 DEVFW_HOOK_BUDGET=99
want_block vf_budget_cannot_be_raised "checking the git hook install took too long"
# no time left before the install check: its own reason (not the library's network wording)
vfs sv1 "$W" "git status" DEVFW_TEST_VERIFY_BUDGET_MS=1
want_block vf_no_time_left_blocks "ran out of time before checking the git hook install (the machine may be busy; nothing was changed, retrying is safe)"
mv -f "$PLUGIN/bin/git-hooks.real" "$PLUGIN/bin/git-hooks"
# fix round 2: check 5's two git calls are bounded too. A fake git first on PATH hangs (30 s) on one of them: the call
# is stopped and blocked inside the budget.
mkdir -p "$TMP/slowgit"
slowgit() {  # slowgit <pattern>: the fake git sleeps $SLOW_GIT_S when its arguments match <pattern>
  printf '%s\n' '#!/bin/bash' "case \"\$*\" in *\"$1\"*) sleep \"\${SLOW_GIT_S:-0}\" ;; esac" \
    "exec '$(command -v git)' \"\$@\"" > "$TMP/slowgit/git"; chmod +x "$TMP/slowgit/git"
}
slowgit "config --get core.hooksPath"
vfs sv1 "$W" "git status" "PATH=$TMP/slowgit:$PATH" SLOW_GIT_S=30
if want_block vf_check5_config_hang_blocks "checking the effective core.hooksPath (git config) took too long (stopped at the time limit,"; then
  in_time vf_check5_config_hang_blocks; fi
# the same fake git, not slow: allowed (the wrapper is not what blocks)
vfs sv1 "$W" "git status" "PATH=$TMP/slowgit:$PATH" SLOW_GIT_S=0
want_allow vf_fast_finish_allows
slowgit "rev-parse --is-inside-work-tree"
vfs sv1 "$NR" "git status" "PATH=$TMP/slowgit:$PATH" SLOW_GIT_S=30
if want_block vf_check5_revparse_hang_blocks "checking the effective core.hooksPath (git rev-parse) took too long (stopped at the time limit,"; then
  in_time vf_check5_revparse_hang_blocks; fi
# (final review M3) hook_net's own failure (exit 125: no temp file) on check 5's rev-parse blocks; before the fix it
# read as "no work tree" and the call was allowed with check 5 skipped. A fake git marks when the install check has
# run (its `hash-object`), and from then on a fake mktemp fails, so exactly check 5's hook_net cannot start.
mkdir -p "$TMP/infra"
printf '%s\n' '#!/bin/bash' "case \"\$*\" in *hash-object*) : > '$TMP/infra/marker' ;; esac" \
  "exec '$(command -v git)' \"\$@\"" > "$TMP/infra/git"
printf '%s\n' '#!/bin/bash' "[ ! -e '$TMP/infra/marker' ] || exit 1" "exec '$(command -v mktemp)' \"\$@\"" > "$TMP/infra/mktemp"
chmod +x "$TMP/infra/git" "$TMP/infra/mktemp"
rm -f "$TMP/infra/marker"
vfs sv1 "$W" "git status" "PATH=$TMP/infra:$PATH"
want_block vf_revparse_infra_error_blocks "cannot check the effective core.hooksPath (git rev-parse could not run: no temp file)" \
  && { [ -e "$TMP/infra/marker" ] || fail "vf_revparse_infra_error_blocks: the install check never ran (marker missing)"; }

[ -z "${VF_ONLY:-}" ] || { echo "PARTIAL: VF_ONLY=$VF_ONLY skipped the earlier rows ($fails failure(s)); not a full run"; exit 3; }
fx_done
