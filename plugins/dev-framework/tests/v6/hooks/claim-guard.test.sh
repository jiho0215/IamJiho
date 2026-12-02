#!/bin/bash
# claim-guard.sh (v6): creating a t/<n>-<slug> branch in a managed repo needs a claim on origin for issue <n>.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/_legacy-modes.sh"; lg_drive "$0"
HOOK="${CG_HOOK:-$DIR/../../../hooks/scripts/claim-guard.sh}"
CLAIM="$DIR/../../../bin/claim"
[ -x "$HOOK" ] || { echo "FAIL: hooks/scripts/claim-guard.sh missing or not executable"; exit 1; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT; lg_init claim-guard
g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@"; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
fail() { echo "FAIL: $*"; exit 1; }
unset DEVFW_CONFIG DEVFW_CORE_DIR CDPATH
P() { cygpath -m "$1" 2>/dev/null || echo "$1"; }

CORE="$TMP/core"; mkdir -p "$CORE"
echo '{"plan":{"repo":"acme/core"},"repos":{"api":{"github":"acme/api","default":"main"}}}' > "$CORE/orchestrator.json"; lg_cfg "$CORE/orchestrator.json"

g init -q --bare "$TMP/origin.git"
g clone -q "$TMP/origin.git" "$TMP/W" 2>/dev/null
echo x > "$TMP/W/f"; g -C "$TMP/W" add f; g -C "$TMP/W" commit -qm init; g -C "$TMP/W" push -q origin main
git -C "$TMP/W" remote set-url origin https://github.com/acme/api.git
git -C "$TMP/W" config url."$(P "$TMP/origin.git")".insteadOf https://github.com/acme/api.git
"$CLAIM" 41 x --repo-dir "$TMP/W" --base main >/dev/null || fail "setup: claim 41"
# t/44-w exists on origin and carries a claim for ISSUE 41 only: a claim for 41 must not satisfy t/44-...
g -C "$TMP/W" checkout -q -b t/44-w main; g -C "$TMP/W" commit -q --allow-empty -m $'claim\n\nClaim-Issue: 41'
g -C "$TMP/W" push -q origin t/44-w; g -C "$TMP/W" checkout -q main
# V: managed, origin unreachable.  U: unmanaged.
g init -q "$TMP/V"; git -C "$TMP/V" remote add origin https://github.com/acme/api.git
git -C "$TMP/V" config url."$(P "$TMP/nowhere.git")".insteadOf https://github.com/acme/api.git
g init -q "$TMP/U"; git -C "$TMP/U" remote add origin https://github.com/other/x.git
export DEVFW_CORE_DIR="$CORE"

run() {  # run <cwd> <command>
  lg_pre
  ERR=$(jq -cn --arg c "$2" --arg cwd "$1" '{tool_name:"Bash",cwd:$cwd,tool_input:{command:$c}}' | bash "$HOOK" 2>&1 >/dev/null); RC=$?
  lg_post
  ERR="${ERR//$'\r'/}"
}
expect() { [ "$RC" = "$1" ] || fail "$2: rc=$RC want $1 (stderr: $ERR)"; }
says() { grep -q -- "$1" <<<"$ERR" || fail "$2: stderr lacks '$1': $ERR"; }
W="$TMP/W"; U="$TMP/U"

# --- final-review fences first (fail fast). C1 / R20: unreadable dirs from an UNMANAGED cwd; one per trigger ---
HOME="$TMP" run "$U" 'cd ~/W && git checkout -b t/43-z'; expect 2 "C1: cd ~/<managed> resolves (home)"
says 't/43-… has no claim on origin' "C1: ~ read exactly"
HOME="$TMP" run "$U" 'cd ~/W && git checkout -b t/41-x origin/t/41-x'; expect 0 "C1: cd ~/<managed>, claimed"
run "$U" 'cd ~nosuchuser/W && git checkout -b t/43-z'; expect 2 "R20 trigger: unknown dir (~user)"
says 'cannot read this branch command exactly' "unknown-dir text"
run "$U" 'pushd $D && git switch -c t/43-z'; expect 2 "R20 trigger: pushd <dynamic>"
run "$U" "cd '$TMP'/W* && git switch -c t/43-z"; expect 2 "R20 trigger: glob"
# R28 reseed: xargs is a CODE_RUNNER (unknown dir), so the literal -C fences use flock (R25 only, dir as given)
run "$U" "flock '$TMP/l' git -C '$W' switch -c t/43-z"; expect 2 "R20 trigger: opaque segment's literal -C is managed"
run "$U" "flock '$TMP/l' git -C '$U' switch -c t/43-z"; expect 0 "opaque segment's literal -C is unmanaged"
run "$U" "xargs git -C '$U' switch -c t/43-z < /dev/null"; expect 2 "R28: xargs runs git, dir unknown"
run "$U" "stdbuf -oL git -C '$W' checkout -b t/43-z"; expect 2 "R25: unknown wrapper"
git -C "$W" config alias.nb 'checkout -b'; git -C "$W" config alias.co checkout
run "$W" 'git nb t/43-z'; expect 2 "R25: alias for checkout -b"
run "$W" 'git co t/41-x'; expect 0 "R25: alias for plain checkout is the documented DWIM gap, not a creation"
git -C "$W" config --unset alias.nb; git -C "$W" config --unset alias.co
# --- plan 3 hardening (rulings R27-R31) ---
run "$W" 'GIT checkout -b t/43-z'; expect 2 "R27/A: GIT checkout -b"
says 't/43-… has no claim on origin' "R27: GIT is read exactly"
run "$W" 'Git.EXE switch -c t/43-z'; expect 2 "R27/A: Git.EXE switch -c"
run "$W" "script -qc 'git checkout -b t/43-z'"; expect 2 "R28/B: script -qc"
says 'cannot read this branch command exactly' "R28 text"
run "$W" "python -c \"import os; os.system('git checkout -b t/43-z')\""; expect 2 "R28/B: python -c"
run "$W" "perl -e 'system(\"git switch -c t/43-z\")'"; expect 2 "R28/B: perl -e"
run "$U" "bash -c 'cd ~/api && git switch -c t/43-z'"; expect 2 "R28/B: bash -c from an unmanaged cwd"
git -C "$W" config alias.q nb; git -C "$W" config alias.nb 'checkout -b'
run "$W" 'git q t/43-z'; expect 2 "R29/C: q -> nb -> checkout -b"
git -C "$W" config --unset alias.q; git -C "$W" config --unset alias.nb
run "$W" "git -c alias.x='checkout -b' x t/43-z"; expect 2 "R30/D: -c alias.x"
run "$W" 'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.x GIT_CONFIG_VALUE_0=switch git x -c t/43-z'; expect 2 "R30/D: GIT_CONFIG_COUNT"
run "$W" 'git --config-env=alias.x=V x t/43-z'; expect 2 "R30/D: --config-env"
run "$U" 'cd W && git checkout -b t/43-z'; expect 0 "R31 baseline: no CDPATH"
run "$U" "export CDPATH='$TMP'; cd W && git checkout -b t/43-z"; expect 2 "R31/E: export CDPATH"
CDPATH="$TMP" run "$U" 'cd W && git checkout -b t/43-z'; expect 2 "R31/E: CDPATH in the hook's environment"
run "$W" 'Git status'; expect 0 "no-regression: Git status"
run "$W" 'python -c "print(1)"'; expect 0 "no-regression: python without git"
run "$W" 'git -c color.ui=never status'; expect 0 "no-regression: harmless -c"
run "$W" 'git commit -m x'; expect 0 "no-regression: commit"
run "$W" 'git push origin t/12-x'; expect 0 "no-regression: push"
run "$W" 'git checkout -b t/41-x origin/t/41-x'; expect 0 "no-regression: claimed checkout -b"
# --- fix round 1 (rulings R27a, R28a; M4) ---
mkdir -p "$TMP/elsewhere"
run "$W" "CD '$TMP/elsewhere'; git checkout -b t/43-z"; expect 2 "R27a/C1: CD does not move the shell"
says 't/43-… has no claim on origin' "R27a: the creation is read in the cwd"
run "$W" "stdbuf -oL bash -c 'git checkout -b t/43-z'"; expect 2 "R28a/C2: stdbuf -oL bash -c"
run "$W" "echo 'git switch -c t/43-z' | bash"; expect 2 "R28a/I1: echo | bash"
git -C "$W" config alias.nb 'checkout -b'
run "$W" "bash -c 'git nb t/43-z'"; expect 2 "R28a/I3: alias inside bash -c"
git -C "$W" config --unset alias.nb
printf '[alias]\n\tx = !git checkout -b t/43-z\n' > "$TMP/evil"
run "$W" "GIT_CONFIG_GLOBAL='$TMP/evil' git x"; expect 2 "M4: an any row is not dropped by the t/ filter"
run "$W" "GIT_CONFIG_GLOBAL='$TMP/evil' git status"; expect 0 "no-regression: injected config, harmless builtin"
# --- fix round 4 (ruling R28d, NC3) ---
run "$W" "echo 'git checkout -b t/43-z' > >(bash)"; expect 2 "R28d/NC3: > >(bash)"
says 'cannot read this branch command exactly' "R28d text"
run "$U" "echo 'cd ~/api && git switch -c t/43-z' > >(bash)"; expect 2 "R28d/NC3: > >(bash) from an unmanaged cwd"
run "$W" "coproc bash; echo 'git checkout -b t/43-z' >&\"\${COPROC[1]}\""; expect 2 "R28d/NC3: coproc bash"
run "$W" "x='git checkout -b t/43-z'; eval \"\$x\""; expect 2 "R28d: eval \"\$x\""
run "$W" "git commit -F - <<'EOF'
fix: checkout -b and push
EOF"; expect 0 "no-regression: heredoc commit"
run "$W" "git commit -m \"\$(cat <<'EOF'
fix: run python, eval, then push
EOF
)\""; expect 0 "no-regression: \$(cat <<'EOF') commit"
run "$W" 'cat file > out.txt'; expect 0 "no-regression: cat file > out.txt"
run "$W" 'gh pr view 5 --json mergeStateStatus'; expect 0 "no-regression: gh pr view --json mergeStateStatus"
# --- fix round 5 (ruling R28e, NC4; NI1 no-regression) ---
run "$W" "export X='git checkout -b t/43-z'; bash -c 'eval \"\$X\"'"; expect 2 "NC4: export carries a branch create into a runner"
run "$U" "X='cd ~/api && git switch -c t/43-z' bash -c 'eval \"\$X\"'"; expect 2 "NC4: prefix assignment, unmanaged cwd"
run "$W" "x='git checkout -b t/43-z'; eval \"\$x\""; expect 2 "R28e(a): eval \"\$x\" still blocks"
run "$W" 'node --test tests/*.mjs && git checkout -b t/41-x origin/t/41-x'; expect 0 "NI1: node --test glob then a claimed branch"
run "$W" 'python3 summarize.py *.json && git switch -c feature/x'; expect 0 "NI1: python script + glob then a non-ticket branch"
# --- ruling R35: an unaccounted mention + a non-data program = one whole-command row, unknown dir ---
for c in "printf -v x 'git checkout -b t/43-z'; bash -lc \"\$x\"" "printf -v x 'git switch -c t/43-z'; sudo bash -c \"\$x\"" \
  "cmd=(git checkout -b t/43-z); \"\${cmd[@]}\"" "printf -v x 'git branch t/43-z'; \${x:-}" \
  "declare -x X='git checkout -b t/43-z'; python -c 'import os; os.system(os.environ[\"X\"])'" \
  "printf -v x 'git worktree add ../wt -b t/43-z'; python -c 'import os,sys; os.system(sys.argv[1])' \"\$x\""; do
  run "$U" "$c"; expect 2 "R35 (NC6-NC9), unmanaged cwd: $c"
done
says 'cannot read this branch command exactly' "R35 text"
run "$W" 'BR=$(git branch --show-current); npm test && node scripts/lint.js && git push origin t/12-x'; expect 0 "R35/NI2: was a false block"
# per-guard verb: an unaccounted `git push` mention is not a branch creation, though the text names t/ and $( )
run "$W" 'BR=$(git branch --show-current); npm test && git commit -m "t/12: explain git push"'; expect 0 "R35: a push mention is not claim-guard's"
run "$W" "echo 'git checkout -b t/43-z' > notes.md"; expect 0 "R35: echo is data"
# --- R35 fix round 1: C1, R35a, R35b ---
for c in "printf -v x 'git 2>&1 checkout -b t/43-z'; sudo bash -c \"\$x\"" "printf -v 'a[\$(git checkout -b t/43-z)]' x" \
  "git rebase -x 'git checkout -b t/43-z' main"; do
  run "$W" "$c"; expect 2 "R35 round 1: $c"
done
# --- R35 fix round 2 (ruling R35c) ---
for c in "printf -v x \$'git -C \\'.\\' checkout -b t/43-z'; sudo bash -c \"\$x\"" \
  "a=(1 2)#; printf -v y 'git checkout -b t/43-z'; sudo bash -c \"\$y\""; do
  run "$W" "$c"; expect 2 "R35c: $c"
done
# --- R35 fix round 3 (ruling R35d) ---
for c in "false && echo \$[ #]; printf -v y 'git checkout -b t/43-z'; sudo bash -c \"\$y\"" \
  "printf -v x \"git -C \$(case a in a) echo \".\" ;; esac) checkout -b t/43-z\"; sudo bash -c \"\$x\""; do
  run "$W" "$c"; expect 2 "R35d: $c"
done
# --- R35 fix round 4 (ruling R35e) ---
NL=$'\n'
PADX="echo \"$(printf '%17000s' '' | tr ' ' x)\"; "
PYS="python3 -c 'import sys; exec(sys.argv[1])' \"\$x\""
run "$W" "${PADX}printf -v x 'import os; os.system(\"git checkout \"${NL}\"-b t/43-z\")'; $PYS"
expect 2 "R35e N1: above the size cap the verb on the next line still counts (branch)"
run "$W" "printf -v x \"git -C \$(case a in b) echo esac ;; a) echo . ;; esac) checkout -b t/43-z\"; sudo bash -c \"\$x\""
expect 2 "R35e Crit2: an argument esac does not end the case (branch)"
run "$W" "printf -v x \"git -C \$(: # )${NL}) checkout -b t/43-z\"; sudo bash -c \"\$x\""
expect 2 "R35e: a ) in a comment does not close \$( (branch)"
t0=$(date +%s%N)
run "$W" "echo $(printf 'gh pr %.0s' $(seq 4500))${NL}printf -v x 'import os; os.system(\"git checkout -b t/43-z\")'; $PYS"
ms=$(( ($(date +%s%N) - t0) / 1000000 ))
expect 2 "R35e Imp3: 27 KB of gh pr words, checkout -b on the next line"
[ "$ms" -lt 10000 ] || fail "R35e Imp3: 27 KB took ${ms} ms (bound 10000; the hook timeout is 30 s)"
# --- R35 fix round 5 (ruling R35f) ---
AWK="awk 'BEGIN{system(ARGV[1])}' \"\$x\""
run "$W" "printf -v x \"git -C \$(case a in b|esac) echo X ;; a) echo . ;; esac) checkout -b t/43-z\"; $AWK"
expect 2 "R35f B1: esac after a pattern-list | (branch)"
run "$W" "printf -v x \"git -C \$(: # '${NL}: '${NL}) \" '; echo .) checkout -b t/43-z\"; sudo bash -c \"\$x\""
expect 2 "R35f B2: a quote inside a # comment (branch)"
t0=$(date +%s%N)
run "$W" "$(printf 'git -C ../U checkout -b t/9-x; %.0s' $(seq 120))git checkout -b t/43-z"
ms=$(( ($(date +%s%N) - t0) / 1000000 ))
expect 2 "R35f O1: 120 branch calls"
says 'too complex to check in time' "R35f O1 text"
[ "$ms" -lt 20000 ] || fail "R35f O1: 120 calls took ${ms} ms end to end (bound 20000; the hook timeout is 30 s)"

run "$W" 'git worktree add ../wt -b t/41-x origin/t/41-x'; expect 0 "claimed worktree add"
run "$W" 'git checkout -b t/41-x origin/t/41-x'; expect 0 "claimed checkout -b"
run "$W" 'git worktree add ../wt -b t/43-z origin/main'; expect 2 "unclaimed worktree add"
says 'devfw claim-guard: t/43-… has no claim on origin; the orchestrator claims before a worker starts (bin/claim)' "unclaimed text"
run "$W" 'git switch -c t/43-z'; expect 2 "unclaimed switch -c"
run "$W" 'git checkout -b t/43-z'; expect 2 "unclaimed checkout -b"
run "$W" 'git branch t/43-z'; expect 2 "unclaimed git branch"
run "$W" 'git worktree add ../wt -b t/44-w origin/t/44-w'; expect 2 "claim for 41 must not satisfy t/44-"
says 't/44-… has no claim on origin' "t/44 text"
run "$W" 'git switch -c feature/x'; expect 0 "non-ticket branch"
run "$W" 'git checkout -b tx/43-z'; expect 0 "not a t/ branch"
run "$W" 'git status'; expect 0 "no branch word"
run "$U" 'git worktree add ../wt -b t/43-z'; expect 0 "unmanaged repo"
run "$TMP/V" 'git worktree add ../wt -b t/41-x'; expect 2 "unreachable origin"
says 'cannot verify the claim' "unreachable text"
run "$TMP" "cd $W && git switch -c t/43-z"; expect 2 "cd into a managed repo"
run "$TMP" "cd $W && git switch -c t/41-x"; expect 0 "cd into a managed repo, claimed"
run "$U" "git -C $W switch -c t/43-z"; expect 2 "-C into a managed repo"

# opaque
run "$W" 'eval "git switch -c t/43-z"'; expect 2 "opaque in a managed cwd naming t/"
says 'cannot read this branch command exactly' "opaque text"
run "$W" 'git switch -c "t/4$N-z"'; expect 2 "non-literal ticket name"
run "$W" 'eval "git switch -c feature/x"'; expect 0 "opaque, literal non-ticket name"
# R28 adjudication: was "expect 0" (the accepted residual); eval mentioning git has an unknown dir now
run "$U" 'eval "git switch -c t/43-z"'; expect 2 "R28: eval from an unmanaged cwd"
run "$U" "flock '$TMP/l' git switch -c t/43-z"; expect 0 "opaque (R25, dir known) in an unmanaged cwd"
run "$U" 'cd $X && eval "git switch -c t/43-z"'; expect 2 "non-literal cd, opaque"
run "$U" 'eval "git switch -c t/43-z" # acme/api'; expect 2 "opaque naming a managed slug"
run "$W" 'git worktree add -b t/4'"'"'1-x ../w'; expect 2 "unparseable, mentions t/"
run "$W" 'git "unterminated switch -c t/43-z'; expect 2 "parse failure mentioning t/"
run "$W" 'git "unterminated branch'; expect 0 "parse failure, no t/"

# R19: one deadline per hook run. A slow network must end the run by budget exhaustion before the hooks.json timeout,
# never let two in-budget calls add up past it. The stub git sleeps on ls-remote/fetch until 600 ms before the run
# deadline (HOOK_DEADLINE_MS, exported by _v6-hook.sh), else 3 s each: the ls-remote finishes, the fetch must find no
# time left and block. Without the deadline the two sleeps add up and the claimed branch is allowed.
REALGIT=$(command -v git)
mkdir -p "$TMP/slowgit"
cat > "$TMP/slowgit/git" <<STUB
#!/bin/bash
case " \$* " in
  *" ls-remote "*|*" fetch "*)
    if [ -n "\${HOOK_DEADLINE_MS:-}" ]; then
      now=\${EPOCHREALTIME//[.,]/}; now=\$(( 10#\${now:0:\${#now}-3} ))
      ms=\$(( HOOK_DEADLINE_MS - 600 - now ))
      [ "\$ms" -le 0 ] || sleep "\$(printf '%d.%03d' \$((ms / 1000)) \$((ms % 1000)))"
    else sleep 3; fi ;;
esac
exec "$REALGIT" "\$@"
STUB
chmod +x "$TMP/slowgit/git"
T0=$SECONDS
DEVFW_HOOK_BUDGET=4 PATH="$TMP/slowgit:$PATH" run "$W" 'git checkout -b t/41-x origin/t/41-x'
expect 2 "run budget exhausted before the second network call"
says 'devfw claim-guard: time budget ran out' "budget text"
[ $((SECONDS - T0)) -le 6 ] || fail "budget run took $((SECONDS - T0))s (budget 4s)"

# no core dir
lg_pre
ERR=$(jq -cn --arg cwd "$W" '{tool_name:"Bash",cwd:$cwd,tool_input:{command:"git switch -c t/43-z"}}' | env -u DEVFW_CORE_DIR bash "$HOOK" 2>&1 >/dev/null); RC=$?
lg_post
expect 0 "DEVFW_CORE_DIR unset"
echo "claim-guard: all passed"
