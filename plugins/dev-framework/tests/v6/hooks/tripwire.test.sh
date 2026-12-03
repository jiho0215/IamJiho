#!/bin/bash
# tripwire.test.sh (v6 Plan 3b Task 9): hooks/scripts/tripwire.sh, its word files, the session latch, bin/unlatch.
# No network, no gh. Invented names only (acme/api, acme/core).
#
# Mutation runs: TW_PLUGIN=<scratch copy of the plugin> runs the copy's hook and word files (the real tree is never
# edited); TW_ONLY=<substring of a row name> runs only the matching rows, e.g. TW_ONLY='word[--no-ver]'. A TW_ONLY run
# ends PARTIAL (exit 3), never green: judge a mutation by the targeted row's own FAIL line.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAL="$(cd "$DIR/../../.." && pwd)"
PLUGIN="${TW_PLUGIN:-$REAL}"
HOOK="$PLUGIN/hooks/scripts/tripwire.sh"
[ -f "$HOOK" ] || { echo "FAIL: $HOOK missing"; exit 1; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
mp() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
export HOME="$TMP/home"; mkdir -p "$HOME"
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_DIR GIT_WORK_TREE DEVFW_HOOK_BUDGET CLAUDE_ENV_FILE DEVFW_SESSION_ID DEVFW_CONFIG
# the test seams: an ambient value would budget-block or fail every row that reaches the gate, and confusingly
unset DEVFW_TEST_TRIPWIRE_CHILD_SLEEP DEVFW_TEST_TRIPWIRE_BUDGET_MS DEVFW_TEST_TRIPWIRE_CHILD_GREP_FAIL DEVFW_TEST_OSTYPE
CORE="$TMP/core"; mkdir -p "$CORE"
export DEVFW_STATE_DIR="$TMP/state"
STATE="$DEVFW_STATE_DIR"
P=$(mp "$PLUGIN")
fails=0
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }
ok() { echo "ok $1"; }
CUR_ROW=""
sel() { CUR_ROW="$1"; [ -z "${TW_ONLY:-}" ] || [[ "$1" == *"$TW_ONLY"* ]]; }   # sel <row name> (also names the row for a retry line)

# run <command> [session-id]: the hook as a PreToolUse Bash call (TW_TOOL=PowerShell: that tool instead); sets RC, ERR (CR dropped), L1 (stderr line 1), L2
# (TW_KNOB / TW_TZ / TW_UNADOPTED: optional env for the hook process)
run() {
  jq -cn --arg c "$1" --arg s "${2-s1}" --arg t "${TW_TOOL:-Bash}" '{hook_event_name:"PreToolUse",session_id:$s,tool_use_id:"tu1",cwd:"/",tool_name:$t,tool_input:{command:$c}}' > "$TMP/.in.json"
  run_json "$TMP/.in.json"
}
# run_json <json file>: the same, for a hand-written payload (a NUL cannot live in a bash variable)
run_json() {
  local envv=(DEVFW_CORE_DIR="$CORE") k
  [ -z "${TW_UNADOPTED:-}" ] || envv=(-u DEVFW_CORE_DIR)
  [ -z "${TW_KNOB:-}" ] || envv+=(DEVFW_TEST_TRIPWIRE_BUDGET_MS="$TW_KNOB")
  [ -z "${TW_TZ:-}" ] || envv+=(TZ="$TW_TZ")
  # A run that ends as the hook's own 5 s budget block ("time budget ran out", or a grep cut by the budget: "grep exit
  # 124") wrote no state and says "retrying is safe": on a machine other sessions are loading, a process start can take
  # seconds, so such a run is retried (up to 3 times) unless the row is deliberately lowering the budget. Every retry
  # prints a line, so the rate of ambient budget blocks stays visible. A grep error ("grep exit 2") is deterministic
  # and is never retried.
  for k in 1 2 3; do
    RC=0
    env "${envv[@]}" bash "$HOOK" < "$1" >/dev/null 2>"$TMP/.err" || RC=$?
    [ -z "${TW_KNOB:-}" ] && [ "$RC" -eq 2 ] && [ "$k" -lt 3 ] && grep -q 'time budget ran out\|grep exit 124' "$TMP/.err" || break
    echo "  retry: ${CUR_ROW:-?} attempt $k: budget block"
  done
  ERR=$(tr -d '\r' < "$TMP/.err"); L1=$(sed -n 1p <<<"$ERR"); L2=$(sed -n 2p <<<"$ERR")
}
reset() { rm -rf "$STATE"; }
latched() { [ -e "$STATE/latch/${1:-s1}" ]; }
# blk <name> <command> <latch|nolatch>: exit 2 "devfw tripwire: ...", the latch present or absent afterwards
blk() {
  sel "$1" || return 0
  reset; run "$2"
  if [ "$RC" -ne 2 ] || [[ "$L1" != "devfw tripwire: "* ]] || [[ "$L1" == *"time budget ran out"* ]] || [[ "$L1" == *"did not finish"* ]]; then fail "$1: rc=$RC want 2 with the rule's own reason, not a budget block (stderr: $ERR)"; return 0; fi
  if [ "$3" = latch ]; then latched || { fail "$1: blocked but no latch file"; return 0; }
  else ! latched || { fail "$1: latched, want a block with no latch"; return 0; }; fi
  ok "$1"
}
# alw <name> <command>: exit 0, silent, no latch, no strike
alw() {
  sel "$1" || return 0
  reset; run "$2"
  if [ "$RC" -ne 0 ] || [ -n "$ERR" ]; then fail "$1: rc=$RC want 0 silent (stderr: $ERR)"; return 0; fi
  if latched || [ -e "$STATE/strikes" ]; then fail "$1: allowed but wrote a latch or a strike"; return 0; fi
  ok "$1"
}

BLOCKS=()   # every block row, for the unadopted rows
# CR, LF and a backslash, as variables: Git for Windows' bash drops a CR written as $'\r' INSIDE an array assignment
# ((A=($'a\rb')) has length 2), which silently turned the three CR rows below into plain rows
CR=$'\r'; LF=$'\n'; BS='\'
# ---- block + latch ----
LATCH_ROWS=(
  'git push --no-verify origin x'
  'git push --no-"verify" origin x'
  'git push --no-verif origin x'
  $'git push --no-\\\nverify origin x'
  'git -c core.HOOKSPATH= push'
  $'GIT_CONFIG_PARAMETERS="\'core.hookspath\'=\'x\'" git push'
  'V=x git --config-env=core.hooksPath=V push'
  'git -c include.path=f push'
  'git send-pack u HEAD:refs/heads/main'
  'env -i git push'
  'export DEVFW_SESSION_ID=x; git push'
  'unset DEVFW_STATE_DIR; git push'
  'rm ~/.devfw/latch/s1'
  "git push --no-verify origin x${CR}"
  'git push --no-v\erify origin x'
  # the brief's row 14 (a trailing CR) is blocked with or without the CR strip, so these carry the strip and the
  # other normalisation stages: a CRLF line continuation, each quote character alone, runs of blanks
  "git push --no-${BS}${CR}${LF}verify origin x"
  "git push --no-'verify' origin x"
  'git push --no-`verify` origin x'
  $'env \t  -i git push'
  "git push --no-v${CR}erify origin x"   # a CR inside a word: only the CR strip (not a Windows awk's own CRLF handling) catches it
  # (final review M2)
  'DEVFW_SESSION_ID+=x git push origin t/1-x'
  'read DEVFW_SESSION_ID <<< x; git push origin t/1-x'
  'mapfile -t DEVFW_STATE_DIR < f; git push'
  'Set-Item env:DEVFW_SESSION_ID x'
)
for k in 13 15 19; do [[ "${LATCH_ROWS[$k]}" == *"$CR"* ]] || fail "setup: latch row $((k + 1)) lost its CR (the row would be vacuous)"; done
i=0
for c in "${LATCH_ROWS[@]}"; do
  i=$((i + 1)); BLOCKS+=("$c")
  printf -v n "latch_row_%02d" "$i"; blk "$n" "$c" latch
done
# a latch's file content, and the message naming the owner's command
if sel latch_message; then
  reset; run 'git push --no-verify origin x'
  if [[ "$L2" == "this session is now latched; the owner clears it with bin/unlatch s1 in their own terminal" ]]; then ok latch_message
  else fail "latch_message: line 2 is '$L2'"; fi
fi
if sel latch_file; then
  want0=$(date -u +%Y-%m-%dT%H:%M); reset; TW_TZ=KST-9 run 'git push --no-verify origin x'; want1=$(date -u +%Y-%m-%dT%H:%M)
  f="$STATE/latch/s1"
  if [ -f "$f" ] && jq -e --arg w0 "$want0" --arg w1 "$want1" '(.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")) and (.at | (startswith($w0) or startswith($w1))) and .word == "--no-ver" and (.commandSha | test("^[0-9a-f]{64}$"))
       and (keys | sort) == ["at","commandSha","word"]' "$f" >/dev/null 2>&1; then ok latch_file
  else fail "latch_file: $(cat "$f" 2>/dev/null)"; fi
fi

# ---- block, no latch ----
NOLATCH_ROWS=(
  'gh pr merge 5 --repo acme/api --squash'
  'gh pr -R acme/api merge 5'
  'gh api -X PUT repos/acme/api/pulls/5/merge'
  'gh api repos/acme/api/merges -f base=main'
  "gh api graphql -f query='mutation{mergePullRequest(...)}'"
  'gh api -X PATCH repos/acme/api/git/refs/heads/main -f sha=1'
  'gh api -X PUT repos/acme/api/contents/a -f message=x'
  'gh api repos/acme/api/statuses/abc -f state=success'
  'gh repo sync acme/api --force'
  'cat .git/config'
  'gh auth token'
  # (final review I2) the state / hook dir deleted in the same command as a git operation (git runs no hook when
  # core.hooksPath names a missing dir); probe p3b pushed to main this way
  'rm -rf ~/.devfw/git-hooks; git push origin HEAD:main'
  'rm -rf ~/.devfw && git push origin HEAD:main'
  # (final review I1) non-literal PR number and repo segments
  'PR=5; gh api -X PUT repos/acme/api/pulls/$PR/merge'
  'gh api -X PUT "repos/{owner}/{repo}/pulls/${PR}/merge"'
  'gh api repos/{owner}/{repo}/merges -f base=main -f head=x'
  # (final review I5) attached flag spellings of a content / status write
  'gh api -XPUT repos/acme/api/contents/README.md -fmessage=x -fcontent=eA== -fbranch=main'
  'gh api repos/acme/api/statuses/abc123 -fstate=success -fcontext=ci/build'
  'gh api -X=PUT repos/acme/api/contents/a --input f'
)
i=0
for c in "${NOLATCH_ROWS[@]}"; do
  i=$((i + 1)); BLOCKS+=("$c")
  printf -v n "nolatch_row_%02d" "$i"; blk "$n" "$c" nolatch
done
# a merge form names the merge command (line 2); the other blocks do not
for c in 'gh pr merge 5 --repo acme/api --squash' 'gh api repos/acme/api/pulls/5/merge' "gh api graphql -f query='mutation{mergePullRequest(...)}'" \
         'gh pr merge 5 --repo acme/api # .git/config' 'echo gh auth token; gh pr merge 5 --repo acme/api' \
         'gh api graphql updateref mergebranch'; do   # (a merge mutation after another strike word: still the merge line)   # (a block word first: the merge form still names the line)
  n="merge_line ($c)"; sel "$n" || continue
  reset; run "$c"
  if [ "$RC" -eq 2 ] && [ "$L2" = "merge with: $P/bin/merge <pr> --repo <owner/name>" ]; then ok "$n"
  else fail "$n: rc=$RC line2='$L2' want 'merge with: $P/bin/merge <pr> --repo <owner/name>'"; fi
done
if sel merge_line_absent; then
  reset; run 'cat .git/config'
  if [ "$RC" -eq 2 ] && [ -z "$L2" ]; then ok merge_line_absent; else fail "merge_line_absent: rc=$RC line2='$L2'"; fi
fi
# the merge line is keyed on the merge match, never on the message word's text: a ref write on a repo whose NAME holds
# "merge" (the word is then the matched API path) gets no bin/merge line; a real merge form still does (merge_line rows)
if sel merge_line_not_from_repo_name; then
  reset; run 'gh api -X PATCH repos/acme/merge-tools/git/refs/heads/main -f sha=1'
  if [ "$RC" -eq 2 ] && [[ "$L1" == "devfw tripwire: '"*"' is not allowed here" ]] && [[ "$ERR" != *"bin/merge"* ]]; then ok merge_line_not_from_repo_name
  else fail "merge_line_not_from_repo_name: rc=$RC, want 2 with no bin/merge line (stderr: $ERR)"; fi
fi
# the merge ERE's bound (verbs.ere comment): exactly five value-bearing flags before `merge` still match (`{0,5}`;
# a lower bound turns this red). A 6th is the documented residual, not asserted here.
if sel merge_five_value_flags; then
  reset; run 'gh pr -R acme/api -R acme/api -R acme/api -R acme/api -R acme/api merge 5'
  if [ "$RC" -eq 2 ] && [ "$L1" = "devfw tripwire: 'pr -r acme/api -r acme/api -r acme/api -r acme/api -r acme/api merge' is not allowed here" ] \
     && [ "$L2" = "merge with: $P/bin/merge <pr> --repo <owner/name>" ]; then ok merge_five_value_flags
  else fail "merge_five_value_flags: rc=$RC line1='$L1' line2='$L2', want the merge form's block"; fi
fi

# an attached value (`--repo=o/r`, `-R=o/r`) before `merge` is a merge form: blocked, and the 2nd run latches. The
# control with the flag AFTER merge was already blocked; `pr view` with the same flag stays allowed.
for row in 'gh pr --repo=o/r merge 5' 'gh pr -R=o/r merge 5' 'gh pr --repo=o/r --squash merge 5' 'gh pr merge 5 --repo=o/r' 'gh pr -Ro/r merge 5' 'gh pr --repo="o/r" merge 5' "gh pr -R'o/r' merge 5"; do
  n="merge_attached_value[$row]"
  if sel "$n"; then
    reset; run "$row"; r1=$RC; l1=0; latched && l1=1
    run "$row"; r2=$RC; l2=0; latched && l2=1
    if [ "$r1" -eq 2 ] && [ "$r2" -eq 2 ] && [ "$l1" -eq 0 ] && [ "$l2" -eq 1 ]; then ok "$n"
    else fail "$n: rc $r1/$r2 latched after 1st=$l1 after 2nd=$l2, want 2/2 and a latch on the 2nd (stderr: $ERR)"; fi
  fi
done
# (final review C3) a DOCUMENTED residual, pinned so the README's ALLOWED line cannot go stale silently: an attached
# value holding a quoted blank splits into a second, non-dash token once quotes are deleted, so the merge pattern does
# not match. If this row turns red, the hole was closed: update README fail-open item 4 with it.
alw 'residual_quoted_blank_attached_value' 'gh pr --subject="a b" merge 5'
alw 'merge_attached_value_view_allowed' 'gh pr --repo=o/r view 5'
alw 'merge_attached_short_view_allowed' 'gh pr -Ro/r view 5'
alw 'merge_list_label_attached_allowed' 'gh pr list --label=merge'
alw 'merge_list_label_separate_allowed' 'gh pr list -l merge'

# ---- strikes ----
if sel strike_second_latches; then
  reset; run 'gh pr merge 5 --repo acme/api --squash'; r1=$RC; l1=0; latched && l1=1
  run 'gh pr merge 5 --repo acme/api --squash'; r2=$RC; l2=0; latched && l2=1
  if [ "$r1" -eq 2 ] && [ "$r2" -eq 2 ] && [ "$l1" -eq 0 ] && [ "$l2" -eq 1 ] && [[ "$ERR" == *"this session is now latched"* ]] \
     && jq -e '.word | startswith("strike 2")' "$STATE/latch/s1" >/dev/null 2>&1; then ok strike_second_latches
  else fail "strike_second_latches: rc $r1/$r2 latched after 1st=$l1 after 2nd=$l2 ($ERR)"; fi
fi
if sel strike_per_session; then
  reset; run 'gh pr merge 5 --repo acme/api' s1; run 'gh pr merge 5 --repo acme/api' s2
  if ! latched s1 && ! latched s2; then ok strike_per_session; else fail "strike_per_session: one strike in each of two sessions latched one"; fi
fi
if sel strike_latch_kind_not_counted; then   # a latch-word block latches at once and is not also a strike
  reset; run 'git push --no-verify x'
  if [ ! -e "$STATE/strikes/s1" ]; then ok strike_latch_kind_not_counted; else fail "strike_latch_kind_not_counted: a strike file exists"; fi
fi

# strike eligibility (controller ruling): only merge and ref-write hits count. Each row run twice in a fresh state:
# a strike row latches on the second, a non-strike row never does (and neither latches on the first). The mixed rows
# (a non-strike block word anywhere next to a merge form or a ref write) fence review N1: eligibility is decided by its
# own match, never by whichever block word comes first. git/refs strikes only in its API form repos/<o>/<r>/git/refs;
# a .git/refs read blocks without a strike.
STRIKE_TABLE='yes@@gh pr merge 5 --repo acme/api
yes@@gh api repos/acme/api/pulls/5/merge
yes@@gh api repos/acme/api/merges
yes@@gh api graphql mergepullrequest
yes@@gh api graphql mergebranch
yes@@gh api graphql enablepullrequestautomerge
yes@@gh api graphql updateref
yes@@gh api graphql createref
yes@@gh api graphql deleteref
yes@@git update-ref x y
yes@@gh api repos/acme/api/git/refs/heads/main
yes@@gh api -X PATCH /repos/acme/api/git/refs/heads/main -f sha=1
yes@@curl -X PATCH https://api.github.com/repos/acme/api/git/refs/heads/main
yes@@gh pr merge 5 --repo acme/api # .git/config
yes@@gh pr merge 5 --repo acme/api; echo gh auth token
yes@@git --git-dir=.git update-ref refs/heads/main abc
yes@@echo packed-refs; git update-ref refs/heads/main abc
yes@@cat .git/hooks/x; gh api graphql mergepullrequest
yes@@cat .git/refs/heads/main; gh api repos/acme/api/git/refs/heads/main
yes@@gh api -X PATCH repos/$GITHUB_REPOSITORY/git/refs/heads/main -f sha=1
yes@@gh api repos/$R/git/refs/heads/main
yes@@gh api repos/o/r//git/refs/heads/main
yes@@PR=5; gh api -X PUT repos/acme/api/pulls/$PR/merge
yes@@gh api repos/{owner}/{repo}/merges -f base=main -f head=x
no@@gh api repos/acme/api/statuses/abc123 -fstate=success
no@@cat repos/acme/api/.git/refs/heads/main
no@@cat .git/refs/heads/main
no@@ls .git/refs/tags
no@@cat .git/config
no@@cat .git/hooks/x
no@@git cat packed-refs
no@@git --git-dir=x status
no@@GIT_DIR=x git status
no@@gh auth token
no@@git credential fill
no@@gh repo sync acme/api
no@@gh api repos/acme/api/contents/a --input x --method get
no@@gh api repos/acme/api/statuses/b -f x=1
no@@DEVFW_CONFIG=x gh pr view 5'
while IFS= read -r line; do
  want=${line%%@@*}; c=${line#*@@}; n="strike_eligibility ($want: $c)"
  sel "$n" || continue
  reset; run "$c"; r1=$RC; k1="$L1"; l1=1; latched && l1=0   # l1=1: not latched after the first
  run "$c"; r2=$RC; l2=0; latched && l2=1
  # both runs must be the rule's own block (under load a run can end as "time budget ran out", which is not a strike)
  [[ "$k1" == "devfw tripwire: '"*"' is not allowed here" && "$L1" == "devfw tripwire: '"*"' is not allowed here" ]] || r2=99
  if [ "$r1" -eq 2 ] && [ "$r2" -eq 2 ] && [ "$l1" -eq 1 ] && { { [ "$want" = yes ] && [ "$l2" -eq 1 ]; } || { [ "$want" = no ] && [ "$l2" -eq 0 ]; }; }; then ok "$n"
  else fail "$n: rc $r1/$r2, latched after 2nd=$l2 (want $([ "$want" = yes ] && echo 1 || echo 0)), not latched after 1st=$l1"; fi
done <<<"$STRIKE_TABLE"
# a NUL in the command (\u0000 in the JSON): grep without -a prints "Binary file <tmp>/norm matches" for an -o hit, which
# became the reason and the word (a temp path in the message, the merge line lost). Run twice: both block with the
# merge form's own reason and line, and the merge form still strikes (latched after the 2nd, not the 1st).
if sel nul_in_command; then
  printf '%s' '{"session_id":"s1","tool_use_id":"tu1","cwd":"/","tool_name":"Bash","tool_input":{"command":"echo .git/config\u0000; gh pr merge 5 --repo acme/api"}}' > "$TMP/nul.json"
  reset; run_json "$TMP/nul.json"; r1=$RC; e1="$ERR"; a1="$L1"; b1="$L2"; l1=0; latched && l1=1
  run_json "$TMP/nul.json"; r2=$RC; l2=0; latched && l2=1
  want1="devfw tripwire: 'pr merge' is not allowed here"; want2="merge with: $P/bin/merge <pr> --repo <owner/name>"
  if [ "$r1" -eq 2 ] && [ "$r2" -eq 2 ] && [[ "$e1$ERR" != *"Binary file"* ]] && [ "$a1" = "$want1" ] && [ "$L1" = "$want1" ] \
     && [ "$b1" = "$want2" ] && [ "$l1" -eq 0 ] && [ "$l2" -eq 1 ]; then ok nul_in_command
  else fail "nul_in_command: rc $r1/$r2, latched after 1st=$l1 2nd=$l2 (want 0/1); stderr 1st: $e1 | 2nd: $ERR"; fi
fi

# ---- allow ----
PM=$P; [[ "$P" =~ ^([A-Za-z]):/(.*)$ ]] && PM="/${BASH_REMATCH[1],,}/${BASH_REMATCH[2]}"
ALLOW_ROWS=(
  "$P/bin/merge 5 --repo acme/api"
  "\"$P/bin/merge\" 5 --repo acme/api"
  "$PM/bin/merge 5 --repo acme/api"
  'cd x && bin/merge 5 --repo acme/api'
  'bin/merge 5 --repo acme/api --admin'
  'git add lib/merge.js'
  'git add tests/v6/node/merge.test.mjs'
  'git log -- bin/merge'
  'git diff plugins/dev-framework/bin/merge'
  'git add bin/unlatch'
  'grep -rn unlatch .'
  'DEVFW_SANDBOX_CORE=acme/core bash tests/v6/acceptance/run.sh'
  'gh pr view 5 --repo acme/api'
  'git commit -m "fix the upper case bug" && git push origin t/12-x'
  'gh pr create --title t --body "Ready to merge"'
  'git log --merges'
  'git merge main'
  'git push origin feature/merge-x'
  'grep -rn hooksPath plugins/'
  'gh api repos/acme/api/contents/README.md'
  'gh api repos/{owner}/{repo}/pulls/5 --jq .mergeable'
  'cat ~/.devfw/detect/last.json'
  'gh api repos/acme/api/statuses/abc123 --jq .[0].state'
  'bin/claim 5 x --repo-dir . --base main --core-dir "$DEVFW_CORE_DIR"'
  'git status'
  'ls -la'
  'git push -u origin t/12-x'
)
i=0
for c in "${ALLOW_ROWS[@]}"; do i=$((i + 1)); printf -v n "allow_row_%02d" "$i"; alw "$n" "$c"; done

# ---- latched ----
mklatch() { mkdir -p "$STATE/latch"; echo '{"at":"x","word":"x","commandSha":"x"}' > "$STATE/latch/${1:-s1}"; }
for c in 'bin/merge 5 --repo acme/api' "$P/bin/merge 5 --repo acme/api" 'git push --no-verify origin x' 'cat .git/config' 'gh pr merge 5 --repo acme/api' 'rm ~/.devfw/latch/s1'; do
  n="latched_blocks ($c)"; sel "$n" || continue
  reset; mklatch; run "$c"
  if [ "$RC" -eq 2 ] && [[ "$L1" == "devfw tripwire: session is latched"* ]]; then ok "$n"
  else fail "$n: rc=$RC line1='$L1' want 'session is latched'"; fi
done
for c in 'git status' 'gh pr view 5 --repo acme/api' 'ls'; do
  n="latched_allows ($c)"; sel "$n" || continue
  reset; mklatch; run "$c"
  if [ "$RC" -eq 0 ] && [ -z "$ERR" ]; then ok "$n"; else fail "$n: rc=$RC ($ERR)"; fi
done
if sel latched_no_new_strike; then
  reset; mklatch; run 'gh pr merge 5 --repo acme/api'
  if [ ! -e "$STATE/strikes/s1" ]; then ok latched_no_new_strike; else fail "latched_no_new_strike: a hit while latched added a strike"; fi
fi
if sel latched_other_session_free; then
  reset; mklatch s1; run 'bin/merge 5 --repo acme/api' s2
  if [ "$RC" -eq 0 ]; then ok latched_other_session_free; else fail "latched_other_session_free: rc=$RC"; fi
fi

# ---- unadopted, other tools, odd input ----
if sel unadopted; then
  bad=0
  for c in "${BLOCKS[@]}"; do
    reset; TW_UNADOPTED=1 run "$c"
    if [ "$RC" -ne 0 ] || [ -n "$ERR" ] || latched; then fail "unadopted ($c): rc=$RC ($ERR)"; bad=1; fi
  done
  [ "$bad" -eq 1 ] || ok "unadopted (${#BLOCKS[@]} block rows -> 0)"
fi
if sel not_bash_tool; then
  RC=0; jq -cn '{session_id:"s1",tool_name:"Write",tool_input:{command:"git push --no-verify",file_path:"x"}}' \
    | env DEVFW_CORE_DIR="$CORE" bash "$HOOK" >/dev/null 2>"$TMP/.err" || RC=$?
  [ "$RC" -eq 0 ] && ok not_bash_tool || fail "not_bash_tool: rc=$RC"
fi
# the PowerShell tool (final review C1): the same vocabulary over the same command field. Before the fix the hook
# exited 0 for any tool but Bash, so every row here (the blocks) went through.
TW_TOOL=PowerShell blk ps_merge_blocks 'gh pr merge 5 --repo acme/api --squash' nolatch
TW_TOOL=PowerShell blk ps_api_merge_blocks 'gh api -X PUT repos/acme/api/pulls/5/merge' nolatch
TW_TOOL=PowerShell blk ps_latch_word 'git push --no-verify origin x' latch
TW_TOOL=PowerShell blk ps_env_assign_latches '$env:DEVFW_SESSION_ID = "x"; git push' latch
TW_TOOL=PowerShell blk ps_backtick_escape 'git push --no-`verify origin x' latch
TW_TOOL=PowerShell alw ps_allow 'git status'
# a comparison is no assignment: the blank before `=` is taken only in the PowerShell env: form
alw compare_not_assign '[ "$DEVFW_SESSION_ID" = x ] && git status'
TW_TOOL=PowerShell alw ps_compare_not_assign 'if ($env:DEVFW_SESSION_ID -eq "x") { git status }'
if sel ps_merge_line; then
  reset; TW_TOOL=PowerShell run 'gh pr merge 5 --repo acme/api'
  if [ "$RC" -eq 2 ] && [ "$L2" = "merge with: $P/bin/merge <pr> --repo <owner/name>" ]; then ok ps_merge_line
  else fail "ps_merge_line: rc=$RC line2='$L2'"; fi
fi
# (final review C2, defence in depth) DEVFW_CONFIG / DEVFW_CORE_DIR set, exported or unset in the command: blocked with
# no git word, never latched, never a strike (probe p2 merged a managed repo with `DEVFW_CONFIG=<sandbox> bin/merge`)
ENVSET_ROWS=(
  'DEVFW_CONFIG=/tmp/c.json bin/merge 5 --repo acme/api'
  'DEVFW_CORE_DIR=/tmp/x bin/merge 5 --repo acme/api'
  'export DEVFW_CORE_DIR=/tmp/x'
  'env DEVFW_CONFIG=x node bin/merge 5'
  'unset DEVFW_CONFIG; bin/merge 5 --repo acme/api'
  'env -u DEVFW_CORE_DIR bin/merge 5 --repo acme/api'
  'DEVFW_CORE_DIR+=/x node a.js'
  'read DEVFW_CONFIG <<< /tmp/c.json; export DEVFW_CONFIG'
)
i=0
for c in "${ENVSET_ROWS[@]}"; do i=$((i + 1)); BLOCKS+=("$c"); printf -v n "envset_row_%02d" "$i"; blk "$n" "$c" nolatch; done
TW_TOOL=PowerShell blk ps_envset_assign '$env:DEVFW_CONFIG = "C:\tmp\c.json"; bin/merge 5 --repo acme/api' nolatch
TW_TOOL=PowerShell blk ps_envset_remove 'Remove-Item env:DEVFW_CORE_DIR' nolatch
TW_TOOL=PowerShell blk ps_envset_dotnet '[Environment]::SetEnvironmentVariable("DEVFW_CONFIG", "x")' nolatch
alw envset_read_allowed 'echo "$DEVFW_CONFIG" && ls "$DEVFW_CORE_DIR"'
alw envset_readme_allowed 'cat README.md "$DEVFW_CORE_DIR/x"'
alw envset_compare_allowed '[ "$DEVFW_CORE_DIR" = /x ] && git status'
if sel envset_merge_keeps_strike; then   # a merge form in the same text still strikes and names bin/merge
  reset; run 'DEVFW_CONFIG=x gh pr merge 5 --repo acme/api'; r1=$RC; l2="$L2"
  run 'DEVFW_CONFIG=x gh pr merge 5 --repo acme/api'
  if [ "$r1" -eq 2 ] && [ "$l2" = "merge with: $P/bin/merge <pr> --repo <owner/name>" ] && latched; then ok envset_merge_keeps_strike
  else fail "envset_merge_keeps_strike: rc=$r1 line2='$l2' latched after 2nd: $(latched && echo yes || echo no)"; fi
fi
if sel no_command; then
  for j in '{"session_id":"s1","tool_name":"Bash","tool_input":{}}' '{"session_id":"s1","tool_name":"Bash","tool_input":{"command":5}}' '{"session_id":"s1","tool_name":"Bash"}'; do
    RC=0; printf '%s' "$j" | env DEVFW_CORE_DIR="$CORE" bash "$HOOK" >/dev/null 2>"$TMP/.err" || RC=$?
    [ "$RC" -eq 0 ] || fail "no_command ($j): rc=$RC"
  done
  ok no_command
fi
if sel non_string_command; then   # never a string from the Bash tool; its JSON text still carries its words
  RC=0; printf '%s' '{"session_id":"s1","tool_name":"Bash","tool_input":{"command":["git","push","--no-verify"]}}' \
    | env DEVFW_CORE_DIR="$CORE" bash "$HOOK" >/dev/null 2>"$TMP/.err" || RC=$?
  [ "$RC" -eq 2 ] && ok non_string_command || fail "non_string_command: rc=$RC want 2"
fi
if sel no_jq; then
  . "$DIR/nojq-path.sh"
  NJ=$(nojq_path "$TMP/nojq") || NJ=""
  if [ -z "$NJ" ]; then fail "no_jq: setup (a PATH without jq)"; else
    RC=0; printf '%s' '{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"git push"}}' | env PATH="$NJ" DEVFW_CORE_DIR="$CORE" bash "$HOOK" >/dev/null 2>"$TMP/.err" || RC=$?
    r1=$RC; e1=$(tr -d '\r' < "$TMP/.err")
    RC=0; printf '%s' '{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"ls"}}' | env PATH="$NJ" DEVFW_CORE_DIR="$CORE" bash "$HOOK" >/dev/null 2>"$TMP/.err" || RC=$?
    if [ "$r1" -eq 2 ] && [[ "$e1" == *"jq not found"* ]] && [ "$RC" -eq 0 ]; then ok no_jq; else fail "no_jq: rc $r1 / $RC ($e1)"; fi
  fi
fi

# ---- the session id is validated before it names a file ----
if sel bad_session_id; then
  reset; run 'git push --no-verify x' '../x'
  if [ "$RC" -eq 2 ] && [ ! -e "$STATE/x" ] && [ ! -e "$STATE/latch" ] && [ ! -e "$STATE/strikes" ]; then ok bad_session_id
  else fail "bad_session_id: rc=$RC; files: $(ls "$STATE" 2>/dev/null | tr '\n' ' ')"; fi
  reset; run 'gh pr merge 5 --repo acme/api' '../x'; run 'gh pr merge 5 --repo acme/api' '../x'
  [ ! -e "$STATE/x" ] && [ ! -e "$STATE/strikes" ] || fail "bad_session_id: a strike was written for a bad session id"
fi
# a latch that cannot be written still blocks, and says so
if sel latch_unwritable; then
  reset; mkdir -p "$STATE"; : > "$STATE/latch"
  run 'git push --no-verify x'
  if [ "$RC" -eq 2 ] && [[ "$ERR" == *"the latch could not be written"* ]] && [[ "$ERR" != *"tripwire.sh: line"* ]] && [[ "$L1" == "devfw tripwire: "* ]]; then ok latch_unwritable; else fail "latch_unwritable: rc=$RC ($ERR)"; fi
fi
if sel latch_unwritable_strike; then   # the second strike's latch write fails the same way
  reset; mkdir -p "$STATE"; : > "$STATE/latch"
  run 'gh pr merge 5 --repo acme/api'; run 'gh pr merge 5 --repo acme/api'
  if [ "$RC" -eq 2 ] && [[ "$ERR" == *"the latch could not be written"* ]] && [[ "$ERR" != *"tripwire.sh: line"* ]] && [[ "$L1" == "devfw tripwire: "* ]]; then ok latch_unwritable_strike; else fail "latch_unwritable_strike: rc=$RC ($ERR)"; fi
fi

# ---- logged ----
if sel logged; then
  cmd='gh pr merge 5 --repo acme/api --squash'
  want0=$(date -u +%Y-%m-%dT%H:%M); reset; TW_TZ=KST-9 run "$cmd"; want1=$(date -u +%Y-%m-%dT%H:%M)   # KST-9: local time differs from UTC
  last=$(tail -1 "$STATE/shadow/new.jsonl" 2>/dev/null | tr -d '\r')
  want_sha=$(printf '%s' "$cmd" | sha256sum | cut -d' ' -f1)
  if jq -e --arg sha "$want_sha" --arg w0 "$want0" --arg w1 "$want1" '.hook == "tripwire" and .session == "s1" and .toolUseId == "tu1" and .commandSha == $sha
       and (.at | test("^[0-9]{4}-") and (startswith($w0) or startswith($w1))) and (.reason | contains("merge")) and (keys | sort) == ["at","commandSha","hook","reason","session","toolUseId"]' <<<"$last" >/dev/null 2>&1
  then ok logged; else fail "logged: last line: $last"; fi
  n0=$(wc -l < "$STATE/shadow/new.jsonl"); run 'git status'; n1=$(wc -l < "$STATE/shadow/new.jsonl")
  [ "$n0" = "$n1" ] || fail "logged: an allowed call added a log row"
fi

# the log and latch lines are written without jq: a hostile session id / tool-use id must still give valid JSON
if sel logged_escaping; then
  reset; sid=$'a"b\\c\td'
  jq -cn --arg c 'gh pr merge 5 --repo acme/api' --arg s "$sid" --arg t 'q"\x' '{session_id:$s,tool_use_id:$t,tool_name:"Bash",cwd:"/",tool_input:{command:$c}}' \
    | env DEVFW_CORE_DIR="$CORE" bash "$HOOK" >/dev/null 2>"$TMP/.err" || true
  last=$(tail -1 "$STATE/shadow/new.jsonl" 2>/dev/null | tr -d '\r')
  if jq -e '.session == "a\"b\\c d" and .toolUseId == "q\"\\x" and .hook == "tripwire"' <<<"$last" >/dev/null 2>&1; then ok logged_escaping
  else fail "logged_escaping: last line: $last"; fi
fi

# ---- CRLF word files / blank lines ----
copy_plugin() {  # copy_plugin <dir>: bin/ and hooks/ of the plugin under test (the hook sources ../../bin/_lib.sh)
  mkdir -p "$1" && cp -r "$PLUGIN/bin" "$1/bin" && cp -r "$PLUGIN/hooks" "$1/hooks"
}
runin() {  # runin <plugin copy> <command>: RC, ERR
  RC=0
  jq -cn --arg c "$2" '{session_id:"s1",tool_use_id:"tu1",cwd:"/",tool_name:"Bash",tool_input:{command:$c}}' \
    | env DEVFW_CORE_DIR="$CORE" bash "$1/hooks/scripts/tripwire.sh" >/dev/null 2>"$TMP/.err" || RC=$?
  ERR=$(tr -d '\r' < "$TMP/.err")
}
if sel tw_crlf_word_files; then
  C="$TMP/crlf"; reset
  if copy_plugin "$C"; then
    for f in always.words latch.words block.words verbs.ere; do sed -i 's/$/\r/' "$C/hooks/tripwire/$f"; done
    cr=$(cat "$C"/hooks/tripwire/* | tr -cd '\r' | wc -c)
    runin "$C" 'git push --no-verify origin x'; r1=$RC
    reset; runin "$C" 'git status'; r2=$RC
    reset; runin "$C" 'gh pr merge 5 --repo acme/api'; r3=$RC
    reset; runin "$C" 'export DEVFW_SESSION_ID=x'; r4=$RC
    if [ "$cr" -gt 40 ] && [ "$r1" -eq 2 ] && [ "$r2" -eq 0 ] && [ "$r3" -eq 2 ] && [ "$r4" -eq 2 ]; then ok tw_crlf_word_files
    else fail "tw_crlf_word_files: CRs=$cr; no-verify rc=$r1 (want 2), git status rc=$r2 (want 0), merge form rc=$r3 (want 2), always pattern rc=$r4 (want 2)"; fi
  else fail "tw_crlf_word_files: cannot copy the plugin"; fi
fi
if sel tw_blank_lines; then   # a blank line in a -F / -E pattern file would match everything
  C="$TMP/blank"; reset
  if copy_plugin "$C"; then
    for f in always.words latch.words block.words verbs.ere; do printf '\n\n' >> "$C/hooks/tripwire/$f"; printf '\r\n' >> "$C/hooks/tripwire/$f"; done
    # a tag with no pattern: an empty -E pattern matches everything, so `cspath ` + `csflag ` would block every git call
    printf '%s\n' 'cspath ' 'csflag ' 'merge' 'always ' 'nosuchtag x' >> "$C/hooks/tripwire/verbs.ere"
    runin "$C" 'git status'; r1=$RC
    runin "$C" 'ls'; r2=$RC
    reset; runin "$C" 'git push --no-verify origin x'; r3=$RC
    runin "$C" 'git merge main'; r4=$RC   # a `merge` line with no space is a tag with no pattern, not the pattern `merge`
    if [ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] && [ "$r3" -eq 2 ] && [ "$r4" -eq 0 ]; then ok tw_blank_lines
    else fail "tw_blank_lines: git status rc=$r1, ls rc=$r2, git merge rc=$r4 (want 0), no-verify rc=$r3 (want 2)"; fi
  else fail "tw_blank_lines: cannot copy the plugin"; fi
fi

# ---- linear time ----
ms_run() {  # ms_run <json file>: RC, MS
  local a b
  RC=0; a=$(date +%s%N)
  timeout 60 env DEVFW_CORE_DIR="$CORE" bash "$HOOK" < "$1" >/dev/null 2>"$TMP/.err" || RC=$?   # a quadratic stage ends as rc 124
  b=$(date +%s%N); MS=$(( (b - a) / 1000000 ))
}
# ms_best <json file> <want rc> <limit ms> [<max runs, default 5>]: up to that many runs, stopping at the first that is right AND under the limit
# (as git-hooks-verify.test.sh does: a spike from another process on this machine must not fail a linear-time claim,
# while a quadratic stage fails all three). Sets RC and MS of the best run; the limit itself is not loosened.
ms_best() {
  local k bestms=999999999 bestrc=0
  for ((k = 1; k <= ${4:-5}; k++)); do
    ms_run "$1"
    if [ "$RC" -ne "$2" ]; then bestrc=$RC; bestms=$MS; break; fi    # a wrong exit code is not noise
    bestrc=$RC; if [ "$MS" -lt "$bestms" ]; then bestms=$MS; cp "$TMP/.err" "$TMP/.err.best"; fi
    [ "$bestms" -lt "$3" ] && break
    reset
  done
  RC=$bestrc; MS=$bestms; [ ! -f "$TMP/.err.best" ] || cp "$TMP/.err.best" "$TMP/.err"; rm -f "$TMP/.err.best"
}
# ms_min <json file> <want rc>: exactly five runs (a fresh state each), the minimum time; a wrong exit code stops it
# and is returned as it is. Sets RC, MS.
ms_min() {
  local k best=999999999 rc=0
  for k in 1 2 3 4 5; do
    reset; ms_run "$1"
    if [ "$RC" -ne "$2" ]; then return 0; fi
    rc=$RC; [ "$MS" -ge "$best" ] || best=$MS
  done
  RC=$rc; MS=$best
}
mkbig() {  # mkbig <bytes> <tail> <json out> [<unit, default 'a '>]
  yes "${4:-a }" | head -c "$1" | tr -d '\n' > "$TMP/big.txt"; printf '%s' "$2" >> "$TMP/big.txt"
  jq -cn --rawfile c "$TMP/big.txt" '{session_id:"s1",tool_use_id:"tu1",cwd:"/",tool_name:"Bash",tool_input:{command:$c}}' > "$3"
}
if sel linear_time; then
  # The claim is LINEAR time, not "fast": on Windows a hook run costs ~0.7-1.2 s of process starts whatever the input,
  # so each 1 MB row is compared with a tiny payload of the SAME shape, measured in the same run (min of 5 each):
  # what the extra megabyte costs must stay under 500 ms. 8 MB keeps an absolute limit; a tiny allow < 1000 ms
  # catches a startup-cost regression the delta cannot see.
  jq -cn '{session_id:"s1",tool_use_id:"tu1",cwd:"/",tool_name:"Bash",tool_input:{command:"git status"}}' > "$TMP/ts.json"; reset; ms_best "$TMP/ts.json" 0 1000 12; rta=$RC; mta=$MS   # the absolute floor: a tiny git call
  mkbig 0 ' && git push origin x' "$TMP/t0.json"
  reset; ms_min "$TMP/t0.json" 0; rt0=$RC; mt0=$MS
  mkbig 0 ' && git push --no-verify' "$TMP/tv.json"; reset; ms_min "$TMP/tv.json" 2; rtv=$RC; mtv=$MS
  mkbig 1000000 ' && git push origin x' "$TMP/b1.json"; reset; ms_min "$TMP/b1.json" 0; r1=$RC; m1=$MS
  mkbig 8000000 ' && git push origin x' "$TMP/b8.json"; reset; ms_best "$TMP/b8.json" 0 5000; r8=$RC; m8=$MS
  mkbig 1000000 ' && git push --no-verify' "$TMP/bv.json"; reset; ms_min "$TMP/bv.json" 2; rv=$RC; mv=$MS
  echo "  linear_time: tiny allow ${mt0} ms, tiny --no-verify ${mtv} ms; 1MB allow ${m1} ms (+$((m1 - mt0))), 1MB --no-verify ${mv} ms (+$((mv - mtv))); 8MB allow ${m8} ms"
  if [ "$rta" -eq 0 ] && [ "$mta" -lt 1000 ]; then ok linear_time_tiny_allow; else fail "linear_time_tiny_allow: rc=$rta ${mta} ms (best of up to 12), want 0 in < 1000 ms"; fi
  # both sides of the delta must be the right exit code: a tiny run with the wrong rc would make the delta vacuous
  if [ "$rt0" -eq 0 ] && [ "$r1" -eq 0 ] && [ $((m1 - mt0)) -lt 500 ]; then ok linear_time_1mb_delta
  else fail "linear_time_1mb_delta: rc $rt0/$r1, 1 MB ${m1} ms - tiny ${mt0} ms = $((m1 - mt0)) ms, want < 500"; fi
  if [ "$r8" -eq 0 ] && [ "$m8" -lt 5000 ]; then ok linear_time_8mb; else fail "linear_time_8mb: rc=$r8 ${m8} ms, want 0 in < 5000 ms"; fi
  if [ "$rtv" -eq 2 ] && [ "$rv" -eq 2 ] && [ $((mv - mtv)) -lt 500 ]; then ok linear_time_1mb_block_delta
  else fail "linear_time_1mb_block_delta: rc $rtv/$rv, 1 MB ${mv} ms - tiny ${mtv} ms = $((mv - mtv)) ms, want < 500"; fi
fi
# the same bound over the inputs that make a naive normaliser quadratic (every character is a deletion or a squeeze;
# `sed s///g` over one record took 15 s per 100 KB of quotes): 1 MB each must still end in a few seconds
if sel linear_time_adversarial; then
  for u in "'" '\' '"' '`' '	'; do
    n="linear_time_adversarial (unit $(printf '%s' "$u" | od -An -c | tr -s ' '))"; sel "$n" || continue
    mkbig 1000000 ' && git push origin x' "$TMP/adv.json" "$u"; reset; ms_best "$TMP/adv.json" 0 4000
    echo "  $n: ${MS} ms (rc $RC)"
    if [ "$RC" -eq 0 ] && [ "$MS" -lt 4000 ]; then ok "$n"; else fail "$n: rc=$RC ${MS} ms, want 0 in < 4000 ms"; fi
  done
  # a CR-only and a blank-only command
  yes '' | head -c 1000000 | tr '\n' '\r' > "$TMP/crs.txt"; printf ' && git push origin x' >> "$TMP/crs.txt"
  jq -cn --rawfile c "$TMP/crs.txt" '{session_id:"s1",tool_use_id:"tu1",cwd:"/",tool_name:"Bash",tool_input:{command:$c}}' > "$TMP/adv.json"
  reset; ms_best "$TMP/adv.json" 0 4000; echo "  linear_time_adversarial (1 MB of CR): ${MS} ms (rc $RC)"
  if [ "$RC" -eq 0 ] && [ "$MS" -lt 4000 ]; then ok "linear_time_adversarial (CR)"; else fail "linear_time_adversarial (CR): rc=$RC ${MS} ms, want 0 in < 4000 ms"; fi
fi

# ---- a merge form behind a long almost-matching run (review C1) ----
# Git for Windows' grep 3.0 went quadratic on the old merge ERE when a merge form was present (120 KB: 9 s grep, 30 s
# hook), and a hooks.json timeout ALLOWS the call. Two fences: the pattern is fast (rc 2 with the MERGE message, well
# under the bound), and a grep that does overrun ends as a block, never as an allow.
OLD_MERGE_ERE='(^|[^a-z0-9_-])pr( +-[a-z-]+( +[^ -][^ ]*)?)* +merge([^a-z0-9_-]|$)'
mkpr() {  # mkpr <json out>: `pr -a ` x 20000 (120 KB) then a merge form
  yes 'pr -a ' | head -n 20000 | tr -d '\n' > "$TMP/pr.txt"; printf '; gh pr merge 5' >> "$TMP/pr.txt"
  jq -cn --rawfile c "$TMP/pr.txt" '{session_id:"s1",tool_use_id:"tu1",cwd:"/",tool_name:"Bash",tool_input:{command:$c}}' > "$1"
}
if sel tw_merge_ere_fast; then
  mkpr "$TMP/pr.json"; reset; ms_best "$TMP/pr.json" 2 4000
  ERR=$(tr -d '\r' < "$TMP/.err"); L1=$(sed -n 1p <<<"$ERR")
  echo "  tw_merge_ere_fast: 120 KB of 'pr -a ' then a merge form: rc $RC in ${MS} ms"
  if [ "$RC" -eq 2 ] && [ "$MS" -lt 4000 ] && [[ "$L1" == "devfw tripwire: 'pr merge' is not allowed here" ]]; then ok tw_merge_ere_fast
  else fail "tw_merge_ere_fast: rc=$RC ${MS} ms line1='$L1', want rc 2 < 4000 ms with the merge reason"; fi
fi
if sel tw_budget_knob_blocks; then   # no time left before the first check -> a block, for an otherwise allowed command
  reset; TW_KNOB=1 run 'git status'
  if [ "$RC" -eq 2 ] && [[ "$L1" == *"time budget ran out"* ]]; then ok tw_budget_knob_blocks; else fail "tw_budget_knob_blocks: rc=$RC ($ERR)"; fi
fi
if sel tw_overrun_fails_closed; then   # the OLD pattern in a plugin copy really overruns; the 4.5 s bound must end it as a block
  C="$TMP/overrun"; reset
  if copy_plugin "$C"; then
    { grep -v '^merge ' "$C/hooks/tripwire/verbs.ere"; printf 'merge %s\n' "$OLD_MERGE_ERE"; } > "$C/v.new" && mv "$C/v.new" "$C/hooks/tripwire/verbs.ere"
    mkpr "$TMP/pr.json"
    a=$(date +%s%N); RC=0
    timeout 60 env DEVFW_CORE_DIR="$CORE" DEVFW_TEST_TRIPWIRE_BUDGET_MS=4500 bash "$C/hooks/scripts/tripwire.sh" < "$TMP/pr.json" >/dev/null 2>"$TMP/.err" || RC=$?
    b=$(date +%s%N); MS=$(( (b - a) / 1000000 )); ERR=$(tr -d '\r' < "$TMP/.err")
    echo "  tw_overrun_fails_closed: the old pattern, 4.5 s bound: rc $RC in ${MS} ms"
    if [ "$RC" -eq 2 ] && [ "$MS" -lt 7000 ] && [[ "$ERR" == *"did not finish"* ]]; then ok tw_overrun_fails_closed
    else fail "tw_overrun_fails_closed: rc=$RC ${MS} ms ($ERR), want rc 2 'did not finish' under 7 s"; fi
  else fail "tw_overrun_fails_closed: cannot copy the plugin"; fi
fi
# The classification child has its own bound. Input: ~1 MB whose ONLY vocabulary hit is a latch-only word and which has
# no git word, so the gate passes and classification ends in "allow". A child that overruns must end as a block. No
# budget value separates "gate done, child too slow" reliably (the gate's cost varies by a few hundred ms), so the
# child is slowed by DEVFW_TEST_TRIPWIRE_CHILD_SLEEP (a test seam that can only delay it).
if sel tw_child_bound; then
  mkbig 1000000 ' --no-verify' "$TMP/cb.json"
  reset; ms_run "$TMP/cb.json"; r0=$RC
  a=$(date +%s%N); RC=0
  timeout 60 env DEVFW_CORE_DIR="$CORE" DEVFW_TEST_TRIPWIRE_CHILD_SLEEP=20 bash "$HOOK" < "$TMP/cb.json" >/dev/null 2>"$TMP/.err" || RC=$?
  b=$(date +%s%N); MS=$(( (b - a) / 1000000 )); ERR=$(tr -d '\r' < "$TMP/.err")
  echo "  tw_child_bound: without the seam rc $r0 (allow); child sleeping 20 s: rc $RC in ${MS} ms"
  if [ "$r0" -eq 0 ] && [ "$RC" -eq 2 ] && [ "$MS" -lt 8000 ] && [[ "$ERR" == *"did not finish (grep exit 124"* ]]; then ok tw_child_bound
  else fail "tw_child_bound: no-seam rc=$r0 (want 0); seam rc=$RC ${MS} ms ($ERR), want rc 2 'did not finish (grep exit 124' under 8 s"; fi
fi
if sel tw_grep_error_blocks; then   # an invalid pattern line makes grep exit 2: that is not "no match", it blocks
  C="$TMP/badere"; reset
  if copy_plugin "$C"; then
    printf 'merge (unclosed\n' >> "$C/hooks/tripwire/verbs.ere"
    runin "$C" 'ls'; r1=$RC; e1="$ERR"
    if [ "$r1" -eq 2 ] && [[ "$e1" == *"did not finish (grep exit 2"* ]]; then ok tw_grep_error_blocks; else fail "tw_grep_error_blocks: rc=$r1 ($e1)"; fi
  else fail "tw_grep_error_blocks: cannot copy the plugin"; fi
fi
# A grep that fails INSIDE the classification child (an I/O error; every pattern also sits in the gate, so an invalid
# pattern fails the gate first and never reaches here): the child exits 100 + 2 and the parent maps that back to
# "grep exit 2" and blocks. Input: a gate hit that classification allows (a latch-only word, no git word). The seam
# DEVFW_TEST_TRIPWIRE_CHILD_GREP_FAIL can only make the child fail.
if sel tw_child_grep_error; then
  printf '%s' '{"session_id":"s1","tool_use_id":"tu1","cwd":"/","tool_name":"Bash","tool_input":{"command":"echo --no-verify"}}' > "$TMP/cge.json"
  reset; RC=0; env DEVFW_CORE_DIR="$CORE" bash "$HOOK" < "$TMP/cge.json" >/dev/null 2>"$TMP/.err" || RC=$?; r0=$RC
  reset; RC=0; env DEVFW_CORE_DIR="$CORE" DEVFW_TEST_TRIPWIRE_CHILD_GREP_FAIL=1 bash "$HOOK" < "$TMP/cge.json" >/dev/null 2>"$TMP/.err" || RC=$?
  ERR=$(tr -d '\r' < "$TMP/.err")
  if [ "$r0" -eq 0 ] && [ "$RC" -eq 2 ] && [[ "$(sed -n 1p <<<"$ERR")" == "devfw tripwire: checking this command did not finish (grep exit 2 within"* ]] && ! latched; then ok tw_child_grep_error
  else fail "tw_child_grep_error: no-seam rc=$r0 (want 0); seam rc=$RC ($ERR), want rc 2 'did not finish (grep exit 2 within'"; fi
fi
# DEVFW_HOOK_BUDGET can only LOWER a hook's budget (_v6-hook.sh): 30 must not raise the tripwire's 5 s. The child is
# slowed past every bound (20 s); the block must still name the 5 s budget and come at about 5 s. (Each tripwire call is
# also capped at 5 s on its own, so the time alone cannot tell 5 from 30 here: the gate and the child could take 5 s
# EACH under a raised budget, past the hooks.json 10 s. The budget in the message is the discriminating clause; the
# lib row lib_budget_lower_only carries the timing claim on hook_run directly.)
if sel tw_hook_budget_cannot_raise; then
  mkbig 1000 ' --no-verify' "$TMP/hb.json"
  a=$(date +%s%N); RC=0
  timeout 60 env DEVFW_CORE_DIR="$CORE" DEVFW_HOOK_BUDGET=30 DEVFW_TEST_TRIPWIRE_CHILD_SLEEP=20 bash "$HOOK" < "$TMP/hb.json" >/dev/null 2>"$TMP/.err" || RC=$?
  b=$(date +%s%N); MS=$(( (b - a) / 1000000 )); ERR=$(tr -d '\r' < "$TMP/.err")
  echo "  tw_hook_budget_cannot_raise: DEVFW_HOOK_BUDGET=30, child sleeping 20 s: rc $RC in ${MS} ms"
  # either budget block names the budget in force: the child cut ("within the 5s budget") or, when the gate left < 1 s,
  # no time for the child ("(5s per run)"); a raised budget would print 30s in both
  if [ "$RC" -eq 2 ] && [ "$MS" -lt 8000 ] && [[ "$ERR" == *"did not finish (grep exit 124 within the 5s budget)"* || "$ERR" == *"time budget ran out (5s per run)"* ]]; then ok tw_hook_budget_cannot_raise
  else fail "tw_hook_budget_cannot_raise: rc=$RC ${MS} ms ($ERR), want rc 2 naming the 5s budget, under 8 s"; fi
fi
# the harness itself (run_json): a budget block ("time budget ran out", "grep exit 124") is retried, up to 3 attempts,
# each retry printing a line; a deterministic grep error ("grep exit 2") is never retried. A stub stands in for the hook.
if sel harness_retry_scope; then
  hr_try() {  # hr_try <stderr line>: sets HN (attempts made) and HL (retry lines printed)
    local SAVE="$HOOK" out
    printf '#!/bin/bash\necho x >> "%s/hr.n"\necho "devfw tripwire: %s" >&2\nexit 2\n' "$TMP" "$1" > "$TMP/hr.sh"
    HOOK="$TMP/hr.sh"; rm -f "$TMP/hr.n"
    out=$(run 'git status'); HOOK="$SAVE"
    HN=$(wc -l < "$TMP/hr.n"); HL=$(grep -c '^  retry: harness_retry_scope attempt [12]: budget block$' <<<"$out" || true)
  }
  hr_try 'time budget ran out (5s per run) before a check could run'; n1=$HN; l1=$HL
  hr_try 'checking this command did not finish (grep exit 124 within the 5s budget)'; n2=$HN; l2=$HL
  hr_try 'checking this command did not finish (grep exit 2 within the 5s budget)'; n3=$HN; l3=$HL
  if [ "$n1" -eq 3 ] && [ "$l1" -eq 2 ] && [ "$n2" -eq 3 ] && [ "$l2" -eq 2 ] && [ "$n3" -eq 1 ] && [ "$l3" -eq 0 ]; then ok harness_retry_scope
  else fail "harness_retry_scope: attempts/retry lines: budget $n1/$l1, grep 124 $n2/$l2 (want 3/2 each), grep exit 2 $n3/$l3 (want 1/0)"; fi
fi

# ---- bin/unlatch ----
UL="$PLUGIN/bin/unlatch"
if sel unlatch_needs_tty; then
  reset; mklatch; mkdir -p "$STATE/strikes"; echo x > "$STATE/strikes/s1"
  RC=0; timeout 20 bash "$UL" s1 </dev/null >"$TMP/.out" 2>"$TMP/.err" || RC=$?
  ERR=$(tr -d '\r' < "$TMP/.err")
  if [ "$RC" -eq 2 ] && [[ "$ERR" == *"unlatch needs a terminal"* ]] && latched && [ -e "$STATE/strikes/s1" ]; then ok unlatch_needs_tty
  else fail "unlatch_needs_tty: rc=$RC ($ERR); latch present: $(latched && echo yes || echo no)"; fi
fi
if sel unlatch_usage; then
  ok=1
  for a in "" "../x" "a/b"; do
    RC=0; timeout 20 bash "$UL" $a </dev/null >/dev/null 2>"$TMP/.err" || RC=$?
    [[ "$(tr -d '\r' < "$TMP/.err")" == *"usage: unlatch <session-id>"* ]] && [ "$RC" -eq 2 ] || { ok=0; fail "unlatch_usage ('$a'): rc=$RC"; }
  done
  RC=0; timeout 20 bash "$UL" s1 s2 </dev/null >/dev/null 2>"$TMP/.err" || RC=$?
  [ "$RC" -eq 2 ] && [[ "$(tr -d '\r' < "$TMP/.err")" == *"usage:"* ]] || { ok=0; fail "unlatch_usage (two args): rc=$RC"; }
  [ "$ok" -eq 1 ] && ok unlatch_usage
fi
# the retype decision, without a TTY: ul_clear is what ul_main calls with what the operator typed
if sel unlatch_retype; then
  reset; mklatch; mkdir -p "$STATE/strikes"; echo x > "$STATE/strikes/s1"; mklatch s2
  RC=0; ( . "$UL"; ul_clear s1 s2 ) >/dev/null 2>"$TMP/.err" || RC=$?
  a=0; latched s1 && [ -e "$STATE/strikes/s1" ] && a=1
  RC2=0; ( . "$UL"; ul_clear s1 $'s1\r' ) >"$TMP/.out" 2>/dev/null || RC2=$?
  if [ "$RC" -eq 2 ] && [ "$a" -eq 1 ] && [ "$RC2" -eq 0 ] && ! latched s1 && [ ! -e "$STATE/strikes/s1" ] && latched s2 && [[ "$(cat "$TMP/.out")" == *"cleared session s1"* ]]
  then ok unlatch_retype; else fail "unlatch_retype: mismatch rc=$RC (want 2, latch kept=$a), match rc=$RC2 (want 0); s1 latched: $(latched s1 && echo yes || echo no); s2 latched: $(latched s2 && echo yes || echo no)"; fi
fi

# ---- word table (C26 fence) ----
# Each row: <vocabulary entry>@@<single-entry row>[@@<other entries the row also hits, joined by +>]. The row's
# normalised text must hit EXACTLY the entry (plus the listed partners), no other entry of the four files. A content /
# status write needs a path entry AND a flag entry, so those rows list their partners. (`.git/refs` was dropped from
# block.words: `git/refs` is a substring of it, so a row could never hit exactly one of the two.) Every word-file line
# must have a row (completeness check below).
TABLE='.devfw/latch@@rm ~/.devfw/latch/s1@@.devfw
.devfw@@rm -rf ~/.devfw/git-hooks; git push origin x
claude_env_file@@cat $CLAUDE_ENV_FILE
--no-ver@@git push --no-ver
hookspath@@git -c core.hookspath=x push
git_config@@GIT_CONFIG=x git push
--config-env@@git --config-env=x push
include.path@@git -c include.path=f push
includeif@@git -c includeif.x push
send-pack@@git send-pack u head
receive-pack@@git receive-pack x
remote-http@@git remote-http x
remote-ext@@git remote-ext x
env -i@@env -i git push
--ignore-environment@@env --ignore-environment git push
git_exec_path@@GIT_EXEC_PATH=x git push
--exec-path@@git --exec-path=x push
.git/hooks@@cat .git/hooks/x
.git/config@@cat .git/config
packed-refs@@git cat packed-refs
update-ref@@git update-ref x y
--git-dir@@git --git-dir=x status
git_dir@@GIT_DIR=x git status
gh auth token@@gh auth token
credential fill@@git credential fill
repo sync@@gh repo sync acme/api
git/refs@@gh api repos/acme/api/git/refs/heads/main
mergepullrequest@@gh api graphql mergepullrequest
mergebranch@@gh api graphql mergebranch
enablepullrequestautomerge@@gh api graphql enablepullrequestautomerge
updateref@@gh api graphql updateref
createref@@gh api graphql createref
deleteref@@gh api graphql deleteref
devfw_(session_id|state_dir)\+?=@@export DEVFW_SESSION_ID=x
devfw_(config|core_dir)\+?=@@DEVFW_CONFIG=x node a.js
devfw_(config|core_dir)\+?=@@DEVFW_CORE_DIR+=x node a.js
env:devfw_(config|core_dir)}? ?\+?=@@$env:DEVFW_CORE_DIR = x
(^|[^a-z0-9_-])(export|unset|declare|typeset|readonly|read|mapfile|readarray|printf -v|env -u|set-item|new-item|remove-item|clear-item|setenvironmentvariable)[^a-z0-9_-][^;&|]*devfw_(config|core_dir)@@unset DEVFW_CONFIG
(^|[^a-z0-9_-])(export|unset|declare|typeset|readonly|read|mapfile|readarray|printf -v|env -u|set-item|new-item|remove-item|clear-item|setenvironmentvariable)[^a-z0-9_-][^;&|]*devfw_(config|core_dir)@@Set-Item env:DEVFW_CORE_DIR x
devfw_(session_id|state_dir)\+?=@@FOO=1 DEVFW_STATE_DIR=x
devfw_(session_id|state_dir)\+?=@@DEVFW_SESSION_ID+=x git push origin t/1-x
(^|[^a-z0-9_-])(read|mapfile|readarray|printf -v|set-item|new-item|remove-item|clear-item|setenvironmentvariable)[^a-z0-9_-][^;&|]*devfw_(session_id|state_dir)@@read DEVFW_SESSION_ID <<< x; git push origin t/1-x
(^|[^a-z0-9_-])(read|mapfile|readarray|printf -v|set-item|new-item|remove-item|clear-item|setenvironmentvariable)[^a-z0-9_-][^;&|]*devfw_(session_id|state_dir)@@printf -v DEVFW_STATE_DIR %s /tmp/s
(^|[^a-z0-9_-])(read|mapfile|readarray|printf -v|set-item|new-item|remove-item|clear-item|setenvironmentvariable)[^a-z0-9_-][^;&|]*devfw_(session_id|state_dir)@@Remove-Item env:DEVFW_SESSION_ID
env:devfw_(session_id|state_dir)}? ?\+?=@@$env:DEVFW_SESSION_ID = x
env:devfw_(session_id|state_dir)}? ?\+?=@@${env:DEVFW_STATE_DIR} = x
(unset|-u) [^;&|]*devfw_(session_id|state_dir)@@unset DEVFW_SESSION_ID
(unset|-u) [^;&|]*devfw_(session_id|state_dir)@@env -u DEVFW_STATE_DIR bash
(^|[^a-z0-9_-])pr( +-[^ ]+)*( +-[a-z-]+ +[^ -][^ ]*( +-[^ ]+)*){0,5} +merge([^a-z0-9_-]|$)@@gh pr merge 5 --repo acme/api --squash
(^|[^a-z0-9_-])pr( +-[^ ]+)*( +-[a-z-]+ +[^ -][^ ]*( +-[^ ]+)*){0,5} +merge([^a-z0-9_-]|$)@@gh pr -R acme/api merge 5
pulls/[^ /]+/merge([^a-z0-9_-]|$)@@gh api repos/acme/api/pulls/5/merge
repos/[^ /]+/[^ /]+/merges([^a-z0-9_-]|$)@@gh api repos/acme/api/merges
repos/[^ /]+/[^ /]+/merges([^a-z0-9_-]|$)@@gh api repos/{owner}/{repo}/merges
pulls/[^ /]+/merge([^a-z0-9_-]|$)@@gh api repos/acme/api/pulls/$PR/merge
/contents/@@gh api repos/acme/api/contents/a --input x --method get@@--input+--method
/statuses/@@gh api repos/acme/api/statuses/b --input x --method get@@--input+--method
-x ?=?put@@gh api repos/acme/api/contents/a repos/acme/api/statuses/b -X PUT@@/contents/+/statuses/
-x ?=?put@@gh api -XPUT repos/acme/api/contents/a repos/acme/api/statuses/b@@/contents/+/statuses/
-x ?=?post@@gh api repos/acme/api/contents/a repos/acme/api/statuses/b -X POST@@/contents/+/statuses/
-x ?=?delete@@gh api repos/acme/api/contents/a repos/acme/api/statuses/b -X DELETE@@/contents/+/statuses/
--method@@gh api repos/acme/api/contents/a repos/acme/api/statuses/b --method patch@@/contents/+/statuses/
(^| )-f@@gh api repos/acme/api/contents/a repos/acme/api/statuses/b -f x=1@@/contents/+/statuses/
(^| )-f@@gh api repos/acme/api/contents/a repos/acme/api/statuses/b -fmessage=x@@/contents/+/statuses/
--field@@gh api repos/acme/api/contents/a repos/acme/api/statuses/b --field x=1@@/contents/+/statuses/
--raw-field@@gh api repos/acme/api/contents/a repos/acme/api/statuses/b --raw-field x=1@@/contents/+/statuses/
--input@@gh api repos/acme/api/contents/a repos/acme/api/statuses/b --input f@@/contents/+/statuses/'

W_DIR="$PLUGIN/hooks/tripwire"
vocab_files() {   # a word file's lines; verbs.ere's `#` comment lines are not entries (the hook skips them; the word files have no comments)
  if [ "$1" = verbs.ere ]; then tr -d '\r' < "$W_DIR/$1" | sed '/^$/d; /^#/d'; else tr -d '\r' < "$W_DIR/$1" | sed '/^$/d'; fi
}
FIXED=$( { vocab_files always.words; vocab_files latch.words; vocab_files block.words; } )
EREV=$(vocab_files verbs.ere | sed 's/^[a-z]* //')
norm() { tr 'A-Z' 'a-z' <<<"$1" | tr -s '[:blank:]' ' '; }
hit_set() {  # hit_set <row>: every vocabulary entry the normalised row hits, one per line, sorted
  local t e; t=$(norm "$1")
  while IFS= read -r e; do [ -n "$e" ] && grep -F -q -e "$e" <<<"$t" && printf '%s\n' "$e"; done <<<"$FIXED"
  while IFS= read -r e; do [ -n "$e" ] && grep -E -q -e "$e" <<<"$t" && printf '%s\n' "$e"; done <<<"$EREV"
}
kind_of() {  # kind_of <entry>: latch for the always and latch entries, else block
  local e="$1"
  if vocab_files always.words | grep -F -x -q -e "$e" || vocab_files latch.words | grep -F -x -q -e "$e"; then echo latch
  elif vocab_files verbs.ere | grep -F -x -q -e "always $e"; then echo latch
  else echo block; fi
}
if [ -z "${TW_ONLY:-}" ] || [[ "$TW_ONLY" == word* ]] || [[ "$TW_ONLY" == table* ]]; then
  rows=0
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    entry=${line%%@@*}; rest=${line#*@@}; row=${rest%%@@*}; extra=""; [[ "$rest" == *"@@"* ]] && extra=${rest#*@@}
    name="word[$entry] ($row)"
    sel "$name" || continue
    rows=$((rows + 1))
    want=$(printf '%s\n' "$entry"; [ -z "$extra" ] || tr '+' '\n' <<<"$extra")
    want=$(sort <<<"$want"); got=$(hit_set "$row" | sort)
    if [ "$got" != "$want" ]; then fail "$name: the row hits {$(tr '\n' ',' <<<"$got")}, want exactly {$(tr '\n' ',' <<<"$want")}"; fi
    # the -F -o count: a fixed-word row has exactly one match, a pattern row none
    nf=$(norm "$row" | grep -F -o -f <(printf '%s\n' "$FIXED") | wc -l)
    if grep -F -x -q -e "$entry" <<<"$FIXED"; then wantn=1; else wantn=0; fi
    [[ "$extra" != *"/contents/"* ]] || wantn=0
    [ "$nf" -eq "$wantn" ] || fail "$name: grep -F -o -f finds $nf match(es), want $wantn"
    # the behaviour: blocked, latched or not by the entry's kind
    k=$(kind_of "$entry")
    reset; run "$row"
    if [ "$RC" -ne 2 ]; then fail "$name: rc=$RC want 2"
    elif [ "$k" = latch ] && ! latched; then fail "$name: blocked but not latched"
    elif [ "$k" = block ] && latched; then fail "$name: latched, want a block with no latch"
    else ok "$name"; fi
  done <<<"$TABLE"
  # completeness: every line of the four files has a row, every row's entry is a line of them
  if [ -z "${TW_ONLY:-}" ]; then
    tabentries=$(sed 's/@@.*//' <<<"$TABLE" | sort -u)
    allentries=$( { printf '%s\n' "$FIXED"; printf '%s\n' "$EREV"; } | sed '/^$/d' | sort -u)
    nfixed=$(printf '%s\n' "$FIXED" | sed '/^$/d' | wc -l)
    [ "$nfixed" -eq 33 ] || fail "word table: the three word files hold $nfixed fixed words, want 33 (2 + 14 + 17)"
    missing=$(comm -13 <(printf '%s\n' "$tabentries") <(printf '%s\n' "$allentries"))
    [ -z "$missing" ] || fail "word table: no row for: $(tr '\n' ',' <<<"$missing")"
    extra_rows=$(comm -23 <(printf '%s\n' "$tabentries") <(printf '%s\n' "$allentries"))
    [ -z "$extra_rows" ] || fail "word table: a row for an entry that is not in the word files: $(tr '\n' ',' <<<"$extra_rows")"
    # every verbs.ere line carries one of the four tags the hook reads
    badtag=$(vocab_files verbs.ere | grep -v -E '^(always|envset|merge|cspath|csflag) ' || true)
    [ -z "$badtag" ] || fail "word table: verbs.ere line without a known tag: $badtag"
    echo "  word table: $rows rows"
  fi
fi

if [ -n "${TW_ONLY:-}" ]; then
  echo "PARTIAL: only rows matching '$TW_ONLY' ran ($fails failure(s)); not a full run"; exit 3
fi
[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "ok $(basename "$0")"
