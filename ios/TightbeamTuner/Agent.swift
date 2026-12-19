import Foundation

/// The Chat server's agent list. It holds only active agents.
struct Roster: Decodable {
    let agents: [Agent]
    /// Whether it lacks what newer Chat servers say of each agent: its host and the account it is pinned to.
    let isFromOlderChat: Bool

    private enum CodingKeys: String, CodingKey { case agents }
    private struct Host: Decodable {
        let isGiven: Bool
        private enum CodingKeys: String, CodingKey { case host }
        init(from decoder: Decoder) throws { isGiven = try decoder.container(keyedBy: CodingKeys.self).contains(.host) }
    }

    private struct Row: Decodable {
        let sessionKey, displayName: String
        let parent, archetype, harness, host, model, effort, pinnedAccountId: String?
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isFromOlderChat = try values.decode([Host].self, forKey: .agents).contains { !$0.isGiven }
        agents = try values.decode([Row].self, forKey: .agents).map {
            Agent(id: $0.sessionKey, name: $0.displayName, state: "active", parent: $0.parent, archetype: $0.archetype,
                  harness: $0.harness, host: $0.host, model: $0.model, effort: $0.effort, pinnedAccountID: $0.pinnedAccountId)
        }
    }
}

struct Agent: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let state: String
    let parent: String?
    let archetype: String?
    let harness: String?
    let host: String?
    let model: String?
    let effort: String?
    /// The provider account this agent is pinned to. Others run on whichever account is serving
    /// their harness and host.
    var pinnedAccountID: String?

    private struct Account: Codable {
        let id: String
        let pinned: Bool?
    }

    struct HarnessMaker: Hashable {
        let logo: String
        let name: String
    }

    /// The company that makes the harness the agent runs on now (not its model's maker).
    var harnessMaker: HarnessMaker? {
        switch harness?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "claude": HarnessMaker(logo: "MakerAnthropic", name: "Anthropic")
        case "codex": HarnessMaker(logo: "MakerOpenAI", name: "OpenAI")
        case "antigravity": HarnessMaker(logo: "MakerGoogle", name: "Google")
        case "pi": HarnessMaker(logo: "MakerEarendil", name: "Earendil")
        default: nil
        }
    }

    var rowDescription: String? {
        let archetype = archetype?.trimmingCharacters(in: .whitespacesAndNewlines)
        let runtimeDetails = [model, effort]
            .compactMap { value -> String? in
                guard let value else { return nil }
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            .joined(separator: " ")

        guard let archetype, !archetype.isEmpty else {
            return runtimeDetails.isEmpty ? nil : runtimeDetails
        }
        return runtimeDetails.isEmpty ? archetype : "\(archetype) • \(runtimeDetails)"
    }

    enum CodingKeys: String, CodingKey {
        case id = "sessionKey"
        case name = "displayName"
        case state
        case currentParent
        case topologyParent
        case archetype
        case harness
        case host
        case model
        case effort
        case account
        case thinkingLevel
    }

    init(id: String, name: String, state: String, parent: String?, archetype: String?, harness: String?,
         host: String?, model: String?, effort: String?, pinnedAccountID: String?) {
        self.id = id
        self.name = name
        self.state = state
        self.parent = parent
        self.archetype = archetype
        self.harness = harness
        self.host = host
        self.model = model
        self.effort = effort
        self.pinnedAccountID = pinnedAccountID
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        state = try values.decode(String.self, forKey: .state)
        parent = try values.decodeIfPresent(String.self, forKey: .currentParent)
            ?? values.decodeIfPresent(String.self, forKey: .topologyParent)
        archetype = try values.decodeIfPresent(String.self, forKey: .archetype)
        harness = try? values.decodeIfPresent(String.self, forKey: .harness)
        host = try? values.decodeIfPresent(String.self, forKey: .host)
        model = try? values.decodeIfPresent(String.self, forKey: .model)
        effort = (try? values.decodeIfPresent(String.self, forKey: .effort))
            ?? (try? values.decodeIfPresent(String.self, forKey: .thinkingLevel))
        let account = try? values.decodeIfPresent(Account.self, forKey: .account)
        pinnedAccountID = account?.pinned == true ? account?.id : nil
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(state, forKey: .state)
        try values.encodeIfPresent(parent, forKey: .currentParent)
        try values.encodeIfPresent(archetype, forKey: .archetype)
        try values.encodeIfPresent(harness, forKey: .harness)
        try values.encodeIfPresent(host, forKey: .host)
        try values.encodeIfPresent(model, forKey: .model)
        try values.encodeIfPresent(effort, forKey: .effort)
        try values.encodeIfPresent(pinnedAccountID.map { Account(id: $0, pinned: true) }, forKey: .account)
    }
}
