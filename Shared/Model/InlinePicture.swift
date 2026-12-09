import Foundation
import ImageIO
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A picture placed in what you write (pasted, or added with the picture button). It goes out the standard way, as
/// an image inside the email (multipart/related, shown with `<img src="cid:…">`), which every mail program shows, and
/// at the width it has here (which you can change from its menu).
final class InlinePicture: NSTextAttachment {
    /// Its Content-ID in the email.
    let pictureID: String
    let pictureData: Data
    let mimeType: String
    /// Its own size, in pixels.
    let pixels: CGSize
    /// How wide it shows, here and in the email (points / CSS pixels).
    private(set) var width: CGFloat

    /// The widths offered in its menu.
    static let sizes: [(title: String, width: CGFloat)] = [("Small", 160), ("Medium", 320), ("Large", 480), ("Full Width", 640)]
    static let defaultWidth: CGFloat = 480

    init(data: Data, mimeType: String, pixels: CGSize, id: String = "dew-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased() + "@dewmail", width: CGFloat? = nil) {
        pictureID = id
        pictureData = data
        self.mimeType = mimeType
        self.pixels = pixels
        self.width = max(24, min(width ?? min(pixels.width, Self.defaultWidth), 640))
        super.init(data: nil, ofType: nil)
        #if os(macOS)
        image = NSImage(data: data)
        #else
        image = UIImage(data: data)
        #endif
        resize(to: self.width)
    }

    required init?(coder: NSCoder) { fatalError("Pictures aren't archived") }

    var height: CGFloat { pixels.width > 0 ? (width * pixels.height / pixels.width).rounded() : width }

    func resize(to newWidth: CGFloat) {
        width = max(24, min(newWidth, 640))
        bounds = CGRect(x: 0, y: 0, width: width, height: height)
    }

    /// The file name it goes out with.
    var fileName: String {
        let ext = UTType(mimeType: mimeType)?.preferredFilenameExtension ?? "jpg"
        return "picture-\(pictureID.prefix(16).replacingOccurrences(of: "dew-", with: "")).\(ext)"
    }

    /// A picture ready for an email, from a file's or the clipboard's contents: photos are made no bigger than 1,600
    /// pixels and sent as JPEG (iPhone photos are HEIC, which many mail programs can't show); PNGs (screenshots,
    /// drawings, transparency) and GIFs (animation) stay as they are unless they're big.
    static func make(from data: Data) -> InlinePicture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let type = (CGImageSourceGetType(source) as String?).flatMap(UTType.init) ?? .jpeg
        var pixelWidth = properties[kCGImagePropertyPixelWidth] as? CGFloat ?? 0
        var pixelHeight = properties[kCGImagePropertyPixelHeight] as? CGFloat ?? 0
        // Turned the right way (a photo's orientation flag swaps width and height).
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, (5...8).contains(orientation) {
            swap(&pixelWidth, &pixelHeight)
        }
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let longest = max(pixelWidth, pixelHeight)
        let keep = (type.conforms(to: .png) && data.count < 3_000_000 && longest <= 2400)
            || (type.conforms(to: .gif) && data.count < 3_000_000)
            || (type.conforms(to: .jpeg) && data.count < 1_500_000 && longest <= 1600 && (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        if keep {
            return InlinePicture(data: data, mimeType: type.preferredMIMEType ?? "image/png", pixels: CGSize(width: pixelWidth, height: pixelHeight),
                                 width: screenWidth(pixelWidth, type: type))
        }
        // Smaller, upright and as JPEG (PNG if it has transparency).
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(longest, 1600)]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let alpha = image.alphaInfo
        // JPEG can't be see-through: a screenshot or drawing (PNG, TIFF, GIF) with transparency stays PNG. Photos
        // (HEIC, JPEG) always become JPEG, even though HEIC says it has an alpha channel.
        let drawing = type.conforms(to: .png) || type.conforms(to: .tiff) || type.conforms(to: .gif)
        let transparent = drawing && !(alpha == .none || alpha == .noneSkipLast || alpha == .noneSkipFirst)
        let outType: UTType = transparent ? .png : .jpeg
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, outType.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        return InlinePicture(data: out as Data, mimeType: outType.preferredMIMEType ?? "image/jpeg", pixels: size,
                             width: screenWidth(size.width, type: outType))
    }

    /// One back from a saved draft, as it was (its ID, so the email keeps referring to it, and its width).
    static func reopened(data: Data, type: String, id: String, width: CGFloat?) -> InlinePicture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let pixelHeight = properties[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        return InlinePicture(data: data, mimeType: type, pixels: CGSize(width: pixelWidth, height: pixelHeight), id: id, width: width)
    }

    /// How wide it starts: a screenshot at the size it was on screen (half its pixels), anything else up to 480.
    private static func screenWidth(_ pixels: CGFloat, type: UTType) -> CGFloat {
        let points = type.conforms(to: .png) && pixels >= 400 ? pixels / 2 : pixels
        return min(points, defaultWidth)
    }
}
