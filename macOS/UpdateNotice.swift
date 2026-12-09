import SwiftUI
import Sparkle
import UserNotifications

/// What Sparkle is doing with an update, for the pop-up in the main window, a notification and Settings (as Dew Mail for
/// Windows shows it): an update found and downloading, then ready, with a button to restart into it now. Without the
/// button it still goes in when Dew Mail quits, as before.
@MainActor @Observable
final class UpdateNotice: NSObject {
    static let shared = UpdateNotice()

    enum State: Equatable {
        case idle
        /// Found and being downloaded (Sparkle doesn't say how far a background download has got).
        case downloading(build: String)
        /// Downloaded and checked: in place when Dew Mail quits, or now with Restart.
        case ready(build: String)
    }

    private(set) var state = State.idle
    /// What's new in it (the release notes from the update feed).
    private(set) var notes = ""
    /// The update you closed the pop-up for (it stays in Settings, and still goes in on quit).
    var dismissed: String?
    /// The last time it looked, and what it found ("Up to date"), for Settings.
    private(set) var lastResult: String?
    @ObservationIgnored private var installNow: (() -> Void)?
    /// Sparkle's own Check for Updates (its window, with progress), for Settings.
    @ObservationIgnored var checkNow: (() -> Void)?
    /// A check in the background, without Sparkle's window (at launch).
    @ObservationIgnored var checkQuietly: (() -> Void)?

    var build: String? {
        switch state {
        case .idle: nil
        case .downloading(let build), .ready(let build): build
        }
    }

    /// The pop-up shows for an update in progress or ready, until it's closed.
    var showsPopUp: Bool { build != nil && build != dismissed }

    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: .dewMailRestartToUpdate, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { UpdateNotice.shared.restart() }
        }
    }

    /// Installs the downloaded update and opens Dew Mail again (anything waiting to go to Gmail goes first).
    func restart() {
        guard let installNow else { return }
        Task {
            await MailStore.current?.flushPending()
            installNow()
        }
    }

    private func describe(_ item: SUAppcastItem) -> String {
        "Build \(item.versionString)"
    }

    private func notes(of item: SUAppcastItem) -> String {
        let text = item.itemDescription ?? ""
        return GmailAPI.stripHTML(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The system notification, once per update: "Dew Mail Build 35 is ready", with Restart Now.
    private func announce(_ item: SUAppcastItem) {
        let key = "updateAnnounced"
        guard UserDefaults.standard.string(forKey: key) != item.versionString else { return }
        UserDefaults.standard.set(item.versionString, forKey: key)
        let content = UNMutableNotificationContent()
        content.title = "Dew Mail update ready"
        content.body = notes.isEmpty ? "\(describe(item)) is ready. Restart Dew Mail to use it."
            : "\(describe(item)): \(notes)"
        content.categoryIdentifier = Self.category
        content.userInfo = ["update": item.versionString]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "update." + item.versionString, content: content, trigger: nil))
    }

    nonisolated static let category = "update"
    nonisolated static let restartAction = "update.restart"
}

extension UpdateNotice: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        notes = notes(of: item)
        if case .ready = state { return }
        state = .downloading(build: item.versionString)
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        notes = notes(of: item)
        state = .downloading(build: item.versionString)   // still to be unpacked and checked
    }

    /// Downloaded, checked and waiting for Dew Mail to quit. Saying yes here means the app shows it (rather than
    /// Sparkle's own window), with `immediateInstallationBlock` for Restart Now.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock: @escaping () -> Void) -> Bool {
        notes = notes(of: item)
        installNow = immediateInstallationBlock
        state = .ready(build: item.versionString)
        lastResult = "\(describe(item)) is ready."
        announce(item)
        return true
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        lastResult = "Up to date (checked \(Date.now.formatted(date: .omitted, time: .shortened)))."
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        if case .downloading = state { state = .idle }
        let code = (error as NSError).code
        // "No update" comes through here too when checking by hand.
        if code != Int(SUError.noUpdateError.rawValue) { lastResult = "Couldn't update: \(error.localizedDescription)" }
    }
}

/// The pop-up in the corner of the main window: downloading, then ready with what's new and Restart Now.
struct UpdatePopUp: View {
    @State private var notice = UpdateNotice.shared

    var body: some View {
        ZStack {
            if notice.showsPopUp, let build = notice.build { card(build) }
        }
        .animation(.snappy, value: notice.showsPopUp)
    }

    private func card(_ build: String) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        if case .ready = notice.state {
                            Text("Dew Mail Build \(build) is ready").font(.headline)
                            Text("Restart to use it now, or it goes in next time Dew Mail opens.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            Text("Downloading Dew Mail Build \(build)").font(.headline)
                            Text("It's coming down in the background.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        withAnimation(.snappy) { notice.dismissed = build }
                    } label: {
                        Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(width: 20, height: 20).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Close (it still goes in when Dew Mail quits)")
                }
                if !notice.notes.isEmpty {
                    Text(notice.notes).font(.callout).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                }
                if case .ready = notice.state {
                    HStack {
                        Spacer()
                        Button("Later") { withAnimation(.snappy) { notice.dismissed = build } }
                        Button("Restart Now") { notice.restart() }
                            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    }
                    .controlSize(.large)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            .padding(16)
            .frame(width: 360)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator.opacity(0.6)))
            .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
            .padding(18)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Settings › Account: the version, what the last check found, and Check for Updates / Restart to Update.
struct UpdateSettingsRow: View {
    @State private var notice = UpdateNotice.shared

    var body: some View {
        LabeledContent {
            if case .ready = notice.state {
                Button("Restart to Update") { notice.restart() }.buttonStyle(.borderedProminent)
            } else if case .downloading = notice.state {
                ProgressView().controlSize(.small)
            } else {
                Button("Check for Updates…") { notice.checkNow?() }
            }
        } label: {
            Text("Updates")
            Text(notice.lastResult ?? "Dew Mail checks every day and updates itself.")
        }
    }
}
