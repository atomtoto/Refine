import SwiftUI
import UIKit

/// Home Screen icons. The spectrogram is the primary icon; the original bars are kept as an alternate.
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

    /// The style of the icon in use, from its name.
    @MainActor static var current: AppIcon {
        allCases.first { $0.alternateIconName == UIApplication.shared.alternateIconName } ?? .spectrogram
    }
}
