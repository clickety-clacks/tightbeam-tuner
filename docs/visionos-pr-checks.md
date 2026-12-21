# Independent visionOS PR checks

Each feature PR gets `tuner/visionos-build` and `tuner/visionos-tests` on its
exact head commit. The build is unsigned generic visionOS Release. Tests use
`TightbeamTunerVision` on a fresh Vision simulator leased from the shared Mac
allocator. A PR can pass independently of every other PR. These commands do
not merge, retarget PRs, change branch protection, start Xcode Cloud, or publish.

From a tooling checkout containing these scripts on a Mac with Xcode, XcodeGen,
Python 3 and an existing `gh` login for this repository:

```sh
python3 ios/ci_scripts/pr_checks.py plan 123
python3 ios/ci_scripts/pr_checks.py run 123 --output-dir /absolute/scratch/pr-123-head
```

The operator command reads the PR's changed paths, fetches its head into a
separate candidate checkout and runs the shared wrapper there. Keep the tooling
checkout separate from candidate checkouts. `plan` is read-only and prints the
SHA, paths and selected tests. `run` posts a PR comment with the same evidence
and publishes both status contexts linking to that comment. Logs, the generated
project log, isolated DerivedData and `.xcresult` stay under the output directory;
`evidence.json` records the exact commands, revision and results. The PR comment
includes XCTest counts when the result bundle supplies them.

Exit 75 means shared capacity is occupied. Both uncompleted checks stay pending.
Invoke the same command later to retry **through the allocator**; a successful
build is reused for that head and selection, and each attempt keeps its own logs.
Do not bypass the allocator or stop other jobs. A changed head or test selection
needs a new output directory. Other check exits publish failure; rerunning can
retry them too. Saved successful results are reposted to GitHub on reuse, so a
transient status/comment write failure does not require another build or suite.
An unrelated base-branch advancement does not require rebasing or rerunning an
unchanged head and selection. If the operator is interrupted, its pending status needs another
invocation. Keep evidence until the lead has recorded it, then remove your own
output directory (including candidate, DerivedData and result bundles).

## Path-to-test table

`ios/ci_scripts/visionos_test_map.json` maps narrow subsystems to existing XCTest
classes. `*` matches descendants as well as files. Every matching row contributes
its tests, and all changed paths contribute their union. Renames include both old
and new paths. **Any unmapped path selects the entire Vision scheme**, with no
`-only-testing` arguments. There are no exclusions for documentation or CI files.

The initial groups are edge scaling, scene/curve rendering, flame rendering,
sound, browser history/address handling, and plan usage. Their entries name the
existing classes that exercise those areas; they are not per-method lists.
Shared app state, immersive workspace/turntable code, project configuration,
shared UI-test helpers and other cross-cutting paths are deliberately unmapped.
New areas remain full-suite until a credible group is added to the table. Review
a table change with the affected source and tests; do not infer coverage solely
from a filename. The scene group runs both scene and curve UI tests because they
share the drawing/line rendering path. Edge scaling also runs its layout-model,
pull-in and spatial consumers, plus the settings UI classes that exercise the
scaling sliders. Flame rendering includes spatial flame-clearance behavior;
browser history includes the search-results class that constructs its history.
The shared head-turn UI-test hook remains unmapped.

## Shared wrapper for feature and release checks

Invoke from the checkout of the exact candidate:

```sh
/path/to/tooling/ios/ci_scripts/visionos_checks.sh build /absolute/output/build
/path/to/tooling/ios/ci_scripts/visionos_checks.sh test /absolute/output/full
/path/to/tooling/ios/ci_scripts/visionos_checks.sh test /absolute/output/scene \
  TightbeamTunerVisionUITests/VisionSceneUITests \
  TightbeamTunerVisionUITests/VisionCurveUITests
```

Zero identifiers runs the full scheme. Explicit identifiers become separate
`-only-testing:` arguments. Each invocation owns its allocator lease; do not wrap
it in another lease. Use a fresh output subdirectory for each invocation, so a
result bundle never overwrites another attempt. XcodeGen runs inside the lease;
checks use their own DerivedData. Simulator testing disables parallel test
clones so the lease's simulator is the destination. The allocator owns simulator
teardown. Local checks require no signing identity.

The default allocator is
`/Users/Shared/mac-test-resources/mac-test-resources.py`; set `MAC_TEST_ALLOCATOR`
to the host's canonical helper if installed elsewhere. Existing allocator
configuration is inherited from the environment. `VISIONOS_SIMULATOR_TYPE` and
`VISIONOS_SIMULATOR_RUNTIME` can select an installed Vision device/runtime;
defaults are `com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro-4K` and
`com.apple.CoreSimulator.SimRuntime.xrOS-26-5`.

The integration lead configures both contexts as required on `tuner-integration`
with strict up-to-date checking disabled. The existing release-note and archive
procedures remain with the release lead; these feature checks do not establish
a passing full-suite release revision.

## Verification

```sh
python3 ios/ci_scripts/check_pr_checks.py
```

This exercises the complete operator command against disposable local Git and
GitHub/Xcode command fixtures, including two independent heads, the union and
unmapped fallback, capacity refusal/retry, status publication, and forwarding
through the real shared wrapper. Run this command on a Mac too, so the zero-identifier fallback is
exercised through Apple Bash 3.2. It does not replace running the real checks on
disposable GitHub PRs and a full suite on the integration candidate before
cutover.
