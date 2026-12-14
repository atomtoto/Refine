import SwiftUI
#if os(macOS)
import AppKit

/// The decoded-image type of the platform's framework: `UIImage` on iOS, `NSImage` on the Mac. One name in the
/// views, which only ever draw it, resize it or hand it to Now Playing.
typealias PlatformImage = NSImage
#else
typealias PlatformImage = UIImage
#endif

extension Image {
    /// The image of the platform's decoded type, which the views name the same on both platforms.
    static func platform(_ image: PlatformImage) -> Image {
        #if os(macOS)
        Image(nsImage: image)
        #else
        Image(uiImage: image)
        #endif
    }
}

extension ImageRenderer {
    /// The rendered image in the platform's type: `uiImage` on iOS, the equivalent on the Mac.
    @MainActor var platformImage: PlatformImage? {
        #if os(macOS)
        // `cgImage` is main-actor isolated on the Mac, as is the renderer itself.
        guard let cgImage else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #else
        uiImage
        #endif
    }
}
