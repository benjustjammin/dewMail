import Foundation

/// What the Focus filter and the app share. On the iPhone the filter mostly runs in its own small extension (iOS
/// starts it when a Focus comes on or goes off, with Dew Mail closed), so this is kept in the App Group they both
/// see; on the Mac, where the filter runs in the app, in its own settings.
enum FocusShared {
    #if os(iOS)
    static let defaults = UserDefaults(suiteName: "group.com.automate.dewmail") ?? .standard
    #else
    static let defaults = UserDefaults.standard
    #endif

    /// A Darwin notification the extension posts when a Focus changes, so a running Dew Mail updates at once.
    static let changedNotification = "com.automate.dewmail.focusChanged"

    /// The accounts the Focus that's on shows (their focus keys: "main" for the Google sign-in one); nil for all.
    static var accounts: [String]? {
        get { defaults.stringArray(forKey: "focusAccounts") ?? UserDefaults.standard.stringArray(forKey: "focusAccounts") }
        set {
            if let newValue, !newValue.isEmpty {
                defaults.set(newValue, forKey: "focusAccounts")
            } else {
                defaults.removeObject(forKey: "focusAccounts")
            }
            if defaults != .standard { UserDefaults.standard.removeObject(forKey: "focusAccounts") }
        }
    }

    /// The accounts a Focus filter can pick from, as [focus key: address] (the app keeps it up to date; the
    /// extension can't see the accounts list itself).
    static var choices: [(id: String, name: String)] {
        get {
            let pairs = defaults.array(forKey: "focusChoices") as? [[String]] ?? []
            return pairs.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
        }
        set { defaults.set(newValue.map { [$0.id, $0.name] }, forKey: "focusChoices") }
    }

    /// Tells a running Dew Mail the Focus changed.
    static func announce() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(changedNotification as CFString), nil, nil, true)
    }
}
