import AppIntents
import Foundation

/// A Focus filter (Settings › Focus › a Focus › Add Filter › Dew Mail): while that Focus is on, Dew Mail shows only
/// the accounts picked (a Work Focus with just the work account), and new-mail notifications from the others stay
/// quiet. With no accounts picked, everything shows.
struct AccountsFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Mail Accounts"
    static let description: IntentDescription? = "Show only these accounts' mail, and only their notifications, while this Focus is on."

    @Parameter(title: "Accounts")
    var accounts: [MailAccountEntity]?

    var displayRepresentation: DisplayRepresentation {
        let names = (accounts ?? []).map(\.name)
        return DisplayRepresentation(title: names.isEmpty ? "All accounts" : "\(names.joined(separator: ", "))")
    }

    /// Notifications (Dew Mail's own, marked with their account) from accounts not picked are held back by the system.
    var appContext: FocusFilterAppContext {
        let keys = (accounts ?? []).map(\.id)
        let predicate = keys.isEmpty ? NSPredicate(value: true) : NSPredicate(format: "SELF IN %@", keys)
        return FocusFilterAppContext(notificationFilterPredicate: predicate)
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        // Called when the Focus comes on (with its accounts) and when it goes off (with none).
        let keys = (accounts ?? []).map(\.id)
        if keys.isEmpty {
            UserDefaults.standard.removeObject(forKey: "focusAccounts")
        } else {
            UserDefaults.standard.set(keys, forKey: "focusAccounts")
        }
        MailStore.current?.focusChanged()
        return .result()
    }
}

/// An account, as a Focus filter lists it.
struct MailAccountEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mail Account"
    static let defaultQuery = MailAccountQuery()

    /// The account's focus key: "main" for the Google sign-in account, else its ID.
    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct MailAccountQuery: EntityQuery {
    func entities(for identifiers: [MailAccountEntity.ID]) async throws -> [MailAccountEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [MailAccountEntity] { all() }

    /// The Google sign-in account (if signed in on this device) and every other account.
    private func all() -> [MailAccountEntity] {
        var found: [MailAccountEntity] = []
        if let main = UserDefaults.standard.string(forKey: "accountEmail") { found.append(MailAccountEntity(id: "main", name: main)) }
        found += AccountList.load().map { MailAccountEntity(id: $0.id, name: $0.email) }
        return found
    }
}
