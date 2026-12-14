import SwiftUI

/// Home Screen icons. The spectrogram is the primary icon; the original bars are kept as an alternate.
///
/// Only iOS lets an app replace its icon; on the Mac `supportsAlternateIcons` is always `false`.
enum AppIcon: String, CaseIterable, Identifiable {
    case spectrogram
    case classic

    var id: Self { self }

    /// Name of the alternate `.icon` file, `nil` for the primary icon.
    var alternateIconName: String? {
        switch self {
        case .spectrogram: nil
        case .classic: "AppIconClassic"
        }
    }

    var title: String {
        switch self {
        case .spectrogram: String(localized: "Spectrogramme")
        case .classic: String(localized: "Classique")
        }
    }

    var preview: ImageResource {
        switch self {
        case .spectrogram: .appIconPreview
        case .classic: .appIconClassicPreview
        }
    }

    /// Whether this platform can change the icon at all.
    @MainActor static var supportsAlternateIcons: Bool {
        #if os(iOS)
        UIApplication.shared.supportsAlternateIcons
        #else
        false
        #endif
    }

    /// The style of the icon in use.
    @MainActor static var current: AppIcon {
        #if os(iOS)
        allCases.first { $0.alternateIconName == UIApplication.shared.alternateIconName } ?? .spectrogram
        #else
        .spectrogram
        #endif
    }

    /// Asks the system to show this style. The Mac has no alternate icons to ask for.
    @MainActor static func apply(_ icon: AppIcon) async throws {
        #if os(iOS)
        try await UIApplication.shared.setAlternateIconName(icon.alternateIconName)
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }
}
