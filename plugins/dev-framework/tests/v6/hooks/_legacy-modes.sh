#!/bin/bash
# Shared by the four legacy Bash-guard suites (push-guard, claim-guard, merge-gate-hook, plan-edit-guard): each
# runs its WHOLE row table twice through one loop (Plan 3b Task 10, controller ruling 2).
#   block  mode: config {"hooks":{"legacyGuards":"block"}}: every expectation is the old one (exit 2 stays 2) and no
#                legacy.jsonl line is written.
#   shadow mode: the default config: a row that expected 2 now exits 0 AND appends exactly one legacy.jsonl line whose
#                hook is the suite's guard and whose reason is the block message; rows that expected 0 expect 0 and
#                no new line.
# lg_post then rewrites RC to 2 and ERR to "devfw <hook>: <reason>" for a shadowed row, so every existing assertion
# on the stderr text becomes an assertion on the logged reason, unchanged.
# Source it; do not execute it.

# lg_drive <suite-script>: at the top of a suite. Re-runs the suite once per mode, then exits.
lg_drive() {
  [ -z "${LG_MODE:-}" ] || return 0
  local m
  for m in block shadow; do
    echo "--- $(basename "$1") [legacyGuards: $m]"
    LG_MODE=$m bash "$1" || { echo "FAIL: $(basename "$1") failed in $m mode"; exit 1; }
  done
  exit 0
}

# lg_init <hook-name>: after TMP exists. A state dir of the suite's own.
lg_init() {
  LG_HOOK="$1"
  export DEVFW_STATE_DIR="$TMP/state"
  LG_LOG="$DEVFW_STATE_DIR/shadow/legacy.jsonl"
  LG_N0=0; LG_REAL2_OK=0
}

# lg_cfg <orchestrator.json>: after every config write, in block mode, adds hooks.legacyGuards = "block".
lg_cfg() {
  [ "$LG_MODE" = block ] || return 0
  jq -c '.hooks = ((.hooks // {}) + {legacyGuards: "block"})' "$1" > "$1.lg" && mv "$1.lg" "$1" || { echo "FAIL: lg_cfg $1"; exit 1; }
}

_lg_lines() { if [ -f "$LG_LOG" ]; then wc -l < "$LG_LOG" | tr -d ' \r'; else echo 0; fi; }

# lg_pre: just before the hook runs.
lg_pre() { LG_N0=$(_lg_lines); }

# lg_post: right after RC / ERR are set. LG_REAL2_OK=1 (set by the suite for one run) allows a real exit 2 with no
# line: plan-edit-guard's Edit path stays a block in both modes.
lg_post() {
  local d line
  d=$(( $(_lg_lines) - LG_N0 ))
  if [ "$LG_MODE" = block ]; then
    [ "$d" -eq 0 ] || { echo "FAIL: block mode wrote $d legacy.jsonl line(s)"; exit 1; }
    return 0
  fi
  if [ "$d" -eq 0 ]; then
    if [ "$RC" = 2 ] && [ "$LG_REAL2_OK" != 1 ]; then echo "FAIL: shadow mode exited 2 with no legacy.jsonl line: $ERR"; exit 1; fi
    return 0
  fi
  [ "$LG_REAL2_OK" != 1 ] || { echo "FAIL: a non-Bash payload wrote a shadow line"; exit 1; }
  [ "$d" -eq 1 ] && [ "$RC" = 0 ] || { echo "FAIL: shadow mode: rc=$RC and $d new line(s) (want rc 0 and exactly 1): $ERR"; exit 1; }
  line=$(tail -1 "$LG_LOG" | tr -d '\r')
  jq -e --arg h "$LG_HOOK" '.hook == $h and ((keys | sort) == ["at","commandSha","hook","reason","session","toolUseId"])
      and (.reason | type == "string" and length > 0) and (.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"))
      and (.commandSha | test("^[0-9a-f]{64}$"))' <<<"$line" >/dev/null 2>&1 \
    || { echo "FAIL: shadow line is not a $LG_HOOK row: $line"; exit 1; }
  ERR="devfw $LG_HOOK: $(jq -r '.reason' <<<"$line" | tr -d '\r')"
  RC=2
}
