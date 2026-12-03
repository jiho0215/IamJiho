#!/bin/bash
# hooks/git/_git-lib.sh as a library: the gk_* functions later tasks' rules call (gk_net, gk_managed,
# gk_default_of, gk_latched, gk_block, GK_SESSION, the git-hook scope_net).
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS DEVFW_SESSION_ID DEVFW_CONFIG DEVFW_CORE_DIR CDPATH
for v in $(compgen -e | grep -E '^GIT_CONFIG_(KEY|VALUE)_'); do unset "$v"; done
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_fixture.sh"

LIBS=". '$PLUGIN/bin/_lib.sh'; . '$PLUGIN/bin/_scope.sh'; . '$PLUGIN/hooks/git/_git-lib.sh'"
gl() {  # gl <snippet>: a fresh bash with the libs sourced and gk_init pre-push $HK; sets R (rc|stdout) and E (stderr)
  local out rc=0
  out=$(bash -c "$LIBS; gk_init pre-push '$HK'; $1" 2>"$TMP/.gle") || rc=$?
  R="$rc|${out//$'\r'/}"; E=$(tr -d '\r' < "$TMP/.gle")
}

# gl_net_assigns: stdout to the named var IN THIS SHELL, stderr to GK_NET_ERR, the command's exit code
gl 'gk_net o 5 sh -c "echo a; echo b >&2; exit 3"; rc=$?; echo "rc=$rc [$o] [$GK_NET_ERR]"'
[ "$R" = "0|rc=3 [a] [b]" ] && ok gl_net_assigns || fail "gl_net_assigns: $R"
gl 'gk_net o 1 sleep 3; echo "rc=$?"'
[ "$R" = "0|rc=124" ] && ok gl_net_timeout || fail "gl_net_timeout: $R"

# gl_net_no_timeout_blocks: no `timeout` binary -> block, never an unbounded call
mkdir -p "$TMP/notimeout"
for t in cat mktemp rm tr date mkdir jq cygpath awk basename dirname; do
  p=$(command -v "$t" 2>/dev/null) && ln -s "$p" "$TMP/notimeout/$t" 2>/dev/null || cp "$p" "$TMP/notimeout/$t" 2>/dev/null
done
rc=0; out=$(PATH="$TMP/notimeout" "$BASH" -c "$LIBS; GK_HOOK=pre-push; gk_net o 5 echo hi; echo after" 2>"$TMP/.gle") || rc=$?
[ "$rc" -eq 1 ] && [ -z "$out" ] && grep -q '^devfw pre-push: timeout not found' "$TMP/.gle" && ok gl_net_no_timeout_blocks \
  || fail "gl_net_no_timeout_blocks: rc=$rc out=$out err=$(cat "$TMP/.gle")"

# gl_scope_net_constant: the git hooks' scope_net bounds every call by 20 s, whatever the caller asks for
cat > "$TMP/fakebin/timeout" <<'STUB'
#!/bin/bash
echo "bound=$1"
STUB
chmod +x "$TMP/fakebin/timeout"
gl 'scope_net o 99 true; echo "$o"'
rm -f "$TMP/fakebin/timeout"
[ "$R" = "0|bound=20" ] && ok gl_scope_net_constant || fail "gl_scope_net_constant: $R"

# gl_managed: the three URL forms, any case, first matching argument; unmanaged and empty print nothing
gl 'gk_managed "" https://github.com/other/x.git git@github.com:Acme/API.git https://github.com/acme/core'
[ "$R" = "0|acme/api" ] && ok gl_managed_first_match || fail "gl_managed_first_match: $R"
gl 'gk_managed ssh://git@github.com/acme/core.git'
[ "$R" = "0|acme/core" ] || fail "gl_managed ssh form: $R"
gl 'gk_managed https://github.com/other/x.git "" https://github.com/acme/api-x.git; echo "rc=$?"'
[ "$R" = "0|rc=0" ] && ok gl_managed_none || fail "gl_managed_none: $R"
# gl_scope_slug_spellings (final review I3): every valid spelling of a GitHub URL names the repo (before the fix only
# lowercase https / git@ / ssh://git@ forms did, so these pushes were unscoped); look-alikes and an SSH host alias
# (a documented residual) name nothing.
SLUG_ROWS='https://GitHub.com/Acme/API.GIT@Acme/API
http://github.com/acme/api@acme/api
https://github.com:443/acme/api.git@acme/api
https://user@github.com/acme/api.git/@acme/api
ssh://git@ssh.github.com:443/acme/api.git@acme/api
SSH://git@GITHUB.COM/acme/api@acme/api
git+ssh://git@github.com/acme/api.git@acme/api
git@GITHUB.COM:acme/api.git@acme/api
git@ssh.github.com:acme/api@acme/api
github.com:acme/api@acme/api
https://github.com.evil.com/acme/api@
https://evil.com/github.com/acme/api@
git@github-work:acme/api@
https://github.com/acme/api/pull/5@'
r=0
while IFS= read -r line; do
  u="${line%@*}"; want="${line##*@}"
  got=$(bash -c "$LIBS; scope_slug \"\$1\"" _ "$u" 2>&1 | tr -d '\r')
  [ "$got" = "$want" ] || { fail "gl_scope_slug_spellings ($u): got '$got', want '$want'"; r=1; }
done <<<"$SLUG_ROWS"
[ "$r" -eq 1 ] || ok gl_scope_slug_spellings
gl 'gk_managed https://GITHUB.COM:443/ACME/API.git'
[ "$R" = "0|acme/api" ] && ok gl_managed_spelling || fail "gl_managed_spelling: $R"

# gl_default_of
gl 'gk_default_of Acme/API; gk_default_of other/x'
[ "$R" = "0|main
main" ] || fail "gl_default_of fixture: $R"
printf '%s\n' '{"plan":{"repo":"acme/core","default":"trunk"},"repos":{"api":{"github":"acme/api","default":"dev"}}}' > "$TMP/cfg-d.json"
HKD=$("$GITHOOKS" install --core-dir "$CORE" --config "$TMP/cfg-d.json" --state-dir "$TMP/sd" | jq -r .dir | tr -d '\r')
R=$(bash -c "$LIBS; gk_init pre-push '$HKD'; gk_default_of acme/api; gk_default_of ACME/core; gk_default_of other/x" 2>&1 | tr -d '\r')
[ "$R" = "dev
trunk
main" ] && ok gl_default_of || fail "gl_default_of: $R"

# gl_lease_env_pinned (final review C2, carried line 30): gk_lease_check runs bin/lease with DEVFW_CONFIG = the
# install's config (GK_CONFIG, from scope.env) and with no GIT_CONFIG_PARAMETERS, whatever the caller exported. A stub
# lease records the env it got. (plan-lease.test.sh pc_command_config_scrubbed cannot discriminate the
# GIT_CONFIG_PARAMETERS clause in that fixture: a command-scope insteadOf of equal length loses to the local one.)
mkdir -p "$TMP/stubbin"
printf '#!/bin/bash\nprintf "cfg=%%s|gcp=%%s\\n" "${DEVFW_CONFIG-unset}" "${GIT_CONFIG_PARAMETERS-unset}" > "%s"\nexit 0\n' "$(mp "$TMP/lease.env")" > "$TMP/stubbin/lease"
chmod +x "$TMP/stubbin/lease"
WANTCFG=$(sed -n 's/^DEVFW_HK_CONFIG=//p' "$HK/scope.env" | tr -d '\r')
rm -f "$TMP/lease.env"
gl "export DEVFW_CONFIG=/evil/c.json GIT_CONFIG_PARAMETERS=\"'url.x.insteadof'='y'\"; GK_BIN='$TMP/stubbin'; gk_lease_check '' acme/core ''; echo rc=\$?"
GOT=$(tr -d '\r' < "$TMP/lease.env" 2>/dev/null)
[ "$R" = "0|rc=0" ] && [ -n "$WANTCFG" ] && [ "$GOT" = "cfg=$WANTCFG|gcp=unset" ] && ok gl_lease_env_pinned \
  || fail "gl_lease_env_pinned: $R; lease saw '$GOT', want 'cfg=$WANTCFG|gcp=unset'"

# gl_session: a valid DEVFW_SESSION_ID is GK_SESSION; an invalid or missing one is empty
R=$(DEVFW_SESSION_ID=s-1_A bash -c "$LIBS; gk_init pre-push '$HK'; echo \"[\$GK_SESSION]\"" 2>&1 | tr -d '\r')
[ "$R" = "[s-1_A]" ] || fail "gl_session valid: $R"
R=$(DEVFW_SESSION_ID='../x' bash -c "$LIBS; gk_init pre-push '$HK'; echo \"[\$GK_SESSION]\"" 2>&1 | tr -d '\r')
[ "$R" = "[]" ] || fail "gl_session path-like: $R"
R=$(DEVFW_SESSION_ID="$(printf 'a%.0s' {1..65})" bash -c "$LIBS; gk_init pre-push '$HK'; echo \"[\$GK_SESSION]\"" 2>&1 | tr -d '\r')
[ "$R" = "[]" ] && ok gl_session || fail "gl_session too long: $R"

# gl_latched
mkdir -p "$TMP/state/latch"
R=$(DEVFW_SESSION_ID=s9 bash -c "$LIBS; gk_init pre-push '$HK'; gk_latched; echo \$?" 2>&1 | tr -d '\r')
[ "$R" = 1 ] || fail "gl_latched none: $R"
touch "$TMP/state/latch/s9"
R=$(DEVFW_SESSION_ID=s9 bash -c "$LIBS; gk_init pre-push '$HK'; gk_latched; echo \$?" 2>&1 | tr -d '\r')
[ "$R" = 0 ] || fail "gl_latched latched: $R"
R=$(bash -c "$LIBS; gk_init pre-push '$HK'; gk_latched; echo \$?" 2>&1 | tr -d '\r')
[ "$R" = 1 ] && ok gl_latched || fail "gl_latched no session: $R"

# gl_block_row: stderr line, exit 1, one JSON row with every field; empty repo/ref when not given
rm -f "$TMP/state/shadow/new.jsonl"
rc=0; DEVFW_SESSION_ID=s1 bash -c "$LIBS; gk_init pre-push '$HK'; gk_block 'why \"q\"' acme/api refs/heads/main; echo after" \
  >"$TMP/.glo" 2>"$TMP/.gle" || rc=$?
ROW=$(tail -1 "$TMP/state/shadow/new.jsonl" 2>/dev/null | tr -d '\r')
[ "$rc" -eq 1 ] && [ ! -s "$TMP/.glo" ] && [ "$(tr -d '\r' < "$TMP/.gle")" = 'devfw pre-push: why "q"' ] \
  && jq -e '.hook == "pre-push" and .reason == "why \"q\"" and .repo == "acme/api" and .ref == "refs/heads/main"
            and .session == "s1" and (.at | test("^[0-9-]{10}T[0-9:]{8}Z$"))' >/dev/null 2>&1 <<<"$ROW" \
  && ok gl_block_row || fail "gl_block_row: rc=$rc err=$(cat "$TMP/.gle") row=$ROW"
bash -c "$LIBS; gk_init reference-transaction '$HK'; gk_block plain" 2>/dev/null
ROW=$(tail -1 "$TMP/state/shadow/new.jsonl" 2>/dev/null | tr -d '\r')
jq -e '.hook == "reference-transaction" and .repo == "" and .ref == "" and .session == ""' >/dev/null 2>&1 <<<"$ROW" \
  && ok gl_block_row_minimal || fail "gl_block_row_minimal: $ROW"

# gl_init_normalises: a /c/-form hooks dir becomes the C:/ form
if command -v cygpath >/dev/null 2>&1; then
  R=$(bash -c "$LIBS; gk_init pre-push '$(cygpath -u "$HK")'; echo \"\$GK_HK|\$GK_PLAN_REPO|\$GK_STATE\"" 2>&1 | tr -d '\r')
  [ "$R" = "$HK|acme/core|$(mp "$TMP/state")" ] && ok gl_init_normalises || fail "gl_init_normalises: $R"
fi

# gl_init_hk_forms (Task 5b): GK_HK equals `cygpath -m` of the dir in every form, now that the normal C:/ form skips
# the cygpath fork: a path with spaces, MSYS /c/ and /tmp/ forms, lower-case drive, backslashes, //, /./, trailing /
if command -v cygpath >/dev/null 2>&1; then
  SPD="$TMP/hk with space"; mkdir -p "$SPD"; cp -r "$HK" "$SPD/"; SPH="$(mp "$SPD")/${HK##*/}"
  r=0
  for form in "$HK" "$SPH" "$(cygpath -u "$SPH")" "/$(tr 'A-Z' 'a-z' <<<"${SPH:0:1}")${SPH:2}" \
              "$(tr 'A-Z' 'a-z' <<<"${SPH:0:1}")${SPH:1}" "${SPH//\//\\}" "${SPH%/*}\\${SPH##*/}" "${SPH%/*}//${SPH##*/}" "${SPH%/*}/./${SPH##*/}" \
              "${SPH%/*}/../${SPD##*/}/${SPH##*/}" "$SPH/"; do
    want=$(cygpath -m -- "$form" | tr -d '\r')
    got=$(bash -c "$LIBS; gk_init pre-push \"\$1\"; printf '%s' \"\$GK_HK\"" _ "$form" 2>&1 | tr -d '\r')
    [ "$got" = "$want" ] || { fail "gl_init_hk_forms: '$form' -> '$got', want '$want'"; r=1; }
  done
  [ "$r" -eq 1 ] || ok gl_init_hk_forms
fi

# gl_init_managed_crlf (Task 5b): GK_MANAGED read with builtins equals $(tr -d '\r' < managed.tsv): every CR gone
# (also one inside a line), trailing newlines gone, inner lines kept
cp -r "$HK" "$TMP/hk-crlf"; printf 'acme/core\tmain\tsquash\r\nac\rme/api\tdev\tmerge\r\n\r\n\n' > "$TMP/hk-crlf/managed.tsv"
want=$(tr -d '\r' < "$TMP/hk-crlf/managed.tsv")
got=$(bash -c "$LIBS; gk_init pre-push '$(mp "$TMP/hk-crlf")'; printf '%s|' \"\$GK_MANAGED\"" 2>&1)
[ "$got" = "$want|" ] && ok gl_init_managed_crlf || fail "gl_init_managed_crlf: got '$got' want '$want|'"

# gl_lib_script_name (Task 5b): bin/_lib.sh's DEVFW_SCRIPT, now builtins, equals `basename "${0:-devfw}"`
r=0
for z in 'C:/Users/x y/bin/claim' '/c/Users/x/bin/lease' 'C:\Users\x\bin\claim' 'bin/claim' 'claim' 'a/b/' './x' 'a//b' '///'; do
  want=$(basename "$z" | tr -d '\r')
  got=$(bash -c ". '$PLUGIN/bin/_lib.sh'; printf '%s' \"\$DEVFW_SCRIPT\"" "$z" 2>&1)
  [ "$got" = "$want" ] || { fail "gl_lib_script_name: \$0='$z' -> '$got', want '$want'"; r=1; }
done
got=$(bash -c ". '$PLUGIN/bin/_lib.sh'; printf '%s' \"\$DEVFW_SCRIPT\"" '' 2>&1)
[ "$got" = devfw ] || { fail "gl_lib_script_name: empty \$0 -> '$got', want devfw"; r=1; }
[ "$r" -eq 1 ] || ok gl_lib_script_name

# gl_stdin_take (Task 5b): at most <n> lines into GK_STDIN_DATA, byte-exact, EOF flag; the rest stays on stdin
printf 'a 1\n  b\\x \nc' > "$TMP/take.in"
got=$(bash -c "$LIBS; gk_stdin_take 2; printf '[%s][%s]' \"\$GK_STDIN_DATA\" \"\$GK_STDIN_EOF\"; cat" < "$TMP/take.in" 2>&1)
[ "$got" = $'[a 1\n  b\\x \n][0]c' ] || fail "gl_stdin_take partial: '$got'"
got=$(bash -c "$LIBS; gk_stdin_take 5; printf '[%s][%s]' \"\$GK_STDIN_DATA\" \"\$GK_STDIN_EOF\"; cat" < "$TMP/take.in" 2>&1)
[ "$got" = $'[a 1\n  b\\x \nc][1]' ] && ok gl_stdin_take || fail "gl_stdin_take all: '$got'"

# gl_until_knob_partial (owner rule: a run that did not finish green is a failure): a *_UNTIL knob that stops a run
# makes it exit non-zero with PARTIAL, never 0 or `ok <file>`, whether the stopping row passed or failed; and every
# suite with a knob is wired to fx_until_knob / fx_partial (none may stop through fx_done).
r=0
for row in ok fail; do
  out=$( (fails=0; FX_K=r1; fx_until_knob FX_K; "$row" r1; echo "continued"; fx_done) 2>&1 ); rc=$?
  { [ "$rc" -ne 0 ] && [[ "$out" == *PARTIAL* ]] && [[ "$out" != *continued* ]] && [[ "$out" != *"ok git-lib"* ]]; } \
    || { fail "gl_until_knob_partial: $row row stopped with rc=$rc: $(tr '\n' '|' <<<"$out")"; r=1; }
done
out=$( (fails=0; FX_K=other; fx_until_knob FX_K; ok r1; echo continued) 2>&1 )
[[ "$out" == *continued* ]] || { fail "gl_until_knob_partial: a non-matching row stopped the run"; r=1; }
for f in plan-lease:PL_UNTIL pre-push:PP_UNTIL ref-tx:RT_UNTIL; do
  grep -qx "fx_until_knob ${f#*:}" "$FX_DIR/${f%%:*}.test.sh" \
    || { fail "gl_until_knob_partial: ${f%%:*}.test.sh is not wired to fx_until_knob ${f#*:}"; r=1; }
done
grep -q 'PF_UNTIL:-}" != "$1" ] || fx_partial' "$FX_DIR/perf.test.sh" \
  || { fail "gl_until_knob_partial: perf.test.sh until_row does not end in fx_partial"; r=1; }
grep -nE '_UNTIL[^|]*\|\|[[:space:]]*fx_done' "$FX_DIR"/*.test.sh && { fail "gl_until_knob_partial: a knob still stops through fx_done"; r=1; }
[ "$r" -eq 1 ] || ok gl_until_knob_partial

fx_done
