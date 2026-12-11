#!/usr/bin/env bash
# Behaviour of validate-macos/pluginval-pass.sh against a stub pluginval.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# The stub replays one outcome per call, read from the words in $PLAN.
cat > "$TMP/pluginval" <<'STUB'
#!/usr/bin/env bash
calls=$(($(cat "$CALLS" 2>/dev/null || echo 0) + 1))
echo "$calls" > "$CALLS"
read -r -a plan <<< "$PLAN"
echo "Num plugins found: 1"
case "${plan[$((calls - 1))]}" in
    pass) echo "SUCCESS" ;;
    fail) echo "!!! Test 1 failed: boom"; echo "FAILURE"; exit 1 ;;
    gpu) echo "Assertion failed: (x), file AppleParavirtCommandBuffer.mm, line 369."; exit 134 ;;
    crash) echo "pluginval received Segmentation fault: 11"; exit 139 ;;
esac
STUB
chmod +x "$TMP/pluginval"

failures=0
# usage: check <name> <expected exit: ok|error> <expected calls> <signature> <plan>
check() {
    local name="$1" want="$2" want_calls="$3" signature="$4" got=ok calls
    rm -f "$TMP/calls"
    PLAN="$5" CALLS="$TMP/calls" PLUGINVAL="$TMP/pluginval" LOG_DIR="$TMP/logs" \
        RETRY_ON_SIGNATURE="$signature" \
        bash "$ROOT/validate-macos/pluginval-pass.sh" test plugin >"$TMP/out" 2>&1 || got=error
    calls=$(cat "$TMP/calls")
    if [ "$got" = "$want" ] && [ "$calls" = "$want_calls" ]; then
        echo "ok   $name"
    else
        echo "FAIL $name: got $got after $calls call(s), want $want after $want_calls"
        cat "$TMP/out"
        failures=$((failures + 1))
    fi
}

SIG=AppleParavirtCommandBuffer.mm
check "pass runs once" ok 1 "$SIG" "pass"
check "known driver abort is retried" ok 2 "$SIG" "gpu pass"
check "driver abort is retried only once" error 2 "$SIG" "gpu gpu"
check "test failure is not retried" error 1 "$SIG" "fail pass"
check "other crash is not retried" error 1 "$SIG" "crash pass"
check "no retry without a signature" error 1 "" "gpu pass"

[ "$failures" -eq 0 ]
