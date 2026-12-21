#!/usr/bin/env bash
# Run from an isolated checkout of the candidate, even when this script is elsewhere.
set -euo pipefail

if [[ $# -lt 2 || ( $1 != build && $1 != test ) || $2 != /* ]]; then
    echo 'usage: visionos_checks.sh build|test <absolute-output-dir> [XCTest identifiers...]' >&2
    exit 64
fi
mode=$1
output=$2
shift 2
if [[ $mode == build && $# -ne 0 ]]; then
    echo 'XCTest identifiers apply to test mode only' >&2
    exit 64
fi
root=$(git rev-parse --show-toplevel)
mkdir -p "$output"
git rev-parse HEAD > "$output/revision.txt"
printf '%s\n' "$@" > "$output/selectors.txt"
allocator=${MAC_TEST_ALLOCATOR:-/Users/Shared/mac-test-resources/mac-test-resources.py}
lease=(run)
if [[ $mode == test ]]; then
    lease+=(--simulator "${VISIONOS_SIMULATOR_TYPE:-com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro-4K}"
        "${VISIONOS_SIMULATOR_RUNTIME:-com.apple.CoreSimulator.SimRuntime.xrOS-26-5}")
fi
# The allocator owns creation and teardown. Exit 75 means capacity is busy;
# callers keep the check pending and invoke this command again later.
exec "$allocator" "${lease[@]}" -- /bin/bash -c '
    set -euo pipefail
    root=$1; mode=$2; output=$3; shift 3
    cd "$root/ios"
    xcodegen generate > "$output/xcodegen.log" 2>&1
    args=(-project TightbeamTuner.xcodeproj -scheme TightbeamTunerVision
        -derivedDataPath "$output/DerivedData")
    if [[ $mode == build ]]; then
        xcodebuild build "${args[@]}" -configuration Release \
            -destination "generic/platform=visionOS" CODE_SIGNING_ALLOWED=NO 2>&1 | tee "$output/xcodebuild.log"
    else
        selectors=()
        for identifier in "$@"; do selectors+=("-only-testing:$identifier"); done
        xcodebuild test "${args[@]}" -destination "id=$MAC_TEST_SIMULATOR_UDID" \
            -parallel-testing-enabled NO -resultBundlePath "$output/vision.xcresult" \
            "${selectors[@]}" 2>&1 | tee "$output/xcodebuild.log"
    fi
' _ "$root" "$mode" "$output" "$@"
