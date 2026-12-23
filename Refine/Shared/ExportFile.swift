import AVFoundation
import OSLog
import SwiftUI
import UniformTypeIdentifiers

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
    /// The song as it was imported, its restored version, or a copy without the voice.
    var item: URL
    /// Whose title, artist, cover and other tags a file made by Refine takes along. The original has its own.
    var track: Track?
    /// What sets this version apart, after the title: "sans voix".
    var note: String?
    @Binding var exporting: ExportedFile?
    @ViewBuilder var label: Label

    private var song: SongExport? {
        track.map { track in
            SongExport(
                file: item, original: track.originalURL,
                title: note.map { "\(track.title) (\($0))" } ?? track.title, artist: track.artist)
        }
    }

    var body: some View {
        #if os(macOS)
        Button {
            guard let song else { return exporting = ExportedFile(url: item) }
            Task { exporting = ExportedFile(url: await song.tagged()) }
        } label: { label }
        #else
        if let track, let song {
            let picture = SongPicture(artwork: track.artworkData, seed: track.id)
            ShareLink(item: song, preview: SharePreview(song.title, image: picture)) { label }
        } else {
            ShareLink(item: item) { label }
        }
        #endif
    }
}

/// A file Refine made, on its way out: what leaves is a copy that carries the tags of the original.
struct SongExport: Sendable {
    var file: URL
    var original: URL
    var title: String
    var artist: String?

    func tagged() async -> URL {
        var tags = await SongTags.read(from: AVURLAsset(url: original))
        tags.texts[.title] = title
        tags.texts[.artist] = artist
        do {
            let copy = try TrackFiles.newExport(named: file.lastPathComponent)
            try await tags.copy(file, to: copy)
            return copy
        } catch {
            // The music matters more than its tags: it leaves without them.
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "Refine", category: "export")
                .error("Couldn't tag an export: \(error.localizedDescription, privacy: .public)")
            return file
        }
    }
}

#if !os(macOS)
/// The song's picture in the share sheet, drawn only when the sheet asks for it.
private struct SongPicture: Transferable {
    var artwork: Data?
    var seed: UUID

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { song in
            await VinylView.picture(artwork: song.artwork, seed: song.seed)?.pngData() ?? Data()
        }
    }
}

extension SongExport: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        // One for each type of file Refine makes.
        representation(for: "m4a")
        representation(for: "wav")
    }

    private static func representation(for fileExtension: String) -> some TransferRepresentation<SongExport> {
        FileRepresentation(exportedContentType: UTType(filenameExtension: fileExtension) ?? .audio) {
            SentTransferredFile(await $0.tagged())
        }
        .exportingCondition { $0.file.pathExtension == fileExtension }
    }
}
#endif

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
