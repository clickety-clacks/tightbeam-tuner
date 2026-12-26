#!/bin/bash
set -euo pipefail

case "${1-}" in
    ios|visionos) platform=$1 ;;
    *) echo "Usage: $0 <ios|visionos> [TestClass/testMethod ...]" >&2; exit 2 ;;
esac
shift
: "${MAC_TEST_SIMULATOR_REGISTRY:?Run inside the Mac test allocation}"
runner=$(cd "$(dirname "$0")" && pwd)
output_root=${TUNER_E2E_OUTPUT_DIR:-${ORG_E2E_WORK:-${TMPDIR:-/tmp}}}
mkdir -p "$output_root"
job=$(mktemp -d "$output_root/tuner-$platform.XXXXXXXX")
echo "Tuner $platform results directory: $job"
xcrun simctl list runtimes --json > "$job/runtimes.json"

pair=$(python3 - "$job/runtimes.json" "$platform" <<'PY'
import json
import sys

prefix, device = {
    "ios": (".iOS-", "iPhone"),
    "visionos": (".xrOS-", "Apple Vision Pro"),
}[sys.argv[2]]
with open(sys.argv[1], encoding="utf-8") as inventory:
    candidates = []
    for runtime in json.load(inventory)["runtimes"]:
        if not runtime["isAvailable"] or prefix not in runtime["identifier"]:
            continue
        version = tuple(int(n) for n in runtime["version"].split("."))
        if version < (26,):
            continue
        for model in runtime["supportedDeviceTypes"]:
            if model["name"].startswith(device):
                candidates.append((version, runtime["identifier"], model["identifier"]))
                break
if not candidates:
    sys.exit(f"No available {sys.argv[2]} 26+ simulator runtime supporting {device}")
_, runtime, model = max(candidates)
print(runtime, model)
PY
)
read -r runtime model <<< "$pair"
simulator=$(xcrun simctl create "Tuner $platform ${job##*.}" "$model" "$runtime")
if ! printf '%s\n' "$simulator" >> "$MAC_TEST_SIMULATOR_REGISTRY"; then
    xcrun simctl delete "$simulator"
    exit 1
fi
xcrun simctl boot "$simulator"
xcrun simctl bootstatus "$simulator" -b
exec "$runner/run.sh" "$platform" "$simulator" "$job/results" "$@"
