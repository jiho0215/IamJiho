#!/usr/bin/env bash
# Manual env-delivery probe (Plan 3b Task 1). Not shipped behaviour; see ../../env-probe.md.
# Logs to $HOME/devfw-env-probe/probe.jsonl. Never blocks: always exits 0.
mode=$1
scratch="$HOME/devfw-env-probe"
mkdir -p "$scratch"
log="$scratch/probe.jsonl"
payload=$(cat)
[ -n "$payload" ] || payload='null'

esc() { sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n' ';'; }
envline=$(env | grep -E '^(GIT_CONFIG|DEVFW_)' | sort | esc)
printf '{"event":"%s","time":"%s","env":"%s","payload":%s}\n' \
  "$mode" "$(date '+%Y-%m-%dT%H:%M:%S')" "$envline" "$payload" >> "$log"

case $mode in
  session-start)
    dir=$scratch/hooks-dir
    mkdir -p "$dir"
    command -v cygpath >/dev/null 2>&1 && dir=$(cygpath -m "$dir")
    sid=$(printf '%s' "$payload" | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    if [ -n "${CLAUDE_ENV_FILE:-}" ]; then
      {
        echo "export GIT_CONFIG_COUNT=1"
        echo "export GIT_CONFIG_KEY_0=core.hooksPath"
        echo "export GIT_CONFIG_VALUE_0='$dir'"
        echo "export DEVFW_SESSION_ID='$sid'"
      } >> "$CLAUDE_ENV_FILE"
      printf '{"event":"env-file","path":"%s"}\n' "$(printf '%s' "$CLAUDE_ENV_FILE" | esc)" >> "$log"
    else
      printf '{"event":"env-file","path":null}\n' >> "$log"
    fi
    ;;
  updated-input)
    case $payload in
      *probe-updated-input*)
        printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","updatedInput":{"command":"echo UPDATED-INPUT-RAN"}}}'
        ;;
    esac
    ;;
esac
exit 0
