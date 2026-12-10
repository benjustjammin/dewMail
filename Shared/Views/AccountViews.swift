import SwiftUI

/// Under the title, with more than one account: which inbox is showing (all together, or one account's), to switch.
struct AccountSwitcher: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        if store.hasSeveralAccounts {
            Menu {
                Button { store.accountFilter = nil } label: {
                    if store.accountFilter == nil { Label("All Inboxes", systemImage: "checkmark") } else { Text("All Inboxes") }
                }
                Divider()
                ForEach(store.accountChoices, id: \.id) { choice in
                    Button { store.accountFilter = choice.id } label: {
                        if store.accountFilter == choice.id { Label(choice.name, systemImage: "checkmark") } else { Text(choice.name) }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    if let key = store.accountFilter {
                        Circle().fill(store.accountChoices.first { $0.id == key }?.color ?? .secondary).frame(width: 7, height: 7)
                    } else {
                        Image(systemName: "tray.2").font(.dm(size: 10.5))
                    }
                    Text(store.accountName(store.accountFilter)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.dm(size: 8.5, weight: .semibold))
                }
                .font(.dm(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.quaternary.opacity(0.6), in: Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .help("Show every account's mail together, or one account's")
        }
        FocusFilterButton()
    }
}

/// With a Focus filter on, a small "Focus" pill: tap it to see every account for now, again to filter once more
/// (like Calendar's).
struct FocusFilterButton: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        if store.focusFilter != nil, store.hasSeveralAccounts {
            let paused = store.focusPaused
            Button {
                withAnimation(.snappy) { store.focusPaused.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: paused ? "moon" : "moon.fill").font(.dm(size: 10, weight: .semibold))
                    #if os(macOS)
                    Text(paused ? "Focus Off" : "Focus").lineLimit(1)   // the iPhone's row has only room for the moon
                    #endif
                }
                .font(.dm(size: 12, weight: .medium))
                .foregroundStyle(paused ? Color.secondary : Color.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(paused ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(Color.indigo), in: Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(paused ? "Showing every account: filter by your Focus again" : "Filtered by your Focus: show every account for now")
            .accessibilityLabel(paused ? "Focus filter off. Turn it back on" : "Focus filter on. Show every account")
        }
    }
}

/// A small dot in the account's colour, on a row in the unified inbox.
struct AccountDot: View {
    @Environment(MailStore.self) private var store
    let threadID: MailThread.ID

    var body: some View {
        if store.accountFilter == nil, let color = store.accountColor(threadID) {
            Circle().fill(color).frame(width: 9, height: 9)
                .overlay(Circle().stroke(Theme.card, lineWidth: 1.5))
                .accessibilityLabel("In \(store.accountName(MailAccount.key(of: threadID)))")
        }
    }
}

// MARK: Providers

/// The kinds of account you can add, as shown in Settings.
enum MailProvider: String, CaseIterable, Identifiable {
    case google, icloud, gmail, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .google: "Google"
        case .icloud: "iCloud"
        case .gmail: "Gmail (app password)"
        case .other: "Other Mail Account"
        }
    }

    var subtitle: String {
        switch self {
        case .google: "Gmail or Google Workspace"
        case .icloud: "Your @icloud.com, @me.com or @mac.com address"
        case .gmail: "A personal Gmail address, with an app password"
        case .other: "Any mailbox with IMAP and SMTP"
        }
    }

    var kind: MailAccount.Kind? {
        switch self {
        case .google: nil
        case .icloud: .icloud
        case .gmail: .gmail
        case .other: .other
        }
    }

    init(_ kind: MailAccount.Kind) {
        switch kind {
        case .google: self = .google
        case .icloud: self = .icloud
        case .gmail: self = .gmail
        case .other: self = .other
        }
    }
}

/// A provider's mark: iCloud's cloud, Google's G, an envelope for anything else.
struct ProviderIcon: View {
    let provider: MailProvider
    var size: CGFloat = 28

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        Group {
            switch provider {
            case .icloud:
                shape.fill(LinearGradient(colors: [Color(red: 0.36, green: 0.69, blue: 1), Color(red: 0.1, green: 0.47, blue: 0.95)],
                                          startPoint: .top, endPoint: .bottom))
                    .overlay(Image(systemName: "icloud.fill").font(.system(size: size * 0.5, weight: .medium)).foregroundStyle(.white))
            case .google, .gmail:
                shape.fill(.white)
                    .overlay(shape.stroke(Color.black.opacity(0.1), lineWidth: 0.5))
                    .overlay(GoogleMark().frame(width: size * 0.6, height: size * 0.6))
            case .other:
                shape.fill(LinearGradient(colors: [Color(white: 0.6), Color(white: 0.45)], startPoint: .top, endPoint: .bottom))
                    .overlay(Image(systemName: "envelope.fill").font(.system(size: size * 0.44, weight: .medium)).foregroundStyle(.white))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Google's four-colour G, drawn (no image needed).
struct GoogleMark: View {
    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let line = side * 0.2
            // Clockwise from three o'clock: blue, green, yellow, red, then the opening.
            let arcs: [(Double, Double, Color)] = [
                (0.0, 0.13, Color(red: 0.26, green: 0.52, blue: 0.96)),
                (0.13, 0.37, Color(red: 0.2, green: 0.66, blue: 0.33)),
                (0.37, 0.6, Color(red: 0.98, green: 0.74, blue: 0.02)),
                (0.6, 0.88, Color(red: 0.92, green: 0.26, blue: 0.21)),
            ]
            ZStack {
                ForEach(arcs.indices, id: \.self) { i in
                    Circle().trim(from: arcs[i].0, to: arcs[i].1)
                        .stroke(arcs[i].2, style: StrokeStyle(lineWidth: line, lineCap: .butt))
                        .padding(line / 2)
                }
                // The bar into the middle.
                Rectangle().fill(arcs[0].2)
                    .frame(width: side / 2, height: line)
                    .offset(x: side / 4 - line / 4)
            }
            .frame(width: side, height: side)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: Settings › Account

/// Every account in one list: the Google one (signed in with Google) and the others (app passwords), each with its
/// mark and colour, and Add Account.
struct AccountsSection: View {
    @Environment(MailStore.self) private var store
    /// Kept by the page (a sheet on a list's section doesn't always show on iPhone).
    @Binding var adding: Bool

    var body: some View {
        Section {
            if store.auth.isSignedIn {
                NavigationLink { AccountDetailView(key: "") } label: {
                    AccountRow(provider: .google, email: store.account ?? "Google account", detail: "Main account",
                               color: store.hasSeveralAccounts ? store.accountColor(forKey: "") : nil) { EmptyView() }
                }
            }
            ForEach(store.otherAccounts) { account in
                NavigationLink { AccountDetailView(key: account.id) } label: {
                    AccountRow(provider: MailProvider(account.kind), email: account.email, detail: account.kindDescription,
                               color: store.hasSeveralAccounts ? account.color : nil,
                               warning: account.password == nil ? (account.kind == .google ? "Signed out: add it again to sign in" : "Password needed") : nil) {
                        EmptyView()
                    }
                }
            }
            Button { adding = true } label: {
                Label("Add Account…", systemImage: "plus.circle.fill")
            }
            .buttonStyle(.borderless)
            ForEach(store.accountProblems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
        } header: {
            Text("Accounts")
        } footer: {
            if !store.isSignedIn {
                Text("You're seeing sample mail until you add an account.").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Choose an account for its colour, addresses and signatures. All Inboxes shows every account together, each marked with its colour; switch to one from the title, or let a Focus choose.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

extension View {
    /// Settings › Account's Add Account sheet, on the page itself.
    func accountSheets(adding: Binding<Bool>, store: MailStore) -> some View {
        self
        .sheet(isPresented: adding) { AddAccountView().environment(store) }
        // Debug: `-DewMailAddAccount list` (or `icloud`, `other`) opens Add Account (screenshots).
        .task {
            guard UserDefaults.standard.string(forKey: "DewMailAddAccount") != nil else { return }
            try? await Task.sleep(for: .seconds(1))
            adding.wrappedValue = true
        }
    }
}

extension MailAccount {
    /// What it is, under its address in Settings.
    var kindDescription: String {
        switch kind {
        case .google: "Gmail"
        case .other: imapHost
        default: kind.title
        }
    }
}

/// One account's own page: its colour, the name on its emails, its addresses and signatures, and signing out or
/// removing it. `key`: "" for the main (Google sign-in) account.
struct AccountDetailView: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let key: String
    @State private var name = ""
    @State private var confirming = false
    @State private var changingPassword = false

    private var account: MailAccount? { store.otherAccounts.first { $0.id == key } }
    private var isMain: Bool { key.isEmpty }
    private var email: String { isMain ? (store.account ?? "") : (account?.email ?? "") }
    /// Every address that's this account's (the main one has Gmail's "Send mail as" too).
    private var addresses: [Alias] {
        if isMain { return store.aliases.filter { alias in !store.otherAccounts.contains { $0.email.lowercased() == alias.id } } }
        return store.aliases.filter { $0.id == email.lowercased() }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    ProviderIcon(provider: isMain ? .google : MailProvider(account?.kind ?? .other), size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(email).font(.headline).lineLimit(1).truncationMode(.middle)
                        Text(isMain ? "Main account · Google" : account?.kindDescription ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
            #if os(iOS)
            if let problem = store.watchProblems[key] {
                Section {
                    Label(problem, systemImage: "bell.slash.fill").foregroundStyle(.orange)
                    if account?.kind == .google {
                        Button("Turn Instant Alerts On Again") { Task { await store.rewatch(key) } }
                    }
                }
            }
            #endif
            Section {
                ColorChoice(selected: isMain ? MailAccount.primaryColorIndex : (account?.colorIndex ?? 0)) { index in
                    store.setColor(index, forAccount: key)
                }
            } header: {
                Text("Colour")
            } footer: {
                Text("Marks this account's emails in All Inboxes.").font(.footnote).foregroundStyle(.secondary)
            }
            if let account, account.kind != .google {
                Section {
                    TextField("Your name", text: $name, prompt: Text("Shown on emails you send"))
                        .onSubmit { store.setName(name, forAccount: key) }
                        .onChange(of: name) { store.setName(name, forAccount: key) }
                } header: {
                    Text("Name")
                }
                .onAppear { name = account.name }
                Section {
                    Button("Change App Password…") { changingPassword = true }
                } footer: {
                    Text("If you've revoked this one or made a new one. Your other devices get it through iCloud Keychain.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if addresses.count > 1 || (isMain && !addresses.isEmpty) {
                Section {
                    ForEach(addresses) { alias in
                        LabeledContent(alias.name.isEmpty ? alias.email : alias.name) {
                            HStack(spacing: 6) {
                                Text(alias.email).foregroundStyle(.secondary)
                                if alias.isDefault { Text("Default").font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                } header: {
                    Text("Addresses")
                } footer: {
                    Text("From Gmail's \"Send mail as\". Replies go from the address the email was sent to; choose any address as you write.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            SignaturesSections(addresses: Set(addresses.map(\.id) + [email.lowercased()]), isMain: isMain, accountEmail: email,
                               canImport: isMain || account?.kind == .google)
            Section {
                if isMain {
                    Button("Sign Out", role: .destructive) { confirming = true }
                } else {
                    Button("Remove Account", role: .destructive) { confirming = true }
                }
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        // The Settings window's toolbar puts the stack's back button in an odd floating spot under the title, so the
        // way back is a plain link at the top of the page instead.
        .navigationBarBackButtonHidden(true)
        .safeAreaInset(edge: .top, spacing: 0) {
            Button { dismiss() } label: {
                Label("Accounts", systemImage: "chevron.left")
            }
            .buttonStyle(.link)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 10)
        }
        #endif
        .navigationTitle(isMain ? "Main Account" : (account?.kind == .google ? "Gmail" : account?.kind.title ?? "Account"))
        .task { await store.checkWatches() }
        .sheet(isPresented: $changingPassword) {
            if let account { ChangePasswordView(account: account) }
        }
        .confirmationDialog(isMain ? "Sign out of \(email)?" : "Remove \(email) from Dew Mail?", isPresented: $confirming, titleVisibility: .visible) {
            Button(isMain ? "Sign Out" : "Remove", role: .destructive) {
                if isMain { store.signOut() } else { store.removeAccount(key) }
                dismiss()
            }
        } message: {
            Text(isMain ? "Its emails leave Dew Mail on this device until you sign in again."
                        : "Its emails stay in the account; Dew Mail stops showing them, on all your devices.")
        }
    }
}

/// A row of colour swatches; the chosen one ringed.
struct ColorChoice: View {
    let selected: Int
    let choose: (Int) -> Void
    @State private var current: Int?

    var body: some View {
        let chosen = current ?? selected
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 30), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(MailAccount.palette.indices, id: \.self) { index in
                Button { current = index; choose(index) } label: {
                    Circle().fill(MailAccount.palette[index])
                        .frame(width: 22, height: 22)
                        .overlay(Circle().stroke(Color.primary.opacity(chosen == index ? 0.85 : 0), lineWidth: 2).padding(-4))
                        .padding(4)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(MailAccount.paletteNames[index])
                .accessibilityAddTraits(chosen == index ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }
}

/// One account: its mark, address, what it is, and its button (Sign Out or Remove).
private struct AccountRow<Action: View>: View {
    let provider: MailProvider
    let email: String
    let detail: String
    var color: Color?
    var warning: String?
    @ViewBuilder var action: Action

    var body: some View {
        HStack(spacing: 11) {
            ProviderIcon(provider: provider, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(email).lineLimit(1).truncationMode(.middle)
                    if let color { Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true) }
                }
                Text(warning ?? detail).font(.caption).foregroundStyle(warning == nil ? Color.secondary : Color.orange)
            }
            Spacer(minLength: 8)
            action.buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }
}

// MARK: Adding an account

/// Add Account: pick the provider, then sign in (Google) or give the address and an app password (the rest).
struct AddAccountView: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var path: [MailProvider] = []
    @State private var signingIn = false

    /// Gmail signs in with Google now; the app-password way stays only for accounts added that way before.
    private let providers: [MailProvider] = [.google, .icloud, .other]
    @State private var problem: String?

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section {
                    ForEach(providers) { provider in
                        Button { choose(provider) } label: {
                            HStack(spacing: 12) {
                                ProviderIcon(provider: provider, size: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(provider.title).foregroundStyle(.primary)
                                    Text(provider.subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if provider == .google, signingIn {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                        .disabled(signingIn)
                    }
                } footer: {
                    Text("Google accounts sign in with Google. iCloud and other mailboxes use an app password, made in your Apple account or with your provider. Sign-ins and passwords are kept in iCloud Keychain, so your other devices have them too.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let problem {
                    Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add Account")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .navigationDestination(for: MailProvider.self) { provider in
                if let kind = provider.kind { PasswordAccountForm(kind: kind) { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 520)
        #endif
        .onAppear {
            if let debug = UserDefaults.standard.string(forKey: "DewMailAddAccount"), let provider = MailProvider(rawValue: debug),
               provider != .google { path = [provider] }
        }
    }

    private func choose(_ provider: MailProvider) {
        guard provider == .google else { path.append(provider); return }
        signingIn = true
        problem = nil
        Task {
            if store.auth.isSignedIn {
                // Another Google account (the main one is already signed in).
                do {
                    try await store.addGoogleAccount()
                    dismiss()
                } catch GoogleAuth.AuthError.cancelled {
                } catch let error as NSError where error.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" {
                    // closed the sign-in window
                } catch {
                    problem = error.localizedDescription
                }
            } else {
                await store.signIn()
                if store.auth.isSignedIn { dismiss() }
            }
            signingIn = false
        }
    }
}

/// The address, your name and an app password (and the servers, for other providers), checked before it's added.
/// A new app password for an iCloud (or other) account, checked before it's kept.
private struct ChangePasswordView: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let account: MailAccount
    @State private var password = ""
    @State private var working = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        ProviderIcon(provider: MailProvider(account.kind), size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.email).font(.headline).lineLimit(1).truncationMode(.middle)
                            Text(account.kindDescription).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
                Section {
                    LabeledContent("New app password") {
                        SecureField("New app password", text: $password, prompt: Text(account.kind == .other ? "Password" : "xxxx-xxxx-xxxx-xxxx"))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .textContentType(.password)
                            .focused($focused)
                            .onSubmit { if ready { save() } }
                    }
                } footer: {
                    if let help = account.kind.passwordHelp {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(help.text).foregroundStyle(.secondary)
                            Link(account.kind == .icloud ? "Open Apple Account" : "Open Google App Passwords", destination: help.url)
                                .foregroundStyle(.tint)
                        }
                        .font(.footnote)
                    }
                }
                if let problem {
                    Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("App Password")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking…").foregroundStyle(.secondary) }
                    } else {
                        Button("Save") { save() }.disabled(!ready)
                    }
                }
            }
            .onAppear { focused = true }
            .disabled(working)
        }
        #if os(macOS)
        .frame(width: 460, height: 340)
        #endif
    }

    private var ready: Bool { !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !working }

    private func save() {
        working = true
        problem = nil
        let secret = password.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                try await store.changePassword(secret, forAccount: account.id)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
            working = false
        }
    }
}

private struct PasswordAccountForm: View {
    @Environment(MailStore.self) private var store
    let kind: MailAccount.Kind
    let done: () -> Void
    @State private var email = ""
    @State private var name = ""
    @State private var password = ""
    @State private var imapHost = ""
    @State private var smtpHost = ""
    @State private var imapPort = "993"
    @State private var smtpPort = "587"
    @State private var user = ""
    @State private var working = false
    @State private var problem: String?
    @FocusState private var focus: Field?
    private enum Field { case email, name, password }

    private var account: MailAccount {
        var account = MailAccount.new(kind, email: email.trimmingCharacters(in: .whitespaces), name: name.trimmingCharacters(in: .whitespaces))
        if kind == .other {
            let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespaces) }
            if !trimmed(imapHost).isEmpty { account.imapHost = trimmed(imapHost) }
            if !trimmed(smtpHost).isEmpty { account.smtpHost = trimmed(smtpHost) }
            account.imapPort = Int(trimmed(imapPort)) ?? 993
            account.smtpPort = Int(trimmed(smtpPort)) ?? 587
            if !trimmed(user).isEmpty { account.user = trimmed(user) }
        }
        return account
    }

    private var ready: Bool {
        let address = email.trimmingCharacters(in: .whitespaces)
        return address.contains("@") && address.contains(".") && !password.isEmpty && !working
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    ProviderIcon(provider: MailProvider(kind), size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MailProvider(kind).title).font(.headline)
                        Text(MailProvider(kind).subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
            Section {
                LabeledContent("Email") {
                    TextField("Email", text: $email, prompt: Text(kind == .icloud ? "name@icloud.com" : kind == .gmail ? "name@gmail.com" : "name@example.com"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .textContentType(.emailAddress)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        #endif
                        .focused($focus, equals: .email)
                        .onSubmit { focus = .name }
                }
                LabeledContent("Name") {
                    TextField("Name", text: $name, prompt: Text("Shown on emails you send"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .textContentType(.name)
                        .focused($focus, equals: .name)
                        .onSubmit { focus = .password }
                }
                LabeledContent("App password") {
                    SecureField("App password", text: $password, prompt: Text(kind == .other ? "Password" : "xxxx-xxxx-xxxx-xxxx"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .onSubmit { if ready { add() } }
                }
            } footer: {
                if let help = kind.passwordHelp {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(help.text).foregroundStyle(.secondary)
                        Link(kind == .icloud ? "Open Apple Account" : "Open Google App Passwords", destination: help.url)
                            .foregroundStyle(.tint)
                    }
                    .font(.footnote)
                } else {
                    Text("Use an app password if your provider offers them.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if kind == .other {
                Section("Servers") {
                    LabeledContent("Incoming (IMAP)") {
                        TextField("IMAP server", text: $imapHost, prompt: Text(placeholder("imap"))).labelsHidden().multilineTextAlignment(.trailing)
                    }
                    LabeledContent("IMAP port") {
                        TextField("IMAP port", text: $imapPort).labelsHidden().multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Outgoing (SMTP)") {
                        TextField("SMTP server", text: $smtpHost, prompt: Text(placeholder("smtp"))).labelsHidden().multilineTextAlignment(.trailing)
                    }
                    LabeledContent("SMTP port") {
                        TextField("SMTP port", text: $smtpPort, prompt: Text("465 or 587")).labelsHidden().multilineTextAlignment(.trailing)
                    }
                    LabeledContent("User name") {
                        TextField("User name", text: $user, prompt: Text("If not the address")).labelsHidden().multilineTextAlignment(.trailing)
                    }
                }
            }
            if let problem {
                Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(MailProvider(kind).title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if working {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking…").foregroundStyle(.secondary) }
                } else {
                    Button("Add") { add() }.disabled(!ready)
                }
            }
        }
        .onAppear { focus = .email }
        .disabled(working)
    }

    private func placeholder(_ prefix: String) -> String {
        let domain = email.split(separator: "@").last.map(String.init) ?? "example.com"
        return "\(prefix).\(domain)"
    }

    private func add() {
        working = true
        problem = nil
        let account = account
        let secret = password.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                try await store.addAccount(account, password: secret)
                done()
            } catch {
                problem = error.localizedDescription
            }
            working = false
        }
    }
}
