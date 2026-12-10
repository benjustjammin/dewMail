import Foundation
import SwiftUI

/// A mail account besides the Google Workspace one (which signs in with Google): iCloud, a personal Gmail, or any
/// other IMAP mailbox, signed in with its address and an app password. The list is shared with your other devices
/// through iCloud; the passwords through iCloud Keychain.
struct MailAccount: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        /// `google`: signed in with Google, read and sent through the Gmail API. The others use IMAP and SMTP with an
        /// app password (`gmail` is Gmail that way).
        case google, icloud, gmail, other
        var id: String { rawValue }
        var title: String {
            switch self {
            case .google: "Google"
            case .icloud: "iCloud"
            case .gmail: "Gmail"
            case .other: "Other"
            }
        }
        /// Where to make an app password.
        var passwordHelp: (text: String, url: URL)? {
            switch self {
            case .icloud: ("Make an app-specific password at account.apple.com › Sign-In and Security.",
                           URL(string: "https://account.apple.com/account/manage")!)
            case .gmail: ("Turn on 2-Step Verification, then make an app password at myaccount.google.com/apppasswords.",
                          URL(string: "https://myaccount.google.com/apppasswords")!)
            case .google, .other: nil
            }
        }
    }

    /// Short and random; the start of this account's conversation IDs ("~ab12cd~…").
    var id: String
    var kind: Kind
    var email: String
    /// Your name on emails from it.
    var name: String
    var imapHost: String
    var imapPort: Int
    var smtpHost: String
    var smtpPort: Int
    /// The sign-in name, when it isn't the address.
    var user: String?
    /// Which colour marks it in the unified inbox.
    var colorIndex = 0

    var login: String { user?.isEmpty == false ? user! : email }

    static func new(_ kind: Kind, email: String, name: String) -> MailAccount {
        let id = String((0..<6).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
        switch kind {
        case .icloud:
            // iCloud signs in with the name before @ for @icloud.com, @me.com and @mac.com, but the whole address works too.
            return MailAccount(id: id, kind: kind, email: email, name: name, imapHost: "imap.mail.me.com", imapPort: 993,
                               smtpHost: "smtp.mail.me.com", smtpPort: 587)
        case .gmail, .google:
            return MailAccount(id: id, kind: kind, email: email, name: name, imapHost: "imap.gmail.com", imapPort: 993,
                               smtpHost: "smtp.gmail.com", smtpPort: 465)
        case .other:
            let domain = email.split(separator: "@").last.map(String.init) ?? ""
            return MailAccount(id: id, kind: kind, email: email, name: name, imapHost: "imap." + domain, imapPort: 993,
                               smtpHost: "smtp." + domain, smtpPort: 587)
        }
    }

    /// Whether the sending server files a copy in Sent itself (Gmail does; iCloud and most others don't).
    var serverSavesSent: Bool { kind == .gmail || smtpHost.lowercased().hasSuffix("gmail.com") }

    /// The app password (for Google, its sign-in), from iCloud Keychain.
    var password: String? { AccountKeychain.read(id) }

    var imapLogin: IMAPClient.Login? {
        guard kind != .google else { return nil }
        return password.map { IMAPClient.Login(host: imapHost, port: imapPort, user: login, password: $0) }
    }
    var smtpLogin: MailSMTP.Login? {
        guard kind != .google else { return nil }
        return password.map { MailSMTP.Login(host: smtpHost, port: smtpPort, user: login, password: $0) }
    }

    /// The colours an account can have (new ones are added at the end, so saved choices keep theirs).
    static let palette: [Color] = [.blue, .orange, .purple, .green, .pink, .teal, .indigo, .brown, .red, .yellow, .mint, .gray]
    static let paletteNames = ["Blue", "Orange", "Purple", "Green", "Pink", "Teal", "Indigo", "Brown", "Red", "Yellow", "Mint", "Grey"]
    var color: Color { Self.palette[colorIndex % Self.palette.count] }

    /// The main (Google sign-in) account's colour: red unless you've picked another. Synced through iCloud.
    static var primaryColorIndex: Int {
        get { (NSUbiquitousKeyValueStore.default.object(forKey: "primaryAccountColor") as? Int) ?? 8 }
        set { NSUbiquitousKeyValueStore.default.set(newValue, forKey: "primaryAccountColor") }
    }
    static var primaryColor: Color { palette[primaryColorIndex % palette.count] }

    /// The name a Focus filter and notifications use for an account ("main" for the Google sign-in one).
    static func focusKey(of id: String) -> String {
        let key = key(of: id)
        return key.isEmpty ? "main" : key
    }

    /// The account a conversation, message or draft ID belongs to ("" for the Google sign-in account).
    static func key(of id: String) -> String {
        guard id.hasPrefix("~"), let end = id.dropFirst().firstIndex(of: "~") else { return "" }
        return String(id[id.index(after: id.startIndex)..<end])
    }
}

/// The accounts list, kept in iCloud's key-value store (so each device knows them) and on the device.
enum AccountList {
    private static let key = "mailAccounts"

    static func load() -> [MailAccount] {
        let data = NSUbiquitousKeyValueStore.default.data(forKey: key) ?? UserDefaults.standard.data(forKey: key)
        return data.flatMap { try? JSONDecoder().decode([MailAccount].self, from: $0) } ?? []
    }

    static func save(_ accounts: [MailAccount]) {
        let data = try? JSONEncoder().encode(accounts)
        UserDefaults.standard.set(data, forKey: key)
        NSUbiquitousKeyValueStore.default.set(data, forKey: key)
        NSUbiquitousKeyValueStore.default.synchronize()
    }
}

/// App passwords, in iCloud Keychain (synchronizable), so adding an account on the Mac adds it on the iPhone too.
enum AccountKeychain {
    private static let service = "com.automate.dewmail.account"

    static func read(_ id: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: id, kSecReturnData as String: true,
                                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ id: String, _ password: String) {
        delete(id)
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: id, kSecValueData as String: Data(password.utf8),
                                   kSecAttrSynchronizable as String: true,
                                   kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess {
            // Without iCloud Keychain (or its entitlement), kept on this device only.
            var local = item
            local[kSecAttrSynchronizable as String] = false
            SecItemAdd(local as CFDictionary, nil)
        }
    }

    static func delete(_ id: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                       kSecAttrAccount as String: id, kSecAttrSynchronizable as String: kSecAttrSynchronizableAny] as CFDictionary)
    }
}
