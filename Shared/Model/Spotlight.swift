import CoreSpotlight
import UniformTypeIdentifiers

/// Puts your conversations in Spotlight (Mac and iPhone): search for a subject, a name or words from an email, and the
/// result opens it in Dew Mail. It's kept on this device only, like the rest of Spotlight. Conversations in the Bin or
/// Spam are left out; signing out takes everything back out.
@MainActor
final class SpotlightIndex {
    private let index = CSSearchableIndex.default()
    /// What's in the index, by conversation: a fingerprint of what was indexed (0: kept out, in the Bin or Spam), so
    /// each refresh only re-indexes conversations that changed.
    private var indexed: [MailThread.ID: Int] = [:]

    /// Adds or updates the conversations that changed since last time, and takes out ones that went to the Bin or Spam.
    func update(_ threads: [MailThread]) {
        var items: [CSSearchableItem] = []
        var gone: [String] = []
        for thread in threads {
            if thread.isInBin || thread.isSpam {
                if indexed[thread.id] != 0 { gone.append(thread.id); indexed[thread.id] = 0 }
                continue
            }
            var hasher = Hasher()
            hasher.combine(thread.subject)
            hasher.combine(thread.messages.map(\.id))
            hasher.combine(thread.messages.map(\.body))
            let fingerprint = hasher.finalize() | 1   // never 0
            guard indexed[thread.id] != fingerprint else { continue }
            indexed[thread.id] = fingerprint
            items.append(Self.item(thread))
        }
        if !items.isEmpty { index.indexSearchableItems(items) }
        if !gone.isEmpty { index.deleteSearchableItems(withIdentifiers: gone) }
    }

    /// Takes conversations out (deleted for good, or gone from Gmail).
    func remove(_ ids: [MailThread.ID]) {
        guard !ids.isEmpty else { return }
        for id in ids { indexed[id] = 0 }
        index.deleteSearchableItems(withIdentifiers: ids)
    }

    /// Signing out: nothing of the account stays in Spotlight.
    func removeAll() {
        indexed = [:]
        index.deleteAllSearchableItems()
    }

    private static func item(_ thread: MailThread) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .emailMessage)
        let people = thread.messages.map(\.from) + thread.messages.flatMap { $0.to + ($0.cc ?? []) }
        let senders = Array(Set(thread.messages.map(\.from)))
        attributes.title = thread.subject
        attributes.subject = thread.subject
        attributes.displayName = thread.subject
        attributes.contentDescription = "\(thread.correspondent.displayName): \(String(thread.latest.body.prefix(280)))"
        // The words you'd remember: every email's text (the full text once opened, Gmail's snippet before then).
        attributes.textContent = thread.messages.map(\.body).joined(separator: "\n\n")
        attributes.authorNames = senders.map(\.displayName)
        attributes.authorEmailAddresses = senders.map(\.email)
        attributes.recipientEmailAddresses = Array(Set(thread.messages.flatMap { $0.to + ($0.cc ?? []) }.map(\.email)))
        attributes.emailAddresses = Array(Set(people.map(\.email)))
        attributes.contentCreationDate = thread.messages.first?.date
        attributes.contentModificationDate = thread.date
        attributes.lastUsedDate = thread.date
        let item = CSSearchableItem(uniqueIdentifier: thread.id, domainIdentifier: "mail", attributeSet: attributes)
        item.expirationDate = .now.addingTimeInterval(365 * 24 * 3600)   // the default (a month) is too short for mail
        return item
    }
}
