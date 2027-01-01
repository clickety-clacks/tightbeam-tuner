# Apple simulator journeys

Run from a clean checkout on a Mac with Xcode 26 or later selected, Python 3, and an allocated iOS or visionOS simulator with a compatible 26.0 or newer runtime. The checked-in Xcode project includes both shared schemes. Each invocation uses one simulator and a new output directory. The runner supplies the simulator UDID and owns its lifecycle.

```sh
ios/e2e/run.sh ios "$IOS_SIMULATOR_UDID" "$RUN_DIR/ios"
ios/e2e/run.sh visionos "$VISIONOS_SIMULATOR_UDID" "$RUN_DIR/visionos"
```

Both commands run the existing `ConnectingUITests/testTheChatServersAddressConnects` journey. It launches Tuner, enters a fixture Chat address, checks the warning for an older server, connects to the supported fixture, selects an agent, and checks the reply in chat. It then follows the fixture's change stream through Replies: a chat with a decision-request pill and no new reply appears there once with a dot in the pill's color (light and dark on iPhone and iPad), stays while open and read, and leaves when the request is resolved, while a chat with an unread reply stays. The fixture runs locally inside the test environment.

The visionOS batch also runs `VisionSceneUITests/testIndexedBufferGeometryPreservesNativeMeshAndMovesWithItsHandle`. This journey opens a linked Playground scene in Immersive, checks the indexed mesh and tests its movement. The same batch runs `VisionSceneUITests/testLinkedSceneDragsReportsAndReloads` to exercise dragging and hot reload.

To exercise a change, pass one or more affected XCUITest methods as trailing `TestClass/testMethod` arguments. These replace the default selection. Batch methods for the same simulator in one invocation. For example, to keep the connection journey and also exercise the incomplete-roster warning on iOS:

```sh
ios/e2e/run.sh ios "$IOS_SIMULATOR_UDID" "$RUN_DIR/ios-roster" \
    ConnectingUITests/testTheChatServersAddressConnects \
    ConnectingUITests/testAnOlderServersListSaysChatNeedsUpdating
```

Every visionOS run also checks that the app it built declares `NSCameraUsageDescription`. App Store Connect refuses the upload without it, because the video library behind SharePlay window sharing contains camera code; Tuner never opens the camera. `VisionWindowShareUITests/testSharedChatAndPageStreamLiveAndGoAwayOnStopCloseAndLeave` is the journey that streams shared windows through that library.

Exit zero means Xcode succeeded, the result records each requested method as passed, and, for visionOS, the camera purpose string is present. The output directory contains `xcodebuild.log`, and Xcode writes `result.xcresult` with per-test results and any attachments. After a successful Xcode command, `tests.json` contains the exported test tree. An early build or destination failure can leave only a log. Retain the evidence privately with the tested revision. The temporary `DerivedData` directory is build output.

The project defines iOS and visionOS application targets. The Lines3D Swift package declares macOS support as a library and is linked into the visionOS app.

## Allocated shell

Run `ios/e2e/run-allocated.sh ios` or `ios/e2e/run-allocated.sh visionos` inside the Mac allocation. The wrapper uses the newest installed compatible runtime, creates a supported iPhone or Apple Vision Pro simulator, registers its UDID in `MAC_TEST_SIMULATOR_REGISTRY` for allocator cleanup, then boots it and runs the same batch. Trailing test method arguments select a custom batch.

Each invocation prints its results directory and each verified method to the job log. For native evidence that outlives a temporary allocation, set `TUNER_E2E_OUTPUT_DIR` to a retained directory supplied by the runner. Otherwise the files live under `ORG_E2E_WORK` or the temporary directory for the lifetime of the allocation.
