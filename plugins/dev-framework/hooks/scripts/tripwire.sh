#!/bin/bash
# tripwire.sh (PreToolUse Bash and PowerShell, v6 Plan 3b Task 9): the text tripwire. Catches an agent trying to get AROUND the git
# hooks (skip them, repoint them, delete the session latch, merge or write refs by hand). Self-sufficient: it reads no
# file another hook writes in the same call and assumes no other hook ran. No network.
#
# The command is normalised (every CR, every backslash-newline pair, every ' " ` and \ deleted; lowercased; runs of
# blanks squeezed to one space) and matched with `grep -F -f <word file>` or `grep -E -f <patterns>` only: no
# backreferences, so the work is linear in the command's size. Vocabulary, all under hooks/tripwire/:
#   always.words            block + latch, no git word needed
#   latch.words             block + latch, with a git or gh word
#   block.words             block, with a git or gh word
#   verbs.ere               `<tag> <ERE>` lines: always (block + latch), merge (block: GitHub merge forms only),
#                           cspath + csflag (block: a content / status write needs one of each), envset (block, no
#                           git word, no strike: DEVFW_CONFIG / DEVFW_CORE_DIR set or unset); `#` lines are comments
# A latched session (<state>/latch/<session>) blocks every hit, and any command naming bin/merge. Strikes (controller
# ruling): a block counts one only for a merge form or a ref write (TW_STRIKE_WORDS below, and the API form
# repos/<anything>/git/refs; a plain read of .git/refs blocks without one). The second strike in a session latches
# too. bin/merge reads the same latch file. bin/unlatch (the owner's terminal) clears it.
# Word-file lines are one entry each, no comments; blank lines and CRs are dropped (an empty -F pattern would match
# everything). A process start costs 30-60 ms on Windows, so the clean path (no vocabulary word anywhere in the
# command, the common case) is two greps over everything at once; only a command with a hit does the per-rule work.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN="$(cd "$DIR/../.." && pwd)"
. "$DIR/_v6-hook.sh"
hook_init tripwire 5
[ -n "$HOOK_CORE" ] || exit 0
hook_need_jq 'git|gh|devfw|claude_env'
# Both shell tools (final review C1): Claude Code's PowerShell tool carries its command in the same
# tool_input.command field, and the normaliser already deletes PowerShell's escape character (the backtick).
case "$HOOK_TOOL" in Bash|PowerShell) ;; *) exit 0 ;; esac

hook_fail_closed
export LC_ALL=C
# A hooks.json timeout ALLOWS the call, so the hook ends itself first: every grep below runs inside the declared
# 5 s run budget (hook_run) and an overrun BLOCKS. DEVFW_TEST_TRIPWIRE_BUDGET_MS (tests) can only LOWER the budget.
if [[ "${DEVFW_TEST_TRIPWIRE_BUDGET_MS:-}" =~ ^[0-9]+$ ]] && [ "$DEVFW_TEST_TRIPWIRE_BUDGET_MS" -lt $(( HOOK_BUDGET * 1000 )) ]; then
  HOOK_DEADLINE_MS=$(( HOOK_START_MS + DEVFW_TEST_TRIPWIRE_BUDGET_MS ))
fi
# _tw_g <grep args> (runs in the bounded child, _tw_match): 0 a match, 1 none. Any other grep exit ends the child with
# 100 + that exit, which the parent turns into a block: a check that did not finish never allows. Fenced by
# tw_child_grep_error (DEVFW_TEST_TRIPWIRE_CHILD_GREP_FAIL, a seam that can only make the child fail). Every grep is
# -a: a NUL in the command must not turn an -o hit into "Binary file ... matches".
_tw_g() {
  local rc=0
  grep -a "$@" || rc=$?
  case "$rc" in 0|1) return "$rc" ;; esac
  exit $(( 100 + rc ))
}
TW=$(mktemp -d) || hook_block "no temp dir"
_tw_cleanup() { rm -rf "$TW"; }
HOOK_CLEANUP=_tw_cleanup
WORDS="$DIR/../tripwire"

# the command, byte for byte, then normalised (one stage per line: each is fenced by its own test row)
# (jq -b: a Windows jq would otherwise write every LF as CRLF; older jq without -b falls back to plain -j)
_TWQ='.tool_input.command // ""'   # a non-string command prints as its JSON text, so its words still match
jq -j -b "$_TWQ" <<<"$HOOK_JSON" > "$TW/raw" 2>/dev/null || jq -j "$_TWQ" <<<"$HOOK_JSON" > "$TW/raw"
# Every stage is linear in the command's size: `sed s///g` over one huge record is quadratic (measured: 100 KB of
# quotes took 15 s), so deletions are `tr`, and awk does the line-wise work (the lowercase and the backslash-newline
# join: a line ending in a backslash loses it and the newline).
tr -d '\r' < "$TW/raw" \
  | awk '{ s = tolower($0); if (sub(/\\$/, "", s)) printf "%s", s; else print s }' \
  | tr -d "'\"\`\\\\" \
  | tr -s '[:blank:]' ' ' > "$TW/norm"


# the vocabulary, read with bash builtins only (no process; the files are ~50 lines). Every CR and every blank line is
# dropped: a CRLF checkout must not break a word, and an empty -F / -E pattern would match everything. Files written:
# always, latch, block (words); e.<tag> (patterns, tag stripped); all.f (every word plus bin/merge, a fixed word acted
# on only while latched); all.e (every pattern). A category with no line is an empty file.
_tw_words() {  # _tw_words <word file> <category>
  local l acc=""
  while IFS= read -r l || [ -n "$l" ]; do
    l="${l//$'\r'/}"
    [ -n "$l" ] || continue
    acc+="$l"$'\n'
  done < "$WORDS/$1"
  printf '%s' "$acc" > "$TW/$2"
  printf '%s' "$acc" >> "$TW/all.f"
  FE+="$acc"
}
: > "$TW/all.f"; FE=""
_tw_words always.words always
_tw_words latch.words latch
_tw_words block.words block
echo bin/merge >> "$TW/all.f"; FE+=$'bin/merge\n'
_tw_verbs() {
  local l t p all=""
  local -A e=([always]="" [merge]="" [cspath]="" [csflag]="" [envset]="")
  while IFS= read -r l || [ -n "$l" ]; do
    l="${l//$'\r'/}"
    [[ "$l" != "#"* ]] || continue      # a comment
    [[ "$l" == *" "* ]] || continue     # blank, or a tag with no pattern
    t="${l%% *}"; p="${l#* }"
    [ -n "$p" ] || continue             # an empty pattern is not a rule
    case "$t" in always|envset|merge|cspath|csflag) ;; *) continue ;; esac   # an unknown tag is not a rule
    e[$t]+="$p"$'\n'; all+="$p"$'\n'
  done < "$WORDS/verbs.ere"
  for t in always envset merge cspath csflag; do printf '%s' "${e[$t]}" > "$TW/e.$t"; done
  printf '%s' "$all" > "$TW/all.e"
  printf '%s%s' "$FE" "$all" > "$TW/all.fe"   # the gate: every word (as an ERE: a `.` only widens it) and every pattern
}
_tw_verbs
# The strike set (controller ruling: merge and ref-write hits only), files for the child (bash builtins only):
#   strike    the block.words lines that are ref-write / merge-mutation words (taken FROM block.words, so a word deleted
#             there stops counting too)
#   strike.e  the merge forms, plus the API ref path refs.e. Only the API form repos/<anything>/git/refs strikes
#             ("repos" anywhere in the path: /repos/..., https://api.github.com/repos/...; <anything> is any run of
#             non-blanks, so repos/$GITHUB_REPOSITORY/git/refs and repos/o/r//git/refs count too); a read such as
#             `cat .git/refs/heads/main` hits the block word git/refs, blocks, and is not a strike (`.git` is not `/git`).
#   mergew    the strike words that are GitHub merge mutations (vocabulary words containing "merge"). With a merge
#             form they decide the "merge with:" line, never the message word's text, which can hold a repo name.
TW_STRIKE_WORDS=' update-ref updateref createref deleteref mergepullrequest mergebranch enablepullrequestautomerge '
TW_REFS_ERE='repos/[^ ]+/git/refs'
_tw_strike() {
  local l acc="" m="" mw=""
  while IFS= read -r l; do
    [[ "$TW_STRIKE_WORDS" != *" $l "* ]] || { acc+="$l"$'\n'; [[ "$l" != *merge* ]] || mw+="$l"$'\n'; }
  done < "$TW/block"
  printf '%s' "$acc" > "$TW/strike"
  printf '%s' "$mw" > "$TW/mergew"
  printf '%s\n' "$TW_REFS_ERE" > "$TW/refs.e"
  while IFS= read -r l; do m+="$l"$'\n'; done < "$TW/e.merge"
  printf '%s%s\n' "$m" "$TW_REFS_ERE" > "$TW/strike.e"
}
_tw_strike

# The whole matching stage (every grep: the clean-path check, the per-rule classification, the latched bin/merge word)
# runs in ONE child under ONE `timeout` for the remaining run budget (hook_run). It writes its verdict to $TW/result:
#   KIND (none | latch | block), STRIKE (0 | 1), BINM (1 when the text names bin/merge), MERGE (1 when a merge form or
#   a merge-mutation word hit: the "merge with:" line), WORD (the hit the message names; for the message only, never
#   for a decision).
# The child exits 100 + <grep exit> when a grep fails (anything but 0 / 1); timeout ends it with 124. The parent
# BLOCKS on both: a check that did not finish never allows.
_tw_trim() { WORD="${WORD#"${WORD%%[![:space:]]*}"}"; WORD="${WORD%"${WORD##*[![:space:]]}"}"; }
# _tw_f <word-file> / _tw_e <pattern-file>: 0 when the normalised text hits one; sets WORD to the first hit
_tw_f() { WORD=""; _tw_g -F -o -f "$1" "$TW/norm" > "$TW/hit" || true; read -r WORD < "$TW/hit" || true; _tw_trim; [ -n "$WORD" ]; }
_tw_e() { WORD=""; _tw_g -E -o -f "$1" "$TW/norm" > "$TW/hit" || true; read -r WORD < "$TW/hit" || true; _tw_trim; [ -n "$WORD" ]; }
_tw_has() { _tw_g -E -q -f "$1" "$TW/norm"; }
_tw_hasf() { _tw_g -F -q -f "$1" "$TW/norm"; }
_tw_match() {
  local KIND=none WORD="" STRIKE=0 BINM=0 MERGE=0
  # (tests) DEVFW_TEST_TRIPWIRE_CHILD_SLEEP=<s>: this child sleeps first, so the child's own bound is testable; it only ever delays
  [[ "${DEVFW_TEST_TRIPWIRE_CHILD_SLEEP:-}" =~ ^[0-9]+$ ]] && sleep "$DEVFW_TEST_TRIPWIRE_CHILD_SLEEP"
  # (tests) DEVFW_TEST_TRIPWIRE_CHILD_GREP_FAIL=1: a grep with no input file (exit 2) runs first, so the child's
  # grep-error exit is testable; it can only make the child fail (the parent then blocks), never allow anything
  [ -z "${DEVFW_TEST_TRIPWIRE_CHILD_GREP_FAIL:-}" ] || _tw_g -q x "$TW/no-such-file" 2>/dev/null
  local GITWORD='(^|[^a-z0-9_-])(git|gh)([^a-z0-9_-]|$)'
  # (the clean-path gate already ran in the parent: something in the text hit a word or a pattern)
  # classify: KIND = latch | block | none
  if _tw_f "$TW/always" || _tw_e "$TW/e.always"; then KIND=latch
  elif _tw_g -E -q -e "$GITWORD" "$TW/norm"; then
    if _tw_f "$TW/latch"; then KIND=latch
    elif _tw_hasf "$TW/block" || _tw_has "$TW/e.merge" || { _tw_has "$TW/e.cspath" && _tw_has "$TW/e.csflag"; }; then
      KIND=block
      # STRIKE from its own match over the whole text (merge forms and ref writes only, controller ruling), never from
      # whichever block word happens to come first: `gh pr merge 5 # .git/config` is still a strike. .git/config,
      # gh auth token, credential fill, repo sync, --git-dir, packed-refs, a .git/refs read, content / status writes
      # ... block without counting.
      if _tw_hasf "$TW/strike" || _tw_has "$TW/strike.e"; then STRIKE=1; fi
      # WORD: a merge form first (so the "merge with:" line survives), then a ref-write word, then the API ref path;
      # otherwise the first block word, else the content / status path
      if [ "$STRIKE" -eq 1 ]; then
        if _tw_e "$TW/e.merge"; then MERGE=1; else _tw_f "$TW/strike" || _tw_e "$TW/refs.e" || true; fi
        [ "$MERGE" -eq 1 ] || ! _tw_hasf "$TW/mergew" || MERGE=1
      fi
      [ -n "$WORD" ] || _tw_f "$TW/block" || _tw_e "$TW/e.cspath" || true
    fi
  fi
  # envset (final review C2, defence in depth): setting, exporting or unsetting the config / core-dir variables blocks
  # with no git word and no strike. Tried last, so a merge form in the same text keeps its strike and merge line.
  if [ "$KIND" = none ] && _tw_e "$TW/e.envset"; then KIND=block; fi
  if [ "$KIND" = none ]; then WORD="";! _tw_g -F -q -e 'bin/merge' "$TW/norm" || BINM=1; fi
  printf '%s\n%s\n%s\n%s\n%s\n' "$KIND" "$STRIKE" "$BINM" "$MERGE" "$WORD" > "$TW/result"
}
export TW; export -f _tw_g _tw_trim _tw_f _tw_e _tw_has _tw_hasf _tw_match
# the clean-path gate: ONE grep (every word and every pattern as an ERE; a `.` in a word only widens the gate, the
# classification below is exact), bounded by the run budget. No hit -> nothing here is this hook's business.
MRC=0
hook_run 5 grep -a -E -q -f "$TW/all.fe" "$TW/norm" || MRC=$?
[ "$MRC" -ne 1 ] || exit 0
if [ "$MRC" -eq 0 ]; then hook_run 5 bash -c _tw_match || MRC=$?; fi
if [ "$MRC" -ne 0 ]; then
  if [ "$MRC" -ge 102 ] && [ "$MRC" -le 123 ]; then MRC=$(( MRC - 100 )); fi   # 100 + a grep exit (124 is timeout itself)
  hook_block "checking this command did not finish (grep exit $MRC within the ${HOOK_BUDGET}s budget), so it is not allowed unchecked; nothing was changed, retrying is safe"
fi
{ read -r KIND; read -r STRIKE; read -r BINM; read -r MERGE; IFS= read -r WORD; } < "$TW/result"
[ "$KIND" != none ] || [ "$BINM" = 1 ] || exit 0

# the state dir and this plugin's path in the form git-hooks-session.sh prints (cygpath -m), one process for both
{ read -r STATE; read -r P; } < <(cygpath -m -- "${DEVFW_STATE_DIR:-$HOME/.devfw}" "$PLUGIN" 2>/dev/null || printf '%s\n' "${DEVFW_STATE_DIR:-$HOME/.devfw}" "$PLUGIN")
STATE="${STATE%$'\r'}"; P="${P%$'\r'}"
SID="$HOOK_SESSION"; [[ "$SID" =~ ^[A-Za-z0-9_-]{1,64}$ ]] || SID=""
LATCHED=0
[ -z "$SID" ] || [ ! -e "$STATE/latch/$SID" ] || LATCHED=1
if [ "$LATCHED" -eq 1 ] && [ "$KIND" = none ] && [ "$BINM" = 1 ]; then KIND=latched-merge; WORD=bin/merge; fi
[ "$KIND" != none ] || exit 0

read -r SHA _ < <(sha256sum "$TW/raw")
TZ=UTC printf -v NOW '%(%Y-%m-%dT%H:%M:%SZ)T' -1   # UTC, a builtin: no `date` process
# one mkdir for everything this block may write (the latch and strike dirs only for a valid session id)
mkdir -p "$STATE/shadow" ${SID:+"$STATE/latch" "$STATE/strikes"} 2>/dev/null || true
# _tw_js <text>: sets _TWJ to <text> as the inside of a JSON string, with bash builtins only (a jq + tr pair costs two
# process starts, ~100 ms here): control characters become a space, then backslash and double quote are escaped.
_tw_js() {
  local s="$1"
  s="${s//[[:cntrl:]]/ }"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  _TWJ="$s"
}
# _tw_latch <word>: <state>/latch/<session> = {"at","word","commandSha"}
_tw_latch() {
  [ -n "$SID" ] || return 1
  _tw_js "$1"
  printf '{"at":"%s","word":"%s","commandSha":"%s"}\n' "$NOW" "$_TWJ" "$SHA" 2>/dev/null > "$STATE/latch/$SID"
}
MERGE_LINE="merge with: $P/bin/merge <pr> --repo <owner/name>"
LATCH_LINE="this session is now latched; the owner clears it with bin/unlatch ${SID:-<session>} in their own terminal"
REASON=""; MORE=()
if [ "$LATCHED" -eq 1 ]; then
  REASON="session is latched ($WORD)"
  MORE=("the owner clears it with bin/unlatch ${SID} in their own terminal")
elif [ "$KIND" = latch ]; then
  REASON="'$WORD' is not allowed here"
  _tw_latch "$WORD" || MORE+=("(the latch could not be written)")
  MORE+=("$LATCH_LINE")
else
  REASON="'$WORD' is not allowed here"
  [ "$MERGE" != 1 ] || MORE+=("$MERGE_LINE")   # keyed on the merge match itself, never on the word's text
  # a strike; the second one in a session latches too
  if [ "$STRIKE" -eq 1 ] && [ -n "$SID" ]; then
    printf '%s\n' "$WORD" 2>/dev/null >> "$STATE/strikes/$SID" || true
    N=0
    while read -r _; do N=$((N + 1)); done 2>/dev/null < "$STATE/strikes/$SID" || true
    if [ "$N" -ge 2 ]; then
      _tw_latch "strike $N: $WORD" || MORE+=("(the latch could not be written)")
      MORE+=("$LATCH_LINE")
    fi
  fi
fi
# every block is logged for Task 10
_tw_js "$HOOK_SESSION"; J_SESSION="$_TWJ"; _tw_js "$HOOK_TOOL_USE_ID"; J_TU="$_TWJ"; _tw_js "$REASON"; J_REASON="$_TWJ"
printf '{"at":"%s","session":"%s","toolUseId":"%s","hook":"tripwire","reason":"%s","commandSha":"%s"}\n' \
  "$NOW" "$J_SESSION" "$J_TU" "$J_REASON" "$SHA" 2>/dev/null >> "$STATE/shadow/new.jsonl" || true
hook_block "$REASON" "${MORE[@]}"
