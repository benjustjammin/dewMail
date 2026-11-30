import Foundation
import Observation

/// Where attachments are saved when you download them (Settings → Downloads). On the Mac it starts as your Downloads
/// folder; on iPhone, Dew Mail's own folder in the Files app (On My iPhone › Dew Mail). Any folder you choose is
/// remembered with a security-scoped bookmark, so the sandboxed app can keep writing there.
@MainActor @Observable
final class DownloadLocation {
    private(set) var chosen: URL?

    init() {
        if let data = UserDefaults.standard.data(forKey: "downloadFolder") {
            var stale = false
            chosen = try? URL(resolvingBookmarkData: data, options: Self.resolveOptions, relativeTo: nil, bookmarkDataIsStale: &stale)
            if stale, let chosen { remember(chosen) }
        }
    }

    /// The default: Downloads (Mac) or the app's folder in Files (iPhone).
    static var standard: URL {
        #if os(macOS)
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL.downloadsDirectory
        #else
        URL.documentsDirectory
        #endif
    }

    var folder: URL { chosen ?? Self.standard }
    var isStandard: Bool { chosen == nil }
    var name: String {
        if isStandard {
            #if os(macOS)
            return "Downloads"
            #else
            return "Dew Mail (in Files)"
            #endif
        }
        return FileManager.default.displayName(atPath: folder.path())
    }

    /// Uses a folder you picked (from the folder picker, which grants access to it).
    func choose(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        remember(url)
        chosen = url
    }

    func reset() {
        chosen = nil
        UserDefaults.standard.removeObject(forKey: "downloadFolder")
    }

    private func remember(_ url: URL) {
        if let data = try? url.bookmarkData(options: Self.bookmarkOptions, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: "downloadFolder")
        }
    }

    /// Copies files into the folder (adding " 2", " 3"… rather than replacing anything there). Returns where they went.
    func save(_ files: [URL]) throws -> [URL] {
        let folder = folder
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try files.map { file in
            let target = Self.unique(file.lastPathComponent, in: folder)
            try FileManager.default.copyItem(at: file, to: target)
            return target
        }
    }

    private static func unique(_ name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = folder.appending(path: name)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path()) {
            candidate = folder.appending(path: ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }

    #if os(macOS)
    private static let bookmarkOptions: URL.BookmarkCreationOptions = .withSecurityScope
    private static let resolveOptions: URL.BookmarkResolutionOptions = .withSecurityScope
    #else
    private static let bookmarkOptions: URL.BookmarkCreationOptions = []   // picker URLs carry their access on iOS
    private static let resolveOptions: URL.BookmarkResolutionOptions = []
    #endif
}
