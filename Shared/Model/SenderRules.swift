import Foundation

/// Senders you've blocked (their emails go straight to the Bin) or muted (they still arrive, but quietly: no
/// notification, and they don't count on the badge). Not Gmail filters: the list is kept on Dew's server, so the Mac,
/// iPhone and Windows share it and the server's new-mail alerts leave these senders out, and each app carries it out
/// with whichever email provider the account is on. A copy stays on the device, and changes made without a connection
/// wait there until the server can be told.
@MainActor @Observable
final class SenderRules {
    enum Rule: String, Codable {
        case block, mute
    }

    /// By address (lower case).
    private(set) var rules: [String: Rule] = [:]
    private let tracker: Tracker

    init(tracker: Tracker) {
        self.tracker = tracker
        if let saved = UserDefaults.standard.dictionary(forKey: "senderRules") as? [String: String] {
            rules = saved.compactMapValues(Rule.init(rawValue:))
        }
    }

    func rule(for address: String) -> Rule? { rules[address.lowercased()] }
    func isBlocked(_ address: String) -> Bool { rule(for: address) == .block }
    func isMuted(_ address: String) -> Bool { rule(for: address) == .mute }

    /// Sorted for Settings.
    var list: [(address: String, rule: Rule)] { rules.map { ($0.key, $0.value) }.sorted { $0.address < $1.address } }

    /// Changes not yet on the server (address → rule, "" for neither).
    private var unsent: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "senderRulesUnsent") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "senderRulesUnsent") }
    }

    /// Blocks or mutes a sender, or neither (nil): here at once, on the server as soon as it can be told.
    func set(_ rule: Rule?, for address: String) {
        let address = address.trimmingCharacters(in: .whitespaces).lowercased()
        guard address.contains("@") else { return }
        rules[address] = rule
        save()
        unsent[address] = rule?.rawValue ?? ""
        Task { await sync() }
    }

    /// Gives the server any changes made here, then takes its list (changes from your other devices).
    func sync() async {
        let waiting = unsent
        if !waiting.isEmpty {
            let body: [String: Any] = ["senders": waiting.map { address, rule -> [String: Any] in
                ["address": address, "rule": rule.isEmpty ? NSNull() : rule]
            }]
            guard await tracker.serverJSON("/v1/senders", body: body) != nil else { return }
            var left = unsent
            for (address, rule) in waiting where left[address] == rule { left[address] = nil }
            unsent = left
        }
        guard let json = await tracker.serverJSON("/v1/senders"), let senders = json["senders"] as? [String: String] else { return }
        var fresh = senders.compactMapValues(Rule.init(rawValue:))
        // Anything changed here meanwhile wins until the server has it.
        for (address, rule) in unsent { fresh[address] = Rule(rawValue: rule) }
        if fresh != rules {
            rules = fresh
            save()
        }
    }

    private func save() {
        UserDefaults.standard.set(rules.mapValues(\.rawValue), forKey: "senderRules")
    }
}
