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
    /// Mac: a little bigger in a big window (a large display), in steps so resizing doesn't redraw at every point.
    private(set) var fit: CGFloat = 1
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
        // The window's growth and the Text size choice together stay within what the layout can take.
        factor = system * min(choice.factor * fit, max(choice.factor, 1.4))
        Self.current = factor
    }

    /// Normal up to a 1440-point-wide window, then up to 30% bigger by 2560 points (a 27-inch display, full screen).
    func fit(width: CGFloat) {
        let grown = 1 + 0.3 * min(max((width - 1440) / 1120, 0), 1)
        let stepped = (grown * 10).rounded(.down) / 10
        if stepped != fit { fit = stepped; update() }
    }
}

extension Font {
    /// Dew Mail's fonts: the system font at `size`, scaled with the app's text size.
    @MainActor static func dm(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: (size * TextScale.shared.factor).rounded(), weight: weight, design: design)
    }
}
