# Tuner end-to-end journeys

The **Build E2E harnesses** workflow packages every registered journey on each pull request and push to `main`. Its artifact contains one directory per target. Each directory includes the journey entry point, the source archive from the tested commit, and the commit ID. Download the artifact for the revision you want to exercise.

| Target | Journey | Resource |
| --- | --- | --- |
| `ios` | Connect to a fixture Chat server through the app | Allocated Mac with Xcode and an iOS Simulator runtime |
| `visionos` | Exercise the native app through its visionOS UI test scheme | Allocated Mac with Xcode and a visionOS Simulator runtime |
| `desktop` | Select a fixture agent in the picker and wait for its Chat page to load | Linux with the [desktop journey dependencies](../tests/desktop/README.md) |
| `r3f` | Edit, reload and redraw a scene against both the source-built runtime and the shipped bundle | Linux with Node 22 or later, npm and access to the locked dependencies |

To build the same inputs locally, start in a checkout of the commit to test. On a submission client, set `ORG_E2E_RUNNER` to the shared Ops runner script, then select the project and platform.

```sh
output=$(mktemp -d)
scripts/e2e/build-harnesses "$output"
python3 "$ORG_E2E_RUNNER" run "$output/r3f" linux
```

The shared runner initializes the selected project on submission. It stages the inputs in a fresh work directory and returns the journey exit status. Use the desktop target on a Linux allocation with the patched Quickshell build. For Apple, select an allocation with the corresponding simulator runtime and use the [Apple journey entry points](../ios/e2e/README.md). The packages can also be built with the workflow’s manual trigger.

To register another subproject, add its launcher in `scripts/e2e/journeys/` and its product assertions alongside the subproject. The packager discovers the launcher by filename. For a code change, give the independent E2E modifier the behavior request, revision and applicable journey, and record the journey command, revision and result on its linked review assignment.

The browser-based Web Tuner ships from [Tightbeam Chat](https://github.com/clickety-clacks/tightbeam-chat). Its browser journey runs with that repository’s Chat compatibility suite.
