#!/usr/bin/env bash
#
# pluginval and auval against both slices of a macOS Universal Binary.
# Called only through ./action.yml, which supplies every INPUT_*.
#
# Why x86_64 is validated on a thinned copy (measurements: basilica-audio/Crypta
# #108 and #123):
#   - `arch -x86_64` does not choose which slice of an Audio Unit runs; against
#     an x86_64-only component, native and translated validators both succeed.
#     Only a bundle thinned with `lipo -thin x86_64` pins the slice. lipo
#     extracts, so the code under test is the code that ships.
#   - `arch -x86_64` does choose the hosting mode. An arch-matched validator
#     loads the component in-process, as every real Mac does. A mismatched one
#     goes through AUHostingServiceXPC, which no shipped build uses and which
#     fails intermittently on its own. Both AU checks therefore run translated,
#     and the pass fails if that hosting service shows up.
#
# The one tolerated flake: on GitHub-hosted macOS runners the virtual GPU driver
# can abort an AU pass (native or translated) during "Editor Automation":
#   Assertion failed: (...), function -[AppleParavirtCommandBuffer endCurrentChunk],
#   file AppleParavirtCommandBuffer.mm, line 369.
# That is the runner's driver, not the plugin. pluginval's --skip-gui-tests
# (v1.0.4, Source/CommandLine.cpp) would avoid it but also drops all six tests
# marked requiresGUI, so the pass instead keeps them and is retried exactly once,
# only when the log names that driver file. The native VST3 pass is never retried.

set -euo pipefail

VST3=${INPUT_VST3_PATH:?vst3-path is required}
AU=${INPUT_COMPONENT_PATH:?component-path is required}
AU_TYPE=${INPUT_AU_TYPE:?au-type is required}
AU_SUBTYPE=${INPUT_AU_SUBTYPE:?au-subtype is required}
AU_MANUFACTURER=${INPUT_AU_MANUFACTURER:?au-manufacturer is required}
export LOG_DIR=${INPUT_LOG_DIR:-pluginval-logs}

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
WORK_DIR="${RUNNER_TEMP:?}/validate-macos"
COMPONENTS_DIR="$HOME/Library/Audio/Plug-Ins/Components"
PARAVIRT_ABORT="AppleParavirtCommandBuffer.mm"

# pluginval release and the SHA-256 of its macOS archive. Bump both together.
PLUGINVAL_VERSION=v1.0.4
PLUGINVAL_SHA256=3c4c533bda0c5059eea3ddaea752d757ee2025041f0f47e6bcb0e87f6082b29f

fail() {
    echo "::error::validate-macos: $1" >&2
    exit 1
}

executable_of() {
    local bin
    bin="$1/Contents/MacOS/$(basename "${1%.*}")"
    [ -f "$bin" ] || bin=$(find "$1/Contents/MacOS" -maxdepth 1 -type f | head -n 1)
    [ -f "$bin" ] || fail "no executable in '$1/Contents/MacOS'."
    printf '%s' "$bin"
}

assert_universal() {
    local bin archs wanted
    [ -d "$1" ] || fail "no bundle at '$1'."
    bin=$(executable_of "$1")
    archs=$(lipo -archs "$bin")
    echo "$bin: $archs"
    for wanted in arm64 x86_64; do
        case " $archs " in
            *" $wanted "*) ;;
            *) fail "$bin is missing the $wanted slice (found: $archs)." ;;
        esac
    done
}

# Copies, thins and ad-hoc re-signs; the artefact under build/ stays Universal.
thin_bundle() {
    local src="$1" dest="$2" src_bin dest_bin
    src_bin=$(executable_of "$src")
    rm -rf "$dest"
    cp -R "$src" "$dest"
    dest_bin="${dest}/Contents/MacOS/$(basename "$src_bin")"
    lipo -thin x86_64 "$src_bin" -output "${dest_bin}.x86_64"
    mv "${dest_bin}.x86_64" "$dest_bin"
    codesign --force --sign - "$dest" || fail "could not re-sign '$dest'."
    [ "$(lipo -archs "$dest_bin")" = "x86_64" ] || fail "'$dest' is not x86_64-only."
}

# macOS resolves an AU through the component registry, not from a path on disk.
install_component() {
    local installed
    installed="${COMPONENTS_DIR}/$(basename "$1")"
    mkdir -p "$COMPONENTS_DIR"
    rm -rf "$installed"
    cp -R "$1" "$installed"
    killall -9 AudioComponentRegistrar 2>/dev/null || true
    printf '%s' "$installed"
}

# usage: run_auval <label> [launcher...]
run_auval() {
    local log="${LOG_DIR}/$1.log" rc
    echo "::group::auval [$1]: ${AU_TYPE} ${AU_SUBTYPE} ${AU_MANUFACTURER}"
    shift
    set +e
    "$@" auval -strict -v "$AU_TYPE" "$AU_SUBTYPE" "$AU_MANUFACTURER" 2>&1 | tee "$log"
    rc=${PIPESTATUS[0]}
    set -e
    echo "::endgroup::"
    [ "$rc" -eq 0 ] || fail "auval exited with code $rc (see $log)."
    grep -q "AU VALIDATION SUCCEEDED" "$log" || fail "auval did not report success (see $log)."
}

pass() { bash "${SCRIPT_DIR}/pluginval-pass.sh" "$@"; }

mkdir -p "$WORK_DIR" "$LOG_DIR"
assert_universal "$VST3"
assert_universal "$AU"

curl -fsSL -o "${WORK_DIR}/pluginval.zip" \
    "https://github.com/Tracktion/pluginval/releases/download/${PLUGINVAL_VERSION}/pluginval_macOS.zip"
echo "${PLUGINVAL_SHA256}  ${WORK_DIR}/pluginval.zip" | shasum -a 256 -c -
unzip -qo "${WORK_DIR}/pluginval.zip" -d "${WORK_DIR}/pluginval"
export PLUGINVAL="${WORK_DIR}/pluginval/pluginval.app/Contents/MacOS/pluginval"
chmod +x "$PLUGINVAL"

# --- Native arm64: full strictness; only the AU pass may retry once. ---
installed=$(install_component "$AU")
pass macos-vst3-arm64 "$VST3"
RETRY_ON_SIGNATURE="$PARAVIRT_ABORT" pass macos-au-arm64 "$installed"
run_auval macos-auval-arm64

# --- x86_64 under Rosetta, on x86_64-only copies. -----------------------------
if ! arch -x86_64 /usr/bin/true 2>/dev/null; then
    sudo softwareupdate --install-rosetta --agree-to-license
fi
[ "$(arch -x86_64 /usr/bin/uname -m)" = "x86_64" ] || fail "cannot run x86_64 code on this runner."

vst3_x86="${WORK_DIR}/$(basename "$VST3")"
au_x86="${WORK_DIR}/$(basename "$AU")"
thin_bundle "$VST3" "$vst3_x86"
thin_bundle "$AU" "$au_x86"

pass macos-vst3-x86_64 "$vst3_x86" arch -x86_64

installed=$(install_component "$au_x86")
[ "$(lipo -archs "$(executable_of "$installed")")" = "x86_64" ] || fail "the installed component is not x86_64-only."

# Watch for out-of-process hosting for as long as the AU pass runs.
marker="${WORK_DIR}/out-of-process-hosting-seen"
stop="${WORK_DIR}/stop-watching"
rm -f "$marker" "$stop"
(
    while [ ! -f "$stop" ]; do
        if pgrep -x AUHostingServiceXPC >/dev/null 2>&1 ||
            pgrep -f 'AUHostingServiceXPC.xpc/Contents/MacOS' >/dev/null 2>&1; then
            touch "$marker"
            break
        fi
        sleep 1
    done
) &
watcher=$!
trap 'touch "$stop"' EXIT

RETRY_ON_SIGNATURE="$PARAVIRT_ABORT" pass macos-au-x86_64 "$installed" arch -x86_64

touch "$stop"
wait "$watcher" 2>/dev/null || true
[ ! -f "$marker" ] || fail "AUHostingServiceXPC ran during the x86_64 AU pass: the component was hosted out-of-process, so the result is not about the shipping configuration."

run_auval macos-auval-x86_64 arch -x86_64
echo "validate-macos: VST3, AU and auval passed on arm64 and x86_64."
