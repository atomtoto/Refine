import Foundation

struct RestorationJob: Sendable {
    var source: URL
    var destination: URL
    var analysis: AudioAnalysis
    var settings: RestorationSettings
    /// What it may compute with, which changes as the app comes and goes.
    var access = ComputeAccess()

    /// The engine's own output, lossless, before the finishing stages.
    var firstPassURL: URL { destination.deletingPathExtension().appendingPathExtension("pass1.caf") }
    /// The same, as far as it went before iOS ended the app.
    var savedPassURL: URL { destination.deletingPathExtension().appendingPathExtension("saved.caf") }
}

struct RestorationOutput: Sendable {
    /// Analysis of the restored file, showing the new bandwidth.
    var analysis: AudioAnalysis
    var spectrogramPNG: Data?
    /// Display name of the engine that produced it.
    var engine: String
    /// What the finishing stages did, in plain words.
    var notes: [String] = []
}

struct RestorationProgress: Sendable {
    enum Stage: Sendable {
        /// The engine itself: band replication or the neural network.
        case engine
        /// Finishing stages: highs, stereo image, attacks.
        case finishing
    }

    /// Overall fraction done.
    var fraction: Double
    var stage: Stage
    /// Restored spectrogram painted so far; `nil` keeps the previous one.
    var preview: SpectrogramImage?
    /// Share of the timeline the preview covers.
    var previewCoverage = 0.0
}

/// Anything that can turn a lossy file into a 16-bit / 44.1 kHz file.
protocol RestorationEngine: Sendable {
    /// Blocks until the file is written. Between two blocks, `job.access.checkpoint()` pauses or cancels it.
    func run(_ job: RestorationJob, progress: @escaping (RestorationProgress) -> Void) throws -> RestorationOutput
}

extension RestorationEngine {
    /// Runs away from the caller's actor, and reports to it. Even cancelled, it only returns once the work has really
    /// stopped: whoever comes next has the GPU and the memory to itself.
    nonisolated(nonsending) func restore(
        _ job: RestorationJob, progress: (RestorationProgress) -> Void
    ) async throws -> RestorationOutput {
        let (reports, continuation) = AsyncStream.makeStream(of: RestorationProgress.self)
        let work = Task.detached(priority: .userInitiated) {
            defer { continuation.finish() }
            return try run(job) { continuation.yield($0) }
        }
        return try await withTaskCancellationHandler {
            for await report in reports { progress(report) }
            return try await work.value
        } onCancel: {
            work.cancel()
        }
    }
}

extension RestorationSettings.Engine {
    /// The engine that runs this choice.
    var implementation: any RestorationEngine {
        switch self {
        case .signal: DSPRestorationEngine()
        case .apollo: ApolloRestorationEngine()
        case .enhancementsOnly: EnhancementOnlyEngine()
        }
    }
}
