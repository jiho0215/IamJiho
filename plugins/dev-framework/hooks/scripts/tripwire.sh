#!/bin/bash
# tripwire.sh (PreToolUse Bash, v6 Plan 3b Task 9): the text tripwire. Catches an agent trying to get AROUND the git
# hooks (skip them, repoint them, delete the session latch, merge or write refs by hand). Self-sufficient: it reads no
# file another hook writes in the same call and assumes no other hook ran. No network.
#
# The command is normalised (every CR, every backslash-newline pair, every ' " ` and \ deleted; lowercased; runs of
# blanks squeezed to one space) and matched with `grep -F -f <word file>` or `grep -E -f <patterns>` only: no
# backreferences, so the work is linear in the command's size. Vocabulary, all under hooks/tripwire/:
#   always.words            block + latch, no git word needed
#   latch.words             block + latch, with a git or gh word
#   block.words             block (a strike), with a git or gh word
#   verbs.ere               `<tag> <ERE>` lines: always (block + latch), merge (block, a strike: GitHub merge forms
#                           only), cspath + csflag (block, a strike: a content / status write needs one of each)
# A latched session (<state>/latch/<session>) blocks every hit, and any command naming bin/merge. The second strike
# in a session latches too. bin/merge reads the same latch file. bin/unlatch (the owner's terminal) clears it.
# Word-file lines are one entry each, no comments; blank lines and CRs are dropped (an empty -F pattern would match
# everything). A process start costs 30-60 ms on Windows, so the clean path (no vocabulary word anywhere in the
# command, the common case) is two greps over everything at once; only a command with a hit does the per-rule work.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN="$(cd "$DIR/../.." && pwd)"
. "$DIR/_v6-hook.sh"
hook_init tripwire 5
[ -n "$HOOK_CORE" ] || exit 0
hook_need_jq 'git|gh|devfw|claude_env'
[ "$HOOK_TOOL" = Bash ] || exit 0

hook_fail_closed
export LC_ALL=C
# A hooks.json timeout ALLOWS the call, so the hook ends itself first: every grep below runs inside the declared
# 5 s run budget (hook_run) and an overrun BLOCKS. DEVFW_TEST_TRIPWIRE_BUDGET_MS (tests) can only LOWER the budget.
if [[ "${DEVFW_TEST_TRIPWIRE_BUDGET_MS:-}" =~ ^[0-9]+$ ]] && [ "$DEVFW_TEST_TRIPWIRE_BUDGET_MS" -lt $(( HOOK_BUDGET * 1000 )) ]; then
  HOOK_DEADLINE_MS=$(( HOOK_START_MS + DEVFW_TEST_TRIPWIRE_BUDGET_MS ))
fi
# _tw_g <grep args>: 0 a match, 1 none. A -E grep is bounded by the budget (the DFA can fall back to a slow matcher
# on some inputs); anything but 0 or 1 (a timeout is 124, a grep error 2) BLOCKS: a check that did not finish never allows.
_tw_g() {
  local rc=0
  if [ "$1" = -E ]; then hook_run 5 grep "$@" || rc=$?; else grep "$@" || rc=$?; fi
  case "$rc" in 0|1) return "$rc" ;; esac
  hook_block "checking this command did not finish (grep exit $rc within the ${HOOK_BUDGET}s budget), so it is not allowed unchecked; nothing was changed, retrying is safe"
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
}
: > "$TW/all.f"
_tw_words always.words always
_tw_words latch.words latch
_tw_words block.words block
echo bin/merge >> "$TW/all.f"
_tw_verbs() {
  local l t p all=""
  local -A e=([always]="" [merge]="" [cspath]="" [csflag]="")
  while IFS= read -r l || [ -n "$l" ]; do
    l="${l//$'\r'/}"
    [[ "$l" == *" "* ]] || continue     # blank, or a tag with no pattern
    t="${l%% *}"; p="${l#* }"
    [ -n "$p" ] || continue             # an empty pattern is not a rule
    case "$t" in always|merge|cspath|csflag) ;; *) continue ;; esac   # an unknown tag is not a rule
    e[$t]+="$p"$'\n'; all+="$p"$'\n'
  done < "$WORDS/verbs.ere"
  for t in always merge cspath csflag; do printf '%s' "${e[$t]}" > "$TW/e.$t"; done
  printf '%s' "$all" > "$TW/all.e"
}
_tw_verbs

# clean path: one -F grep over every word, one -E grep over every pattern. No hit -> nothing here is this hook's business.
if ! _tw_g -F -q -f "$TW/all.f" "$TW/norm" && ! _tw_g -E -q -f "$TW/all.e" "$TW/norm"; then exit 0; fi

# something hit: per-rule classification.
# _tw_f <word-file> / _tw_e <pattern-file>: 0 when the normalised text hits one; sets WORD to the first hit
_tw_trim() { WORD="${WORD#"${WORD%%[![:space:]]*}"}"; WORD="${WORD%"${WORD##*[![:space:]]}"}"; }
_tw_f() { WORD=""; _tw_g -F -o -f "$1" "$TW/norm" > "$TW/hit" || true; read -r WORD < "$TW/hit" || true; _tw_trim; [ -n "$WORD" ]; }
_tw_e() { WORD=""; _tw_g -E -o -f "$1" "$TW/norm" > "$TW/hit" || true; read -r WORD < "$TW/hit" || true; _tw_trim; [ -n "$WORD" ]; }
_tw_has() { _tw_g -E -q -f "$1" "$TW/norm"; }

# classify: KIND = latch | block (a strike) | none
KIND=none; WORD=""; STRIKE=0
GITWORD='(^|[^a-z0-9_-])(git|gh)([^a-z0-9_-]|$)'
if _tw_f "$TW/always" || _tw_e "$TW/e.always"; then KIND=latch
elif _tw_g -E -q -e "$GITWORD" "$TW/norm"; then
  if _tw_f "$TW/latch"; then KIND=latch
  elif _tw_f "$TW/block"; then
    KIND=block
    # only merge and ref-write hits are strikes (controller ruling); .git/config, gh auth token, credential fill,
    # repo sync, --git-dir, packed-refs, content / status writes ... block without counting
    case "$WORD" in git/refs|update-ref|updateref|createref|deleteref|mergepullrequest|mergebranch|enablepullrequestautomerge) STRIKE=1 ;; esac
  elif _tw_e "$TW/e.merge"; then KIND=block; STRIKE=1
  elif _tw_has "$TW/e.cspath" && _tw_has "$TW/e.csflag"; then
    KIND=block; _tw_e "$TW/e.cspath"
  fi
fi

# the state dir and this plugin's path in the form git-hooks-session.sh prints (cygpath -m), one process for both
{ read -r STATE; read -r P; } < <(cygpath -m -- "${DEVFW_STATE_DIR:-$HOME/.devfw}" "$PLUGIN" 2>/dev/null || printf '%s\n' "${DEVFW_STATE_DIR:-$HOME/.devfw}" "$PLUGIN")
STATE="${STATE%$'\r'}"; P="${P%$'\r'}"
SID="$HOOK_SESSION"; [[ "$SID" =~ ^[A-Za-z0-9_-]{1,64}$ ]] || SID=""
LATCHED=0
[ -z "$SID" ] || [ ! -e "$STATE/latch/$SID" ] || LATCHED=1
if [ "$LATCHED" -eq 1 ] && [ "$KIND" = none ] && _tw_g -F -q -e 'bin/merge' "$TW/norm"; then KIND=latched-merge; WORD=bin/merge; fi
[ "$KIND" != none ] || exit 0

read -r SHA _ < <(sha256sum "$TW/raw")
TZ=UTC printf -v NOW '%(%Y-%m-%dT%H:%M:%SZ)T' -1   # UTC, a builtin: no `date` process
# one mkdir for everything this block may write (the latch and strike dirs only for a valid session id)
mkdir -p "$STATE/shadow" ${SID:+"$STATE/latch" "$STATE/strikes"} 2>/dev/null || true
# _tw_latch <word>: <state>/latch/<session> = {"at","word","commandSha"}
_tw_latch() {
  [ -n "$SID" ] || return 1
  jq -cn --arg at "$NOW" --arg w "$1" --arg s "$SHA" '{at:$at, word:$w, commandSha:$s}' 2>/dev/null \
    | tr -d '\r' 2>/dev/null > "$STATE/latch/$SID"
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
  [[ "$WORD" != *merge* ]] || MORE+=("$MERGE_LINE")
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
jq -cn --arg at "$NOW" --arg session "$HOOK_SESSION" --arg tu "$HOOK_TOOL_USE_ID" \
     --arg reason "$REASON" --arg sha "$SHA" \
     '{at:$at, session:$session, toolUseId:$tu, hook:"tripwire", reason:$reason, commandSha:$sha}' 2>/dev/null \
   | tr -d '\r' 2>/dev/null >> "$STATE/shadow/new.jsonl" || true
hook_block "$REASON" "${MORE[@]}"
