import Foundation
import Contacts

/// The people you might be writing to, suggested as you type in To, Cc and Bcc: everyone in your email (the people
/// you write to first, then those who write to you, the recent before the long ago) and, if you allow it, your
/// Contacts. No-reply addresses are left out. Kept on this device only.
@MainActor final class People {
    private struct Entry: Codable {
        var name: String
        var email: String
        var score: Double
        var last: Date
    }

    private var entries: [String: Entry] = [:]
    /// Emails already counted, so seeing a conversation again doesn't count it twice.
    private var counted: Set<String> = []
    private var contacts: [Person] = []
    private var contactsLoaded = false
    private var saveTask: Task<Void, Never>?
    /// Sample mode learns nothing and keeps nothing (its people are made up).
    private let keeps: Bool

    private struct Saved: Codable {
        var entries: [String: Entry]
        var counted: [String]
    }

    nonisolated private static var file: URL { URL.cachesDirectory.appending(path: "people.json") }

    init(keeps: Bool) {
        self.keeps = keeps
        if keeps, let data = try? Data(contentsOf: Self.file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            entries = saved.entries
            counted = Set(saved.counted)
        }
    }

    /// Counts the people in these conversations: who you wrote to (more), and who wrote to you.
    func learn(from threads: [MailThread], me: Set<String>) {
        var changed = false
        for thread in threads {
            for message in thread.messages where !counted.contains(message.id) {
                counted.insert(message.id)
                changed = true
                if message.isFromMe || me.contains(message.from.email.lowercased()) {
                    for person in message.to + (message.cc ?? []) { note(person, weight: 3, at: message.date, me: me) }
                } else {
                    note(message.from, weight: 1, at: message.date, me: me)
                }
            }
        }
        if changed { save() }
    }

    /// Someone you've just written to.
    func wroteTo(_ people: [Person], me: Set<String>) {
        for person in people { note(person, weight: 3, at: .now, me: me) }
        save()
    }

    private func note(_ person: Person, weight: Double, at date: Date, me: Set<String>) {
        let key = person.email.lowercased()
        guard key.contains("@"), !me.contains(key), !Self.isNoReply(key) else { return }
        var entry = entries[key] ?? Entry(name: "", email: person.email, score: 0, last: .distantPast)
        entry.score += weight
        if date >= entry.last {
            entry.last = date
            if !person.name.isEmpty, !person.name.contains("@") { entry.name = person.name }
        } else if entry.name.isEmpty, !person.name.contains("@") {
            entry.name = person.name
        }
        entries[key] = entry
    }

    private static func isNoReply(_ email: String) -> Bool {
        let local = email.split(separator: "@").first.map(String.init) ?? email
        return ["noreply", "no-reply", "no_reply", "donotreply", "do-not-reply", "mailer-daemon", "bounce", "notifications",
                "notification", "postmaster"].contains { local.contains($0) }
    }

    /// The best matches for what you've typed (the start of a name, any word in it, or the address), best first.
    func suggestions(for typed: String, excluding: Set<String>, limit: Int = 5) -> [Person] {
        let query = typed.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return [] }
        func matches(_ name: String, _ email: String) -> Bool {
            let name = name.lowercased(), email = email.lowercased()
            return email.hasPrefix(query) || name.hasPrefix(query)
                || name.split(separator: " ").contains { $0.hasPrefix(query) }
                || (email.split(separator: "@").last?.hasPrefix(query) ?? false)
        }
        var scored: [String: (person: Person, score: Double)] = [:]
        for entry in entries.values where matches(entry.name, entry.email) {
            let days = max(Date.now.timeIntervalSince(entry.last) / 86_400, 0)
            let score = entry.score / (1 + days / 60)   // the people you write to now come before old ones
            scored[entry.email.lowercased()] = (Person(name: entry.name, email: entry.email), score)
        }
        for person in contacts where matches(person.name, person.email) {
            let key = person.email.lowercased()
            if var found = scored[key] {
                if found.person.name.isEmpty { found.person.name = person.name }   // Contacts knows their name
                found.score += 0.5
                scored[key] = found
            } else {
                scored[key] = (person, 0.5)
            }
        }
        let left: [(person: Person, score: Double)] = scored.filter { !excluding.contains($0.key) }.map(\.value)
        let best = left.sorted { a, b in a.score != b.score ? a.score > b.score : a.person.displayName < b.person.displayName }
        return best.prefix(limit).map(\.person)
    }

    /// Contacts too: asks the first time you type an address (once), then reads them in the background.
    func useContacts() {
        guard keeps, !contactsLoaded else { return }   // sample mode: made-up people only
        contactsLoaded = true
        let status = CNContactStore.authorizationStatus(for: .contacts)
        Task {
            if status == .notDetermined {
                guard (try? await CNContactStore().requestAccess(for: .contacts)) == true else { return }
            } else if status == .denied || status == .restricted {
                return
            }
            contacts = await Task.detached(priority: .utility) { Self.readContacts() }.value
        }
    }

    nonisolated private static func readContacts() -> [Person] {
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        var people: [Person] = []
        try? CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, _ in
            let name = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            for address in contact.emailAddresses {
                people.append(Person(name: name.isEmpty ? contact.organizationName : name, email: address.value as String))
            }
        }
        return people
    }

    private func save() {
        guard keeps else { return }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            // Keep it small: the 3,000 people you deal with most, and the last 20,000 emails counted.
            var kept = entries
            if kept.count > 3000 {
                kept = Dictionary(uniqueKeysWithValues: kept.sorted { $0.value.score > $1.value.score }.prefix(3000).map { ($0.key, $0.value) })
            }
            let data = try? JSONEncoder().encode(Saved(entries: kept, counted: Array(counted.suffix(20_000))))
            Task.detached(priority: .utility) { try? data?.write(to: Self.file, options: .atomic) }
        }
    }
}
