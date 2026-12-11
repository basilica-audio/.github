#!/usr/bin/env bash
#
# Execute the x86_64 slice of a Universal Binary test executable under Rosetta.
#
# Usage: run-x86_64-slice.sh <tests-binary> [extra Catch2 arguments...]
#
# GitHub-hosted macOS runners are Apple Silicon, so ctest only ever runs the
# arm64 slice. Architecture-dependent defects (JUCE_INTEL code paths, denormal
# handling, sample-exact golden renders) are invisible without this run; see
# basilica-audio/Crypta#99, #100 and #104. Rosetta executes the instructions
# Apple clang emitted for x86_64; it is not a measurement of Intel silicon.
#
# Asserted before running: the x86_64 slice exists, the child really is x86_64,
# and both slices register the same test cases (a TEST_CASE behind an
# architecture #if would otherwise be silently absent).
#
# The suite runs once, in one process: one Rosetta start per case would cost more
# than the tests do.
#
set -euo pipefail

BINARY=${1:?usage: run-macos-x86_64-slice.sh <tests-binary> [extra Catch2 arguments...]}
shift

fail() {
  echo "::error::macOS x86_64 slice: ${1}"
  exit 1
}

note() { echo "==> $*"; }

# --- 1. The binary must contain the slice this script claims to run. ----------
# If CMAKE_OSX_ARCHITECTURES ever loses x86_64, `arch -x86_64` fails with a bare
# "Bad CPU type in executable"; naming the cause here is cheaper to read.
[ -x "$BINARY" ] || fail "no executable at '${BINARY}'."

ARCHS=$(lipo -archs "$BINARY" 2>/dev/null || true)
note "lipo -archs ${BINARY}: ${ARCHS:-<none>}"
case " $ARCHS " in
  *" x86_64 "*) ;;
  *) fail "'${BINARY}' has no x86_64 slice (found: ${ARCHS:-none}). The macOS configure step must keep -DCMAKE_OSX_ARCHITECTURES=\"arm64;x86_64\"." ;;
esac

# --- 2. Rosetta must be available. --------------------------------------------
# GitHub's macOS arm64 image does not document Rosetta as installed, so this
# probes for it and installs it only if it is missing, rather than assuming
# either way. The installer is a no-op when it is already present, and it adds
# no billed resource - it is an Apple download onto a runner already running.
if ! arch -x86_64 /usr/bin/true 2>/dev/null; then
  note "Rosetta 2 is not available on this image - installing it."
  sudo softwareupdate --install-rosetta --agree-to-license
fi

arch -x86_64 /usr/bin/true 2>/dev/null \
  || fail "cannot execute x86_64 code even after attempting to install Rosetta 2."

# --- 3. The child must really be translated. ----------------------------------
# Without this, a future macOS or `arch` change that silently ran the native
# slice would turn this step into a second arm64 run reported as x86_64
# coverage - a coverage claim rather than coverage.
CHILD_ARCH=$(arch -x86_64 /usr/bin/uname -m)
CHILD_TRANSLATED=$(arch -x86_64 /usr/sbin/sysctl -n sysctl.proc_translated 2>/dev/null || echo "?")
note "translated child reports: uname -m=${CHILD_ARCH}, sysctl.proc_translated=${CHILD_TRANSLATED}"

[ "$CHILD_ARCH" = "x86_64" ] \
  || fail "a child started with 'arch -x86_64' reports uname -m=${CHILD_ARCH}; it is not running the x86_64 slice."

# sysctl.proc_translated is 1 only under Rosetta. On a genuine Intel host it
# reads 0, which is equally correct - the slice would then be running natively -
# so it is reported rather than asserted on.

# --- 4. Both slices must register the same test cases. ------------------------
# Catch2 registers a TEST_CASE at static-initialisation time, so a case behind
# an `#if` on the architecture does not exist at all in the other slice, and a
# run that never contained it still prints "All tests passed". Listing costs
# milliseconds in both slices, so the set is compared rather than trusted.
LIST_ARM=$(mktemp)
LIST_X86=$(mktemp)
LIST_DIFF=$(mktemp)
trap 'rm -f "$LIST_ARM" "$LIST_X86" "$LIST_DIFF"' EXIT

arch -arm64  "$BINARY" --list-tests --verbosity quiet | LC_ALL=C sort > "$LIST_ARM"
arch -x86_64 "$BINARY" --list-tests --verbosity quiet | LC_ALL=C sort > "$LIST_X86"

if ! diff -u "$LIST_ARM" "$LIST_X86" > "$LIST_DIFF" 2>&1; then
  echo "::group::test cases registered by each slice (- arm64, + x86_64)"
  cat "$LIST_DIFF"
  echo "::endgroup::"
  fail "the two slices do not register the same test cases, so one architecture is not running what the other is."
fi

CASE_COUNT=$(grep -c . "$LIST_X86" || true)
note "both slices register the same ${CASE_COUNT} test cases"

# --- 5. Run it. ---------------------------------------------------------------
LOG_DIR=${SLICE_LOG_DIR:-x86_64-slice-logs}
mkdir -p "$LOG_DIR"
LOG="${LOG_DIR}/macos-x86_64-tests.log"

note "running the x86_64 slice: arch -x86_64 ${BINARY} $*"
START=$(date +%s)
set +e
arch -x86_64 "$BINARY" "$@" 2>&1 | tee "$LOG"
RC=${PIPESTATUS[0]}
set -e
ELAPSED=$(( $(date +%s) - START ))

RESULT_LINE=$(grep -E '^(All tests passed|test cases:|assertions:|Failed )' "$LOG" | tr '\n' ' ' || true)

note "x86_64 slice finished in ${ELAPSED}s with exit code ${RC}"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### macOS x86_64 slice (Rosetta)"
    echo
    echo "| | |"
    echo "|---|---|"
    echo "| binary | \`${BINARY}\` (\`${ARCHS}\`) |"
    echo "| translated | \`uname -m=${CHILD_ARCH}\`, \`sysctl.proc_translated=${CHILD_TRANSLATED}\` |"
    echo "| test cases | ${CASE_COUNT}, identical set on both slices |"
    echo "| runtime | ${ELAPSED}s |"
    echo "| result | ${RESULT_LINE:-see the job log} |"
  } >> "$GITHUB_STEP_SUMMARY"
fi

if [ "$RC" -ne 0 ]; then
  fail "the suite failed on x86_64 (exit code ${RC}) where the arm64 slice was green. See the log above."
fi

echo "macOS x86_64 slice OK: ${CASE_COUNT} test cases, ${ELAPSED}s, exit code 0."
