import SwiftUI

/// Setting up the iPhone from the Mac: the Mac shows this as a QR code (Settings → Tracking), the iPhone's Camera
/// opens it in Dew Mail, and Dew Mail asks before copying the read-tracking server and key and your choices (inbox,
/// reading and privacy). Gmail itself is signed in on each device. The link holds the tracking key, so it's only
/// shown when you ask for it.
struct SetupLink {
    var host: String
    var key: String
    var options: [String: Bool]

    /// The choices that travel (UserDefaults keys).
    static let optionKeys = ["trackByDefault", "starredOnTop", "sentInInbox", "newestFirst", "loadImages", "blockTrackers"]

    @MainActor init(store: MailStore) {
        host = store.tracker.host
        key = store.tracker.key
        options = Dictionary(uniqueKeysWithValues: Self.optionKeys.map { key in
            (key, UserDefaults.standard.object(forKey: key) == nil ? key != "trackByDefault" && key != "newestFirst"
                                                                   : UserDefaults.standard.bool(forKey: key))
        })
    }

    init?(url: URL) {
        guard url.scheme == "dewmail", url.host() == "setup",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let values = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        guard let host = values["host"], let key = values["key"], !host.isEmpty, !key.isEmpty else { return nil }
        self.host = host
        self.key = key
        options = Dictionary(uniqueKeysWithValues: Self.optionKeys.compactMap { name in values[name].map { (name, $0 == "1") } })
    }

    var url: URL {
        var parts = URLComponents()
        parts.scheme = "dewmail"
        parts.host = "setup"
        parts.queryItems = [URLQueryItem(name: "host", value: host), URLQueryItem(name: "key", value: key)]
            + Self.optionKeys.compactMap { name in options[name].map { URLQueryItem(name: name, value: $0 ? "1" : "0") } }
        return parts.url!
    }

    @MainActor func apply(to store: MailStore) {
        store.tracker.host = host
        store.tracker.key = key
        for (name, value) in options {
            switch name {
            case "starredOnTop": store.starredOnTop = value
            case "sentInInbox": store.sentInInbox = value
            case "newestFirst": store.newestFirst = value
            case "loadImages": store.loadImages = value
            case "blockTrackers": store.blockTrackers = value
            default: UserDefaults.standard.set(value, forKey: name)   // trackByDefault (read with @AppStorage)
            }
        }
        Task { await store.checkTracking() }
    }
}

#if os(macOS)
import CoreImage.CIFilterBuiltins

/// The setup link as a QR code, crisp at any size.
struct SetupQRCode: View {
    let url: URL

    var body: some View {
        if let image = Self.image(for: url) {
            Image(nsImage: image).interpolation(.none).resizable().scaledToFit()
        }
    }

    static func image(for url: URL) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width / 2, height: output.extent.height / 2))
    }
}
#endif
