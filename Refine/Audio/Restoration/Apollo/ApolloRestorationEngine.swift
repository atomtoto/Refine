import Foundation

/// Restoration by Apollo, a neural network trained to turn MP3-compressed music (24–128 kbps) back into
/// full-band audio. It rebuilds the missing highs and also repairs the encoder's artefacts below the cutoff;
/// the shared finishing stages then take care of the level of the new highs, the stereo image and pre-echo.
///
/// Each channel goes through a `SpectralBlockProcessor` feeding blocks of STFT frames (384 frames, ≈ 3.8 s,
/// for the bundled model) to the network, keeping the central frames of each block. The network's output is
/// used as is: blending the original back in would bring its artefacts back too.
struct ApolloRestorationEngine: RestorationEngine {
    static let name = String(localized: "IA Apollo")
    /// Frames of context recomputed on each side of a block (0.48 s). The network's time convolutions reach
    /// ±54 frames, but with weights that fade towards the edges; the end-to-end test bounds the difference.
    static let margin = 48

    /// Share of the overall progress: the finishing stages take the rest.
    private static let share = 0.85

    func run(_ job: RestorationJob, progress: @escaping (RestorationProgress) -> Void) throws -> RestorationOutput {
        let saved = SavedPass(takingUp: job.firstPassURL, movedTo: job.savedPassURL)
        defer { try? FileManager.default.removeItem(at: job.savedPassURL) }
        return try RestorationPipeline.run(
            job, engineName: Self.name, engineShare: Self.share, progress: progress
        ) { reader, sink in
            let model: any SpectralModel = switch job.settings.computeUnits {
            case .gpu:
                try GPUFirstModel(access: job.access) {
                    try SharedApolloModel()
                } processor: {
                    try ApolloModel(computeUnits: .cpuOnly)
                }
            case .cpu: try ApolloModel(computeUnits: .cpuOnly)
            }
            let stft = MatrixSTFT(size: ApolloModel.frameSize, hop: ApolloModel.hop)
            let processors = (0..<reader.channelCount).map { _ in
                SpectralBlockProcessor(stft: stft, model: model, margin: Self.margin, knownSamples: saved?.frameCount ?? 0)
            }
            let declipper = job.settings.declip && job.analysis.isClipped ? Declipper() : nil
            // Rebuilt peaks need somewhere to go.
            let preGain: Float = declipper == nil ? 1 : 0.89

            let expected = Double(max(reader.estimatedFrameCount * reader.channelCount, 1))
            var restored = 0
            /// Each channel's share is worth a report: on the processor a block takes seconds, and iOS ends the
            /// background work that seems stuck.
            func report(_ samples: [Float]) -> [Float] {
                guard !samples.isEmpty else { return samples }
                restored += samples.count
                progress(RestorationProgress(fraction: Self.share * min(Double(restored) / expected, 1), stage: .engine))
                return samples
            }

            while var block = try reader.read(maxFrames: 44_100) {
                try job.access.checkpoint()
                if let declipper {
                    for index in block.indices { declipper.process(&block[index]) }
                    block = block.map { $0.map { $0 * preGain } }
                }
                var output = try zip(processors, block).map { report(try $0.process($1)) }
                try saved?.complete(&output)
                try sink(output)
            }
            try job.access.checkpoint()
            var output = try processors.map { report(try $0.finish()) }
            try saved?.complete(&output)
            try sink(output)
        }
    }
}
