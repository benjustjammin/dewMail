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

    /// The Dew server's address and key (the app copies them here, as the extension can't read iCloud's settings).
    static var server: (host: String, key: String)? {
        get {
            guard let host = defaults.string(forKey: "serverHost"), let key = defaults.string(forKey: "serverKey"),
                  !host.isEmpty, !key.isEmpty else { return nil }
            return (host, key)
        }
        set {
            defaults.set(newValue?.host, forKey: "serverHost")
            defaults.set(newValue?.key, forKey: "serverKey")
        }
    }

    /// Tells the server which accounts the Focus shows (nil: all), so its instant alerts for the others arrive
    /// quietly (in Notification Centre, without a sound or banner) whether or not iOS applies the filter itself.
    /// iPhone only: the server's alerts only go to iPhones.
    static func tellServer(_ accounts: [String]?, from place: String) async {
        #if os(iOS)
        guard let server, let url = URL(string: "https://\(server.host)/v1/focus") else {
            log("\(place): no server to tell")
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer \(server.key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["accounts": (accounts?.isEmpty ?? true) ? NSNull() : accounts as Any])
        let status = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode
        log("\(place): told the server \(accounts?.joined(separator: ",") ?? "all") (\(status.map(String.init) ?? "no answer"))")
        #endif
    }

    /// A short record of Focus changes and who handled them (newest last), to see what ran.
    static func log(_ line: String) {
        var lines = defaults.stringArray(forKey: "focusLog") ?? []
        lines.append("\(Date.now.formatted(.iso8601)) \(line)")
        defaults.set(Array(lines.suffix(60)), forKey: "focusLog")
    }

    /// Tells a running Dew Mail the Focus changed.
    static func announce() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(changedNotification as CFString), nil, nil, true)
    }
}
