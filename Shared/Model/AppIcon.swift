import SwiftUI

/// The app icon (Settings → Appearance): the classic envelope with its blue drop, or one of the alternatives, the
/// same family as Dew's icons.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case classic, ink, haloLight, haloDark, spectrumLight, spectrumDark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .haloLight: "Halo Light"
        case .haloDark: "Halo Dark"
        case .spectrumLight: "Spectrum"
        case .spectrumDark: "Spectrum Dark"
        default: rawValue.capitalized
        }
    }
    /// Asset name part: "Ink", "HaloDark"…
    private var assetName: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    /// The iOS alternate icon set (nil: the primary icon).
    var iconName: String? { self == .classic ? nil : "AppIcon-\(assetName)" }
    /// Picker image (on the Mac, also the Dock icon).
    var previewName: String { "AppIconPreview-\(assetName)" }

    /// The saved choice. iOS remembers the Home Screen icon itself, so follow that there.
    @MainActor static var current: AppIconChoice {
        #if os(iOS)
        let name = UIApplication.shared.alternateIconName
        return allCases.first { $0.iconName == name } ?? .classic
        #else
        return AppIconChoice(rawValue: UserDefaults.standard.string(forKey: "appIcon") ?? "") ?? .classic
        #endif
    }

    /// Mac: shows the icon in the Dock now and (through the Dock tile plug-in) once Dew Mail has quit. iOS: switches
    /// the Home Screen icon (iOS shows its own confirmation).
    @MainActor func apply() {
        UserDefaults.standard.set(rawValue, forKey: "appIcon")
        #if os(macOS)
        NSApp.applicationIconImage = self == .classic ? nil : NSImage(named: previewName)
        DistributedNotificationCenter.default().postNotificationName(.init("com.automate.dewmail.appIcon." + rawValue),
                                                                     object: nil, userInfo: nil, deliverImmediately: true)
        #else
        guard UIApplication.shared.supportsAlternateIcons, UIApplication.shared.alternateIconName != iconName else { return }
        UIApplication.shared.setAlternateIconName(iconName)
        #endif
    }
}

/// One choice in the picker: its picture, its name, and a ring when it's the current one.
struct AppIconTile: View {
    let choice: AppIconChoice
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(choice.previewName)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2.5))
                Text(choice.title).font(.caption).foregroundStyle(isSelected ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(choice.title) icon")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
