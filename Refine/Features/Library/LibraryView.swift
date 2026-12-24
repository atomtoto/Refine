import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Query(sort: \Track.importedAt, order: .reverse) private var tracks: [Track]
    @Environment(TrackProcessor.self) private var processor
    @Environment(\.modelContext) private var modelContext

    @State private var selection: Track?
    @State private var searchText = ""
    @State private var importing = false
    @State private var showingSettings = false
    @State private var restoringAll = false
    @State private var exporting: ExportedFile?

    static let importableTypes: [UTType] = [.mp3, .audio, .mpeg4Audio, .wav, .aiff]
        + [UTType("org.xiph.flac")].compactMap { $0 }

    private var filteredTracks: [Track] {
        guard !searchText.isEmpty else { return tracks }
        return tracks.filter {
            $0.title.localizedStandardContains(searchText) || ($0.artist?.localizedStandardContains(searchText) ?? false)
        }
    }

    /// What « Tout restaurer » restores: the tracks on screen that have no restored version yet, from top to bottom.
    private var restorableTracks: [Track] {
        filteredTracks.filter { !$0.isRestored && $0.failureMessage == nil && !processor.isQueued($0) }
    }

    var body: some View {
        NavigationSplitView {
            // Nothing to search in an empty library.
            Group {
                if tracks.isEmpty {
                    trackList
                } else {
                    trackList.searchable(text: $searchText, prompt: "Titre ou artiste")
                }
            }
            .navigationTitle("Refine")
            #if os(macOS)
            // Left to itself, the sidebar is too narrow for the titles and pushes the import button into the overflow menu.
            .navigationSplitViewColumnWidth(min: 240, ideal: 300)
            #endif
            // iOS opens the settings from a sheet; on the Mac they are the app's own Settings window (⌘,).
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    Button("Réglages", systemImage: "gearshape") { showingSettings = true }
                        .help("Réglages")
                }
                #endif
                if !restorableTracks.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Tout restaurer", systemImage: "wand.and.sparkles") { restoringAll = true }
                            .help("Restaurer les morceaux qui n'ont pas encore de version restaurée")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Importer", systemImage: "plus") { importing = true }
                        .help("Importer des fichiers audio")
                }
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
            .sheet(isPresented: $restoringAll) {
                RestoreSettingsView(settings: .lastUsed(), trackCount: restorableTracks.count) { settings in
                    processor.restore(restorableTracks, with: settings)
                }
                .platformSheetSizing()
            }
            .overlay {
                if tracks.isEmpty {
                    emptyState
                } else if filteredTracks.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
        } detail: {
            // The stack stays when nothing is selected. On iPhone, a page that arrives along with its stack never
            // starts its tasks: a track imported after going back to the library waited for its analysis forever.
            NavigationStack {
                if let selection {
                    TrackDetailView(track: selection)
                        .id(selection.id)
                } else {
                    ContentUnavailableView(
                        "Aucun morceau sélectionné",
                        systemImage: "waveform",
                        description: Text("Choisissez un morceau pour voir son spectre."))
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.importableTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { importFiles(urls) }
        }
        .onOpenURL { url in
            // A file opened from the Finder (or another app) lives outside the sandbox: `importFiles` reads it
            // through its security-scoped URL and copies it into Refine's own storage.
            importFiles([url])
        }
        // On iPad, a list with rows refuses what comes from another app: only the track page takes it then.
        .dropDestination(for: DroppedAudio.self) { files, _ in
            importFiles(files.map(\.url))
            files.forEach { $0.discard() }
        }
        .task { processor.resumeInterruptedWork(tracks) }
        .alert(
            "Oups",
            isPresented: Binding(get: { processor.lastError != nil }, set: { if !$0 { processor.lastError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(processor.lastError ?? "")
        }
        .platformExportPanel($exporting)
    }

    private var trackList: some View {
        List(selection: $selection) {
            if let progress = processor.queueProgress, progress.total > 1 {
                Section {
                    ProgressView(value: progress.fraction) {
                        Text("Restauration : \(progress.place) sur \(progress.total)")
                    }
                    Button("Tout annuler") { processor.cancelAllRestorations() }
                        #if os(iOS)
                        // In a sidebar, a button's title would otherwise look like that of a track.
                        .foregroundStyle(.tint)
                        #endif
                }
            }
            // The selection alone opens the page, without a `NavigationLink`. With one, on iPhone, a page opened after
            // going back to the library appeared then disappeared at once for SwiftUI, which cancelled its tasks:
            // its player stayed empty.
            ForEach(filteredTracks) { track in
                TrackRow(track: track)
                    .accessibilityElement(children: .combine)
                    #if os(iOS)
                    .accessibilityAddTraits(.isButton)
                    #endif
                    .swipeActions {
                        Button("Supprimer", systemImage: "trash", role: .destructive) { delete(track) }
                        if processor.isQueued(track) { cancelButton(for: track) }
                    }
                    .contextMenu {
                        if processor.isQueued(track) { cancelButton(for: track) }
                        if let restoredURL = track.restoredURL {
                            ExportFile(item: restoredURL, track: track, exporting: $exporting) {
                                Label("Partager la version restaurée", systemImage: "square.and.arrow.up")
                            }
                        }
                        ExportFile(item: track.originalURL, exporting: $exporting) {
                            Label("Partager l'original", systemImage: "doc.on.doc")
                        }
                        Divider()
                        Button("Supprimer", systemImage: "trash", role: .destructive) { delete(track) }
                    }
                    .tag(track)
            }
        }
    }

    private func cancelButton(for track: Track) -> some View {
        Button("Annuler la restauration", systemImage: "xmark.circle") { processor.cancelRestoration(of: track) }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Redonnez de l'air à vos MP3", systemImage: "waveform.badge.magnifyingglass")
        } description: {
            Text("Importez un fichier : Refine révèle ce que la compression a coupé, puis reconstruit les aigus et l'exporte en qualité CD.")
        } actions: {
            Button("Importer un fichier", systemImage: "plus") { importing = true }
                .buttonStyle(.glassProminent)
        }
    }

    private func importFiles(_ urls: [URL]) {
        let imported = processor.importFiles(urls, into: modelContext)
        if imported.count == 1 { selection = imported.first }
    }

    private func delete(_ track: Track) {
        if selection == track { selection = nil }
        processor.delete(track, from: modelContext)
    }
}
