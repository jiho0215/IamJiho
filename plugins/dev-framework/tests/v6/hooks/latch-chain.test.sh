#!/bin/bash
# latch-chain (final review M7): the session-id / state-dir chain end to end, each side through its real code:
#   SessionStart (git-hooks-session.sh) writes the env file  ->  the tripwire (a hook process, which does NOT see the
#   env file: Task 1 P6 = no) latches the session  ->  bin/merge, run with ONLY the env file's devfw variables, exits 7.
# Each side pins its own layout elsewhere; this row is the one that goes red when the two derivations drift apart
# (cygpath form, default dir, key name). No network: gh is a stand-in that fails loudly, so the real gh can never run.
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS DEVFW_SESSION_ID DEVFW_CONFIG DEVFW_CORE_DIR CDPATH
for v in $(compgen -e | grep -E '^GIT_CONFIG_(KEY|VALUE)_'); do unset "$v"; done
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/git-hooks-fx.sh"
cp -r "$REAL_PLUGIN/hooks/tripwire" "$PLUGIN/hooks/tripwire" && cp -r "$REAL_PLUGIN/lib" "$PLUGIN/lib" \
  || { echo "FAIL: copy tripwire/ and lib/"; exit 1; }
mkdir -p "$TMP/fakebin"
# The stand-in gh: bin/merge is node, and node on Windows cannot run an extensionless bash script as `gh` (with the
# stand-in as `gh` only, the REAL gh.exe later on PATH ran once while this row was written). On Windows it is gh.exe, a
# copy of node that a preload turns into the stand-in (as merge.test.mjs does); elsewhere a bash script. GH_HOST names
# a host that cannot resolve, so even a real gh reached by mistake has nowhere to go.
NODE_EXE=$(command -v node) || { echo "FAIL: node not found"; exit 1; }
printf '%s\n' "const fs = require('fs'), path = require('path');" \
  "if (!/^gh(\\.exe)?\$/i.test(path.basename(process.execPath))) return;" \
  "fs.appendFileSync(process.env.FAKE_GH_LOG, process.argv.slice(1).join(' ') + '\\n');" \
  "process.stderr.write('FAKE GH CALLED: ' + process.argv.slice(1).join(' ') + '\\n'); process.exit(99);" > "$TMP/fakebin/pre.cjs"
if [ "${OS:-}" = Windows_NT ]; then cp "$NODE_EXE" "$TMP/fakebin/gh.exe"   # (an extra extensionless gh would be found first and fail to spawn)
else printf '#!/bin/bash\necho "$*" >> "%s"\necho "FAKE GH CALLED: $*" >&2\nexit 99\n' "$(mp "$TMP/gh.log")" > "$TMP/fakebin/gh"; fi
chmod +x "$TMP/fakebin/"gh* 2>/dev/null
export PATH="$TMP/fakebin:$PATH" FAKE_GH_LOG="$(mp "$TMP/gh.log")" NODE_OPTIONS="--require $(mp "$TMP/fakebin/pre.cjs")"
export GH_HOST=devfw-test.invalid GH_TOKEN=devfw-test-not-a-token GH_ENTERPRISE_TOKEN=devfw-test-not-a-token
TW="$PLUGIN/hooks/scripts/tripwire.sh"; MERGE="$PLUGIN/bin/merge"

# chain <row> <sid> [state-dir]: the hook processes run with DEVFW_STATE_DIR=<state-dir>, or with it UNSET (the
# default ~/.devfw under this suite's HOME) when none is given; bin/merge sees only the env file's lines.
chain() {
  local row="$1" sid="$2" st="${3:-}"
  : > "$ENVF"; rm -f "$TMP/gh.log" "$TMP/chain.why"
  (
    # the hook processes (session hook, tripwire) share this env: Claude Code starts both from its own
    if [ -n "$st" ]; then export DEVFW_STATE_DIR="$st"; else unset DEVFW_STATE_DIR; fi
    ss "$sid"
    [ "$SRC" -eq 0 ] && grep -q "^export DEVFW_SESSION_ID=$sid$" "$ENVF" || { echo "session hook rc=$SRC ($SOUT)" > "$TMP/chain.why"; exit 1; }
    trc=0
    jq -cn --arg s "$sid" '{session_id:$s,tool_use_id:"t1",tool_name:"Bash",cwd:".",tool_input:{command:"git push --no-verify"}}' > "$TMP/tw.json"
    # bin/merge (an agent command) sees only the env file for the devfw variables
    unset DEVFW_STATE_DIR DEVFW_SESSION_ID
    set -a; . "$ENVF"; set +a
    m0=0; DEVFW_CORE_DIR="$CORE" "$MERGE" 5 --repo acme/api >/dev/null 2>"$TMP/m0.err" || m0=$?
    n0=$(cat "$TMP/gh.log" 2>/dev/null | wc -l)
    ( if [ -n "$st" ]; then export DEVFW_STATE_DIR="$st"; else unset DEVFW_STATE_DIR; fi; unset DEVFW_SESSION_ID
      DEVFW_CORE_DIR="$CORE" bash "$TW" < "$TMP/tw.json" >/dev/null 2>"$TMP/tw.err" ) || trc=$?
    m1=0; DEVFW_CORE_DIR="$CORE" "$MERGE" 5 --repo acme/api >/dev/null 2>"$TMP/m1.err" || m1=$?
    n1=$(cat "$TMP/gh.log" 2>/dev/null | wc -l)
    # before the latch bin/merge reached the stand-in gh (its pr view) and failed there (1); the tripwire latched (2);
    # after it bin/merge exits 7 before any gh call
    if [ "$m0" -eq 1 ] && [ "$n0" -ge 1 ] && [ "$trc" -eq 2 ] && [ "$m1" -eq 7 ] && [ "$n1" -eq "$n0" ]        && grep -q "^devfw merge: .*latched" "$TMP/m1.err"; then exit 0; fi
    echo "pre-latch bin/merge rc=$m0 gh calls=$n0 ($(head -1 "$TMP/m0.err")); tripwire rc=$trc ($(head -1 "$TMP/tw.err")); post-latch rc=$m1 gh calls=$n1 ($(head -1 "$TMP/m1.err"))" > "$TMP/chain.why"
    exit 1
  ) && ok "$row" || fail "$row: $(cat "$TMP/chain.why" 2>/dev/null)"
}
chain latch_chain_default_state_dir lc1
chain latch_chain_explicit_state_dir lc2 "$TMP/st-explicit"
fx_done
