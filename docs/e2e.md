# Tuner end-to-end journeys

The **Build E2E harnesses** workflow packages every registered journey on each pull request and push to `main`. Its artifact contains one directory per target. Each directory includes the journey entry point, the source archive from the tested commit, and the commit ID. After uploading the artifact, the same Linux worker executes the packaged scene journey. A separate job builds the WebEngine-patched Quickshell 0.3.1 in an Arch container pinned to a dated package snapshot ([`provision-desktop-arch`](../scripts/e2e/ci/provision-desktop-arch)) and executes the packaged desktop journey under Xvfb. Download the artifact to exercise a target on another allocated runner.

| Target | Journey | Resource |
| --- | --- | --- |
| `ios` | Connect to a fixture Chat server through the app, then follow decision-request chats through Replies | Allocated Mac with Xcode and an iOS Simulator runtime |
| `visionos` | Connect to fixture Chat and follow decision-request chats through Replies, move an indexed mesh, then drag and hot-reload a linked scene | Allocated Mac with Xcode and a visionOS Simulator runtime |
| `desktop` | Select a fixture agent in the picker and wait for its Chat page to load | Linux with the [desktop journey dependencies](../tests/desktop/README.md) |
| `r3f` | Edit, reload and redraw a scene against both the source-built runtime and the shipped bundle | Linux with Node 22 or later, npm and access to the locked dependencies |

To build the same inputs locally, start in a checkout of the commit to test. On a submission client, export `ORG_E2E_RUNNER` with the path to the shared Ops runner script or put the executable `org-e2e` on `PATH`, then select the project and platform.

```sh
output=$(mktemp -d)
scripts/e2e/build-harnesses "$output"
sh "$output/r3f/org-e2e/run" linux
```

When the shared runner is available, the build initializes each target with it. For an artifact downloaded from CI, run `org-e2e run <target-directory> <platform>` (or `python3 "$ORG_E2E_RUNNER" run <target-directory> <platform>`) on the submission client to initialize and submit it. It stages the inputs in a fresh work directory and returns the journey exit status. Submit the desktop target to the specialized Linux desktop profile with patched Quickshell, Qt WebEngine and a virtual display. For iOS, select a Mac allocation with a compatible iPhone simulator runtime. For visionOS, use the native Mac allocation that has the visionOS runtime and invoke `ios/e2e/run-allocated.sh visionos` from the extracted source. Set `TUNER_E2E_OUTPUT_DIR` inside the allocation to retain the Xcode result bundle. See the [Apple journey entry points](../ios/e2e/README.md). The packages can also be built with the workflow’s manual trigger.

To register another subproject, add its launcher in `scripts/e2e/journeys/` and its product assertions alongside the subproject. The packager discovers the launcher by filename. For a code change, give the independent E2E modifier the behavior request, revision and applicable journey, and record the journey command, revision and result on its linked review assignment.

The browser-based Web Tuner ships from [Tightbeam Chat](https://github.com/clickety-clacks/tightbeam-chat). Its browser journey runs with that repository’s Chat compatibility suite.
