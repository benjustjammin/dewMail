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

    /// Notifications (Dew Mail's own and the server's, marked with their account) from accounts not picked are held
    /// back by the system. On the iPhone this runs in the Intents extension, so it works with Dew Mail closed.
    var appContext: FocusFilterAppContext {
        let keys = (accounts ?? []).map(\.id)
        let predicate = keys.isEmpty ? NSPredicate(value: true) : NSPredicate(format: "SELF IN %@", keys)
        return FocusFilterAppContext(notificationFilterPredicate: predicate)
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        // Called when the Focus comes on (with its accounts) and when it goes off (with none), in the app if it's
        // running, else in the extension.
        let keys = (accounts ?? []).map(\.id)
        FocusShared.accounts = keys
        #if DEWMAIL_EXTENSION
        let place = "extension"
        FocusShared.announce()
        #else
        let place = "app"
        MailStore.current?.focusChanged()
        #endif
        FocusShared.log("\(place): Focus filter \(keys.isEmpty ? "off" : keys.joined(separator: ","))")
        await FocusShared.tellServer(keys.isEmpty ? nil : keys, from: place)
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

    /// The Google sign-in account (if signed in on this device) and every other account, as the app last listed them.
    private func all() -> [MailAccountEntity] {
        #if !DEWMAIL_EXTENSION
        // In the app (the Mac's filter always runs there): straight from the accounts.
        var found: [MailAccountEntity] = []
        if let main = UserDefaults.standard.string(forKey: "accountEmail") { found.append(MailAccountEntity(id: "main", name: main)) }
        found += AccountList.load().map { MailAccountEntity(id: $0.id, name: $0.email) }
        if !found.isEmpty { return found }
        #endif
        return FocusShared.choices.map { MailAccountEntity(id: $0.id, name: $0.name) }
    }
}
