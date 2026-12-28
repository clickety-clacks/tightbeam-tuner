#!/bin/bash
set -euo pipefail
tar -xzf "$ORG_E2E_INPUTS/source.tar.gz" -C "$ORG_E2E_WORK"
exec bash "$ORG_E2E_WORK/tuner/scripts/e2e/start-journey" bash -c 'npm --prefix tools/playground/r3f ci && npm --prefix tools/playground/r3f test'
