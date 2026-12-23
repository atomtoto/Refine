import SwiftUI

/// Makes a copy of the song as it is heard with the singer turned down, then offers to export it. The restored version
/// is left as it is.
struct VoicelessExportView: View {
    var track: Track
    var format: RestorationSettings.ExportFormat
    /// How much of the voice stays, from 0 (none) to 1 (all of it).
    var voiceLevel: Double
    @Binding var exporting: ExportedFile?

    @Environment(TrackProcessor.self) private var processor
    @State private var isRendering = false
    @State private var fraction = 0.0
    @State private var file: URL?

    private var percentage: String { voiceLevel.formatted(.percent.precision(.fractionLength(0))) }
    /// Tells the copy from the song itself, in its file name and in its title.
    private var note: String { voiceLevel == 0 ? String(localized: "sans voix") : String(localized: "voix baissée") }

    var body: some View {
        Group {
            if let file {
                ExportFile(item: file, track: track, note: note, exporting: $exporting) {
                    Label(
                        voiceLevel == 0
                            ? String(localized: "Exporter sans la voix")
                            : String(localized: "Exporter avec \(percentage) de voix"),
                        systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
            } else if isRendering {
                ProgressCard(
                    title: String(localized: "Traitement de la voix…"), systemImage: "music.microphone",
                    fraction: fraction) { isRendering = false }
            } else {
                Button { isRendering = true } label: {
                    Label(
                        voiceLevel == 0
                            ? String(localized: "Créer une version sans la voix")
                            : String(localized: "Créer une version avec \(percentage) de voix"),
                        systemImage: "music.microphone")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
            }
        }
        .task(id: isRendering) {
            if isRendering { await render() }
        }
    }

    private func render() async {
        fraction = 0
        let name = TrackFiles.exportName(
            title: track.title, artist: track.artist, note: note, fileExtension: format.fileExtension)
        do {
            let destination = try TrackFiles.newExport(named: name)
            try await VoicelessRenderer.render(
                track.restoredURL ?? track.originalURL, to: destination, format: format, voiceLevel: Float(voiceLevel)
            ) { fraction = $0 }
            file = destination
        } catch {
            if !Task.isCancelled { processor.lastError = error.localizedDescription }
        }
        if !Task.isCancelled { isRendering = false }
    }
}
