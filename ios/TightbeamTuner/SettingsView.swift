import SwiftUI
#if os(visionOS)
import UIKit
#endif

struct SettingsView: View {
    let store: TunerStore
    @Binding var showing: Bool
#if os(visionOS)
    /// Whether the window Settings is in draws its tabs, as in the Immersive Space. Anywhere else they
    /// sit along the leading edge of the sheet.
    var windowDrawsTabs = false
    var scalingHeadPreview: WindowScalingHeadPreview?
    @State private var copiedSettings = false
    @State private var copiedKeyboardTrace = false
    @AppStorage(VisionSettingsTab.defaultsKey) private var tab = VisionSettingsTab.general
#endif
    @State private var draft = Connection()
    @State private var connectionError: String?
    /// A new device is asked only for the Chat server, unless that doesn't say the rest.
    @State private var asksForAll = false
    @State private var connecting: Task<Void, Never>?
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("maxRecents") private var maxRecents = 10

#if os(visionOS)
    var body: some View {
        HStack(spacing: VisionSettingsTabStrip.gap) {
            if !windowDrawsTabs {
                VisionSettingsTabStrip()
                    .frame(width: VisionSettingsTabStrip.width, alignment: .leading)
                    .padding(.leading, VisionSettingsTabStrip.gap)
                    .zIndex(1)
            }
            // Each tab opens at its top, with nothing left pushed from another.
            page(tab.title) { sections(of: tab) }
                .id(tab)
        }
        .onAppear {
            startDraft()
            // Nothing else can be used before there is a connection.
            if !store.connection.isComplete { tab = .general }
        }
        .onDisappear { connecting?.cancel() }
        .playsSoundPreviews()
    }

    /// What each tab holds. A new setting goes in the tab of its kind.
    @ViewBuilder
    private func sections(of tab: VisionSettingsTab) -> some View {
        switch tab {
        case .general:
            copySettings
            keyboardTrace
            // Once Tuner is connected, what is changed often comes before the connection.
            if store.connection.isComplete {
                appearanceSettings
                connectionSettings
            } else {
                connectionSettings
                appearanceSettings
            }
            about
        case .sounds:
            SoundVolumeSection()
        case .flames:
            FlameSettingsSection()
        case .gestures:
            VisionTurntableSettingsSection()
            VisionRowSettingsSection()
        case .safeArea:
            IndicatorAppearanceSettingsSection()
            SafeAreaSettingsSection()
        case .following:
            VisionFollowSettingsSection()
        case .windowScaling:
            VisionEdgeScalingSection(headPreview: scalingHeadPreview)
        }
    }

    private var keyboardTrace: some View {
        Section("Keyboard diagnostic") {
            if KeyboardTrace.shared.isRecording {
                Button("Stop and Copy Keyboard Trace", systemImage: "document.on.document") {
                    KeyboardTrace.shared.stopAndCopy()
                    copiedKeyboardTrace = true
                }
            } else {
                Button("Start Keyboard Trace") {
                    copiedKeyboardTrace = false
                    KeyboardTrace.shared.start()
                }
            }
            if copiedKeyboardTrace {
                Text("Keyboard trace copied to clipboard")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var copySettings: some View {
        Section {
            Button("Copy Settings", systemImage: "document.on.document") {
                UIPasteboard.general.string = VisionSettingsExport.text(
                    appearance: appearance, connection: store.connection
                )
                copiedSettings = true
            }
            if copiedSettings {
                Text("Settings copied to clipboard")
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { copiedSettings = false }
    }
#else
    var body: some View {
        page("Tightbeam Tuner") {
            connectionSettings
            appearanceSettings
            agentListSettings
            about
        }
        .onDisappear { connecting?.cancel() }
    }
#endif

    /// A list of settings, with the buttons that close Settings.
    private func page(_ title: String, @ViewBuilder sections: () -> some View) -> some View {
        NavigationStack {
            settingsForm(sections())
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if store.connection.isComplete {
                        Button("Cancel") { showing = false }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(connecting == nil ? "Save and connect" : "Connecting…") {
                        connectionError = nil
                        connecting = Task {
                            do {
                                try await store.connect(to: draft)
                                // Already closed, and perhaps opened again since.
                                if !Task.isCancelled { showing = false }
                            } catch {
                                if error as? ChatServerError == .incomplete { asksForAll = true }
                                connectionError = error.localizedDescription
#if os(visionOS)
                                // Where the error shows.
                                if !Task.isCancelled { tab = .general }
#endif
                            }
                            connecting = nil
                        }
                    }
                    .disabled(draft.origin(draft.chatServer) == nil || connecting != nil)
                }
            }
#if !os(visionOS)
            .onAppear(perform: startDraft)
#endif
        }
    }

    @ViewBuilder
    private func settingsForm<Sections: View>(_ sections: Sections) -> some View {
#if DEBUG && os(visionOS)
        if let slider = ProcessInfo.processInfo.environment["TUNER_UITEST_SETTINGS_SLIDER"] {
            ScrollViewReader { proxy in
                form(sections).task {
                    await Task.yield()
                    proxy.scrollTo(slider, anchor: .top)
                }
            }
        } else {
            form(sections)
        }
#else
        form(sections)
#endif
    }

    private func form<Sections: View>(_ sections: Sections) -> some View {
        Form {
            Group { sections }
                .listRowBackground(Color.nordicSurface)
        }
        .nordicListStyle()
    }

    private func startDraft() {
        draft = store.connection
        asksForAll = store.connection.isComplete
    }

    private var connectionSettings: some View {
        ConnectionSettingsSection(draft: $draft, asksForAll: asksForAll, error: connectionError)
    }

    private var about: some View {
        Section("About") {
            LabeledContent("Version", value: ReleaseNotes.currentVersion)
            if let compatibility = ReleaseNotes.currentCompatibilityStatement {
                LabeledContent("Compatibility", value: compatibility)
            }
            NavigationLink("Release Notes") { ReleaseNotesView() }
        }
    }

    private var appearanceSettings: some View {
        Section("Appearance") {
            Picker("Theme", selection: $appearance) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
#if os(visionOS)
            // The menu a picker opens is not presented in the Immersive Space.
            .pickerStyle(.segmented)
#endif
        }
    }

#if !os(visionOS)
    private var agentListSettings: some View {
        Section {
            Stepper(value: $maxRecents, in: 0...TunerStore.storedRecents) {
                LabeledContent("Recent agents", value: maxRecents == 0 ? "Off" : "\(maxRecents)")
            }
        } header: {
            Text("Agent list")
        } footer: {
            Text("How many recently opened agents appear above the agent tree.")
        }
    }
#endif
}

#if os(visionOS)
/// One text block in Settings tab order, with numbers in the units the preferences use.
private enum VisionSettingsExport {
    static func text(appearance: String, connection: Connection) -> String {
        let defaults = UserDefaults.standard
        let volumes = SoundVolumes(defaults: defaults)

        func value(_ key: String, fallback: Double) -> Double {
            defaults.object(forKey: key) == nil ? fallback : defaults.double(forKey: key)
        }

        func follow(_ spring: ImmersiveFollowSpring) -> String {
            "\(spring.title): \(spring.stiffness(in: defaults)) rad/s"
        }

        let theme = switch appearance {
        case "light": "Light"
        case "dark": "Dark"
        default: "System"
        }

        return VisionSettingsTab.allCases.map { tab in
            let lines: [String]
            switch tab {
            case .general:
                lines = [
                    "Theme: \(theme)",
                    "Device connection (saved)",
                    "  Chat server URL: \(connection.origin(connection.chatServer)?.absoluteString ?? "Not set")",
                    "  Gateway URL: \(connection.origin(connection.gateway, allowHTTP: true)?.absoluteString ?? "Not set")",
                    "  Tightbeam user: \(connection.tightbeamUser.isEmpty ? "Not set" : connection.tightbeamUser)",
                ]
            case .sounds:
                lines = ["Master: \(volumes.master)×"] + TunerSound.allCases.map { sound in
                    "\(sound.title): \(volumes.volume(of: sound))×"
                }
            case .flames:
                lines = FlameSetting.allCases.map { setting in
                    let unit = setting == .distance ? " pt" : "×"
                    return "\(setting.title): \(value(setting.key, fallback: setting.defaultValue))\(unit)"
                }
            case .gestures:
                lines = [follow(.turntable)] + ImmersiveRowSetting.allCases.map { setting in
                    let unit = switch setting {
                    case .height: "m relative to eye level"
                    case .force: "rad/s"
                    case .hold: "s"
                    }
                    return "\(setting.title): \(setting.value(in: defaults)) \(unit)"
                }
            case .safeArea:
                lines = IndicatorAppearanceAxis.allCases.map { axis in
                    "\(axis.title): \(axis.angle(in: defaults))°"
                } + ViewSafeArea.Edge.allCases.map { edge in
                    "\(edge.title): \(value(edge.defaultsKey, fallback: edge.defaultAngle))°"
                }
            case .following:
                let idleDelay = value(AgentBarIdleDelay.key, fallback: AgentBarIdleDelay.defaultValue)
                lines = ["Agent bar idle delay: \(idleDelay) s"]
                    + ImmersiveFollowSpring.allCases.filter { $0 != .turntable }.map(follow)
                    + HeadStabilitySetting.allCases.map { "\($0.title): \($0.degrees(in: defaults).formatted())°" }
                    + ["\(ForwardHysteresisSetting.title): \(ForwardHysteresisSetting.seconds(in: defaults).formatted()) s"]
            case .windowScaling:
                func scalingValue(_ setting: ImmersiveEdgeSetting, multiplier: Float = 1) -> String {
                    (setting.value(in: defaults) * multiplier).formatted(
                        .number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US_POSIX"))
                    )
                }
                lines = [
                    "Sideways keep full size for: \(scalingValue(.sidewaysZone))°",
                    "Sideways ease into shrinking over: \(scalingValue(.sidewaysRamp))°",
                    "Sideways shrink sooner or later: \(scalingValue(.sidewaysShape))",
                    "Sideways size at a 90° turn: \(scalingValue(.sidewaysEndpoint))%",
                    "Up and down keep full size for: \(scalingValue(.upDownZone))°",
                    "Up and down ease into shrinking over: \(scalingValue(.upDownRamp))°",
                    "Up and down shrink sooner or later: \(scalingValue(.upDownShape))",
                    "Up and down size at a 90° turn: \(scalingValue(.upDownEndpoint))%",
                    "Depth: \(scalingValue(.depthDistance, multiplier: 100)) cm",
                ]
            }
            return ([tab.title] + lines).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}
#endif
