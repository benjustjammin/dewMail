import Foundation
import Observation

/// One signature. Ones you write are plain text (kept as `text`, sent as simple HTML); the one imported from Gmail
/// keeps Gmail's HTML (links, formatting, logos) exactly.
struct Signature: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var html: String
    /// Set for signatures written in Dew Mail; `html` is made from it.
    var text: String?
    var fromGmail = false
    /// For imported ones, the address it belongs to.
    var email: String?

    static func plain(_ name: String, text: String) -> Signature {
        Signature(name: name, html: html(from: text), text: text)
    }

    static func html(from text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\n", with: "<br>")
    }
}

/// Your signatures and which one is the default, synced through iCloud so every device has the same set. Gmail's
/// signature is imported once as the default; after that it's yours to rename, edit or replace.
@MainActor @Observable
final class SignatureBook {
    private(set) var all: [Signature] = []
    /// The main account's default.
    private(set) var defaultID: Signature.ID?
    /// Other accounts' defaults, by their address ("none" for no signature).
    private(set) var accountDefaults: [String: String] = [:]

    @ObservationIgnored private let cloud = NSUbiquitousKeyValueStore.default

    init() { load() }

    var `default`: Signature? { all.first { $0.id == defaultID } }

    func load() {
        all = (cloud.data(forKey: "signatures")).flatMap { try? JSONDecoder().decode([Signature].self, from: $0) } ?? []
        defaultID = cloud.string(forKey: "defaultSignature").flatMap(UUID.init(uuidString:))
        accountDefaults = cloud.dictionary(forKey: "accountSignatures") as? [String: String] ?? [:]
    }

    /// An account's signatures: ones made for its address (or imported from it). The main account also has the ones
    /// made before accounts had their own.
    func signatures(for addresses: Set<String>, isMain: Bool) -> [Signature] {
        all.filter { signature in
            guard let email = signature.email?.lowercased() else { return isMain }
            return addresses.contains(email)
        }
    }

    /// Another account's default signature: the one you picked, else its own imported one.
    func defaultID(forAccount email: String) -> Signature.ID? {
        if let chosen = accountDefaults[email.lowercased()] { return UUID(uuidString: chosen) }   // "none" → nil
        return forAddress(email)?.id
    }

    func makeDefault(_ id: Signature.ID?, forAccount email: String) {
        accountDefaults[email.lowercased()] = id?.uuidString ?? "none"
        store()
    }

    func save(_ signature: Signature) {
        if let index = all.firstIndex(where: { $0.id == signature.id }) { all[index] = signature } else { all.append(signature) }
        if defaultID == nil { defaultID = signature.id }
        store()
    }

    func delete(_ id: Signature.ID) {
        all.removeAll { $0.id == id }
        if defaultID == id { defaultID = all.first?.id }
        store()
    }

    /// `nil` means no signature by default.
    func makeDefault(_ id: Signature.ID?) {
        defaultID = id
        cloud.set(true, forKey: "signatureDefaultChosen")   // including "none", which imports then leave alone
        store()
    }

    /// Adds each Gmail address's signature the first time it's seen (the main address's as the default if you don't
    /// have one). `force` refreshes the imported copies from Gmail (Settings → Import from Gmail).
    func importFromGmail(_ aliases: [Alias], force: Bool = false) {
        var imported = Set(cloud.array(forKey: "gmailSignaturesImported") as? [String] ?? [])
        let main = aliases.first(where: \.isDefault) ?? aliases.first
        if cloud.bool(forKey: "gmailSignatureImported"), let main { imported.insert(main.id) }   // from before aliases
        for alias in aliases {
            guard let html = alias.signature else { continue }
            if let index = all.firstIndex(where: { $0.fromGmail && ($0.email ?? main?.email)?.lowercased() == alias.id }) {
                guard force else { continue }
                all[index].html = html
                all[index].text = nil
            } else if force || !imported.contains(alias.id) {   // once: deleting it later means you didn't want it
                let signature = Signature(name: aliases.count > 1 ? alias.email : "Gmail", html: html, fromGmail: true, email: alias.email)
                all.append(signature)
            }
            imported.insert(alias.id)
        }
        if defaultID == nil, !cloud.bool(forKey: "signatureDefaultChosen") { defaultID = (main.flatMap { forAddress($0.email) } ?? all.first)?.id }
        cloud.set(Array(imported), forKey: "gmailSignaturesImported")
        store()
    }

    /// The signature imported for an address, to switch to when you change who an email is from.
    func forAddress(_ email: String) -> Signature? {
        all.first { $0.fromGmail && $0.email?.lowercased() == email.lowercased() }
    }

    private func store() {
        cloud.set(try? JSONEncoder().encode(all), forKey: "signatures")
        cloud.set(defaultID?.uuidString, forKey: "defaultSignature")
        cloud.set(accountDefaults, forKey: "accountSignatures")
    }
}
