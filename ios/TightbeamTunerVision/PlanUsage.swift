import Foundation
import SwiftUI

/// How much of each provider account's plan the gateway last saw used, and which account each
/// harness runs on, host by host.
struct PlanUsage: Equatable, Sendable {
    struct Account: Decodable, Equatable, Sendable {
        let id: String
        let harness: String
        let host: String
        /// Whether chats on this harness and host run on this account now.
        let serving: Bool
    }

    /// One of an account's limits, such as its weekly one.
    struct Limit: Decodable, Equatable, Sendable {
        let usedPercent: Double
        /// Milliseconds since 1970.
        let resetsAt: Double?
        /// Set when the limit counts only one model's use, such as "Fable".
        let model: String?
    }

    var accounts: [Account]
    var limits: [String: [Limit]]

    /// The share of its plan, from 0 to 1, that the account `agent` runs on has left, or nil when
    /// that is not known. Of the limits that can stop this chat it is the one with the least left.
    func remaining(for agent: Agent, at now: Date = .now) -> Double? {
        let candidates = accounts.filter { $0.harness == agent.harness && $0.host == agent.host }
        guard let account = candidates.first(where: { $0.id == agent.pinnedAccountID })
            ?? candidates.first(where: \.serving) else { return nil }
        return limits[account.id, default: []]
            // A limit that has reset since it was read says nothing about what is left now.
            .filter { limit in limit.resetsAt.map { $0 / 1000 > now.timeIntervalSince1970 } ?? true }
            .filter { limit in limit.model.map { Self.counts($0, toward: agent.model) } ?? true }
            .map { min(max(1 - $0.usedPercent / 100, 0), 1) }
            .min()
    }

    /// Whether use of `model`, as a chat names it ("claude-fable-5-2"), counts toward a limit on
    /// `limited`, as the provider names it ("Fable").
    private static func counts(_ limited: String, toward model: String?) -> Bool {
        guard let model else { return false }
        return model.lowercased().contains(limited.lowercased().replacingOccurrences(of: " ", with: "-"))
    }

    /// Reads the output of `tightbeam accounts list --json` and `tightbeam capacity --json`.
    init(accountsJSON: Data, capacityJSON: Data) throws {
        struct Accounts: Decodable { let accounts: [Account] }
        struct Capacity: Decodable {
            struct Result: Decodable {
                struct Sample: Decodable { let windows: [Limit] }
                let accountId: String
                let sample: Sample?
            }
            let results: [Result]
        }
        accounts = try JSONDecoder().decode(Accounts.self, from: accountsJSON).accounts
        limits = Dictionary(
            try JSONDecoder().decode(Capacity.self, from: capacityJSON).results
                .map { ($0.accountId, $0.sample?.windows ?? []) },
            uniquingKeysWith: { _, last in last }
        )
    }

    /// Asks the gateway through the same CLI and SSH login as the agent list.
    static func fetch(connection: Connection) async throws -> PlanUsage {
#if DEBUG
        // UI tests serve stand-in readings from the test runner.
        if let base = ProcessInfo.processInfo.environment["TUNER_UITEST_USAGE"].flatMap(URL.init(string:)) {
            return try PlanUsage(
                accountsJSON: await URLSession.shared.data(from: base.appending(path: "accounts")).0,
                capacityJSON: await URLSession.shared.data(from: base.appending(path: "capacity")).0
            )
        }
#endif
        let output = try await SSHRoster.output(of: [
            ["accounts", "list", "--json", "--as-user", connection.tightbeamUser],
            ["capacity", "--json", "--as-user", connection.tightbeamUser],
        ], connection: connection)
        return try PlanUsage(accountsJSON: output[0], capacityJSON: output[1])
    }
}

/// How depleted a plan is, as the pie's color shows it.
enum PlanUsageLevel: Equatable {
    case plenty, low, nearlyOut

    init(remaining: Double) {
        self = remaining > 0.5 ? .plenty : remaining > 0.2 ? .low : .nearlyOut
    }

    var color: Color {
        switch self {
        case .plenty: .chatOk
        case .low: .chatCaution
        case .nearlyOut: .chatDanger
        }
    }
}

/// The small pie at the upper right of a chat window: the filled part is how much plan usage the
/// account the chat runs on has left. Nothing is drawn while that is not known.
struct ChatUsagePie: View {
    let model: VisionAppModel
    let agentID: String

    var body: some View {
        if let remaining = model.planUsageRemaining(for: agentID) {
            UsagePie(remaining: remaining)
        }
    }
}

struct UsagePie: View {
    let remaining: Double
    static let diameter: CGFloat = 30

    var body: some View {
        let color = PlanUsageLevel(remaining: remaining).color
        ZStack {
            Circle().fill(.black.opacity(0.45))
            PieSlice(fraction: remaining).fill(color).padding(5)
            // Keeps its color in view when nothing is left to fill.
            Circle().strokeBorder(color, lineWidth: 2.5)
        }
        .frame(width: Self.diameter, height: Self.diameter)
        // It floats over the room like the title, so it keeps the bright colors in light mode.
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Plan usage left")
        .accessibilityValue(remaining.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityIdentifier("chat-usage-pie")
    }
}

/// A slice from twelve o'clock, clockwise.
private struct PieSlice: Shape {
    let fraction: Double

    func path(in rect: CGRect) -> Path {
        guard fraction < 1 else { return Path(ellipseIn: rect) }
        guard fraction > 0 else { return Path() }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return Path { path in
            path.move(to: center)
            path.addArc(center: center, radius: min(rect.width, rect.height) / 2,
                        startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fraction), clockwise: false)
            path.closeSubpath()
        }
    }
}
