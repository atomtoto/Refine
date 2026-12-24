import Foundation
import Observation
import SwiftData

/// Owns long-running work (analysis, restoration) so it survives navigation, and publishes its progress.
@MainActor
@Observable
final class TrackProcessor {
    struct RestorationState {
        var fraction: Double
        var stage: RestorationProgress.Stage = .engine
        var preview: SpectrogramImage?
        /// Share of the timeline `preview` covers.
        var previewCoverage: Double = 0
        var engine: RestorationSettings.Engine
    }

    /// How far the restorations are, all together.
    struct QueueProgress: Equatable {
        /// Place of the track being restored, counted from 1.
        var place: Int
        var total: Int
        var fraction: Double
    }

    /// The restorations under way. Those that wait for their turn are only in the queue.
    private var restorations: [UUID: RestorationState] = [:]
    var lastError: String?

    /// Half the cores: twenty files then take a little longer than all at once, but the first results come sooner.
    private let analyses = WorkQueue(limit: max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
    private let queue = WorkQueue(limit: TrackProcessor.restorationsAtOnce)
    /// Since the queue was last empty.
    private var restoredCount = 0
    private var failures: [(title: String, reason: String)] = []

    /// What was asked for each track of the queue.
    @ObservationIgnored private var requests: [UUID: RestorationSettings] = [:]
    @ObservationIgnored private var isAway = false
    private let access: ComputeAccess
    private let activity: RestorationActivity
    private let engine: (RestorationSettings.Engine) -> any RestorationEngine
    private let defaults: UserDefaults

    #if os(macOS)
    /// Two of the engines without AI go twice as fast as one. Apollo has the GPU busy by itself: a second one would only
    /// double the memory, so it stays alone.
    private static let restorationsAtOnce = 2
    #else
    private static let restorationsAtOnce = 1
    #endif

    init(
        engine: @escaping (RestorationSettings.Engine) -> any RestorationEngine = \.implementation,
        defaults: UserDefaults = .standard
    ) {
        self.engine = engine
        self.defaults = defaults
        access = ComputeAccess()
        activity = RestorationActivity(access: access)
        TrackFiles.removeExports()
        queue.onIdle = { [weak self] in self?.queueDidEmpty() }
        activity.onLeave = { [weak self] in
            self?.isAway = true
            self?.saveQueue()
        }
        activity.onReturn = { [weak self] in
            self?.isAway = false
            self?.defaults.removeObject(forKey: Self.interruptedKey)
        }
    }

    // MARK: - Import

    @discardableResult
    func importFiles(_ urls: [URL], into context: ModelContext) -> [Track] {
        var imported: [Track] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let id = UUID()
            do {
                let fileName = try TrackFiles.importFile(at: url, id: id)
                let track = Track(id: id, title: url.deletingPathExtension().lastPathComponent, originalFileName: fileName)
                context.insert(track)
                imported.append(track)
            } catch {
                TrackFiles.removeFiles(for: id)
                lastError = String(localized: "Impossible d'importer « \(url.lastPathComponent) » : \(error.localizedDescription)")
            }
        }
        // From the top of the library, which lists the latest first.
        for track in imported.reversed() { analyze(track) }
        return imported
    }

    // MARK: - Analysis

    /// Picks up what a previous launch left unfinished: analyses cut short (the spectrum would otherwise wait
    /// forever), and the restorations iOS or a quit interrupted.
    func resumeInterruptedWork(_ tracks: [Track]) {
        let interrupted = takeInterruptedRestorations()
        for track in tracks where !queue.contains(track.id) {
            if !interrupted.contains(where: { $0.id == track.id }) { TrackFiles.removeLeftovers(for: track.id) }
            guard track.failureMessage == nil, !analyses.contains(track.id) else { continue }
            let hasSpectrogram = FileManager.default.fileExists(atPath: track.originalSpectrogramURL.path(percentEncoded: false))
            // Analyses from before the loudness and tonal diagnostics are refreshed too.
            if track.analysis?.loudness == nil || !hasSpectrogram { analyze(track) }
        }
        let resumed = interrupted.compactMap { request in
            tracks.first { $0.id == request.id }.map { (track: $0, settings: request.settings) }
        }
        enqueue(resumed, resuming: true)
    }

    func isAnalyzing(_ track: Track) -> Bool { analyses.contains(track.id) }

    func analyze(_ track: Track) {
        let id = track.id
        let url = track.originalURL
        let spectrogramURL = track.originalSpectrogramURL
        track.failureMessage = nil
        analyses.add(id) { [self] in
            async let metadata = TrackMetadata.load(from: url)
            do {
                let output = try await AudioAnalyzer.analyze(url: url)
                let tags = await metadata
                try Task.checkCancellation()
                if let title = tags.title { track.title = title }
                track.artist = tags.artist
                track.artworkData = tags.artwork
                track.thumbnailData = tags.thumbnail
                var analysis = output.analysis
                analysis.declaredBitrate = tags.bitrate
                try output.spectrogramPNG?.write(to: spectrogramURL)
                track.analysis = analysis
            } catch {
                _ = await metadata
                // Deleted in the meantime: there is nothing left to write to.
                guard !Task.isCancelled else { return }
                track.failureMessage = error.localizedDescription
            }
            queue.advance()
        }
    }

    // MARK: - Restoration

    /// `nil` when the track isn't being restored.
    func restoration(of track: Track) -> RestorationState? {
        if let state = restorations[track.id] { return state }
        // Its turn has just come.
        guard queue.running.contains(track.id), let settings = requests[track.id] else { return nil }
        return RestorationState(fraction: 0, engine: settings.engine)
    }

    /// Waiting for its turn, or being restored.
    func isQueued(_ track: Track) -> Bool { queue.contains(track.id) }

    /// `nil` when there is nothing to restore.
    var queueProgress: QueueProgress? {
        let left = queue.ids.count
        guard left > 0 else { return nil }
        let done = restoredCount + failures.count
        let underWay = restorations.values.reduce(0) { $0 + $1.fraction }
        return QueueProgress(place: done + 1, total: done + left, fraction: (Double(done) + underWay) / Double(done + left))
    }

    /// Restores tracks one after the other, in this order. The settings become the starting point of the next ones.
    func restore(_ tracks: [Track], with settings: RestorationSettings) {
        settings.saveAsLastUsed(in: defaults)
        enqueue(tracks.map { ($0, settings) })
    }

    func cancelRestoration(of track: Track) {
        forget(track.id)
        queue.cancel(track.id)
    }

    func cancelAllRestorations() {
        queue.ids.forEach(forget)
        queue.cancelAll()
    }

    private func forget(_ id: UUID) {
        restorations[id] = nil
        requests[id] = nil
        TrackFiles.removeLeftovers(for: id)
    }

    /// - Parameter resuming: whether to take up what an earlier launch computed.
    private func enqueue(_ added: [(track: Track, settings: RestorationSettings)], resuming: Bool = false) {
        for (track, settings) in added where track.failureMessage == nil && !queue.contains(track.id) {
            requests[track.id] = settings
            queue.add(track.id, alone: settings.engine == .apollo) {
                // Added right after its import, a track waits for its analysis.
                track.analysisData != nil || track.failureMessage != nil
            } work: { [self] in
                await run(track, with: settings, resuming: resuming)
            }
        }
        guard let title = added.first?.track.title, let progress = queueProgress else { return }
        activity.begin(with: title, progress: progress)
    }

    private func run(_ track: Track, with settings: RestorationSettings, resuming: Bool) async {
        // Deleted, or found unreadable, while it waited.
        guard !Task.isCancelled, let analysis = track.analysis else { return }
        let id = track.id
        let title = track.title
        if !resuming { TrackFiles.removeLeftovers(for: id) }
        let job = RestorationJob(
            source: track.originalURL,
            destination: track.directory.appending(path: "restoring.\(settings.exportFormat.fileExtension)"),
            analysis: analysis, settings: settings, access: access)
        restorations[id] = RestorationState(fraction: 0, engine: settings.engine)
        if let progress = queueProgress { await activity.show(track, engine: settings.engine, progress: progress) }
        do {
            let output = try await engine(settings.engine).restore(job) { report($0, of: id) }
            try Task.checkCancellation()
            try keep(output, of: job, in: track)
            restoredCount += 1
        } catch {
            try? FileManager.default.removeItem(at: job.destination)
            // Cancelled: what it left was forgotten already, and the track may be gone.
            guard !Task.isCancelled else { return }
            failures.append((title, error.localizedDescription))
        }
        restorations[id] = nil
        requests[id] = nil
        if isAway { saveQueue() }
    }

    private func report(_ progress: RestorationProgress, of id: UUID) {
        // Once cancelled, it still reports until it stops.
        guard var state = restorations[id] else { return }
        state.fraction = progress.fraction
        state.stage = progress.stage
        if let preview = progress.preview {
            state.preview = preview
            state.previewCoverage = progress.previewCoverage
        }
        restorations[id] = state
        guard let queueProgress else { return }
        activity.update(fraction: state.fraction, stage: state.stage, progress: queueProgress)
    }

    private func keep(_ output: RestorationOutput, of job: RestorationJob, in track: Track) throws {
        if let previous = track.restoredURL { try? FileManager.default.removeItem(at: previous) }
        let name = TrackFiles.exportName(
            title: track.title, artist: track.artist, fileExtension: job.settings.exportFormat.fileExtension)
        let url = track.directory.appending(path: name)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: job.destination, to: url)
        try output.spectrogramPNG?.write(to: track.restoredSpectrogramURL)
        track.settings = job.settings
        track.restoredFileName = name
        track.restoredAnalysis = output.analysis
        track.restoredEngine = output.engine
        track.restorationNotes = output.notes.isEmpty ? nil : output.notes.joined(separator: "\n")
        track.restoredAt = .now
        // Now rather than at the next autosave: iOS may end the app before, once it is off the screen.
        try? track.modelContext?.save()
    }

    private func queueDidEmpty() {
        let restored = restoredCount
        let failures = failures
        restoredCount = 0
        self.failures = []
        if let first = failures.first {
            lastError = failures.count == 1
                ? String(localized: "La restauration de « \(first.title) » a échoué : \(first.reason)")
                : String(localized: "\(failures.count) restaurations ont échoué, dont celle de « \(first.title) » : \(first.reason)")
        }
        activity.end(restored: restored, failed: failures.count)
    }

    // MARK: - Interruption

    private struct Request: Codable {
        var id: UUID
        var settings: RestorationSettings
    }

    private static let interruptedKey = "interruptedRestorations"

    /// Notes what is left to restore, for the next launch: iOS may end an app that isn't on screen without a word. Only
    /// done then, so that a track that crashed the app isn't taken up again and again.
    func saveQueue() {
        let left = queue.ids.compactMap { id in requests[id].map { Request(id: id, settings: $0) } }
        defaults.set(left.isEmpty ? nil : try? JSONEncoder().encode(left), forKey: Self.interruptedKey)
    }

    private func takeInterruptedRestorations() -> [Request] {
        guard let data = defaults.data(forKey: Self.interruptedKey) else { return [] }
        defaults.removeObject(forKey: Self.interruptedKey)
        return (try? JSONDecoder().decode([Request].self, from: data)) ?? []
    }

    // MARK: - Deletion

    func delete(_ track: Track, from context: ModelContext) {
        analyses.cancel(track.id)
        cancelRestoration(of: track)
        TrackFiles.removeFiles(for: track.id)
        context.delete(track)
    }
}
