#!/bin/bash
# git-path-guard.test.sh (v6 Plan 3b Task 9): hooks/scripts/git-path-guard.sh, the Edit family may not write the
# places that carry the git hooks' protection. No network. Scratch dirs only.
# Mutation runs: GP_PLUGIN=<scratch copy of the plugin> runs the copy; GP_ONLY=<substring of a row name> runs only the
# matching rows and ends PARTIAL (exit 3), never green.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN="${GP_PLUGIN:-$(cd "$DIR/../../.." && pwd)}"
HOOK="$PLUGIN/hooks/scripts/git-path-guard.sh"
[ -f "$HOOK" ] || { echo "FAIL: $HOOK missing"; exit 1; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
mp() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
export HOME="$TMP/home"; mkdir -p "$HOME"
unset XDG_CONFIG_HOME GIT_DIR GIT_WORK_TREE DEVFW_HOOK_BUDGET CLAUDE_ENV_FILE DEVFW_TEST_OSTYPE
CORE="$TMP/core"; mkdir -p "$CORE"
export DEVFW_STATE_DIR="$TMP/state"
W="$TMP/W"; mkdir -p "$W/src" "$W/.git/hooks"
WM=$(mp "$W"); TM=$(mp "$TMP")
ENVF="$TMP/envfile"; : > "$ENVF"
mkdir -p "$DEVFW_STATE_DIR/sessions"
jq -n --arg e "$(mp "$ENVF")" '{dir:"d",hash:"h",envFile:$e,envLines:[],configHash:"c",delivery:"env-file",reason:""}' > "$DEVFW_STATE_DIR/sessions/s1.json"
fails=0
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }
ok() { echo "ok $1"; }
sel() { [ -z "${GP_ONLY:-}" ] || [[ "$1" == *"$GP_ONLY"* ]]; }

# run <tool> <key> <path> [session] [cwd]: sets RC, ERR
run() {
  local tool="$1" key="$2" path="$3" sid="${4-s1}" cwd="${5-$WM}"
  RC=0
  jq -cn --arg t "$tool" --arg k "$key" --arg p "$path" --arg s "$sid" --arg c "$cwd" \
    '{hook_event_name:"PreToolUse",session_id:$s,cwd:$c,tool_name:$t,tool_input:({($k):$p, content:"x"})}' \
    | env ${GP_UNADOPTED:-DEVFW_CORE_DIR="$CORE"} ${GP_OS:+DEVFW_TEST_OSTYPE=$GP_OS} bash "$HOOK" >/dev/null 2>"$TMP/.err" || RC=$?
  ERR=$(tr -d '\r' < "$TMP/.err")
}
blk() {  # blk <name> <path> [tool] [key] [session] [cwd]
  sel "$1" || return 0
  run "${3:-Write}" "${4:-file_path}" "$2" "${5-s1}" "${6-$WM}"
  if [ "$RC" -eq 2 ] && [ "$(sed -n 1p <<<"$ERR")" = "devfw git-path-guard: $2 is protected" ]; then ok "$1"
  else fail "$1: rc=$RC want 2 'devfw git-path-guard: $2 is protected' (stderr: $ERR)"; fi
}
alw() {  # alw <name> <path> [tool] [key] [session] [cwd]
  sel "$1" || return 0
  run "${3:-Write}" "${4:-file_path}" "$2" "${5-s1}" "${6-$WM}"
  if [ "$RC" -eq 0 ] && [ -z "$ERR" ]; then ok "$1"; else fail "$1: rc=$RC want 0 silent (stderr: $ERR)"; fi
}

# ---- block ----
blk gp_git_config "$WM/.git/config"
blk gp_hooks_dir "$WM/.git/hooks/pre-push"
blk gp_refs_dir "$WM/.git/refs/heads/main"
blk gp_packed_refs "$WM/.git/packed-refs"
# the backslash form on EVERY platform: the lexer turns \ into / everywhere (on Linux it is just another spelling)
if command -v cygpath >/dev/null 2>&1; then WBS="$(cygpath -w "$W")"; else WBS="$W"; fi
blk gp_backslash "${WBS}\\.git\\hooks\\pre-push"
blk gp_backslash2 "${WM//\//\\}\\.git\\config"
# case: each platform's real rule. Windows and macOS have case-insensitive default filesystems (fold, so .GIT is the
# same directory); on Linux .GIT really is a different directory (no fold, allowed).
case "${OSTYPE:-}" in msys*|cygwin*|darwin*) CASEFOLD=1 ;; *) CASEFOLD=0 ;; esac
if [ "$CASEFOLD" -eq 1 ]; then blk gp_case "C:/X/.GIT/HOOKS/a"; blk gp_case2 "$WM/.Git/Config"
else alw gp_case "C:/X/.GIT/HOOKS/a"; alw gp_case2 "$WM/.Git/Config"; fi
# the fold rule itself, run on EVERY machine: the hook's own _gp_folds (cut from the hook file, so this is the shipped
# text) gets each OSTYPE value. Deleting any clause turns its value red here, whatever this machine's own OSTYPE is.
# (Not proved: that a real macOS filesystem is case-insensitive.)
if sel gp_folds_fn; then
  FN=$(sed -n '/^_gp_folds() {$/,/^}$/p' "$HOOK")
  got=""
  for v in darwin22 darwin msys cygwin linux-gnu linux "" freebsd13; do
    rc=0; bash -c "$FN"$'\n''_gp_folds "$1"' _ "$v" || rc=$?; got+="$v=$rc "
  done
  want="darwin22=0 darwin=0 msys=0 cygwin=0 linux-gnu=1 linux=1 =1 freebsd13=1 "
  # ...and it is the ONLY fold rule: both sites call it, and no second clause list exists to drift from it
  sites=$(grep -c -F -e '_gp_folds "${OSTYPE:-}"' -e '_gp_folds "${DEVFW_TEST_OSTYPE:-}"' "$HOOK"); lists=$(grep -c -F 'darwin*' "$HOOK")
  if [ -n "$FN" ] && [ "$got" = "$want" ] && [ "$sites" -eq 1 ] && grep -q -F '_gp_folds "${OSTYPE:-}" || _gp_folds "${DEVFW_TEST_OSTYPE:-}"' "$HOOK" && [ "$lists" -eq 1 ]
  then ok gp_folds_fn; else fail "gp_folds_fn: got '$got' want '$want'; call line found $sites (want 1), darwin* lists $lists (want 1)"; fi
fi
# the knob through the hook: it can only ADD the fold. On a folding machine these rows cannot fail (the real OSTYPE
# folds first); on Linux they show the knob reaches the fold. gp_folds_fn above is what fences each clause here.
GP_OS=darwin22 blk gp_case_darwin "$WM/.GIT/HOOKS/a"
GP_OS=msys blk gp_case_msys "$WM/.GIT/HOOKS/a"
# native rows, no knob: each asserts THIS platform's real rule (Linux: .GIT is another directory, allowed; Windows and
# macOS: the same directory, blocked), so neither reports green for a rule it did not check
if [ "$CASEFOLD" -eq 1 ]; then blk "gp_case_linux (native here: fold, the $OSTYPE rule)" "$WM/.GIT/HOOKS/a"
else alw "gp_case_linux (native: linux, no fold)" "$WM/.GIT/HOOKS/a"; fi
blk "gp_linux_exact_case (native: $OSTYPE)" "$WM/.git/hooks/a"
# review N2: the knob can never UN-fold. On a folding platform, DEVFW_TEST_OSTYPE=linux-gnu still blocks .GIT/HOOKS
# (it is the real hooks directory there); on Linux the knob names Linux's own rule, so it allows
if [ "$CASEFOLD" -eq 1 ]; then GP_OS=linux-gnu blk "gp_knob_cannot_unfold ($OSTYPE)" "$WM/.GIT/HOOKS/pre-push"
else GP_OS=linux-gnu alw "gp_knob_cannot_unfold (linux: no fold either way)" "$WM/.GIT/HOOKS/pre-push"; fi
blk gp_home_gitconfig "$(mp "$HOME")/.gitconfig"
blk gp_tilde_gitconfig "~/.gitconfig"
blk gp_config_git_dir "$(mp "$HOME")/.config/git/ignore"
blk gp_state_dir "$TM/state/git-hooks/x"
blk gp_state_dir_itself "$TM/state"
blk gp_envfile "$(mp "$ENVF")"
blk gp_dotdot "$WM/src/../.git/config"
blk gp_relative ".git/hooks/pre-commit"
blk gp_relative_cwd "config" Write file_path s1 "$WM/.git"       # a bare name, made absolute against the hook's cwd
blk gp_relative_cwd2 "hooks/pre-push" Write file_path s1 "$WM/.git"
blk gp_notebook "$WM/.git/hooks/n.ipynb" NotebookEdit notebook_path
blk gp_multiedit "$WM/.git/config" MultiEdit
blk gp_edit "$WM/.git/config" Edit
# ---- allow ----
alw gp_src "$WM/src/x.js"
alw gp_github_dir "$WM/.github/workflows/x.yml"
alw gp_dot_git_notes "$WM/docs/.git-notes.md"
alw gp_gitignore "$WM/.gitignore"
alw gp_config_lookalike "$WM/.git/config.bak"
alw gp_hooks_lookalike "$WM/.git/hooksx/a"
alw gp_home_other "$(mp "$HOME")/notes.txt"
alw gp_config_git_lookalike "$(mp "$HOME")/.config/gitx/a"
alw gp_state_lookalike "$TM/state-other/a"
alw gp_envfile_other_session "$(mp "$ENVF")" Write file_path s2   # the envFile is the SESSION's: no record, no protection
alw gp_envfile_no_session "$(mp "$ENVF")" Write file_path ""
alw gp_relative_src "src/x.js"
# ---- other ----
if sel gp_unadopted; then
  GP_UNADOPTED="-u DEVFW_CORE_DIR" run Write file_path "$WM/.git/config"
  [ "$RC" -eq 0 ] && [ -z "$ERR" ] && ok gp_unadopted || fail "gp_unadopted: rc=$RC ($ERR)"
fi
if sel gp_not_edit_tool; then
  run Bash file_path "$WM/.git/config"; [ "$RC" -eq 0 ] && ok gp_not_edit_tool || fail "gp_not_edit_tool: rc=$RC"
fi
if sel gp_no_path; then
  RC=0; echo '{"session_id":"s1","tool_name":"Write","tool_input":{"content":"x"}}' | env DEVFW_CORE_DIR="$CORE" bash "$HOOK" >/dev/null 2>&1 || RC=$?
  r1=$RC
  # no path at all, run from a protected directory: a missing path is nothing to guard, not the cwd
  RC=0; jq -cn --arg c "$TM/state" '{session_id:"s1",cwd:$c,tool_name:"Write",tool_input:{content:"x"}}' | env DEVFW_CORE_DIR="$CORE" bash "$HOOK" >/dev/null 2>&1 || RC=$?
  [ "$r1" -eq 0 ] && [ "$RC" -eq 0 ] && ok gp_no_path || fail "gp_no_path: rc $r1 / $RC (want 0 / 0)"
fi
if sel gp_no_jq; then   # without jq the path cannot be read: a call that mentions .git / gitconfig / devfw blocks, any other passes
  . "$DIR/nojq-path.sh"
  NJ=$(nojq_path "$TMP/nojq") || NJ=""
  if [ -z "$NJ" ]; then fail "gp_no_jq: setup (a PATH without jq)"; else
    RC=0; printf '%s' '{"session_id":"s1","tool_name":"Write","tool_input":{"file_path":"/w/.git/config"}}' | env PATH="$NJ" DEVFW_CORE_DIR="$CORE" bash "$HOOK" >/dev/null 2>"$TMP/.err" || RC=$?
    r1=$RC; e1=$(tr -d '\r' < "$TMP/.err")
    RC=0; printf '%s' '{"session_id":"s1","tool_name":"Write","tool_input":{"file_path":"/w/src/x.js"}}' | env PATH="$NJ" DEVFW_CORE_DIR="$CORE" bash "$HOOK" >/dev/null 2>"$TMP/.err" || RC=$?
    if [ "$r1" -eq 2 ] && [[ "$e1" == *"jq not found"* ]] && [ "$RC" -eq 0 ]; then ok gp_no_jq; else fail "gp_no_jq: rc $r1 / $RC ($e1)"; fi
  fi
fi
if sel gp_bad_session_record; then   # an unreadable session record never makes an unrelated path protected, and never crashes
  printf 'not json' > "$DEVFW_STATE_DIR/sessions/s9.json"
  run Write file_path "$WM/src/x.js" s9; r1=$RC
  run Write file_path "$WM/.git/config" s9; r2=$RC
  [ "$r1" -eq 0 ] && [ "$r2" -eq 2 ] && ok gp_bad_session_record || fail "gp_bad_session_record: rc $r1 (want 0) / $r2 (want 2)"
fi

if [ -n "${GP_ONLY:-}" ]; then echo "PARTIAL: only rows matching '$GP_ONLY' ran ($fails failure(s)); not a full run"; exit 3; fi
[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "ok $(basename "$0")"
