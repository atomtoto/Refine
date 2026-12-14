import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

/// One way to get a file out of Refine on every platform.
///
/// iOS offers the share sheet, where "Save to Files" sits next to AirDrop and the rest. The Mac has no share sheet
/// for a plain file: the same gesture is the native save panel.
struct ExportFile<Label: View>: View {
    /// The restored version, or the song as it was imported.
    var item: URL
    @ViewBuilder var label: Label

    #if os(macOS)
    @State private var presenting = false

    var body: some View {
        Button { save() } label: { label }
    }

    /// The save panel takes the file as it is, under the name it already has.
    /// A window is said to be presented when the panel is running, so the button is inert while it is up.
    private func save() {
        guard !presenting else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.lastPathComponent
        panel.allowedContentTypes = [UTType(filenameExtension: item.pathExtension) ?? .audio]
        panel.canCreateDirectories = true
        presenting = true
        panel.begin { response in
            presenting = false
            guard response == .OK, let destination = panel.url else { return }
            Self.copy(item, to: destination)
        }
    }

    private static func copy(_ source: URL, to destination: URL) {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
    #else
    var body: some View {
        ShareLink(item: item) { label }
    }
    #endif
}
