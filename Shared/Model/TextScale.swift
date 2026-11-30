import SwiftUI
import Observation
#if os(iOS)
import UIKit
#endif

/// How big the app's text is. iPhone: follows Settings › Display & Brightness › Text Size (Dynamic Type), times the
/// app's own Text size choice. Mac: the Text size choice (Settings → Appearance), as macOS has no text size for apps
/// to follow. Every font in the app goes through `Font.dm`, so it all scales together, emails included.
@MainActor @Observable
final class TextScale {
    static let shared = TextScale()

    enum Choice: String, CaseIterable, Identifiable {
        case smaller, standard, larger, largest
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var factor: CGFloat {
            switch self {
            case .smaller: 0.9
            case .standard: 1
            case .larger: 1.12
            case .largest: 1.25
            }
        }
    }

    var choice = Choice(rawValue: UserDefaults.standard.string(forKey: "textSize") ?? "") ?? .standard {
        didSet { UserDefaults.standard.set(choice.rawValue, forKey: "textSize"); update() }
    }
    /// The multiplier for every font size.
    private(set) var factor: CGFloat = 1
    /// The same, readable anywhere (the text editor's fonts are made outside views).
    nonisolated(unsafe) static var current: CGFloat = 1

    private init() {
        update()
        #if os(iOS)
        NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TextScale.shared.update() }
        }
        #endif
    }

    private func update() {
        var system: CGFloat = 1
        #if os(iOS)
        // Dynamic Type, as a multiple of the standard body size (kept within what the layout can take).
        system = min(max(UIFontMetrics(forTextStyle: .body).scaledValue(for: 17) / 17, 0.85), 1.4)
        #endif
        factor = system * choice.factor
        Self.current = factor
    }
}

extension Font {
    /// Dew Mail's fonts: the system font at `size`, scaled with the app's text size.
    @MainActor static func dm(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: (size * TextScale.shared.factor).rounded(), weight: weight, design: design)
    }
}
