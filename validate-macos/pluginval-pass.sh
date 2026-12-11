#!/usr/bin/env bash
#
# One pluginval pass at strictness 10, gated by assert-pluginval-passed.sh.
#
# Usage: pluginval-pass.sh <label> <plugin> [launcher...]
# Environment:
#   PLUGINVAL           pluginval executable (required)
#   LOG_DIR             where <label>.log is written (default: pluginval-logs)
#   RETRY_ON_SIGNATURE  if set, and a failed run's log contains this fixed string,
#                       run the same command exactly once more
#
# The retry is for a crash of the test machine, not of the plugin, and is
# therefore tied to that crash's own message: a failed assertion, or any other
# crash, fails on the first run.

set -euo pipefail

LABEL=${1:?usage: pluginval-pass.sh <label> <plugin> [launcher...]}
TARGET=${2:?usage: pluginval-pass.sh <label> <plugin> [launcher...]}
shift 2

PLUGINVAL=${PLUGINVAL:?PLUGINVAL must point at the pluginval executable}
LOG_DIR=${LOG_DIR:-pluginval-logs}
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
LOG="${LOG_DIR}/${LABEL}.log"

mkdir -p "$LOG_DIR"

run_once() {
    echo "::group::pluginval [${LABEL}]: ${TARGET}"
    set +e
    "$@" "$PLUGINVAL" --strictness-level 10 --validate "$TARGET" 2>&1 | tee "$LOG"
    RC=${PIPESTATUS[0]}
    set -e
    echo "::endgroup::"
}

verdict() { bash "${SCRIPT_DIR}/assert-pluginval-passed.sh" "$LOG" "$RC" "$LABEL"; }

run_once "$@"

if [ -n "${RETRY_ON_SIGNATURE:-}" ] && ! verdict >/dev/null 2>&1 && grep -qF -- "$RETRY_ON_SIGNATURE" "$LOG"; then
    echo "::warning::pluginval [${LABEL}] hit the known '${RETRY_ON_SIGNATURE}' abort on this runner; retrying once."
    mv "$LOG" "${LOG_DIR}/${LABEL}.first-attempt.log"
    run_once "$@"
fi

verdict
