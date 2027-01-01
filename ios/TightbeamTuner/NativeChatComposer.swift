import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Native message field inset at the selected transcript edge, shaped like Chat's own composer:
/// a rounded field with the agent name and reported model as placeholder, beside Send.
/// An add button beside the status dot offers Paste, Photo Library and Camera when Chat accepts
/// photos, and Files when Chat accepts files. It is always shown and greyed out when Chat accepts
/// neither. Photos and files wait above the field until they are sent. When Chat can ask the Gateway,
/// a staged file the Gateway says it will not deliver is marked "Won't reach the agent"; the person
/// can remove it or keep it, and Send posts as usual.
struct NativeChatComposer: View {
    @Binding var draft: String
    @Binding var attachments: [ChatHostBridge.Attachment]
    @Binding var pasteState: ComposerPasteState
    let bridge: ChatHostBridge
    /// The open agent's current roster entry, for the harness, model and effort in connection details.
    let agent: Agent?
    let glassHeight: CGFloat?
    let focusOnAppear: Bool
    let onFocusChange: (Bool) -> Void
    var onUserInteraction: (() -> Void)? = nil
    @State private var focused = false
    @State private var field = ComposerPasteInput.Field()
    @State private var showingStatus = false
    @State private var showingLibrary = false
    @State private var showingFiles = false
#if !os(visionOS)
    @State private var showingCamera = false
#else
    @Environment(\.composerPopoverHost) private var popoverHost
    @State private var statusButtonFrame: CGRect = .zero
    @State private var addButtonFrame: CGRect = .zero
#endif
    @State private var libraryPicks: [PhotosPickerItem] = []
    @State private var loadingPhotos = 0
    @State private var attachmentProblem: String?
    /// Set when Edit and resend could not bring back the full failed prompt attachment manifest; cleared on Send.
    @State private var restoreProblem: String?
    /// A comfortable line of body text, about 70 characters, plus the send button.
    /// Scales with Dynamic Type so the line length stays the same at any text size.
    @ScaledMetric(relativeTo: .body) private var maxWidth: CGFloat = 640

    // Compact Filter search is 38 pt tall. The backing UIKit text field can report taller bounds,
    // so use the visible capsule measurement for the composer instead of those transformed bounds.
    static let compactSearchHeight: CGFloat = 38
    private static let horizontalGap: CGFloat = 5
    // Keep adjacent glass shapes separate; the visible gap beside Send is 5 pt.
    private static let glassMergeSpacing: CGFloat = 4
    private static let statusButtonSize: CGFloat = 34
    // The glass button's natural circle around the 20 pt icon is 34 pt.
    private static let sendButtonBaseCircleSize: CGFloat = 34
    // A 34 pt status button with 7 pt above and below yields a 48 pt one-line row.
    private static let standardVerticalGap: CGFloat = 7
    private static let standardContentHeight = statusButtonSize + 2 * standardVerticalGap
    private var matchesCompactSearchHeight: Bool {
        (glassHeight ?? Self.standardContentHeight) < Self.standardContentHeight
    }
    private var contentHeight: CGFloat {
        max(Self.standardContentHeight, glassHeight ?? Self.standardContentHeight)
    }
    private var statusVerticalGap: CGFloat {
        max(Self.standardVerticalGap, (contentHeight - Self.statusButtonSize) / 2)
    }
    private var sendLabelPadding: CGFloat {
        max(0, (contentHeight - Self.sendButtonBaseCircleSize) / 2)
    }
    private var textFieldVerticalPadding: CGFloat {
        guard matchesCompactSearchHeight else { return 11 }
        return 3
    }
    private var glassVerticalInset: CGFloat {
        max(0, ((glassHeight ?? contentHeight) - contentHeight) / 2)
    }
    private var cornerRadius: CGFloat { contentHeight / 2 + glassVerticalInset }
    init(
        draft: Binding<String>,
        attachments: Binding<[ChatHostBridge.Attachment]>,
        pasteState: Binding<ComposerPasteState>,
        bridge: ChatHostBridge,
        agent: Agent? = nil,
        glassHeight: CGFloat?,
        focusOnAppear: Bool = false,
        onUserInteraction: (() -> Void)? = nil,
        onFocusChange: @escaping (Bool) -> Void
    ) {
        _draft = draft
        _attachments = attachments
        _pasteState = pasteState
        self.bridge = bridge
        self.agent = agent
        self.glassHeight = glassHeight
        self.focusOnAppear = focusOnAppear
        self.onUserInteraction = onUserInteraction
        self.onFocusChange = onFocusChange
    }

    private var placeholderName: String {
        guard let name = bridge.agentName, !name.isEmpty else { return "Message" }
        return name
    }

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var loadingPaste: Bool { pasteState.pending?.draft.stillTargets(draft, attachments: attachments) == true }

    private var pasteIssueAffectsDraft: Bool { pasteState.issue?.affects(draft, attachments: attachments) == true }

    var canSend: Bool {
        guard bridge.isReady, !bridge.isSending, loadingPhotos == 0, !loadingPaste, !pasteIssueAffectsDraft else { return false }
        // Photos go only to a Chat that accepts them; otherwise Send waits rather than dropping them.
        if !attachments.isEmpty { return bridge.attachmentCapabilities != nil }
        return !trimmed.isEmpty
    }

    private var offersPhotos: Bool { bridge.attachmentCapabilities?.acceptsPhotos ?? false }

    /// Files of any type go to a Chat that advertises its file capability; Chat and the Gateway decide
    /// what is delivered.
    private var offersFiles: Bool { bridge.fileAttachmentsEnabled && bridge.attachmentCapabilities != nil }

    /// How many more photos Chat accepts in this message; nil when Chat sets no count.
    private var remainingAttachments: Int? {
        guard let limit = bridge.attachmentCapabilities?.maxAttachments else { return nil }
        return max(0, limit - attachments.count - loadingPhotos)
    }

    /// The add button always shows; it is greyed out and disabled while Chat takes neither photos nor
    /// files, or the message already holds as many as Chat accepts.
    private var canAddAttachment: Bool {
        (offersPhotos || offersFiles) && (remainingAttachments.map { $0 > 0 } ?? true)
    }

    /// The most bytes one more file may have under the limits Chat reported, if it reported any.
    private var fileByteAllowance: Int? {
        guard let limits = bridge.attachmentCapabilities else { return nil }
        let remaining = limits.maxTotalBytes.map { total in
            attachments.reduce(total) { max(0, $0 - $1.data.count) }
        }
        return [limits.maxAttachmentBytes, remaining].compactMap { $0 }.min()
    }

    var body: some View {
        TunerGlassContainer(spacing: Self.glassMergeSpacing) {
            VStack(alignment: .leading, spacing: 8) {
                if !attachments.isEmpty || loadingPhotos > 0 || loadingPaste {
                    DraftAttachmentStrip(attachments: $attachments, loading: loadingPhotos + (loadingPaste ? 1 : 0),
                                         wontReach: { bridge.wontReachReason(for: $0) })
                }
                ForEach(attachments.filter { bridge.wontReachReason(for: $0.id) != nil }) { attachment in
                    let reason = bridge.wontReachReason(for: attachment.id) ?? ""
                    Label {
                        Text("\(attachment.filename) won't reach the agent" + (reason.isEmpty ? "" : ": \(reason)"))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .font(TunerTypography.supporting)
                    .foregroundStyle(Color.chatDanger)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .tunerGlass(in: .capsule)
                    .accessibilityIdentifier("wont-reach")
                }
                if let issue = pasteState.issue, !loadingPaste,
                   pasteIssueAffectsDraft || issue.stillTargets(draft, attachments: attachments) {
                    HStack {
                        Text("Some pasted content couldn’t be added.")
                        Button(pasteIssueAffectsDraft ? "Continue with draft" : "Dismiss") { pasteState.issue = nil }
                    }
                    .font(TunerTypography.supporting)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .tunerGlass(in: .capsule)
                }
                if let notice {
                    Label(notice, systemImage: "exclamationmark.circle")
                        .font(TunerTypography.supporting)
                        .foregroundStyle(Color.chatDanger)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .tunerGlass(in: .capsule)
                        .transition(.opacity)
                }
                HStack(alignment: .bottom, spacing: Self.horizontalGap) {
                    HStack(alignment: .bottom, spacing: 0) {
                        // Connection status, the same dot Chat's own composer shows at its left.
                        Button {
                            showConnectionDetails()
                        } label: {
                            Circle()
                                .fill(bridge.connection.color)
                                .frame(width: 11.5, height: 11.5)
                                .frame(width: Self.statusButtonSize, height: Self.statusButtonSize)
                                .contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        // Keep the status dot centered as before; its trailing inset is now the
                        // external 5 pt gap before Send, preserving the text field's usable width.
                        .padding(.leading, Self.horizontalGap)
                        .padding(.vertical, statusVerticalGap)
                        .accessibilityLabel("Connection status: \(bridge.connection.label). Show details")
                        .popover(isPresented: $showingStatus) {
                            ConnectionDetails(bridge: bridge, agent: agent) { showingStatus = false }
                                .presentationCompactAdaptation(.popover)
                        }
#if os(visionOS)
                        .pressedInUITests(as: "Composer connection status", showConnectionDetails)
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named(ComposerPopoverHost.coordinateSpace))
                        } action: { statusButtonFrame = $0 }
#endif

                        addAttachmentButton
                            .padding(.vertical, statusVerticalGap)

                        ComposerPasteInput(
                            text: $draft,
                            focused: $focused,
                            field: field,
                            isHidden: bridge.workItemViewerOpen,
                            onPaste: acquirePaste,
                            onUserInteraction: onUserInteraction,
                            onReturn: send
                        )
                            .overlay(alignment: .leading) {
                                if draft.isEmpty {
                                    HStack(spacing: 0) {
                                        Text(verbatim: placeholderName)
                                        if let model = bridge.agentModel {
                                            Text(verbatim: " • " + model).layoutPriority(1)
                                        }
                                    }
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .foregroundStyle(Color(uiColor: .placeholderText))
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                                }
                            }
                            .padding(.trailing, 4)
                            .padding(.vertical, textFieldVerticalPadding)
                            .frame(minHeight: contentHeight, alignment: .center)
                            .accessibilityLabel("Message")
                            .accessibilityHint(draft.isEmpty ? bridge.agentModel.map { "\(placeholderName) • \($0)" } ?? "" : "")
                    }
                    .padding(.vertical, glassVerticalInset)
                    .tunerGlass(interactive: true, in: .rect(cornerRadius: cornerRadius, style: .continuous))

                    // Size the label so the glass style draws its circle at contentHeight.
                    Button(action: send) {
                        Image(systemName: isRetry ? "arrow.clockwise" : "arrow.up")
                            .frame(width: 20, height: 20)
                            .padding(sendLabelPadding)
                    }
                        .accessibilityLabel(sendTitle)
                        .fontWeight(.semibold)
                        .foregroundStyle(canSend ? Color.chatOnAccent : Color.nordicSecondaryText)
                        // Grey whenever a tap would not send, so Send never looks available when it is not.
                        .tint(canSend ? Color.chatAccent : Color.nordicSecondaryText.opacity(0.25))
                        .tunerProminentButtonStyle()
                        .buttonBorderShape(.circle)
                        // The glass style pads wider than tall and centers its circle in that
                        // width; pin the layout to the circle so the gap is the same on every side.
                        .frame(width: contentHeight, height: contentHeight)
                        .disabled(!canSend)
                        .contentShape(Rectangle())
                }
            }
        }
        .frame(maxWidth: maxWidth)
        .padding(.horizontal, 12)
        .tint(Color.chatAccent)
        .animation(.default, value: notice)
        .onChange(of: attachments) { clearEditedDraftNotices() }
        // Ask again whenever the selection, the Chat page or its capability changes.
        .onChange(of: AssessmentTrigger(ids: attachments.map(\.id), phase: bridge.phase,
                                        enabled: bridge.attachmentAssessmentEnabled), initial: true) {
            bridge.assess(attachments)
        }
        .onChange(of: draft) { clearEditedDraftNotices() }
        .onChange(of: focused, initial: true) { wasFocused, focused in
            bridge.nativeComposerFocused = focused
            onFocusChange(focused)
            if !wasFocused && focused {
                onUserInteraction?()
            }
        }
        .onAppear {
            if focusOnAppear { focused = true }
            if let outgoing = bridge.outgoing, outgoing.status == .interrupted { restoreDraft(outgoing) }
            if let request = bridge.pendingRestore { takeRestore(request) }
            if bridge.overlayOpen { focusChatPage() }
        }
        .onDisappear {
            bridge.nativeComposerFocused = false
            onFocusChange(false)
        }
        .onChange(of: bridge.overlayOpen) { _, open in
            if open {
                focusChatPage()
            } else {
                focused = true
            }
        }
        .photosPicker(isPresented: $showingLibrary, selection: $libraryPicks,
                      maxSelectionCount: remainingAttachments, selectionBehavior: .ordered,
                      matching: .images, preferredItemEncoding: .compatible)
        .onChange(of: libraryPicks) { _, picks in
            guard !picks.isEmpty else { return }
            libraryPicks = []
#if os(visionOS)
            popoverHost?.dismiss()
#endif
            onUserInteraction?()
            addLibraryPhotos(picks)
        }
        // Any file the person picks; Chat and the Gateway decide what is delivered.
        .fileImporter(isPresented: $showingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result, !urls.isEmpty else { return }
            onUserInteraction?()
            addFiles(urls)
        }
#if !os(visionOS)
        .fullScreenCover(isPresented: $showingCamera) {
            CameraCapture { image in
                showingCamera = false
                guard let image else { return }
                if !add(PhotoAttachment.fromCamera(image)) { attachmentProblem = "Could not add the photo" }
            }
            .ignoresSafeArea()
        }
#endif
        .onChange(of: bridge.pendingRestore) { _, request in
            if let request { takeRestore(request) }
        }
        .onChange(of: bridge.outgoing) { _, outgoing in
            guard let outgoing else { return }
            switch outgoing.status {
            case .failed, .uncertain, .interrupted: restoreDraft(outgoing)
            default: break
            }
        }
    }

    private func showConnectionDetails() {
#if os(visionOS)
        if let popoverHost {
            popoverHost.present(
                AnyView(ConnectionDetails(bridge: bridge, agent: agent) { popoverHost.dismiss() }),
                statusButtonFrame
            )
            return
        }
#endif
        showingStatus = true
    }

    @ViewBuilder
    private var addAttachmentButton: some View {
#if os(visionOS)
        if let popoverHost {
            // The same choices as the menu, in a popover the host can open.
            Button {
                showAttachmentOptions(in: popoverHost)
            } label: {
                addAttachmentLabel
            }
            .buttonStyle(.plain)
            .disabled(!canAddAttachment)
            .accessibilityLabel("Add attachment")
            .pressedInUITests(as: "Open composer attachments") {
                if canAddAttachment { showAttachmentOptions(in: popoverHost) }
            }
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(ComposerPopoverHost.coordinateSpace))
            } action: { addButtonFrame = $0 }
        } else {
            addAttachmentMenu
        }
#else
        addAttachmentMenu
#endif
    }

#if os(visionOS)
    private func showAttachmentOptions(in popoverHost: ComposerPopoverHost) {
        popoverHost.present(
            AnyView(
                AttachmentOptions(
                    libraryPicks: $libraryPicks,
                    maxSelectionCount: remainingAttachments,
                    offersPhotos: offersPhotos,
                    offersFiles: offersFiles,
                    onPaste: { providers in
                        popoverHost.dismiss()
                        addPastedPhotos(providers)
                    },
                    onFiles: {
                        // Unlike the photo picker, the file picker opens in the Immersive Space as its own window.
                        popoverHost.dismiss()
                        showingFiles = true
                    }
                )
            ),
            addButtonFrame
        )
    }
#endif

    private var addAttachmentLabel: some View {
        Image(systemName: "plus")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(canAddAttachment ? Color.nordicText : Color.nordicSecondaryText.opacity(0.5))
            .frame(width: Self.statusButtonSize, height: Self.statusButtonSize)
            .contentShape(.circle)
    }

    private var addAttachmentMenu: some View {
#if os(visionOS)
        AttachmentMenu(
            conversation: ObjectIdentifier(bridge),
            offersPhotos: offersPhotos,
            offersFiles: offersFiles,
            canAddAttachment: canAddAttachment,
            label: addAttachmentLabel,
            onPaste: addPastedPhotos,
            onLibrary: { showingLibrary = true },
            onFiles: { showingFiles = true }
        )
        // Draws the menu again only when what it offers changes; see AttachmentMenu.
        .equatable()
#else
        AttachmentMenu(
            conversation: ObjectIdentifier(bridge),
            offersPhotos: offersPhotos,
            offersFiles: offersFiles,
            canAddAttachment: canAddAttachment,
            label: addAttachmentLabel,
            onPaste: addPastedPhotos,
            onLibrary: { showingLibrary = true },
            onCamera: { showingCamera = true },
            onFiles: { showingFiles = true }
        )
        // Draws the menu again only when what it offers changes; see AttachmentMenu.
        .equatable()
#endif
    }

    /// Adds a photo Chat accepts; false when there is none or Chat does not take its type.
    private func add(_ attachment: ChatHostBridge.Attachment?) -> Bool {
        guard let attachment, bridge.attachmentCapabilities?.accepts(attachment.mimeType) == true else { return false }
        attachments.append(attachment)
        return true
    }

    private func clearEditedDraftNotices() {
        attachmentProblem = nil
        if !loadingPaste { pasteState.pending = nil }
        if !pasteIssueAffectsDraft { pasteState.issue = nil }
    }

    private func acquirePaste(_ items: [ComposerPasteItem], insertText: @escaping (String) -> Bool) {
        onUserInteraction?()
        if loadingPaste {
            pasteState.pending?.hadAnotherPaste = true
            return
        }
        let operation = ComposerPasteState.Pending(draft: ComposerPasteDraft(text: draft, attachments: attachments))
        let phase = bridge.phase
        pasteState.pending = operation
        Task { @MainActor in
            var affected = operation.draft
            var failed = false
            func isCurrent() -> Bool {
                pasteState.isCurrent(operation.id, text: draft, attachments: attachments)
            }
            defer {
                pasteState.complete(operation.id, text: draft, attachments: attachments, failed: failed)
            }
            var text: [String] = []
            for item in items {
                if case let .text(provider) = item {
                    if let plainText = await ComposerPasteItem.plainText(from: provider) {
                        text.append(plainText)
                    } else {
                        failed = true
                    }
                }
            }
            guard isCurrent() else { return }
            if !text.isEmpty {
                let pastedText = text.joined(separator: "\n")
                if insertText(pastedText) {
                    affected.text = draft
                    pasteState.pending?.draft = affected
                } else {
                    failed = true
                }
            }
            for item in items {
                guard bridge.phase == phase, isCurrent() else {
                    failed = true
                    break
                }
                let attachment: ChatHostBridge.Attachment?
                switch item {
                case .text:
                    continue
                case let .image(provider, type):
                    let data = await Self.loadImageData(from: provider, typeIdentifier: type.identifier)
                    attachment = data.flatMap { PhotoAttachment.encoded($0, name: "pasted-image") }
                case let .file(provider, type):
                    guard bridge.fileAttachmentsEnabled, let limits = bridge.attachmentCapabilities else {
                        failed = true
                        continue
                    }
                    if let count = limits.maxAttachments, attachments.count >= count {
                        failed = true
                        continue
                    }
                    attachment = await ComposerPasteItem.file(from: provider, type: type, maxBytes: fileByteAllowance)
                }
                if let attachment, bridge.phase == phase, isCurrent(),
                   bridge.acceptsAttachments(attachments + [attachment]) {
                    attachments.append(attachment)
                    affected.attachmentIDs.append(attachment.id)
                    affected.pastedAttachmentIDs.insert(attachment.id)
                    pasteState.pending?.draft = affected
                } else {
                    failed = true
                }
            }
        }
    }

    private func addPastedPhotos(_ providers: [NSItemProvider]) {
        onUserInteraction?()
        let providers = remainingAttachments.map { Array(providers.prefix($0)) } ?? providers
        guard !providers.isEmpty else { return }

        loadingPhotos += providers.count
        Task { @MainActor in
            var failed = 0
            for provider in providers {
                let imageType = provider.registeredTypeIdentifiers.first {
                    UTType($0)?.conforms(to: .image) == true
                }
                let data: Data?
                if let imageType {
                    data = await Self.loadImageData(from: provider, typeIdentifier: imageType)
                } else {
                    data = nil
                }
                if !add(data.flatMap { PhotoAttachment.encoded($0, name: "pasted-image") }) {
                    failed += 1
                }
                loadingPhotos -= 1
            }
            if failed > 0 {
                attachmentProblem = failed == 1 ? "Could not add a photo" : "Could not add \(failed) photos"
            }
        }
    }

    private static func loadImageData(from provider: NSItemProvider, typeIdentifier: String) async -> Data? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private func addLibraryPhotos(_ picks: [PhotosPickerItem]) {
        let picks = remainingAttachments.map { Array(picks.prefix($0)) } ?? picks
        loadingPhotos += picks.count
        Task { @MainActor in
            var failed = 0
            for item in picks {
                // The compatible encoding gives JPEG for HEIC photos, as Safari's photo picker does.
                let data = try? await item.loadTransferable(type: Data.self)
                if !add(data.flatMap(PhotoAttachment.fromLibrary)) { failed += 1 }
                loadingPhotos -= 1
            }
            if failed > 0 { attachmentProblem = failed == 1 ? "Could not add a photo" : "Could not add \(failed) photos" }
        }
    }

    /// Reads each picked file's own bytes, in the order picked, and stages those Chat accepts.
    private func addFiles(_ urls: [URL]) {
        // fileImporter has no selection limit; picks beyond Chat's count are reported, not dropped silently.
        let dropped = remainingAttachments.map { max(0, urls.count - $0) } ?? 0
        let urls = remainingAttachments.map { Array(urls.prefix($0)) } ?? urls
        loadingPhotos += urls.count
        Task { @MainActor in
            var failed = dropped
            var picked: [ChatHostBridge.Attachment] = []
            for url in urls {
                let attachment = await ComposerPasteItem.file(at: url, maxBytes: fileByteAllowance)
                if let attachment, offersFiles, bridge.acceptsAttachments(attachments + picked + [attachment]) {
                    picked.append(attachment)
                } else {
                    failed += 1
                }
            }
            // Stage the whole pick at once, so Chat is asked about one selection rather than each step.
            attachments.append(contentsOf: picked)
            loadingPhotos -= urls.count
            if failed > 0 { attachmentProblem = failed == 1 ? "Could not add a file" : "Could not add \(failed) files" }
        }
    }

    private var isRetry: Bool {
        guard let outgoing = bridge.outgoing,
              ChatHostBridge.isSameMessage(outgoing, content: draft, attachments: attachments) else { return false }
        switch outgoing.status {
        case .failed, .uncertain, .interrupted: return true
        default: return false
        }
    }

    private var sendTitle: String { isRetry ? "Retry" : "Send" }

    private var notice: String? {
        if let attachmentProblem { return attachmentProblem }
        if let restoreProblem { return restoreProblem }
        guard let outgoing = bridge.outgoing,
              outgoing.content.isEmpty || outgoing.content == draft || draft.hasPrefix(outgoing.content + "\n\n"),
              outgoing.attachments.allSatisfy({ sent in attachments.contains { $0.id == sent.id } }) else { return nil }
        switch outgoing.status {
        case let .failed(reason):
            switch reason {
            case "attachment-unavailable": return "This Chat session can't accept these attachments"
            case "attachment-count-limit": return "Too many attachments for this Chat session"
            case "attachment-byte-limit": return "These attachments exceed this Chat session's limits"
            case "invalid-attachment": return "An attachment could not be prepared"
            default: return "Not sent"
            }
        default: return nil
        }
    }

    private func restoreDraft(_ outgoing: ChatHostBridge.Outgoing) {
        // Give the words back so the user can retry or edit them, ahead of anything
        // typed since, so nothing is lost.
        draft = ChatHostBridge.draft(draft, restoring: outgoing.content)
        let missing = outgoing.attachments.filter { sent in !attachments.contains { $0.id == sent.id } }
        attachments = missing + attachments
    }

    /// Edit and resend on a failed turn in Chat: the prompt comes back as a draft to edit, and goes
    /// out only when the person taps Send, as a new message.
    private func takeRestore(_ request: ChatHostBridge.RestoreRequest) {
        pasteState = ComposerPasteState()
        bridge.restoreTaken(request)
        let lost = ChatHostBridge.apply(request, draft: &draft, attachments: &attachments) {
            bridge.acceptsAttachments($0)
        }
        restoreProblem = lost ? "Attachments from that message couldn't be restored" : nil
        focused = true
    }

    private func focusChatPage() {
        focused = false
        Task { @MainActor in
            await Task.yield()
            _ = bridge.webView?.becomeFirstResponder()
        }
    }

    private func send() {
        guard canSend else { return }
        // An inline suggestion showing in the field is part of the draft until it is dropped.
        field.input?.dropSuggestion()
        guard canSend else { return }
        onUserInteraction?()
        let text = draft
        let files = attachments
        pasteState = ComposerPasteState()
        draft = ""
        attachments = []
        attachmentProblem = nil
        restoreProblem = nil
        bridge.send(text, attachments: files)
    }
}

extension ChatHostBridge.Connection {
    /// Red: Chat cannot reach the conversation. The dot's details then offer Connect, as they
    /// also do once a reconnect has stalled (`ChatHostBridge.offersConnect`).
    var isDown: Bool {
        switch self {
        case .disconnected, .unsupported, .unauthorized: true
        case .connecting, .connected, .reconnecting: false
        }
    }

    /// Chat's status colors: moss when connected, ochre while connecting, red when it cannot connect.
    var color: Color {
        switch self {
        case .connected: .chatOk
        case .connecting, .reconnecting: .chatCaution
        case .disconnected, .unsupported, .unauthorized: .chatDanger
        }
    }
}

/// The add button's menu. iOS lets PasteButton paste without asking only when, at the tap, the
/// button is fully drawn; drawing the open menu again, as any change to the message field did,
/// fades it in again, and a tap during that fade gets nothing from the clipboard. So the menu is
/// drawn again only when what it offers changes.
private struct AttachmentMenu<Label: View>: View, Equatable {
    /// The Chat the actions add to; a window that shows another agent's Chat draws the menu again.
    let conversation: ObjectIdentifier
    let offersPhotos: Bool
    let offersFiles: Bool
    let canAddAttachment: Bool
    let label: Label
    let onPaste: ([NSItemProvider]) -> Void
    let onLibrary: () -> Void
#if !os(visionOS)
    let onCamera: () -> Void
#endif
    let onFiles: () -> Void

    var body: some View {
        Menu {
            PasteButton(supportedContentTypes: [.image], payloadAction: onPaste)
                .disabled(!offersPhotos)
            Button("Photo Library", systemImage: "photo.on.rectangle", action: onLibrary)
                .disabled(!offersPhotos)
#if !os(visionOS)
            Button("Camera", systemImage: "camera", action: onCamera)
                .disabled(!offersPhotos || !UIImagePickerController.isSourceTypeAvailable(.camera))
#endif
            Button("Files", systemImage: "folder", action: onFiles)
                .disabled(!offersFiles)
        } label: {
            label
        }
#if os(visionOS)
        // A menu's default button there is a tinted capsule wider than its slot in the composer.
        .buttonStyle(.plain)
#endif
        .disabled(!canAddAttachment)
        .accessibilityLabel("Add attachment")
    }

    /// The actions read the message field's current draft and limits when they run, so for the same
    /// Chat a menu drawn earlier stays correct.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.conversation == rhs.conversation && lhs.offersPhotos == rhs.offersPhotos
            && lhs.offersFiles == rhs.offersFiles && lhs.canAddAttachment == rhs.canAddAttachment
    }
}

#if os(visionOS)
/// Presents the message field's popovers from a RealityKit attachment in Immersive.
/// `present` gets the popover and the frame of the button it belongs to, in the coordinate space
/// named `coordinateSpace` that the host sets up.
struct ComposerPopoverHost {
    static let coordinateSpace = "composer-popover-host"

    let present: (_ content: AnyView, _ source: CGRect) -> Void
    let dismiss: () -> Void
}

extension EnvironmentValues {
    @Entry var composerPopoverHost: ComposerPopoverHost?
    /// The most room a popover from the host can take.
    @Entry var composerPopoverRoom = CGSize(width: CGFloat.infinity, height: .infinity)
}

/// The add button's menu choices, for a popover: Paste, the Photo Library and Files, enabled as in
/// the menu. The system photo picker cannot be presented there either, so Photo Library shows it in
/// the popover. Files opens the system file picker, which the Immersive Space does present.
private struct AttachmentOptions: View {
    @Binding var libraryPicks: [PhotosPickerItem]
    let maxSelectionCount: Int?
    let offersPhotos: Bool
    let offersFiles: Bool
    let onPaste: ([NSItemProvider]) -> Void
    let onFiles: () -> Void
    @State private var showingLibrary = false
    @Environment(\.composerPopoverRoom) private var room

    var body: some View {
        if showingLibrary {
            PhotosPicker(
                selection: $libraryPicks,
                maxSelectionCount: maxSelectionCount,
                selectionBehavior: .ordered,
                matching: .images,
                preferredItemEncoding: .compatible
            ) {
                Label("Photo Library", systemImage: "photo.on.rectangle")
            }
            .photosPickerStyle(.inline)
            .frame(width: min(560, room.width), height: min(520, room.height))
            .pressedInUITests(as: "Inline Photo Library") {}
        } else {
            VStack(alignment: .leading, spacing: 8) {
                PasteButton(supportedContentTypes: [.image], payloadAction: onPaste)
                    .disabled(!offersPhotos)
                Button("Photo Library", systemImage: "photo.on.rectangle", action: showLibrary)
                    .disabled(!offersPhotos)
                    .pressedInUITests(as: "Popover Photo Library", showLibrary)
                Button("Files", systemImage: "folder", action: onFiles)
                    .disabled(!offersFiles)
            }
            .padding()
        }
    }

    private func showLibrary() {
        if offersPhotos { showingLibrary = true }
    }
}
#endif

/// The details Chat's status popup shows, as far as Chat shares them with Tuner.
private struct ConnectionDetails: View {
    let bridge: ChatHostBridge
    let agent: Agent?
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(bridge.connection.label).font(TunerTypography.title)
            } icon: {
                Circle().fill(bridge.connection.color).frame(width: 11.5, height: 11.5)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                row("Gateway", bridge.gatewayOrigin)
                row("Session", bridge.sessionKey)
                row("Agent", bridge.agentName)
                GridRow {
                    Text("Harness").foregroundStyle(Color.nordicSecondaryText)
                    HStack(spacing: 5) {
                        if let maker = agent?.harnessMaker {
                            HarnessMakerLogo(maker: maker, size: 13, relativeTo: .callout)
                        }
                        Text(agent?.harness ?? "Unavailable").textSelection(.enabled)
                    }
                }
                row("Model", agent?.model)
                row("Effort", agent?.effort)
            }
            .font(TunerTypography.compactBody)
            if bridge.offersConnect {
                Button("Connect", systemImage: "arrow.clockwise", action: connect)
                #if os(visionOS)
                .pressedInUITests(as: "Popover Connect", connect)
                #endif
                .tunerProminentButtonStyle()
                .tint(Color.chatAccent)
            }
        }
        .foregroundStyle(Color.nordicText)
        .padding()
        .frame(idealWidth: 320)
    }

    private func connect() {
        dismiss()
        bridge.reconnect()
    }

    private func row(_ name: String, _ value: String?) -> some View {
        GridRow {
            Text(name).foregroundStyle(Color.nordicSecondaryText)
            Text(value ?? "Unavailable").textSelection(.enabled)
        }
    }
}

private struct AssessmentTrigger: Equatable {
    let ids: [UUID]
    let phase: ChatHostBridge.Phase
    let enabled: Bool
}

/// Photos and files waiting to be sent with the message, each removable before Send.
private struct DraftAttachmentStrip: View {
    @Binding var attachments: [ChatHostBridge.Attachment]
    let loading: Int
    var wontReach: (UUID) -> String? = { _ in nil }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    DraftAttachmentThumbnail(attachment: attachment, wontReach: wontReach(attachment.id) != nil) {
                        attachments.removeAll { $0.id == attachment.id }
                    }
                }
                ForEach(0..<loading, id: \.self) { _ in
                    ProgressView()
                        .frame(width: DraftAttachmentThumbnail.size, height: DraftAttachmentThumbnail.size)
                        .accessibilityLabel("Adding attachment")
                }
            }
            .padding(8)
        }
        .scrollIndicators(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .tunerGlass(in: .rect(cornerRadius: 20, style: .continuous))
        .accessibilityLabel("Attachments in this draft")
    }
}

private struct DraftAttachmentThumbnail: View {
    static let size: CGFloat = 56
    let attachment: ChatHostBridge.Attachment
    var wontReach = false
    let remove: () -> Void
    @State private var image: UIImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color.nordicSecondaryText.opacity(0.15)
                        .overlay {
                            if attachment.mimeType != "image/jpeg" && attachment.mimeType != "image/png" {
                                VStack(spacing: 3) {
                                    Image(systemName: "doc")
                                    Text(verbatim: attachment.filename).lineLimit(1).truncationMode(.middle)
                                }
                                .font(.caption2)
                                .padding(4)
                                .accessibilityLabel(attachment.filename)
                            }
                        }
                }
            }
            .frame(width: Self.size, height: Self.size)
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .overlay {
                if wontReach {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.chatDanger, lineWidth: 2)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if wontReach {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.chatDanger)
                        .padding(4)
                        .accessibilityLabel("Won't reach the agent")
                }
            }

            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, Color.black.opacity(0.6))
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: -6)
            .accessibilityLabel("Remove \(attachment.filename)")
        }
        .padding(.top, 6)
        .padding(.trailing, 6)
        .task(id: attachment.id) {
            guard attachment.mimeType == "image/jpeg" || attachment.mimeType == "image/png" else { return }
            let data = attachment.data
            let side = Self.size * displayScale
            image = await Task.detached {
                UIImage(data: data)?.preparingThumbnail(of: CGSize(width: side, height: side))
            }.value
        }
    }
}

/// Turns a photo from the library, camera or system paste action into the JPEG or PNG bytes Tuner
/// hands to Chat. Chat then prepares them exactly as it does a photo picked in its own composer.
enum PhotoAttachment {
    static func fromLibrary(_ data: Data) -> ChatHostBridge.Attachment? {
        encoded(data, name: "photo")
    }

    static func fromCamera(_ image: UIImage) -> ChatHostBridge.Attachment? {
        guard let data = image.jpegData(compressionQuality: 0.9) else { return nil }
        return ChatHostBridge.Attachment(filename: filename("camera", "jpg"), mimeType: "image/jpeg", data: data)
    }

    /// JPEG and PNG pass through unchanged; any other image format is re-encoded as JPEG,
    /// keeping its orientation.
    static func encoded(_ data: Data, name: String) -> ChatHostBridge.Attachment? {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) {
            return ChatHostBridge.Attachment(filename: filename(name, "jpg"), mimeType: "image/jpeg", data: data)
        }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return ChatHostBridge.Attachment(filename: filename(name, "png"), mimeType: "image/png", data: data)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImageFromSource(destination, source, 0,
                                             [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return ChatHostBridge.Attachment(filename: filename(name, "jpg"), mimeType: "image/jpeg", data: output as Data)
    }

    private static func filename(_ name: String, _ ext: String) -> String {
        "\(name)-\(Int(Date().timeIntervalSince1970 * 1000)).\(ext)"
    }
}

#if !os(visionOS)
/// The system camera, returning the captured photo or nil when the user cancels.
private struct CameraCapture: UIViewControllerRepresentable {
    let finish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let finish: (UIImage?) -> Void
        init(finish: @escaping (UIImage?) -> Void) { self.finish = finish }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            finish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
    }
}
#endif

/// In-memory paste state is owned by the same view that owns the agent's draft.
struct ComposerPasteState {
    struct Pending {
        let id = UUID()
        var draft: ComposerPasteDraft
        var hadAnotherPaste = false
    }

    var pending: Pending?
    var issue: ComposerPasteDraft?

    var isEmpty: Bool { pending == nil && issue == nil }

    func isCurrent(_ id: UUID, text: String, attachments: [ChatHostBridge.Attachment]) -> Bool {
        guard let pending, pending.id == id else { return false }
        return pending.draft.stillTargets(text, attachments: attachments)
    }

    mutating func complete(_ id: UUID, text: String, attachments: [ChatHostBridge.Attachment], failed: Bool) {
        guard let pending, pending.id == id else { return }
        defer { self.pending = nil }
        if (failed || pending.hadAnotherPaste), pending.draft.stillTargets(text, attachments: attachments) {
            issue = pending.draft
        }
    }
}

struct ComposerPasteDraft {
    var text: String
    var attachmentIDs: [UUID]
    var pastedAttachmentIDs: Set<UUID> = []

    init(text: String, attachments: [ChatHostBridge.Attachment]) {
        self.text = text
        attachmentIDs = attachments.map(\.id)
    }

    /// Previously staged files alone do not tie a new prompt to this paste.
    func affects(_ draft: String, attachments: [ChatHostBridge.Attachment]) -> Bool {
        attachments.contains { pastedAttachmentIDs.contains($0.id) }
            || (!text.isEmpty && text == draft)
            || (text.isEmpty && !attachmentIDs.isEmpty && stillTargets(draft, attachments: attachments))
    }

    func stillTargets(_ draft: String, attachments: [ChatHostBridge.Attachment]) -> Bool {
        text == draft && attachmentIDs == attachments.map(\.id)
    }
}

/// Only a user-initiated Paste reads providers. A normal text paste stays with UIKit.
struct ComposerPasteInput: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let field: Field
    let isHidden: Bool
    let onPaste: ([ComposerPasteItem], @escaping (String) -> Bool) -> Void
    var onUserInteraction: (() -> Void)? = nil
    /// Return on a hardware keyboard with no modifier, as in Chat's own composer.
    var onReturn: (() -> Void)? = nil

    /// Gives Send the text view, to drop an inline suggestion from it.
    @MainActor final class Field {
        fileprivate(set) weak var input: Input?
    }

    func makeUIView(context: Context) -> Input {
        let view = Input()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textColor = UIColor(resource: .nordicText)
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityIdentifier = "Message"
        return view
    }

    func updateUIView(_ view: Input, context: Context) {
        context.coordinator.parent = self
        field.input = view
        view.onPaste = onPaste
        view.onReturn = onReturn
        view.isHidden = isHidden
        view.accessibilityElementsHidden = isHidden
        if view.text != text {
            let selection = view.selectedRange
            let length = (text as NSString).length
            view.text = text
            let start = min(selection.location, length)
            view.selectedRange = NSRange(location: start, length: min(selection.length, length - start))
        }
        let shouldFocus = focused && !isHidden
        if shouldFocus && !view.isFirstResponder {
            view.becomeFirstResponder()
        } else if !shouldFocus && view.isFirstResponder {
            view.resignFirstResponder()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Input, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let line = uiView.font?.lineHeight ?? 20
        let maximum = ceil(6 * line)
        uiView.isScrollEnabled = height > maximum
        return CGSize(width: width, height: min(maximum, max(ceil(line), height)))
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerPasteInput
        init(parent: ComposerPasteInput) { self.parent = parent }
        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            textView.invalidateIntrinsicContentSize()
            parent.onUserInteraction?()
        }
        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.focused { parent.focused = true }
            parent.onUserInteraction?()
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.focused { parent.focused = false }
        }
    }

    final class Input: UITextView {
        var onPaste: (([ComposerPasteItem], @escaping (String) -> Bool) -> Void)?
        var onReturn: (() -> Void)?
        private var handledPresses = Set<UIPress>()
        private var marksSuggestion = false

        // UIKit shows an inline suggestion as marked text, as it does text being composed with an
        // input method. A suggestion has the caret at its start and no underline; composed text is
        // underlined wherever its caret is.
        override func setAttributedMarkedText(_ markedText: NSAttributedString?, selectedRange: NSRange) {
            marksSuggestion = markedText.map {
                $0.length > 0 && selectedRange == NSRange(location: 0, length: 0)
                    && $0.attribute(.underlineStyle, at: 0, effectiveRange: nil) == nil
            } ?? false
            super.setAttributedMarkedText(markedText, selectedRange: selectedRange)
        }

        // Hardware keys arrive here; the on-screen keyboard's Return still types a newline.
        // Return sends, Shift+Return and Control+Return start a new line, and Return while
        // composing with an input method, or with Option or Command, stays with UIKit. An inline
        // suggestion is dropped first, so only what was typed is sent or kept.
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let handled = presses.filter(handleReturn)
            handledPresses.formUnion(handled)
            let rest = presses.subtracting(handled)
            if !rest.isEmpty { super.pressesBegan(rest, with: event) }
        }

        override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = presses.subtracting(handledPresses)
            if !rest.isEmpty { super.pressesChanged(rest, with: event) }
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = presses.subtracting(handledPresses)
            handledPresses.subtract(presses)
            if !rest.isEmpty { super.pressesEnded(rest, with: event) }
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let rest = presses.subtracting(handledPresses)
            handledPresses.subtract(presses)
            if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
        }

        private func handleReturn(_ press: UIPress) -> Bool {
            guard let key = press.key, key.keyCode == .keyboardReturnOrEnter,
                  markedTextRange == nil || marksSuggestion else { return false }
            switch key.modifierFlags.intersection([.shift, .control, .alternate, .command]) {
            case []:
                guard let onReturn else { return false }
                onReturn()
            case .shift, .control:
                dropSuggestion()
                insertText("\n")
            default:
                return false
            }
            return true
        }

        func dropSuggestion() {
            guard marksSuggestion, let suggestion = markedTextRange else { return }
            // Dismissing a prediction is not a user edit. Undo should only remove the newline.
            let undo = undoManager
            undo?.disableUndoRegistration()
            defer { undo?.enableUndoRegistration() }
            replace(suggestion, withText: "")
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), isEditable, UIPasteboard.general.types.contains(where: {
                guard let type = UTType($0) else { return false }
                return type == .fileURL || type == .data || type.conforms(to: .image)
                    || ComposerPasteItem.isOrdinaryType(type)
            }) { return true }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            if !pasteFiles(from: UIPasteboard.general.itemProviders) {
                super.paste(sender)
            }
        }

        func pasteFiles(from providers: [NSItemProvider]) -> Bool {
            let items = providers.compactMap(ComposerPasteItem.init)
            let hasAttachment = items.contains { item in
                switch item {
                case .file: return true
                case let .image(provider, _):
                    // Apps can offer a picture of copied text alongside its text representation.
                    // Keep that paste with UIKit so the text is inserted instead of attaching it.
                    return !provider.registeredTypeIdentifiers.contains {
                        guard let type = UTType($0) else { return false }
                        return type.conforms(to: .text) || type.conforms(to: .url)
                    }
                case .text: return false
                }
            }
            guard hasAttachment, let onPaste else { return false }
            let selection = selectedRange
            let original = text
            onPaste(items) { [weak self] plainText in
                guard let self, text == original, selection.location != NSNotFound,
                      NSMaxRange(selection) <= textStorage.length else { return false }
                if isFirstResponder {
                    selectedRange = selection
                    insertText(plainText)
                } else {
                    // The same draft can finish a paste after UIKit dismisses the keyboard.
                    textStorage.replaceCharacters(in: selection, with: plainText)
                    selectedRange = NSRange(location: selection.location + plainText.utf16.count, length: 0)
                    delegate?.textViewDidChange?(self)
                }
                return true
            }
            return true
        }
    }
}

@MainActor
enum ComposerPasteItem {
    case file(NSItemProvider, UTType)
    case image(NSItemProvider, UTType)
    case text(NSItemProvider)

    init?(_ provider: NSItemProvider) {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        let nameType = provider.suggestedName.flatMap { name in
            UTType(filenameExtension: (name as NSString).pathExtension)
        }
        // Copied text, links and rich text also carry data-only forms such as a web archive or
        // attributed string. They paste as text unless the provider's name says it is a document.
        let offersText = types.contains { $0.conforms(to: .text) || $0.conforms(to: .url) }
        let isDocument = !offersText || nameType.map { named in
            types.contains { registered in
                ![UTType.item, .content, .data, .compositeContent].contains(registered)
                    && (registered.conforms(to: named) || named.conforms(to: registered)
                        || (registered.conforms(to: .plainText) && named.conforms(to: .plainText)))
            }
        } == true
        if types.contains(.fileURL) {
            self = .file(provider, .fileURL)
        } else if isDocument, let type = types.first(where: Self.isOrdinaryType) {
            self = .file(provider, type)
        } else if let type = types.first(where: { $0.conforms(to: .image) }) {
            self = .image(provider, type)
        } else if isDocument, let named = nameType, named.conforms(to: .text),
                  let type = types.first(where: { $0.conforms(to: .text) }) {
            self = .file(provider, type)
        } else if isDocument, provider.suggestedName != nil, types.contains(.data) {
            self = .file(provider, .data)
        } else if types.contains(where: { $0.conforms(to: .text) }) {
            self = .text(provider)
        } else {
            return nil
        }
    }

    var isFile: Bool {
        if case .file = self { return true }
        return false
    }

    static func isOrdinaryType(_ type: UTType) -> Bool {
        type != .data && type != .content && type.conforms(to: .data)
            && !type.conforms(to: .image) && !type.conforms(to: .text)
            && !type.conforms(to: .url)
    }

    static func plainText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                continuation.resume(returning: (value as? NSString).map { $0 as String })
            }
        }
    }

    static func file(from provider: NSItemProvider, type: UTType,
                     maxBytes: Int?) async -> ChatHostBridge.Attachment? {
        let suggestedName = provider.suggestedName
        let typeID = type.identifier
        let result: ReadableFile? = await withCheckedContinuation { continuation in
            if type == .fileURL {
                provider.loadItem(forTypeIdentifier: typeID, options: nil) { value, _ in
                    let url = value as? URL
                        ?? (value as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    continuation.resume(returning: url.flatMap {
                        readFile($0, suggestedName: nil, typeID: nil, maxBytes: maxBytes)
                    })
                }
            } else {
                provider.loadFileRepresentation(forTypeIdentifier: typeID) { url, _ in
                    continuation.resume(returning: url.flatMap {
                        readFile($0, suggestedName: suggestedName, typeID: typeID, maxBytes: maxBytes)
                    })
                }
            }
        }
        return result.map { .init(filename: $0.filename, mimeType: $0.mimeType, data: $0.data) }
    }

    /// A file chosen in the Files picker, read as its original bytes.
    static func file(at url: URL, maxBytes: Int?) async -> ChatHostBridge.Attachment? {
        let result = await Task.detached { readFile(url, suggestedName: nil, typeID: nil, maxBytes: maxBytes) }.value
        return result.map { .init(filename: $0.filename, mimeType: $0.mimeType, data: $0.data) }
    }

    private struct ReadableFile: Sendable {
        var filename: String
        var mimeType: String
        var data: Data
    }

    private nonisolated static func readFile(_ url: URL, suggestedName: String?, typeID: String?,
                                             maxBytes: Int?) -> ReadableFile? {
        guard url.isFileURL else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0,
              maxBytes.map({ size <= $0 }) ?? true,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        let filename = suggestedName.map { ($0 as NSString).lastPathComponent } ?? url.lastPathComponent
        let nameType = UTType(filenameExtension: (filename as NSString).pathExtension)
        let providedType = typeID.flatMap { UTType($0) }
        let mime = nameType?.preferredMIMEType ?? providedType?.preferredMIMEType
            ?? values.contentType?.preferredMIMEType ?? "application/octet-stream"
        guard size < Int.max else { return nil }
        let data = try? file.read(upToCount: size + 1)
        guard let data, data.count == size, !filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return ReadableFile(filename: filename, mimeType: mime, data: data)
    }
}
