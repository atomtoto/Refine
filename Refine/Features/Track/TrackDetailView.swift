import SwiftData
import SwiftUI

struct TrackDetailView: View {
    @Bindable var track: Track

    @Environment(TrackProcessor.self) private var processor
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var player = ABPlayer()
    @State private var originalSpectrogram: PlatformImage?
    @State private var restoredSpectrogram: PlatformImage?
    @State private var palette = ArtworkPalette.fallback
    @State private var split = 0.5
    @State private var showingSettings = false
    @State private var confirmingDeletion = false
    @State private var exporting: ExportedFile?
    /// Decoded once per change: reading `track.analysis` in the body would decode its JSON on every pass.
    @State private var analysis: AudioAnalysis?
    @State private var restoredAnalysis: AudioAnalysis?
    @State private var settings: RestorationSettings
    /// What the player holds, to leave it alone when only the rest of the page changes.
    @State private var loadedFiles: LoadedFiles?

    private var restoration: TrackProcessor.RestorationState? { processor.restorations[track.id] }

    init(track: Track) {
        self.track = track
        _analysis = State(initialValue: track.analysis)
        _restoredAnalysis = State(initialValue: track.restoredAnalysis)
        _settings = State(initialValue: track.settings)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                header

                if let failure = track.failureMessage {
                    ContentUnavailableView("Lecture impossible", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else {
                    if let analysis {
                        VerdictCard(
                            analysis: analysis, restoredAnalysis: restoredAnalysis,
                            restoredEngine: track.restoredEngine,
                            notes: track.restorationNotes?.components(separatedBy: "\n") ?? [])
                    }
                    spectrumSection
                    actions
                    if player.isVoiceReduced, analysis != nil, restoration == nil {
                        // To the percent shown. Another level, format or version of the song makes another file.
                        let level = (Double(player.voiceLevel) * 100).rounded() / 100
                        VoicelessExportView(track: track, format: settings.exportFormat, voiceLevel: level, exporting: $exporting)
                            .id(VoicelessKey(level: level, format: settings.exportFormat, restoredAt: track.restoredAt))
                    }
                }
            }
            .padding()
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .background { LivingBackground(colors: palette, level: player.level) }
        .safeAreaInset(edge: .bottom) {
            PlayerDeck(player: player)
                .frame(maxWidth: 720)
                .padding(.horizontal)
                .padding(.bottom, 8)
                .platformBottomBarInset()
        }
        .navigationTitle(track.title)
        .platformInlineTitle()
        .toolbar { toolbarContent }
        .sheet(isPresented: $showingSettings) {
            RestoreSettingsView(settings: settings, analysis: analysis) { newSettings in
                settings = newSettings
                processor.restore(track, with: newSettings)
            }
            .platformSheetSizing()
        }
        .confirmationDialog("Supprimer « \(track.title) » ?", isPresented: $confirmingDeletion, titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) {
                player.stop()
                processor.delete(track, from: modelContext)
                dismiss()
            }
        } message: {
            Text("L'original importé et la version restaurée seront effacés.")
        }
        .task(id: track.artworkData) {
            palette = await ArtworkPalette.colors(from: track.artworkData)
                ?? ArtworkPalette.vinyl(hue: VinylView.hue(for: track.id))
        }
        .task(id: MediaKey(
            analysis: track.analysisData, restoredAnalysis: track.restoredAnalysisData,
            restoredAt: track.restoredAt)) {
            await loadMedia()
        }
        .onDisappear { player.stop() }
        .onChange(of: player.voiceFailure) { _, failure in
            guard let failure else { return }
            processor.lastError = failure
            player.voiceFailure = nil
        }
        .platformSensoryFeedback(.success, trigger: track.restoredAt)
        .platformExportPanel($exporting)
    }

    // MARK: - Sections

    private var header: some View {
        VStack(spacing: 14) {
            ArtworkView(data: track.artworkData, seed: track.id, spinning: player.isPlaying)
                .frame(maxWidth: 200)
                .shadow(color: .black.opacity(0.25), radius: 20, y: 10)

            VStack(spacing: 4) {
                Text(track.title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text(track.artist ?? String(localized: "Artiste inconnu"))
                    .font(.body)
                    .foregroundStyle(.secondary)
                if let analysis {
                    Text("\(analysis.formatSummary) · \(analysis.duration.playbackTime)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.top, 8)
    }

    private var spectrumSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Spectre")
                    .font(.headline)
                Spacer()
                if track.isRestored, restoration == nil {
                    Text("Glissez pour comparer")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            SpectrogramRevealView(
                original: originalSpectrogram,
                restored: restoredSpectrogram,
                preview: restoration?.preview?.cgImage,
                progress: restoration.map { $0.stage == .engine ? $0.previewCoverage : 1 },
                cutoff: analysis?.cutoffFrequency,
                player: player,
                split: $split)
        }
    }

    @ViewBuilder
    private var actions: some View {
        if let restoration {
            ProgressCard(title: restoration.title, systemImage: restoration.systemImage, fraction: restoration.fraction) {
                processor.cancelRestoration(track)
            }
        } else if analysis != nil {
            GlassEffectContainer {
                if let restoredURL = track.restoredURL {
                    HStack(spacing: 12) {
                        ExportFile(item: restoredURL, exporting: $exporting) {
                            Label("Exporter", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)

                        Button("Refaire", systemImage: "slider.horizontal.3") { showingSettings = true }
                            .buttonStyle(.glass)
                    }
                    .controlSize(.large)
                } else {
                    VStack(spacing: 12) {
                        Button {
                            processor.restore(track, with: settings)
                        } label: {
                            Label(
                                settings.engine.rebuildsHighs
                                    ? String(localized: "Restaurer en qualité CD")
                                    : String(localized: "Améliorer le son"),
                                systemImage: "wand.and.sparkles")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)

                        Button {
                            showingSettings = true
                        } label: {
                            Label("Réglages · \(settings.engine.title)", systemImage: settings.engine.systemImage)
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu("Plus", systemImage: "ellipsis") {
                Button("Réglages de restauration", systemImage: "slider.horizontal.3") { showingSettings = true }
                    .disabled(track.analysis == nil || restoration != nil)
                ExportFile(item: track.originalURL, exporting: $exporting) {
                    Label("Partager l'original", systemImage: "doc.on.doc")
                }
                Divider()
                Button("Supprimer", systemImage: "trash", role: .destructive) { confirmingDeletion = true }
            }
        }
    }

    // MARK: - Loading

    /// The artwork, or the track's vinyl, for the lock screen and Control Center.
    private var nowPlayingArtwork: PlatformImage? {
        if let data = track.artworkData, let image = PlatformImage(data: data) { return image }
        let renderer = ImageRenderer(content: VinylView(hue: VinylView.hue(for: track.id)).frame(width: 600, height: 600))
        renderer.scale = 1
        return renderer.platformImage
    }

    private struct VoicelessKey: Hashable {
        var level: Double
        var format: RestorationSettings.ExportFormat
        var restoredAt: Date?
    }

    private struct LoadedFiles: Hashable {
        var restored: URL?
        /// A track restored again can keep the same file name.
        var restoredAt: Date?
    }

    private struct MediaKey: Hashable {
        var analysis: Data?
        var restoredAnalysis: Data?
        var restoredAt: Date?
    }

    private func loadMedia() async {
        analysis = track.analysis
        restoredAnalysis = track.isRestored ? track.restoredAnalysis : nil
        settings = track.settings
        originalSpectrogram = PlatformImage(contentsOfFile: track.originalSpectrogramURL.path(percentEncoded: false))
        restoredSpectrogram = track.isRestored ? PlatformImage(contentsOfFile: track.restoredSpectrogramURL.path(percentEncoded: false)) : nil
        // The deck plays every track, analyzed or not; the analysis only decides what else the page shows.
        let files = LoadedFiles(restored: track.restoredURL, restoredAt: track.restoredAt)
        let areNew = files != loadedFiles
        let wasPlaying = player.isPlaying
        let position = player.currentTime
        if areNew {
            do {
                try await player.load(original: track.originalURL, restored: track.restoredURL)
            } catch {
                return
            }
            loadedFiles = files
        }
        player.setNowPlaying(title: track.title, artist: track.artist, artwork: nowPlayingArtwork)
        player.matchLoudness(
            original: analysis?.loudness?.integrated,
            restored: restoredAnalysis?.loudness?.integrated)
        guard areNew else { return }
        if track.isRestored { player.source = .restored }
        player.seek(to: position)
        if wasPlaying { player.play() }
    }
}

/// The track's vinyl, with the cover on its label when there is one, otherwise in the track's own colour.
struct ArtworkView: View {
    var data: Data?
    /// Picks the vinyl's colour when there is no artwork.
    var seed: UUID
    var spinning = false

    var body: some View {
        VinylView(hue: VinylView.hue(for: seed), artwork: data.flatMap(PlatformImage.init(data:)), spinning: spinning)
            .accessibilityHidden(true)
    }
}

private extension TrackProcessor.RestorationState {
    var title: String {
        switch (stage, engine) {
        case (.finishing, _): String(localized: "Réparations, mix et master…")
        case (.engine, .apollo): String(localized: "Restauration par l'IA…")
        case (.engine, .signal): String(localized: "Reconstruction des aigus…")
        case (.engine, .enhancementsOnly): String(localized: "Lecture du morceau…")
        }
    }

    var systemImage: String {
        switch (stage, engine) {
        case (.finishing, _): "slider.horizontal.3"
        case (.engine, .apollo): "brain"
        case (.engine, .signal): "wand.and.sparkles"
        case (.engine, .enhancementsOnly): "waveform"
        }
    }
}
