import ImageIO
import JavaScriptCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
import WebKit
@testable import TightbeamTuner

@MainActor
final class ChatHostBridgeTests: XCTestCase {
    private let lifetime = "l_test"

    private func readyBridge(capabilities: [String: Any]? = nil) -> ChatHostBridge {
        let bridge = ChatHostBridge(chatURL: URL(string: "https://chat.example:9443/")!)
        var event: [String: Any] = [
            "event": "ready", "version": 1, "lifetimeId": lifetime, "sessionKey": "agent:test"
        ]
        if let capabilities { event["capabilities"] = capabilities }
        bridge.handle(type: "ready", event: event)
        return bridge
    }

    private func report(_ bridge: ChatHostBridge, _ type: String, _ correlationId: String, reason: String? = nil) {
        var event: [String: Any] = ["event": type, "lifetimeId": lifetime, "correlationId": correlationId, "attempt": 1]
        if let reason { event["reason"] = reason }
        bridge.handle(type: type, event: event)
    }

    private func reportReady(_ bridge: ChatHostBridge, lifetimeId: String) {
        bridge.handle(type: "ready", event: [
            "event": "ready", "version": 1, "lifetimeId": lifetimeId, "sessionKey": "agent:test"
        ])
    }

    private func command(_ bridge: ChatHostBridge, file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        let json = try XCTUnwrap(bridge.lastCommandJSON, file: file, line: line)
        let data = try XCTUnwrap(json.data(using: .utf8), file: file, line: line)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], file: file, line: line)
    }

    @MainActor private final class RecordingWebView: WKWebView {
        var reloadCount = 0

        override func reload() -> WKNavigation? {
            reloadCount += 1
            return nil
        }
    }

    func testSendIsFreeOnceAccepted() {
        let bridge = readyBridge()
        bridge.send("first")
        XCTAssertTrue(bridge.isSending)
        report(bridge, "accepted", bridge.outgoing!.correlationId)
        XCTAssertFalse(bridge.isSending)
        XCTAssertEqual(bridge.outgoing?.status, .accepted)
    }

    func testEachMessageKeepsItsOwnOutcome() {
        let bridge = readyBridge()
        bridge.send("first")
        let first = bridge.outgoing!.correlationId
        report(bridge, "accepted", first)
        bridge.send("second")
        let second = bridge.outgoing!.correlationId
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(bridge.earlier.map(\.correlationId), [first])

        report(bridge, "delivered", first)
        XCTAssertTrue(bridge.earlier.isEmpty)
        XCTAssertEqual(bridge.outgoing?.content, "second")
    }

    func testEarlierFailureComesBackForRetry() {
        let bridge = readyBridge()
        bridge.send("first")
        let first = bridge.outgoing!.correlationId
        report(bridge, "accepted", first)
        bridge.send("second")
        let second = bridge.outgoing!.correlationId

        // The latest is still sending: the earlier failure waits.
        report(bridge, "failed", first, reason: "refused")
        XCTAssertEqual(bridge.outgoing?.content, "second")

        report(bridge, "accepted", second)
        XCTAssertEqual(bridge.outgoing?.content, "first")
        XCTAssertEqual(bridge.outgoing?.status, .failed("refused"))
        XCTAssertEqual(bridge.earlier.map(\.correlationId), [second])

        // Retrying the same words keeps the earlier message's identity.
        bridge.send("first")
        XCTAssertEqual(bridge.outgoing?.correlationId, first)
    }

    func testPageEndInterruptsOutstandingMessagesWithoutOutcome() {
        let bridge = readyBridge()
        bridge.send("first")
        report(bridge, "accepted", bridge.outgoing!.correlationId)
        bridge.send("second")
        report(bridge, "accepted", bridge.outgoing!.correlationId)
        bridge.pageEnded()
        XCTAssertEqual(bridge.outgoing?.status, .interrupted)
        XCTAssertTrue(bridge.outgoing?.attempted == true)
        XCTAssertEqual(bridge.earlier.map(\.status), [.interrupted])
        XCTAssertEqual(bridge.earlier.map(\.attempted), [true])
        XCTAssertFalse(bridge.isSending)
    }

    func testPageEndAllowsUserRetryWithSameCorrelationAfterReady() throws {
        let bridge = readyBridge()
        bridge.send("hello")
        let correlationId = bridge.outgoing!.correlationId
        bridge.pageEnded()
        XCTAssertEqual(bridge.outgoing?.status, .interrupted)
        XCTAssertTrue(bridge.outgoing?.attempted == true)
        XCTAssertFalse(bridge.isSending)

        reportReady(bridge, lifetimeId: "l_next")
        XCTAssertFalse(bridge.isSending)
        bridge.send("hello")
        XCTAssertEqual(bridge.outgoing?.correlationId, correlationId)
        XCTAssertEqual(bridge.outgoing?.lifetimeId, "l_next")
        let command = try command(bridge)
        XCTAssertEqual(command["correlationId"] as? String, correlationId)
        XCTAssertEqual(command["retry"] as? Bool, true)
    }

    func testRetryAfterPageEndSetsRetryWhenChatStartedAnAttempt() throws {
        let bridge = readyBridge()
        bridge.send("hello")
        let correlationId = bridge.outgoing!.correlationId
        report(bridge, "accepted", correlationId)
        bridge.pageEnded()
        XCTAssertEqual(bridge.outgoing?.status, .interrupted)

        reportReady(bridge, lifetimeId: "l_next")
        bridge.send("hello")
        XCTAssertEqual(bridge.outgoing?.correlationId, correlationId)
        let command = try command(bridge)
        XCTAssertEqual(command["correlationId"] as? String, correlationId)
        XCTAssertEqual(command["retry"] as? Bool, true)
    }

    func testLifetimeEndedDoesNotInterruptOutstandingSend() {
        let bridge = readyBridge()
        bridge.send("hello")
        bridge.handle(type: "lifetime-ended", event: [
            "event": "lifetime-ended", "lifetimeId": lifetime
        ])
        XCTAssertEqual(bridge.outgoing?.status, .sending)
        XCTAssertFalse(bridge.isReady)
    }

    func testConnectionEventsDriveDotAndResetOnPageStart() {
        let bridge = readyBridge()
        XCTAssertEqual(bridge.connection, .connected)

        bridge.handle(type: "connection", event: [
            "event": "connection", "version": 1, "lifetimeId": lifetime, "state": "reconnecting"
        ])
        XCTAssertEqual(bridge.connection, .reconnecting)
        bridge.handle(type: "connection", event: [
            "event": "connection", "version": 1, "lifetimeId": lifetime, "state": "disconnected"
        ])
        XCTAssertEqual(bridge.connection, .disconnected)
        bridge.send("while disconnected")
        XCTAssertEqual(bridge.outgoing?.status, .sending)

        bridge.pageStarted()
        XCTAssertEqual(bridge.connection, .connecting)
        reportReady(bridge, lifetimeId: lifetime)
        XCTAssertEqual(bridge.connection, .connected)
    }

    func testRecoveryObserverTracksUnavailableConnectionAndRestoredReadyState() {
        let bridge = readyBridge()
        var updates = 0
        bridge.recoveryStateObserver = { updates += 1 }

        bridge.handle(type: "unavailable", event: [
            "event": "unavailable", "lifetimeId": lifetime, "reason": "disconnected"
        ])
        XCTAssertTrue(bridge.phaseIsUnavailable)
        XCTAssertEqual(updates, 1)

        reportReady(bridge, lifetimeId: lifetime)
        XCTAssertFalse(bridge.phaseIsUnavailable)
        XCTAssertEqual(updates, 2)

        bridge.handle(type: "connection", event: [
            "event": "connection", "version": 1, "lifetimeId": lifetime, "state": "disconnected"
        ])
        XCTAssertEqual(bridge.connection, .disconnected)
        XCTAssertEqual(updates, 3)
    }

    private func reportConnection(_ bridge: ChatHostBridge, _ state: String, lifetimeId: String? = nil) {
        bridge.handle(type: "connection", event: [
            "event": "connection", "version": 1, "lifetimeId": lifetimeId ?? lifetime, "state": state
        ])
    }

    private func stallBridge() -> ChatHostBridge {
        let bridge = ChatHostBridge(chatURL: URL(string: "https://chat.example:9443/")!,
                                    stalledReconnectDelay: .milliseconds(50))
        bridge.handle(type: "ready", event: [
            "event": "ready", "version": 1, "lifetimeId": lifetime, "sessionKey": "agent:test",
            "capabilities": ["text": true, "reconnect": true]
        ])
        return bridge
    }

    /// Waits past the test bridge's stall delay for its timer to run.
    private func waitPastStallDelay() async throws {
        try await Task.sleep(for: .milliseconds(200))
    }

    func testStalledReconnectDelayMatchesOlderChatsDisconnectedTiming() {
        // Chat turns yellow 1 s into an outage and older Chat turns red at 10 s.
        XCTAssertEqual(ChatHostBridge.defaultStalledReconnectDelay, .seconds(9))
    }

    func testSustainedReconnectingOffersConnectAndRecoveryAfterStallDelay() async throws {
        let bridge = stallBridge()
        var updates = 0
        bridge.recoveryStateObserver = { updates += 1 }

        reportConnection(bridge, "reconnecting")
        XCTAssertEqual(updates, 1)
        XCTAssertFalse(bridge.offersConnect)
        XCTAssertTrue(bridge.isReconnectInProgress)
        XCTAssertEqual(bridge.recoveryConnection, .reconnecting)

        try await waitPastStallDelay()
        XCTAssertEqual(updates, 2, "the stall wakes Tuner's recovery")
        XCTAssertTrue(bridge.reconnectStalled)
        XCTAssertTrue(bridge.offersConnect)
        XCTAssertFalse(bridge.isReconnectInProgress)
        XCTAssertEqual(bridge.recoveryConnection, .disconnected)
        // The dot and its label keep following Chat's own state.
        XCTAssertEqual(bridge.connection, .reconnecting)
        XCTAssertEqual(bridge.connection.label, "Reconnecting; conversation may be out of date")
        XCTAssertEqual(ChatRecoveryPolicy.action(
            isReady: bridge.isReady, connection: bridge.recoveryConnection,
            canReconnectInPlace: bridge.canReconnectInPlace, reconnectIsPending: false,
            chatReconnectIsPending: bridge.isReconnectInProgress, isUnavailable: bridge.phaseIsUnavailable
        ), .reconnect)

        // Connect while stalled is the protocol's in-place reconnect.
        bridge.reconnect()
        XCTAssertEqual(try command(bridge)["type"] as? String, "reconnect")

        reportConnection(bridge, "connected")
        XCTAssertFalse(bridge.reconnectStalled)
        XCTAssertFalse(bridge.offersConnect)
        XCTAssertEqual(bridge.recoveryConnection, .connected)
    }

    func testEarlyDisconnectedKeepsTodaysConnectAndDoesNotStall() async throws {
        let bridge = stallBridge()
        var updates = 0
        bridge.recoveryStateObserver = { updates += 1 }

        reportConnection(bridge, "reconnecting")
        reportConnection(bridge, "disconnected")
        XCTAssertTrue(bridge.offersConnect)
        XCTAssertEqual(bridge.connection.label, "Disconnected")
        XCTAssertEqual(bridge.recoveryConnection, .disconnected)

        try await waitPastStallDelay()
        XCTAssertEqual(updates, 2, "no extra recovery wake after Chat already reported disconnected")
        XCTAssertFalse(bridge.reconnectStalled)
        XCTAssertEqual(bridge.connection, .disconnected)
    }

    func testStallTimingRestartsWhenChatLeavesReconnecting() async throws {
        let bridge = stallBridge()
        reportConnection(bridge, "reconnecting")
        try await waitPastStallDelay()
        XCTAssertTrue(bridge.offersConnect)

        // Older Chat: Tuner's reconnect turns red, then yellow again while Chat retries.
        reportConnection(bridge, "disconnected")
        reportConnection(bridge, "reconnecting")
        XCTAssertFalse(bridge.reconnectStalled)
        XCTAssertFalse(bridge.offersConnect)
        try await waitPastStallDelay()
        XCTAssertTrue(bridge.offersConnect)
    }

    func testReconnectingBrieflyNeverOffersConnect() async throws {
        let bridge = stallBridge()
        reportConnection(bridge, "reconnecting")
        reportConnection(bridge, "connected")
        try await waitPastStallDelay()
        XCTAssertFalse(bridge.reconnectStalled)
        XCTAssertFalse(bridge.offersConnect)
    }

    func testStallClearsOnPageStartAndNewLifetimeButSurvivesRepeatedReady() async throws {
        let bridge = stallBridge()
        reportConnection(bridge, "reconnecting")
        try await waitPastStallDelay()
        XCTAssertTrue(bridge.reconnectStalled)

        // Chat repeats ready for the same lifetime, then the same connection state.
        reportReady(bridge, lifetimeId: lifetime)
        reportConnection(bridge, "reconnecting")
        XCTAssertTrue(bridge.reconnectStalled)

        reportReady(bridge, lifetimeId: "l_next")
        XCTAssertFalse(bridge.reconnectStalled)
        reportConnection(bridge, "reconnecting", lifetimeId: "l_next")
        try await waitPastStallDelay()
        XCTAssertTrue(bridge.reconnectStalled)

        bridge.pageStarted()
        XCTAssertFalse(bridge.reconnectStalled)
        XCTAssertFalse(bridge.offersConnect)
        try await waitPastStallDelay()
        XCTAssertFalse(bridge.reconnectStalled)
    }

    func testUnsupportedAndUnauthorizedStillOfferConnect() {
        let bridge = readyBridge()
        bridge.handle(type: "unavailable", event: [
            "event": "unavailable", "lifetimeId": lifetime, "reason": "unauthorized"
        ])
        XCTAssertTrue(bridge.offersConnect)
    }

    func testHostModeDeclineIsReportedAndRemainsOnChatComposer() {
        let bridge = ChatHostBridge(chatURL: URL(string: "https://chat.example:9443/")!)
        var updates = 0
        bridge.recoveryStateObserver = { updates += 1 }

        bridge.handle(type: "declined", event: ["event": "declined"])

        XCTAssertTrue(bridge.hostModeDeclined)
        XCTAssertFalse(bridge.hostComposerActive)
        XCTAssertEqual(updates, 1)
    }

    func testRecoveryBackoffDoublesToCapAndResets() {
        var backoff = ChatRecoveryBackoff()
        XCTAssertEqual((0..<8).map { _ in backoff.nextDelay() }, [1, 2, 4, 8, 16, 32, 64, 120])
        backoff.reset()
        XCTAssertEqual(backoff.nextDelay(), 1)
    }

    func testRecoveryRetryScheduleWaitsBeyondGatewayTimeoutAndGrowsAcrossAttempts() {
        var backoff = ChatRecoveryBackoff()
        XCTAssertGreaterThanOrEqual(ChatRecoveryPolicy.resumeHealthCheckDelay, 20)
        XCTAssertEqual((0..<5).map { _ in backoff.nextDelay(minimum: ChatRecoveryPolicy.resumeHealthCheckDelay) },
                       [20, 40, 80, 120, 120])
        backoff.reset()
        XCTAssertEqual(backoff.nextDelay(minimum: ChatRecoveryPolicy.resumeHealthCheckDelay), 20)
    }

    func testRecoveryPolicyDoesNotInterruptProgressOrPendingReconnect() {
        XCTAssertEqual(ChatRecoveryPolicy.action(
            isReady: true, connection: .connected, canReconnectInPlace: true, reconnectIsPending: false
        ), .wait)
        XCTAssertEqual(ChatRecoveryPolicy.action(
            isReady: true, connection: .reconnecting, canReconnectInPlace: true, reconnectIsPending: false
        ), .wait)
        XCTAssertEqual(ChatRecoveryPolicy.action(
            isReady: true, connection: .disconnected, canReconnectInPlace: true, reconnectIsPending: true
        ), .wait)
        XCTAssertEqual(ChatRecoveryPolicy.action(
            isReady: false, connection: .reconnecting, canReconnectInPlace: false,
            reconnectIsPending: false, chatReconnectIsPending: true, isUnavailable: true
        ), .wait)
    }

    func testRecoveryPolicyReloadsOrReconnectsOnlyForUnhealthyStates() {
        XCTAssertEqual(ChatRecoveryPolicy.action(
            isReady: false, connection: .connecting, canReconnectInPlace: false, reconnectIsPending: false
        ), .reload)
        XCTAssertEqual(ChatRecoveryPolicy.action(
            isReady: true, connection: .connecting, canReconnectInPlace: true, reconnectIsPending: false
        ), .wait)
        XCTAssertEqual(ChatRecoveryPolicy.action(
            isReady: false, connection: .disconnected, canReconnectInPlace: false, reconnectIsPending: false
        ), .reload)
        XCTAssertEqual(ChatRecoveryPolicy.action(
            isReady: true, connection: .disconnected, canReconnectInPlace: true, reconnectIsPending: false
        ), .reconnect)
        XCTAssertEqual(ChatRecoveryPolicy.action(
            isReady: true, connection: .disconnected, canReconnectInPlace: false, reconnectIsPending: false
        ), .reload)
        XCTAssertEqual(ChatRecoveryPolicy.action(
            isReady: false, connection: .unauthorized, canReconnectInPlace: false, reconnectIsPending: false
        ), .wait)
        XCTAssertEqual(ChatRecoveryPolicy.action(
            isReady: false, connection: .reconnecting, canReconnectInPlace: false,
            reconnectIsPending: false, isUnavailable: true
        ), .reload)
    }

    func testNotReadyRejectionDoesNotChangePhaseOrConnection() throws {
        let bridge = readyBridge()
        bridge.handle(type: "connection", event: [
            "event": "connection", "version": 1, "lifetimeId": lifetime, "state": "reconnecting"
        ])
        bridge.send("hello")
        report(bridge, "rejected", bridge.outgoing!.correlationId, reason: "not-ready")
        XCTAssertEqual(bridge.phase, .ready(lifetimeId: lifetime, sessionKey: "agent:test"))
        XCTAssertEqual(bridge.connection, .reconnecting)
        XCTAssertTrue(bridge.isReady)
        XCTAssertEqual(bridge.outgoing?.status, .failed("not-ready"))

        let correlationId = bridge.outgoing!.correlationId
        bridge.send("hello")
        XCTAssertEqual(bridge.outgoing?.correlationId, correlationId)
        XCTAssertNil(try command(bridge)["retry"])
    }

    func testLocalCommandDoesNotReturnWordsAsFailed() {
        let bridge = readyBridge()
        bridge.send("/settings")
        report(bridge, "rejected", bridge.outgoing!.correlationId, reason: "local-command")
        XCTAssertEqual(bridge.outgoing?.status, .delivered)
        XCTAssertFalse(bridge.isSending)
    }

    func testOverlayEventsTrackDialogState() {
        let bridge = readyBridge()
        bridge.handle(type: "overlay", event: [
            "event": "overlay", "version": 1, "lifetimeId": lifetime, "open": true
        ])
        XCTAssertTrue(bridge.overlayOpen)
        bridge.handle(type: "overlay", event: [
            "event": "overlay", "version": 1, "lifetimeId": lifetime, "open": false
        ])
        XCTAssertFalse(bridge.overlayOpen)
    }

    func testReconnectCommandUsesLatestReadyWhenAdvertised() throws {
        let bridge = readyBridge(capabilities: ["text": true, "reconnect": true])
        let webView = RecordingWebView(frame: .zero, configuration: WKWebViewConfiguration())
        bridge.webView = webView

        bridge.reconnect()

        let command = try command(bridge)
        XCTAssertEqual(Set(command.keys), Set(["type", "lifetimeId", "sessionKey"]))
        XCTAssertEqual(command["type"] as? String, "reconnect")
        XCTAssertEqual(command["lifetimeId"] as? String, lifetime)
        XCTAssertEqual(command["sessionKey"] as? String, "agent:test")
        XCTAssertEqual(webView.reloadCount, 0)
    }

    func testReconnectReloadsWhenOlderChatDoesNotAdvertiseIt() {
        let bridge = readyBridge(capabilities: ["text": true])
        let webView = RecordingWebView(frame: .zero, configuration: WKWebViewConfiguration())
        bridge.webView = webView

        bridge.reconnect()

        XCTAssertEqual(webView.reloadCount, 1)
        XCTAssertNil(bridge.lastCommandJSON)
    }

    // MARK: Attachments

    private let photo = ChatHostBridge.Attachment(filename: "photo-1.jpg", mimeType: "image/jpeg",
                                                  data: Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]))
    private let file = ChatHostBridge.Attachment(filename: "notes.txt", mimeType: "text/plain",
                                                 data: Data("meeting notes".utf8))

    func testAttachmentsNeedChatToAdvertiseThem() {
        let bridge = readyBridge(capabilities: ["text": true, "reconnect": true])
        XCTAssertNil(bridge.attachmentCapabilities)
        bridge.send("", attachments: [photo])
        XCTAssertNil(bridge.outgoing)
        XCTAssertNil(bridge.lastCommandJSON)
        bridge.send("caption", attachments: [photo])
        XCTAssertNil(bridge.outgoing, "a photo is never dropped by sending its caption alone")
    }

    func testReadyAdvertisesAttachmentLimits() throws {
        let bridge = readyBridge(capabilities: ["text": true, "attachments": [
            "mediaTypes": ["image/jpeg", "image/png"], "maxAttachments": 4, "maxAttachmentBytes": 1000
        ]])
        let capabilities = try XCTUnwrap(bridge.attachmentCapabilities)
        XCTAssertEqual(capabilities.maxAttachments, 4)
        XCTAssertEqual(capabilities.maxAttachmentBytes, 1000)
        XCTAssertTrue(capabilities.acceptsPhotos)
        XCTAssertTrue(capabilities.accepts("image/png"))
        XCTAssertFalse(capabilities.accepts("image/heic"))
        XCTAssertTrue(try XCTUnwrap(ChatHostBridge.AttachmentCapabilities([String: Any]())).accepts("image/jpeg"))
        XCTAssertFalse(try XCTUnwrap(ChatHostBridge.AttachmentCapabilities(["mediaTypes": ["application/pdf"]])).acceptsPhotos)
        XCTAssertTrue(try XCTUnwrap(ChatHostBridge.AttachmentCapabilities([String: Any]())).acceptsPhotos)

        bridge.pageStarted()
        XCTAssertNil(bridge.attachmentCapabilities)
    }

    func testFileCapabilityIsNegotiatedOnlyForTheCurrentReadyLifetime() {
        let bridge = readyBridge(capabilities: [
            "attachments": [String: Any](), "fileAttachments": 1
        ])
        XCTAssertTrue(bridge.fileAttachmentsEnabled)
        bridge.pageStarted()
        XCTAssertFalse(bridge.fileAttachmentsEnabled, "page state cannot carry file permission forward")

        // Older Chat peers omit the additive file capability and retain the photo path.
        bridge.handle(type: "ready", event: [
            "event": "ready", "version": 1, "lifetimeId": lifetime, "sessionKey": "agent:test",
            "capabilities": ["attachments": [String: Any]()]
        ])
        XCTAssertFalse(bridge.fileAttachmentsEnabled)
        XCTAssertNotNil(bridge.attachmentCapabilities)

        bridge.handle(type: "ready", event: [
            "event": "ready", "version": 1, "lifetimeId": lifetime, "sessionKey": "agent:test",
            "capabilities": ["attachments": [String: Any](), "fileAttachments": 1]
        ])
        bridge.handle(type: "lifetime-ended", event: [
            "event": "lifetime-ended", "version": 1, "lifetimeId": lifetime
        ])
        XCTAssertFalse(bridge.fileAttachmentsEnabled)
    }

    func testPhotoOnlySendCarriesBase64Bytes() throws {
        let bridge = readyBridge(capabilities: ["text": true, "attachments": [String: Any]()])
        bridge.send("", attachments: [photo])
        XCTAssertEqual(bridge.outgoing?.status, .sending)
        XCTAssertEqual(bridge.outgoing?.attachments, [photo])
        let command = try command(bridge)
        XCTAssertEqual(command["content"] as? String, "")
        let attachments = try XCTUnwrap(command["attachments"] as? [[String: Any]])
        XCTAssertEqual(attachments.count, 1)
        XCTAssertEqual(attachments[0]["filename"] as? String, "photo-1.jpg")
        XCTAssertEqual(attachments[0]["mimeType"] as? String, "image/jpeg")
        XCTAssertEqual((attachments[0]["data"] as? String).flatMap { Data(base64Encoded: $0) }, photo.data)
        XCTAssertNil(command["retry"])

        report(bridge, "accepted", bridge.outgoing!.correlationId)
        XCTAssertEqual(bridge.outgoing?.status, .accepted)
        report(bridge, "delivered", bridge.outgoing!.correlationId)
        XCTAssertEqual(bridge.outgoing?.status, .delivered)
    }

    func testNativeFileProviderPreservesOrderedBytesAndBridgeManifest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let pdf = directory.appendingPathComponent("Quarterly résumé.pdf")
        let pdfBytes = Data([0x25, 0x50, 0x44, 0x46, 0x00, 0xff])
        try pdfBytes.write(to: pdf)

        let pathProvider = NSItemProvider()
        pathProvider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { finish in
            finish(pdf.dataRepresentation, nil)
            return nil
        }
        let namedProvider = NSItemProvider()
        namedProvider.suggestedName = "second.pdf"
        namedProvider.registerFileRepresentation(forTypeIdentifier: UTType.pdf.identifier, fileOptions: [],
                                                 visibility: .all) { finish in
            finish(pdf, false, nil)
            return nil
        }
        let bridge = readyBridge(capabilities: [
            "attachments": ["maxAttachments": 3, "maxAttachmentBytes": 20, "maxTotalBytes": 40],
            "fileAttachments": 1
        ])
        var staged: [ChatHostBridge.Attachment] = []
        for provider in [pathProvider, namedProvider, pathProvider] {
            guard case let .file(source, type)? = ComposerPasteItem(provider) else {
                XCTFail("Expected an actual file provider")
                return
            }
            let candidate = await ComposerPasteItem.file(from: source, type: type, maxBytes: pdfBytes.count)
            let attachment = try XCTUnwrap(candidate)
            XCTAssertTrue(bridge.acceptsAttachments(staged + [attachment]))
            staged.append(attachment)
        }
        bridge.send("Read these files", attachments: staged)
        let encoded = try XCTUnwrap(try command(bridge)["attachments"] as? [[String: Any]])
        XCTAssertEqual(encoded.compactMap { $0["filename"] as? String },
                       ["Quarterly résumé.pdf", "second.pdf", "Quarterly résumé.pdf"])
        XCTAssertEqual(encoded.compactMap { $0["mimeType"] as? String }, Array(repeating: "application/pdf", count: 3))
        XCTAssertEqual(encoded.compactMap {
            ($0["data"] as? String).flatMap { Data(base64Encoded: $0) }
        }, Array(repeating: pdfBytes, count: 3))
    }

    func testNativeFileProviderRejectsOverLimitAndLeavesPlainTextDistinct() async throws {
        let textProvider = NSItemProvider(object: "ordinary clipboard text" as NSString)
        guard case let .text(provider)? = ComposerPasteItem(textProvider) else {
            XCTFail("Plain text must stay on the native text route")
            return
        }
        let text = await ComposerPasteItem.plainText(from: provider)
        XCTAssertEqual(text, "ordinary clipboard text")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("file bytes".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let fileProvider = NSItemProvider()
        fileProvider.registerFileRepresentation(forTypeIdentifier: UTType.plainText.identifier, fileOptions: [],
                                                 visibility: .all) { finish in
            finish(url, false, nil)
            return nil
        }
        fileProvider.suggestedName = "notes.txt"
        guard case let .file(source, type)? = ComposerPasteItem(fileProvider) else {
            XCTFail("A named text document must stage as a file")
            return
        }
        let rejected = await ComposerPasteItem.file(from: source, type: type, maxBytes: 4)
        XCTAssertNil(rejected)
    }

    private func dataProvider(_ representations: [(String, Data)], name: String? = nil) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = name
        for (type, data) in representations {
            provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { finish in
                finish(data, nil)
                return nil
            }
        }
        return provider
    }

    private static let webArchiveBytes = Data("bplist00 web archive".utf8)
    private static let richTextRepresentations: [(String, Data)] = [
        ("com.apple.webarchive", webArchiveBytes),
        ("com.apple.flat-rtfd", Data("rtfd".utf8)),
        (UTType.rtf.identifier, Data("{\\rtf1 Copied words}".utf8)),
        (UTType.html.identifier, Data("<b>Copied words</b>".utf8)),
        (UTType.utf8PlainText.identifier, Data("Copied words".utf8))
    ]

    func testCopiedTextLinksAndRichTextStayTextDespiteWebArchiveForms() async throws {
        let link = "https://example.com/article"
        let safariLink = dataProvider([
            ("com.apple.webarchive", Self.webArchiveBytes),
            (UTType.url.identifier, Data(link.utf8)),
            (UTType.utf8PlainText.identifier, Data(link.utf8))
        ])
        let titledLink = dataProvider([
            (UTType.url.identifier, Data(link.utf8)),
            ("com.apple.webarchive", Self.webArchiveBytes),
            (UTType.utf8PlainText.identifier, Data(link.utf8))
        ], name: "Example.com")
        let richText = dataProvider(Self.richTextRepresentations)
        let otherApp = dataProvider([
            ("com.apple.flat-rtfd", Data("rtfd".utf8)),
            (UTType.rtf.identifier, Data("{\\rtf1 Note}".utf8)),
            (UTType.utf8PlainText.identifier, Data("Note".utf8))
        ])
        for (label, provider, expected) in [
            ("Safari link", safariLink, link), ("titled link", titledLink, link),
            ("Safari rich text", richText, "Copied words"), ("RTF from another app", otherApp, "Note")
        ] {
            guard case let .text(source)? = ComposerPasteItem(provider) else {
                XCTFail("\(label) must paste as text, not a file")
                continue
            }
            let text = await ComposerPasteItem.plainText(from: source)
            XCTAssertEqual(text, expected, label)
        }

        let field = ComposerPasteInput.Input()
        var reads = 0
        field.onPaste = { _, _ in reads += 1 }
        XCTAssertFalse(field.pasteFiles(from: [safariLink]), "A copied link stays with UIKit's text paste")
        XCTAssertFalse(field.pasteFiles(from: [richText, otherApp]), "Copied rich text stays with UIKit's text paste")
        XCTAssertEqual(reads, 0)
    }

    func testCopiedDocumentsStillStageAlongsideRichTextCaption() async throws {
        let archive = dataProvider([("com.apple.webarchive", Self.webArchiveBytes)], name: "Saved page.webarchive")
        guard case let .file(_, archiveType)? = ComposerPasteItem(archive) else {
            return XCTFail("A web archive copied from Files is still a file")
        }
        XCTAssertEqual(archiveType.identifier, "com.apple.webarchive")

        let pdf = dataProvider([(UTType.pdf.identifier, Data([0x25, 0x50, 0x44, 0x46]))], name: "report.pdf")
        let html = dataProvider([(UTType.html.identifier, Data("<p>page</p>".utf8))], name: "page.html")
        let png = dataProvider([(UTType.png.identifier, Data([0x89, 0x50, 0x4E, 0x47]))])
        guard case .file? = ComposerPasteItem(pdf) else { return XCTFail("A copied PDF is a file") }
        guard case .file? = ComposerPasteItem(html) else { return XCTFail("A named HTML document is a file") }
        guard case .image? = ComposerPasteItem(png) else { return XCTFail("A copied image is still an image") }
        for name in ["notes.md", "table.csv"] {
            let document = dataProvider([(UTType.utf8PlainText.identifier, Data("a,b".utf8))], name: name)
            guard case .file? = ComposerPasteItem(document) else { return XCTFail("\(name) offered as UTF-8 text is a file") }
        }

        let caption = dataProvider(Self.richTextRepresentations)
        let items = [pdf, caption].compactMap(ComposerPasteItem.init)
        XCTAssertEqual(items.map(\.isFile), [true, false], "Mixed paste keeps the file and the rich-text caption separate")

        let field = ComposerPasteInput.Input()
        var received: [ComposerPasteItem] = []
        field.onPaste = { items, _ in received = items }
        XCTAssertTrue(field.pasteFiles(from: [pdf, caption]))
        XCTAssertEqual(received.map(\.isFile), [true, false])
    }

    func testPastingRichTextFromTheClipboardInsertsTextWithoutAttachments() async throws {
        let bridge = readyBridge(capabilities: [
            "attachments": ["maxAttachments": 3, "maxAttachmentBytes": 100_000, "maxTotalBytes": 200_000],
            "fileAttachments": 1
        ])
        var draft = "See: "
        var attachments: [ChatHostBridge.Attachment] = []
        var pasteState = ComposerPasteState()
        let composer = NativeChatComposer(
            draft: Binding(get: { draft }, set: { draft = $0 }),
            attachments: Binding(get: { attachments }, set: { attachments = $0 }),
            pasteState: Binding(get: { pasteState }, set: { pasteState = $0 }),
            bridge: bridge, glassHeight: nil
        ) { _ in }
        let link = "https://example.com/article"
        let saved = UIPasteboard.general.items
        defer { UIPasteboard.general.items = saved }
        let html = "<a href=\"\(link)\">\(link)</a>"
        let resource: [String: Any] = [
            "WebResourceData": Data(html.utf8),
            "WebResourceURL": link,
            "WebResourceMIMEType": "text/html",
            "WebResourceTextEncodingName": "UTF-8",
            "WebResourceFrameName": ""
        ]
        let archive = try PropertyListSerialization.data(
            fromPropertyList: ["WebMainResource": resource], format: .binary, options: 0
        )
        UIPasteboard.general.setItems([[
            "com.apple.webarchive": archive,
            UTType.html.identifier: Data(html.utf8),
            UTType.url.identifier: URL(string: link)!,
            UTType.utf8PlainText.identifier: link
        ]])

        try await withHostedComposer(composer) { field in
            XCTAssertTrue(field.becomeFirstResponder())
            try await waitForComposer("The native field is active before Paste") {
                bridge.nativeComposerFocused
            }
            field.selectedRange = NSRange(location: (draft as NSString).length, length: 0)
            XCTAssertTrue(field.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
            field.paste(nil)
            try await waitForComposer("The pasted link appears as text") { draft == "See: " + link }
            XCTAssertEqual(field.text, "See: " + link)
            XCTAssertTrue(attachments.isEmpty, "A copied link must not become a web archive attachment")
            XCTAssertNil(pasteState.pending)
            XCTAssertNil(pasteState.issue)
        }
    }

    func testNativeComposerKeepsTypingFocusAndHonorsOverlayAndRestore() async throws {
        let bridge = readyBridge()
        var draft = ""
        let composer = NativeChatComposer(
            draft: Binding(get: { draft }, set: { draft = $0 }), attachments: .constant([]),
            pasteState: .constant(ComposerPasteState()), bridge: bridge, glassHeight: nil
        ) { _ in }

        try await withHostedComposer(composer) { field in
            XCTAssertTrue(field.becomeFirstResponder())
            try await waitForComposer("UIKit reports focus after editing begins") {
                bridge.nativeComposerFocused
            }
            field.insertText("l")
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertTrue(field.isFirstResponder, "Updating the SwiftUI draft must retain the UIKit responder")
            XCTAssertTrue(bridge.nativeComposerFocused)
            field.insertText("eft")
            XCTAssertEqual(draft, "left")

            bridge.handle(type: "overlay", event: [
                "event": "overlay", "version": 1, "lifetimeId": lifetime, "open": true
            ])
            try await waitForComposer("Opening the overlay releases the native responder") {
                !field.isFirstResponder && !bridge.nativeComposerFocused
            }
            bridge.handle(type: "overlay", event: [
                "event": "overlay", "version": 1, "lifetimeId": lifetime, "open": false
            ])
            try await waitForComposer("Closing the overlay returns focus to the native composer") {
                field.isFirstResponder && bridge.nativeComposerFocused
            }

            XCTAssertTrue(field.resignFirstResponder())
            try await waitForComposer("An intentional UIKit dismissal stays dismissed") {
                !field.isFirstResponder && !bridge.nativeComposerFocused
            }
            bridge.handle(type: "restore-requested", event: restoreEvent(content: "restored"))
            try await waitForComposer("Restore updates the draft and focuses the field") {
                field.isFirstResponder && bridge.nativeComposerFocused && draft == "restored\n\nleft"
            }
            XCTAssertEqual(field.text, draft)
            XCTAssertNil(bridge.lastCommandJSON)
        }
    }

    func testLegacyMixedPastePreservesSelectedCaptionAfterFocusEnds() async throws {
        let bridge = readyBridge(capabilities: ["attachments": [String: Any]()])
        XCTAssertFalse(bridge.fileAttachmentsEnabled)
        var draft = "left TARGET right"
        var attachments: [ChatHostBridge.Attachment] = []
        var pasteState = ComposerPasteState()
        let composer = NativeChatComposer(
            draft: Binding(get: { draft }, set: { draft = $0 }),
            attachments: Binding(get: { attachments }, set: { attachments = $0 }),
            pasteState: Binding(get: { pasteState }, set: { pasteState = $0 }),
            bridge: bridge, glassHeight: nil
        ) { _ in }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("file bytes".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let document = NSItemProvider()
        document.suggestedName = "notes.txt"
        document.registerFileRepresentation(forTypeIdentifier: UTType.plainText.identifier, fileOptions: [],
                                            visibility: .all) { finish in
            finish(url, false, nil)
            return nil
        }
        let caption = NSItemProvider(object: "CENTER" as NSString)

        try await withHostedComposer(composer) { field in
            XCTAssertTrue(field.becomeFirstResponder())
            try await waitForComposer("The native field is active before Paste") {
                bridge.nativeComposerFocused
            }
            field.selectedRange = NSRange(location: 5, length: 6)
            XCTAssertTrue(field.pasteFiles(from: [document, caption]))
            XCTAssertNotNil(pasteState.pending)
            XCTAssertTrue(field.resignFirstResponder())
            try await waitForComposer("The mixed paste finishes with a rejected-file warning") {
                pasteState.pending == nil && pasteState.issue != nil
            }
            XCTAssertFalse(field.isFirstResponder, "Completing the caption must leave the keyboard dismissed")
            XCTAssertEqual(field.text, "left CENTER right")
            XCTAssertEqual(draft, "left CENTER right")
            XCTAssertEqual(field.selectedRange, NSRange(location: 11, length: 0))
            XCTAssertTrue(attachments.isEmpty)
            XCTAssertTrue(pasteState.issue?.affects(draft, attachments: attachments) == true)
            XCTAssertFalse(composer.canSend)
            XCTAssertNil(bridge.lastCommandJSON, "A rejected attachment must leave the draft unsent")
        }
    }

    private func withHostedComposer(
        _ composer: NativeChatComposer, exercise: (ComposerPasteInput.Input) async throws -> Void
    ) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let controller = UIHostingController(rootView: composer)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousWindow?.makeKey()
        }
        func findInput(in view: UIView) -> ComposerPasteInput.Input? {
            if let input = view as? ComposerPasteInput.Input { return input }
            for child in view.subviews {
                if let input = findInput(in: child) { return input }
            }
            return nil
        }
        try await waitForComposer("The hosted composer mounts its production UITextView") {
            findInput(in: controller.view) != nil
        }
        try await exercise(XCTUnwrap(findInput(in: controller.view)))
    }

    private func waitForComposer(_ description: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        _ = try XCTUnwrap(condition() ? true : nil, description)
    }

    func testPartialPasteAffectsOnlyTheUnresolvedDraft() throws {
        let text = "Keep these pasted words"
        var scope = ComposerPasteDraft(text: text, attachments: [file])
        scope.pastedAttachmentIDs.insert(file.id)

        XCTAssertTrue(scope.affects(text, attachments: [file]))
        XCTAssertTrue(scope.affects(text, attachments: []))
        XCTAssertFalse(scope.affects("An unrelated draft containing pasted words", attachments: []))
        XCTAssertTrue(scope.affects("", attachments: [file]))
        XCTAssertFalse(scope.affects("", attachments: []))
        XCTAssertFalse(scope.stillTargets("A new prompt", attachments: [photo]))

        let empty = ComposerPasteDraft(text: "", attachments: [])
        XCTAssertTrue(empty.stillTargets("", attachments: []))
        XCTAssertFalse(empty.affects("A new prompt", attachments: []))

        let olderHost = readyBridge()
        let next = "An unrelated text-only draft"
        XCTAssertFalse(scope.affects(next, attachments: []))
        olderHost.send(next)
        let encoded = try command(olderHost)
        XCTAssertEqual(encoded["content"] as? String, next)
        XCTAssertNil(encoded["attachments"])
    }

    func testLatePasteCannotFollowReplacementTextWithTheSamePhoto() {
        let original = "Read these files"
        let replacement = "Send the photo by itself"
        let photoDraft = [photo]
        let operation = ComposerPasteState.Pending(draft: ComposerPasteDraft(text: original, attachments: photoDraft))
        var state = ComposerPasteState(pending: operation)

        XCTAssertTrue(state.isCurrent(operation.id, text: original, attachments: photoDraft))
        XCTAssertFalse(state.isCurrent(operation.id, text: replacement, attachments: photoDraft))
        state.complete(operation.id, text: replacement, attachments: photoDraft, failed: true)
        XCTAssertTrue(state.isEmpty)
        XCTAssertFalse(operation.draft.affects(replacement, attachments: photoDraft))
    }

    func testPartialPasteIssueSurvivesComposerRecreationForTheAffectedDraft() {
        let original = "Send these together"
        let bridge = readyBridge(capabilities: ["attachments": [String: Any]()])
        let photos = [photo]
        let operation = ComposerPasteState.Pending(draft: ComposerPasteDraft(text: original, attachments: photos))
        var state = ComposerPasteState(pending: operation)
        let binding = Binding(get: { state }, set: { state = $0 })

        func makeComposer(_ text: String) -> NativeChatComposer {
            NativeChatComposer(draft: .constant(text), attachments: .constant(photos),
                               pasteState: binding, bridge: bridge, glassHeight: nil) { _ in }
        }

        XCTAssertFalse(makeComposer(original).canSend)
        state.complete(operation.id, text: original, attachments: photos, failed: true)
        XCTAssertFalse(makeComposer(original).canSend)
        XCTAssertTrue(makeComposer("Only send the existing photo").canSend)
    }

    func testFileSendPreservesOrderedBytesAndDuplicateManifestEntries() throws {
        let bridge = readyBridge(capabilities: [
            "attachments": [
                "mediaTypes": ["image/jpeg", "image/png"],
                "maxAttachments": 4, "maxAttachmentBytes": 100, "maxTotalBytes": 200
            ],
            "fileAttachments": 1
        ])
        let repeatedFile = ChatHostBridge.Attachment(filename: file.filename, mimeType: file.mimeType, data: file.data)
        let manifest = [file, photo, repeatedFile]

        bridge.send("read both", attachments: manifest)

        XCTAssertEqual(bridge.outgoing?.status, .sending)
        XCTAssertEqual(bridge.outgoing?.attachments.map(\.data), manifest.map(\.data))
        let encoded = try XCTUnwrap(try command(bridge)["attachments"] as? [[String: Any]])
        XCTAssertEqual(encoded.compactMap { $0["filename"] as? String }, ["notes.txt", "photo-1.jpg", "notes.txt"])
        let decoded = encoded.compactMap { item -> Data? in
            guard let base64 = item["data"] as? String else { return nil }
            return Data(base64Encoded: base64)
        }
        XCTAssertEqual(decoded, manifest.map(\.data))
    }

    func testFileRetryKeepsTheOrderedBytesAndCorrelation() throws {
        let bridge = readyBridge(capabilities: [
            "attachments": [
                "mediaTypes": ["image/jpeg", "image/png"],
                "maxAttachments": 4, "maxAttachmentBytes": 100, "maxTotalBytes": 200
            ],
            "fileAttachments": 1
        ])
        let manifest = [file, photo]
        bridge.send("read both", attachments: manifest)
        let correlationId = try XCTUnwrap(bridge.outgoing?.correlationId)
        report(bridge, "failed", correlationId, reason: "upload-failed")

        let readded = manifest.map {
            ChatHostBridge.Attachment(filename: $0.filename, mimeType: $0.mimeType, data: $0.data)
        }
        bridge.send("read both", attachments: readded)

        XCTAssertEqual(bridge.outgoing?.correlationId, correlationId)
        let command = try command(bridge)
        XCTAssertEqual(command["retry"] as? Bool, true)
        let encoded = try XCTUnwrap(command["attachments"] as? [[String: Any]])
        XCTAssertEqual(encoded.compactMap { $0["filename"] as? String }, ["notes.txt", "photo-1.jpg"])
        XCTAssertEqual(encoded.compactMap { item -> Data? in
            guard let base64 = item["data"] as? String else { return nil }
            return Data(base64Encoded: base64)
        }, manifest.map(\.data))
    }

    func testFileWithoutChatNegotiationFailsWithoutSendingTextAlone() {
        let bridge = readyBridge(capabilities: ["attachments": [String: Any]()])

        bridge.send("include the file", attachments: [file])

        XCTAssertFalse(bridge.fileAttachmentsEnabled)
        XCTAssertEqual(bridge.outgoing?.status, .failed("attachment-unavailable"))
        XCTAssertEqual(bridge.outgoing?.content, "include the file")
        XCTAssertEqual(bridge.outgoing?.attachments, [file])
        let rejectedCorrelation = bridge.outgoing?.correlationId
        XCTAssertNil(bridge.lastCommandJSON, "Chat must not receive a text-only command")

        // A repeated local rejection must still publish changed state so the composer restores
        // the text and attachment after its submit handler clears the visible draft.
        bridge.send("include the file", attachments: [file])
        XCTAssertNotEqual(bridge.outgoing?.correlationId, rejectedCorrelation)
        XCTAssertEqual(bridge.outgoing?.attachments, [file])
    }

    func testFileCapabilityAloneDoesNotReplaceAttachmentRuntimeLimits() {
        let bridge = readyBridge(capabilities: ["fileAttachments": 1])
        bridge.send("include the file", attachments: [file])

        XCTAssertTrue(bridge.fileAttachmentsEnabled)
        XCTAssertNil(bridge.attachmentCapabilities)
        XCTAssertEqual(bridge.outgoing?.status, .failed("attachment-unavailable"))
        XCTAssertNil(bridge.lastCommandJSON)
    }

    func testFileCapabilityRequiresNumericVersionOne() {
        let boolean = readyBridge(capabilities: ["attachments": [String: Any](), "fileAttachments": true])
        XCTAssertFalse(boolean.fileAttachmentsEnabled)

        let unsupportedVersion = readyBridge(capabilities: ["attachments": [String: Any](), "fileAttachments": 2])
        XCTAssertFalse(unsupportedVersion.fileAttachmentsEnabled)
    }

    func testFileAndPhotoManifestHonorsCombinedAdvertisedLimits() {
        let bridge = readyBridge(capabilities: [
            "attachments": [
                "mediaTypes": ["image/jpeg", "image/png"],
                "maxAttachments": 2, "maxAttachmentBytes": 4, "maxTotalBytes": 5
            ],
            "fileAttachments": 1
        ])
        let threeByteFile = ChatHostBridge.Attachment(filename: "a.bin", mimeType: "application/octet-stream",
                                                      data: Data([1, 2, 3]))
        let anotherThreeByteFile = ChatHostBridge.Attachment(filename: "b.bin", mimeType: "application/octet-stream",
                                                             data: Data([4, 5, 6]))
        let oversizedFile = ChatHostBridge.Attachment(filename: "large.bin", mimeType: "application/octet-stream",
                                                      data: Data([1, 2, 3, 4, 5]))

        bridge.send("large", attachments: [oversizedFile])
        XCTAssertEqual(bridge.outgoing?.status, .failed("attachment-byte-limit"))
        bridge.send("combined", attachments: [threeByteFile, anotherThreeByteFile])
        XCTAssertEqual(bridge.outgoing?.status, .failed("attachment-byte-limit"))
        bridge.send("count", attachments: [threeByteFile, anotherThreeByteFile, file])
        XCTAssertEqual(bridge.outgoing?.status, .failed("attachment-count-limit"))
        XCTAssertNil(bridge.lastCommandJSON)
    }

    func testMalformedFileIsRejectedWithoutTransport() {
        let bridge = readyBridge(capabilities: [
            "attachments": ["mediaTypes": ["image/jpeg", "image/png"]], "fileAttachments": 1
        ])
        let malformed = [
            ChatHostBridge.Attachment(filename: "  ", mimeType: "text/plain", data: Data([1])),
            ChatHostBridge.Attachment(filename: "empty.txt", mimeType: "text/plain", data: Data()),
            ChatHostBridge.Attachment(filename: "bad.txt", mimeType: "plain-text", data: Data([1]))
        ]

        for (index, attachment) in malformed.enumerated() {
            bridge.send("invalid \(index)", attachments: [attachment])
            XCTAssertEqual(bridge.outgoing?.status, .failed("invalid-attachment"))
            XCTAssertEqual(bridge.outgoing?.attachments, [attachment])
        }
        XCTAssertNil(bridge.lastCommandJSON)
    }

    func testTextOnlySendHasNoAttachmentsField() throws {
        let bridge = readyBridge(capabilities: ["attachments": [String: Any]()])
        bridge.send("hello")
        XCTAssertNil(try command(bridge)["attachments"])
    }

    func testRetryResendsTheSamePhotosWithTheSameCorrelation() throws {
        let bridge = readyBridge(capabilities: ["attachments": [String: Any]()])
        bridge.send("look", attachments: [photo])
        let correlationId = bridge.outgoing!.correlationId
        bridge.handle(type: "failed", event: ["event": "failed", "lifetimeId": lifetime, "correlationId": correlationId,
                                               "attempt": 1, "reason": "upload-failed", "attachmentIndex": 0])
        XCTAssertEqual(bridge.outgoing?.status, .failed("upload-failed"))

        // The same photo, re-added as a new draft item, is still the same message.
        let readded = ChatHostBridge.Attachment(filename: photo.filename, mimeType: photo.mimeType, data: photo.data)
        bridge.send("look", attachments: [readded])
        XCTAssertEqual(bridge.outgoing?.correlationId, correlationId)
        let command = try command(bridge)
        XCTAssertEqual(command["retry"] as? Bool, true)
        XCTAssertEqual((command["attachments"] as? [[String: Any]])?.count, 1)
    }

    func testChangedPhotosAreANewMessage() {
        let bridge = readyBridge(capabilities: ["attachments": [String: Any]()])
        bridge.send("look", attachments: [photo])
        let correlationId = bridge.outgoing!.correlationId
        report(bridge, "failed", correlationId, reason: "refused")
        let other = ChatHostBridge.Attachment(filename: "photo-2.png", mimeType: "image/png", data: Data([0x89, 0x50]))
        bridge.send("look", attachments: [photo, other])
        XCTAssertNotEqual(bridge.outgoing?.correlationId, correlationId)
        report(bridge, "failed", bridge.outgoing!.correlationId, reason: "refused")
        let second = bridge.outgoing!.correlationId
        bridge.send("look")
        XCTAssertNotEqual(bridge.outgoing?.correlationId, second, "dropping the photos makes a new message")
    }

    func testInvalidAttachmentsRejectionFailsTheSend() {
        let bridge = readyBridge(capabilities: ["attachments": [String: Any]()])
        bridge.send("", attachments: [photo])
        bridge.handle(type: "rejected", event: ["event": "rejected", "lifetimeId": lifetime,
                                                 "correlationId": bridge.outgoing!.correlationId,
                                                 "reason": "invalid-attachments"])
        XCTAssertEqual(bridge.outgoing?.status, .failed("invalid-attachments"))
    }

    func testPhotoEncodingKeepsJPEGAndPNGAndConvertsOtherFormats() throws {
        let jpeg = try XCTUnwrap(PhotoAttachment.encoded(photo.data, name: "photo"))
        XCTAssertEqual(jpeg.mimeType, "image/jpeg")
        XCTAssertEqual(jpeg.data, photo.data)
        XCTAssertTrue(jpeg.filename.hasPrefix("photo-") && jpeg.filename.hasSuffix(".jpg"))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 6), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        }
        let pngData = try XCTUnwrap(image.pngData())
        let png = try XCTUnwrap(PhotoAttachment.encoded(pngData, name: "pasted-image"))
        XCTAssertEqual(png.mimeType, "image/png")
        XCTAssertEqual(png.data, pngData)

        let tiff = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(tiff, "public.tiff" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let converted = try XCTUnwrap(PhotoAttachment.encoded(tiff as Data, name: "photo"))
        XCTAssertEqual(converted.mimeType, "image/jpeg")
        XCTAssertTrue(converted.data.starts(with: [0xFF, 0xD8, 0xFF]))
        XCTAssertEqual(UIImage(data: converted.data)?.size, CGSize(width: 8, height: 6))

        XCTAssertNil(PhotoAttachment.encoded(Data("not an image".utf8), name: "photo"))
    }

    func testPhotoDraftsSurviveARelaunch() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "photo-drafts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let other = ChatHostBridge.Attachment(filename: "pasted-image-2.png", mimeType: "image/png", data: Data([0x89, 0x50, 0x4E]))
        PhotoDraftStore(root: root).save([photo, other], for: "agent:one")

        let relaunched = PhotoDraftStore(root: root)
        XCTAssertEqual(relaunched.load("agent:one"), [photo, other])
        XCTAssertEqual(relaunched.load("agent:two"), [])

        relaunched.save([other], for: "agent:one")
        XCTAssertEqual(PhotoDraftStore(root: root).load("agent:one"), [other])

        relaunched.save([], for: "agent:one")
        XCTAssertEqual(PhotoDraftStore(root: root).load("agent:one"), [])
    }

    // MARK: Running model
    private func modelEvent(_ model: Any, lifetimeId: String = "l_test", sessionKey: String = "agent:test",
                            version: Any = 1) -> [String: Any] {
        ["version": version, "lifetimeId": lifetimeId, "sessionKey": sessionKey, "model": model]
    }

    func testAgentModelUpdatesAndNullClearsWithinReadyLifetime() {
        let bridge = readyBridge()
        XCTAssertNil(bridge.agentModel)
        bridge.handle(type: "agent-model", event: modelEvent("Opus 5.5"))
        XCTAssertEqual(bridge.agentModel, "Opus 5.5")
        bridge.handle(type: "agent-model", event: modelEvent("Another model"))
        XCTAssertEqual(bridge.agentModel, "Another model")
        bridge.handle(type: "agent-model", event: modelEvent(NSNull()))
        XCTAssertNil(bridge.agentModel)
        XCTAssertTrue(bridge.isReady)
    }

    func testAgentModelIgnoresWrongTargetAndMalformedValues() {
        let bridge = readyBridge()
        bridge.handle(type: "agent-model", event: modelEvent("Current model"))
        var missingModel = modelEvent(NSNull())
        missingModel.removeValue(forKey: "model")
        for event in [modelEvent(NSNull(), lifetimeId: "l_old"),
                      modelEvent("Other", sessionKey: "agent:other"),
                      modelEvent("Other", version: true),
                      modelEvent("Other", version: 1.5),
                      modelEvent("Other", version: 2),
                      modelEvent(42), modelEvent(" "), modelEvent("one\ntwo"), missingModel] {
            bridge.handle(type: "agent-model", event: event)
            XCTAssertEqual(bridge.agentModel, "Current model")
        }
        bridge.handle(type: "lifetime-ended", event: ["lifetimeId": "l_old"])
        XCTAssertEqual(bridge.agentModel, "Current model")
    }

    func testAgentModelClearsOnFeedLossAndRefreshesBeforeConnectedEvent() {
        let bridge = readyBridge()
        bridge.handle(type: "agent-model", event: modelEvent("Before loss"))
        reportConnection(bridge, "reconnecting")
        XCTAssertNil(bridge.agentModel)
        XCTAssertTrue(bridge.isReady)

        // Chat emits the updated label first, then announces the feed is connected again.
        bridge.handle(type: "agent-model", event: modelEvent("After recovery"))
        XCTAssertNil(bridge.agentModel)
        reportConnection(bridge, "connected")
        XCTAssertEqual(bridge.agentModel, "After recovery")

        reportConnection(bridge, "disconnected")
        reportConnection(bridge, "connected")
        XCTAssertNil(bridge.agentModel)
    }

    func testAgentModelClearsOnReadinessAndPageChanges() {
        let bridge = readyBridge()
        bridge.handle(type: "agent-model", event: modelEvent("First"))
        reportReady(bridge, lifetimeId: lifetime)
        XCTAssertNil(bridge.agentModel)
        bridge.handle(type: "agent-model", event: modelEvent("Refreshed"))
        bridge.handle(type: "unavailable", event: ["lifetimeId": lifetime])
        bridge.handle(type: "agent-model", event: modelEvent("Stale"))
        XCTAssertNil(bridge.agentModel)

        reportReady(bridge, lifetimeId: "l_next")
        bridge.handle(type: "agent-model", event: modelEvent("Still stale"))
        XCTAssertNil(bridge.agentModel)
        bridge.handle(type: "agent-model", event: modelEvent("New", lifetimeId: "l_next"))
        XCTAssertEqual(bridge.agentModel, "New")
        bridge.handle(type: "lifetime-ended", event: ["lifetimeId": "l_next"])
        XCTAssertNil(bridge.agentModel)

        reportReady(bridge, lifetimeId: "l_reload")
        bridge.handle(type: "agent-model", event: modelEvent("Reload", lifetimeId: "l_reload"))
        bridge.pageStarted()
        XCTAssertNil(bridge.agentModel)
    }

    // MARK: Failed-turn restore (Chat's optional restore-requested event)

    private func restoreEvent(lifetimeId: String? = nil, sessionKey: String = "agent:test", messageId: String = "m_failed",
                              correlationId: String? = nil, content: String = "summarize the logs",
                              extra: [String: Any] = [:]) -> [String: Any] {
        var event: [String: Any] = ["event": "restore-requested", "version": 1, "lifetimeId": lifetimeId ?? lifetime,
                                    "sessionKey": sessionKey, "messageId": messageId, "content": content]
        if let correlationId { event["correlationId"] = correlationId }
        return event.merging(extra) { $1 }
    }

    /// Runs the injected script in a bare JavaScript context, as the Chat page would see it.
    func testDeclarationOptsIntoRestoreAndAgentModelVersionOne() throws {
        let bridge = ChatHostBridge(chatURL: URL(string: "https://chat.example:9443/")!)
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            var posted = [];
            var window = { location: { origin: 'https://chat.example:9443' },
              webkit: { messageHandlers: { tunerChatHost: { postMessage: (m) => posted.push(m) } } } };
            """)
        context.evaluateScript(bridge.declarationScript.source)
        let declaration = "window.__TIGHTBEAM_CHAT_HOST__"
        XCTAssertEqual(context.evaluateScript("JSON.stringify(\(declaration).versions)")?.toString(), "[1]")
        XCTAssertEqual(context.evaluateScript("JSON.stringify(\(declaration).capabilities)")?.toString(),
                       #"{"fileAttachments":[1]}"#)
        XCTAssertEqual(context.evaluateScript("JSON.stringify(\(declaration).events)")?.toString(),
                       #"{"restore-requested":[1],"agent-model":[1]}"#)
        XCTAssertTrue(context.evaluateScript("typeof \(declaration).onEvent === 'function'")?.toBool() ?? false)

        let elsewhere = try XCTUnwrap(JSContext())
        elsewhere.evaluateScript("""
            var window = { location: { origin: 'https://other.example' },
              webkit: { messageHandlers: { tunerChatHost: { postMessage: () => {} } } } };
            """)
        elsewhere.evaluateScript(bridge.declarationScript.source)
        XCTAssertTrue(elsewhere.evaluateScript("window.__TIGHTBEAM_CHAT_HOST__ === undefined")?.toBool() ?? false)
    }

    func testRestoreForTheCurrentReadyLifetimeWaitsForTheComposerAndSendsNothing() {
        let bridge = readyBridge()
        bridge.handle(type: "restore-requested", event: restoreEvent(correlationId: "c_from-another-device"))
        let request = bridge.pendingRestore
        XCTAssertEqual(request?.messageId, "m_failed")
        XCTAssertEqual(request?.content, "summarize the logs")
        XCTAssertEqual(request?.attachments, [])
        XCTAssertEqual(request?.attachmentsUnavailable, false)
        XCTAssertNil(bridge.lastCommandJSON, "a restore never sends by itself")
        XCTAssertNil(bridge.outgoing)

        bridge.restoreTaken(request!)
        XCTAssertNil(bridge.pendingRestore)
    }

    func testRestoreIsIgnoredUnlessItMatchesTheCurrentReadyLifetime() {
        let waiting = ChatHostBridge(chatURL: URL(string: "https://chat.example:9443/")!)
        waiting.handle(type: "restore-requested", event: restoreEvent())
        XCTAssertNil(waiting.pendingRestore, "no ready lifetime yet")

        let bridge = readyBridge()
        bridge.handle(type: "restore-requested", event: restoreEvent(lifetimeId: "l_old"))
        bridge.handle(type: "restore-requested", event: restoreEvent(sessionKey: "agent:other"))
        bridge.handle(type: "restore-requested", event: restoreEvent(extra: ["version": 2]))
        bridge.handle(type: "restore-requested", event: restoreEvent(extra: ["content": NSNull()]))
        XCTAssertNil(bridge.pendingRestore)

        bridge.handle(type: "unavailable", event: ["event": "unavailable", "version": 1, "lifetimeId": lifetime,
                                                    "reason": "unauthorized"])
        bridge.handle(type: "restore-requested", event: restoreEvent())
        XCTAssertNil(bridge.pendingRestore, "the lifetime is not ready")

        bridge.handle(type: "lifetime-ended", event: ["event": "lifetime-ended", "version": 1, "lifetimeId": lifetime,
                                                       "reason": "target-changed"])
        reportReady(bridge, lifetimeId: "l_next")
        bridge.handle(type: "restore-requested", event: restoreEvent())
        XCTAssertNil(bridge.pendingRestore, "a tap from the ended lifetime")
        bridge.handle(type: "restore-requested", event: restoreEvent(lifetimeId: "l_next"))
        XCTAssertNotNil(bridge.pendingRestore)
        XCTAssertNil(bridge.lastCommandJSON)
    }

    func testRestoredPromptGoesOutOnlyOnSendAsANewCorrelationWithoutRetry() throws {
        let bridge = readyBridge()
        bridge.send("summarize the logs")
        let original = bridge.outgoing!.correlationId
        report(bridge, "accepted", original)
        report(bridge, "delivered", original)
        let sentBefore = bridge.lastCommandJSON

        // The agent's turn then failed; the person taps Edit and resend in Chat.
        bridge.handle(type: "restore-requested", event: restoreEvent(correlationId: original))
        var draft = ""
        var photos: [ChatHostBridge.Attachment] = []
        let lost = ChatHostBridge.apply(try XCTUnwrap(bridge.pendingRestore), draft: &draft, attachments: &photos) { _ in true }
        XCTAssertFalse(lost)
        XCTAssertEqual(draft, "summarize the logs")
        reportReady(bridge, lifetimeId: lifetime)
        XCTAssertEqual(bridge.lastCommandJSON, sentBefore, "nothing is sent until the person taps Send")

        bridge.send(draft + ", briefly")
        let resend = try command(bridge)
        let correlationId = try XCTUnwrap(resend["correlationId"] as? String)
        XCTAssertNotEqual(correlationId, original)
        XCTAssertTrue(correlationId.hasPrefix("c_"))
        XCTAssertNotNil(UUID(uuidString: String(correlationId.dropFirst(2))))
        XCTAssertNil(resend["retry"])
        XCTAssertEqual(resend["content"] as? String, "summarize the logs, briefly")

        // Unedited, it is still a new message rather than a retry of the failed prompt.
        report(bridge, "accepted", correlationId)
        report(bridge, "delivered", correlationId)
        bridge.send("summarize the logs")
        let unedited = try command(bridge)
        XCTAssertNotEqual(unedited["correlationId"] as? String, original)
        XCTAssertNil(unedited["retry"])
    }

    func testRestoreKeepsTypedTextAndARepeatedTapAddsNothing() throws {
        let bridge = readyBridge(capabilities: ["attachments": [String: Any]()])
        let data = photo.data.base64EncodedString()
        bridge.handle(type: "restore-requested", event: restoreEvent(extra: [
            "attachments": [["filename": "photo.jpg", "mimeType": "image/jpeg", "data": data]]
        ]))
        let first = try XCTUnwrap(bridge.pendingRestore)
        XCTAssertEqual(first.attachments.map(\.data), [photo.data])
        XCTAssertFalse(first.attachmentsUnavailable)

        var draft = "and also check disk usage"
        var photos: [ChatHostBridge.Attachment] = []
        _ = ChatHostBridge.apply(first, draft: &draft, attachments: &photos) { _ in true }
        XCTAssertEqual(draft, "summarize the logs\n\nand also check disk usage")
        XCTAssertEqual(photos.count, 1)

        bridge.handle(type: "restore-requested", event: restoreEvent(extra: [
            "attachments": [["filename": "photo.jpg", "mimeType": "image/jpeg", "data": data]]
        ]))
        let second = try XCTUnwrap(bridge.pendingRestore)
        XCTAssertNotEqual(second.id, first.id, "each tap is its own request")
        _ = ChatHostBridge.apply(second, draft: &draft, attachments: &photos) { _ in true }
        XCTAssertEqual(draft, "summarize the logs\n\nand also check disk usage")
        XCTAssertEqual(photos.count, 1)

        bridge.send(draft, attachments: photos)
        let resend = try command(bridge)
        XCTAssertNil(resend["retry"])
        let sent = try XCTUnwrap(resend["attachments"] as? [[String: Any]])
        XCTAssertEqual(sent.first?["data"] as? String, data)
    }

    func testRestoreKeepsAnEntireOrderedFileAndPhotoManifestIncludingDuplicates() throws {
        let bridge = readyBridge(capabilities: [
            "attachments": [
                "mediaTypes": ["image/jpeg", "image/png"],
                "maxAttachments": 4, "maxAttachmentBytes": 100, "maxTotalBytes": 200
            ],
            "fileAttachments": 1
        ])
        let repeatedFile = ChatHostBridge.Attachment(filename: file.filename, mimeType: file.mimeType, data: file.data)
        let manifest = [file, photo, repeatedFile]
        let items: [[String: String]] = manifest.map {
            ["filename": $0.filename, "mimeType": $0.mimeType, "data": $0.data.base64EncodedString()]
        }
        bridge.handle(type: "restore-requested", event: restoreEvent(extra: ["attachments": items]))

        let request = try XCTUnwrap(bridge.pendingRestore)
        XCTAssertFalse(request.attachmentsUnavailable)
        XCTAssertEqual(request.attachments.map(\.data), manifest.map(\.data))

        var draft = "new detail"
        let existingDraftFile = ChatHostBridge.Attachment(filename: "draft.txt", mimeType: "text/plain",
                                                          data: Data("draft".utf8))
        var staged = [existingDraftFile]
        XCTAssertFalse(ChatHostBridge.apply(request, draft: &draft, attachments: &staged) {
            bridge.acceptsAttachments($0)
        })
        XCTAssertEqual(draft, "summarize the logs\n\nnew detail")
        XCTAssertEqual(staged.map(\.data), manifest.map(\.data) + [existingDraftFile.data])

        // A second Edit tap for the same complete manifest is idempotent; duplicates inside the
        // manifest itself remain intact.
        bridge.handle(type: "restore-requested", event: restoreEvent(extra: ["attachments": items]))
        XCTAssertFalse(ChatHostBridge.apply(try XCTUnwrap(bridge.pendingRestore), draft: &draft,
                                             attachments: &staged) { bridge.acceptsAttachments($0) })
        XCTAssertEqual(staged.map(\.data), manifest.map(\.data) + [existingDraftFile.data])
    }

    func testRestoreOfMixedManifestWithoutFileCapabilityReportsUnavailableWithoutPartialPhotos() throws {
        let bridge = readyBridge(capabilities: ["attachments": [String: Any]()])
        let items: [[String: String]] = [photo, file].map {
            ["filename": $0.filename, "mimeType": $0.mimeType, "data": $0.data.base64EncodedString()]
        }
        bridge.handle(type: "restore-requested", event: restoreEvent(extra: ["attachments": items]))

        let request = try XCTUnwrap(bridge.pendingRestore)
        XCTAssertTrue(request.attachmentsUnavailable)
        XCTAssertTrue(request.attachments.isEmpty, "a partially available manifest must not be restored")
        var draft = "keep my edits"
        let existingDraftPhoto = ChatHostBridge.Attachment(filename: "existing.jpg", mimeType: "image/jpeg",
                                                           data: Data([1, 2, 3]))
        var staged = [existingDraftPhoto]
        XCTAssertTrue(ChatHostBridge.apply(request, draft: &draft, attachments: &staged) {
            bridge.acceptsAttachments($0)
        })
        XCTAssertEqual(draft, "summarize the logs\n\nkeep my edits")
        XCTAssertEqual(staged, [existingDraftPhoto])
    }

    func testUnavailableAttachmentsRestoreTheTextAndAreReported() throws {
        let bridge = readyBridge(capabilities: ["attachments": [String: Any]()])
        bridge.handle(type: "restore-requested", event: restoreEvent(extra: ["attachmentsUnavailable": true]))
        let request = try XCTUnwrap(bridge.pendingRestore)
        XCTAssertTrue(request.attachmentsUnavailable)
        var draft = ""
        var photos: [ChatHostBridge.Attachment] = []
        XCTAssertTrue(ChatHostBridge.apply(request, draft: &draft, attachments: &photos) { _ in true })
        XCTAssertEqual(draft, "summarize the logs")
        XCTAssertEqual(photos, [])

        // Photo bytes that cannot be decoded, or a type this lifetime does not take, are reported the same way.
        bridge.handle(type: "restore-requested", event: restoreEvent(extra: [
            "attachments": [["filename": "photo.jpg", "mimeType": "image/jpeg", "data": "not base64!"]]
        ]))
        XCTAssertEqual(bridge.pendingRestore?.attachmentsUnavailable, true)
        bridge.handle(type: "restore-requested", event: restoreEvent(extra: ["attachments": "not a manifest"]))
        XCTAssertEqual(bridge.pendingRestore?.attachmentsUnavailable, true)
        XCTAssertEqual(bridge.pendingRestore?.attachments, [])
        bridge.handle(type: "restore-requested", event: restoreEvent(content: "", extra: [
            "attachments": [["filename": "photo.jpg", "mimeType": "image/jpeg", "data": photo.data.base64EncodedString()]]
        ]))
        draft = ""
        XCTAssertTrue(ChatHostBridge.apply(try XCTUnwrap(bridge.pendingRestore), draft: &draft, attachments: &photos) { _ in false })
        XCTAssertEqual(photos, [])
        XCTAssertEqual(draft, "")
    }

    func testRestoreLeavesARefusedSendAndItsRetryAlone() throws {
        let bridge = readyBridge()
        bridge.send("refused words")
        let refused = bridge.outgoing!.correlationId
        report(bridge, "failed", refused, reason: "refused")
        bridge.handle(type: "restore-requested", event: restoreEvent())
        XCTAssertEqual(bridge.outgoing?.status, .failed("refused"))
        XCTAssertEqual(bridge.outgoing?.content, "refused words")

        bridge.send("refused words")
        let retry = try command(bridge)
        XCTAssertEqual(retry["correlationId"] as? String, refused)
        XCTAssertEqual(retry["retry"] as? Bool, true)
    }

    func testRestoreOfAnInterruptedSendIsANewMessageNotARetry() throws {
        // A page reload interrupted Tuner's send; Chat later shows it delivered and its turn failed.
        let bridge = readyBridge()
        bridge.send("summarize the logs")
        let original = bridge.outgoing!.correlationId
        report(bridge, "accepted", original)
        bridge.pageStarted()
        XCTAssertEqual(bridge.outgoing?.status, .interrupted)
        reportReady(bridge, lifetimeId: "l_after_reload")

        bridge.handle(type: "restore-requested", event: restoreEvent(lifetimeId: "l_after_reload", correlationId: original))
        XCTAssertEqual(bridge.outgoing?.status, .delivered)
        bridge.send("summarize the logs")
        let resend = try command(bridge)
        XCTAssertNotEqual(resend["correlationId"] as? String, original)
        XCTAssertNil(resend["retry"])
    }

    func testANewPageDropsAnUntakenRestore() {
        let bridge = readyBridge()
        bridge.handle(type: "restore-requested", event: restoreEvent())
        XCTAssertNotNil(bridge.pendingRestore)
        bridge.pageStarted()
        XCTAssertNil(bridge.pendingRestore)
    }
}
