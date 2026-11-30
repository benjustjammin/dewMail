import AppKit

/// Loaded by the Dock (not by Dew Mail), so the app's tile keeps the icon you chose while Dew Mail isn't running. A
/// running app can change its Dock icon, but a closed one shows the icon in its bundle, which can't be changed without
/// breaking the app's signature. Dew Mail posts `com.automate.dewmail.appIcon.<choice>` whenever the icon is set (at
/// launch too); this remembers it and draws it. "classic" goes back to the bundle's own icon.
@objc(DewMailDockTilePlugIn)
final class DewMailDockTilePlugIn: NSObject, NSDockTilePlugIn {
    private static let prefix = "com.automate.dewmail.appIcon."
    private static let choices = ["classic", "ink", "haloLight", "haloDark", "spectrumLight", "spectrumDark"]
    /// The Dock's own preferences domain for this plug-in (the Dock isn't sandboxed; Dew Mail can't write here).
    private let defaults = UserDefaults(suiteName: "com.automate.dewmail.docktile")
    private var tile: NSDockTile?

    func setDockTile(_ dockTile: NSDockTile?) {
        let center = DistributedNotificationCenter.default()
        center.removeObserver(self)
        tile = dockTile
        guard dockTile != nil else { return }
        for choice in Self.choices {
            center.addObserver(self, selector: #selector(iconChanged(_:)), name: Notification.Name(Self.prefix + choice), object: nil)
        }
        show(defaults?.string(forKey: "appIcon") ?? "classic")
    }

    @objc private func iconChanged(_ note: Notification) {
        let choice = String(note.name.rawValue.dropFirst(Self.prefix.count))
        defaults?.set(choice, forKey: "appIcon")
        show(choice)
    }

    private func show(_ choice: String) {
        guard let tile else { return }
        // The plug-in sits at Dew Mail.app/Contents/PlugIns/DewMailDock.docktileplugin; the icons are in the app's catalog.
        let app = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let name = "AppIconPreview-" + choice.prefix(1).uppercased() + choice.dropFirst()
        if choice != "classic", let image = Bundle(url: app)?.image(forResource: name) {
            let view = NSImageView(image: image)
            view.imageScaling = .scaleProportionallyUpOrDown
            tile.contentView = view
        } else {
            tile.contentView = nil
        }
        tile.display()
    }
}
