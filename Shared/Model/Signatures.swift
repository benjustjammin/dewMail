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
    private(set) var defaultID: Signature.ID?

    @ObservationIgnored private let cloud = NSUbiquitousKeyValueStore.default

    init() { load() }

    var `default`: Signature? { all.first { $0.id == defaultID } }

    func load() {
        all = (cloud.data(forKey: "signatures")).flatMap { try? JSONDecoder().decode([Signature].self, from: $0) } ?? []
        defaultID = cloud.string(forKey: "defaultSignature").flatMap(UUID.init(uuidString:))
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
        store()
    }

    /// Adds Gmail's signature the first time it's seen (as the default if you don't have one). `force` refreshes
    /// the imported copy from Gmail (Settings → Import from Gmail).
    func importFromGmail(_ html: String?, force: Bool = false) {
        guard let html else { return }
        if let index = all.firstIndex(where: \.fromGmail) {
            guard force else { return }
            all[index].html = html
            all[index].text = nil
            store()
        } else if force || !cloud.bool(forKey: "gmailSignatureImported") {
            cloud.set(true, forKey: "gmailSignatureImported")   // once: deleting it later means you didn't want it
            let signature = Signature(name: "Gmail", html: html, fromGmail: true)
            all.insert(signature, at: 0)
            if defaultID == nil { defaultID = signature.id }
            store()
        }
    }

    private func store() {
        cloud.set(try? JSONEncoder().encode(all), forKey: "signatures")
        cloud.set(defaultID?.uuidString, forKey: "defaultSignature")
    }
}
