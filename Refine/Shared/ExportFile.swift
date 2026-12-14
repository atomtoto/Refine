import SwiftUI
#if os(macOS)
import UniformTypeIdentifiers
#endif

/// The file the Mac's save panel shows: set by an `ExportFile` button, read by `platformExportPanel`.
struct ExportedFile: Identifiable {
    let id = UUID()
    var url: URL

    #if os(macOS)
    var contentType: UTType { UTType(filenameExtension: url.pathExtension) ?? .audio }
    /// The panel adds the extension itself, so the name offered is the one without it.
    var name: String { url.deletingPathExtension().lastPathComponent }
    #endif
}

/// One way to get a file out of Refine on every platform.
///
/// iOS offers the share sheet, where "Save to Files" sits next to AirDrop and the rest. The Mac has no share sheet
/// for a plain file: the same gesture is the native save panel. The button only says which file to save, and
/// `platformExportPanel` presents the panel: these buttons sit in menus, whose views disappear as they close.
struct ExportFile<Label: View>: View {
    /// The restored version, or the song as it was imported.
    var item: URL
    @Binding var exporting: ExportedFile?
    @ViewBuilder var label: Label

    var body: some View {
        #if os(macOS)
        Button { exporting = ExportedFile(url: item) } label: { label }
        #else
        ShareLink(item: item) { label }
        #endif
    }
}

extension View {
    /// The Mac's save panel, on a view that stays put while the menu the export started from closes.
    @ViewBuilder func platformExportPanel(_ file: Binding<ExportedFile?>) -> some View {
        #if os(macOS)
        modifier(ExportPanel(file: file))
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct ExportPanel: ViewModifier {
    @Binding var file: ExportedFile?
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .fileExporter(
                isPresented: Binding(get: { file != nil }, set: { if !$0 { file = nil } }),
                item: file?.url,
                contentTypes: [file?.contentType ?? .audio],
                defaultFilename: file?.name
            ) { result in
                if case .failure(let error) = result { failure = error.localizedDescription }
                file = nil
            }
            .alert("Oups", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }
}
#endif
