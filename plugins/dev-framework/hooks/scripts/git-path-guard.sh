#!/bin/bash
# git-path-guard.sh (PreToolUse Edit|Write|MultiEdit|NotebookEdit, v6 Plan 3b Task 9): the Edit tools may not write
# the places that carry the git hooks' protection. Blocks (`devfw git-path-guard: <path> is protected`) a
# tool_input.file_path / notebook_path that, normalised like hook_under (lexical resolve, cygpath -m, \ -> /,
# case-insensitive on Windows, relative paths against the hook's cwd), contains /.git/hooks/ or /.git/refs/, ends in
# /.git/config or /.git/packed-refs, is ~/.gitconfig, is under ~/.config/git/, under the state dir
# ($DEVFW_STATE_DIR or ~/.devfw), or is this session's envFile (from <state>/sessions/<session_id>.json). No network.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/_v6-hook.sh"
hook_init git-path-guard 5
[ -n "$HOOK_CORE" ] || exit 0
hook_need_jq '.git|gitconfig|devfw'
case "$HOOK_TOOL" in Edit|Write|MultiEdit|NotebookEdit) ;; *) exit 0 ;; esac
RAW=$(hook_field '.tool_input.file_path // .tool_input.notebook_path')
[ -n "$RAW" ] || exit 0

hook_fail_closed
# _gp_norm <path>: ~ expanded, made absolute, resolved, / separators, lowercase on Windows
_gp_norm() {
  local p="$1"
  case "$p" in "~") p="$HOME" ;; "~/"*|"~\\"*) p="$HOME/${p:2}" ;; esac
  p=$(_hook_norm "$(hook_abs "$p")")
  # a case-insensitive default filesystem (Windows, macOS): fold. DEVFW_TEST_OSTYPE (tests) can only ADD the fold (a
  # test seam can only make a hook stricter): the real $OSTYPE folds whatever the knob says, so it never un-folds
  local f=0
  case "${OSTYPE:-}" in msys*|cygwin*|darwin*) f=1 ;; esac
  case "${DEVFW_TEST_OSTYPE:-}" in msys*|cygwin*|darwin*) f=1 ;; esac
  [ "$f" -eq 0 ] || p="${p,,}"
  case "$p" in /*|[A-Za-z]:/*) ;; *) p="/$p" ;; esac
  printf '%s\n' "$p"
}
P=$(_gp_norm "$RAW")
STATE=$(devfw_path "${DEVFW_STATE_DIR:-$HOME/.devfw}")
S=$(_gp_norm "$STATE")
H=$(_gp_norm "$HOME")
protected=0
case "$P" in
  */.git/hooks/*|*/.git/refs/*) protected=1 ;;
  */.git/config|*/.git/packed-refs) protected=1 ;;
esac
[ "$P" != "$H/.gitconfig" ] || protected=1
[[ "$P" != "$H/.config/git" && "$P" != "$H/.config/git/"* ]] || protected=1
[[ "$P" != "$S" && "$P" != "$S/"* ]] || protected=1
SID="$HOOK_SESSION"
if [ "$protected" -eq 0 ] && [[ "$SID" =~ ^[A-Za-z0-9_-]{1,64}$ ]] && [ -f "$STATE/sessions/$SID.json" ]; then
  EF=$(jq -r '.envFile // empty' "$STATE/sessions/$SID.json" 2>/dev/null | tr -d '\r') || EF=""
  if [ -n "$EF" ] && [ "$P" = "$(_gp_norm "$EF")" ]; then protected=1; fi
fi
[ "$protected" -eq 0 ] || hook_block "$RAW is protected"
exit 0
