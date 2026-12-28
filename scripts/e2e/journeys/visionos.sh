#!/bin/bash
set -euo pipefail
tar -xzf "$ORG_E2E_INPUTS/source.tar.gz" -C "$ORG_E2E_WORK"
exec bash "$ORG_E2E_WORK/tuner/scripts/e2e/start-journey" ios/e2e/run-allocated.sh visionos
