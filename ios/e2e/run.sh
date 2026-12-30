#!/bin/bash
set -euo pipefail

usage() {
    echo "Usage: $0 <ios|visionos> <simulator-UDID> <new-output-directory> [TestClass/testMethod ...]" >&2
    exit 2
}

[[ $# -ge 3 ]] || usage
case "$1" in
    ios) scheme=TightbeamTuner; platform='iOS Simulator' ;;
    visionos) scheme=TightbeamTunerVision; platform='visionOS Simulator' ;;
    *) usage ;;
esac
simulator=$2
output=$3
shift 3
[[ -n "$simulator" && -n "$output" ]] || usage
if [[ $# -eq 0 ]]; then
    set -- ConnectingUITests/testTheChatServersAddressConnects
    if [[ "$scheme" == TightbeamTunerVision ]]; then
        set -- "$@" \
            VisionSceneUITests/testIndexedBufferGeometryPreservesNativeMeshAndMovesWithItsHandle \
            VisionSceneUITests/testLinkedSceneDragsReportsAndReloads
    fi
fi

filters=()
for journey in "$@"; do
    filters+=("-only-testing:${scheme}UITests/$journey")
done

project="$(cd "$(dirname "$0")/.." && pwd)/TightbeamTuner.xcodeproj"
mkdir -p "$(dirname "$output")"
mkdir "$output"
output=$(cd "$output" && pwd)

xcrun xcodebuild test -project "$project" -scheme "$scheme" \
    -destination "platform=$platform,id=$simulator" -parallel-testing-enabled NO \
    -derivedDataPath "$output/DerivedData" -resultBundlePath "$output/result.xcresult" \
    "${filters[@]}" 2>&1 | tee "$output/xcodebuild.log"

# A filter that matched nothing must not produce passing journey evidence.
xcrun xcresulttool get test-results tests --path "$output/result.xcresult" > "$output/tests.json"
python3 - "$output/tests.json" "$@" <<'PY'
import json
import sys

def test_cases(nodes):
    for node in nodes:
        if node["nodeType"] == "Test Case":
            yield node
        yield from test_cases(node.get("children", []))

with open(sys.argv[1], encoding="utf-8") as report:
    cases = list(test_cases(json.load(report)["testNodes"]))
for journey in sys.argv[2:]:
    matches = [case for case in cases if case.get("nodeIdentifier") == journey + "()"]
    if not matches or any(case.get("result") != "Passed" for case in matches):
        sys.exit(f"Missing or unsuccessful XCUITest journey: {journey}")
    print(f"XCUITest passed: {journey}")
PY

# App Store Connect refuses a visionOS upload without a camera purpose string (ITMS-90683),
# because the window-sharing video library links camera capture code. Check the app just tested.
if [[ "$scheme" == TightbeamTunerVision ]]; then
    plist=$(find "$output/DerivedData/Build/Products" -path '*-xrsimulator/TightbeamTunerVision.app/Info.plist' | head -n 1)
    [[ -n "$plist" ]] || { echo "Built TightbeamTunerVision.app not found" >&2; exit 1; }
    purpose=$(/usr/libexec/PlistBuddy -c 'Print :NSCameraUsageDescription' "$plist" 2>/dev/null) || purpose=
    [[ -n "$purpose" ]] || { echo "Built visionOS app has no NSCameraUsageDescription: $plist" >&2; exit 1; }
    echo "Packaged visionOS app declares NSCameraUsageDescription: $purpose"
fi
