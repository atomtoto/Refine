import AVFoundation

/// Writes a copy of a song with the singer turned down, as long as the original and in step with it.
enum VoicelessRenderer {
    /// - Parameter voiceLevel: how much of the voice stays, from 0 (none) to 1 (all of it).
    @concurrent
    static func render(
        _ source: URL, to destination: URL, format: RestorationSettings.ExportFormat, voiceLevel: Float,
        progress: @MainActor (Double) -> Void
    ) async throws {
        let reader = try AudioReader(url: source)
        guard let streamFormat = AVAudioFormat(
            standardFormatWithSampleRate: AudioReader.targetSampleRate, channels: AVAudioChannelCount(reader.channelCount)),
              let block = AVAudioPCMBuffer(pcmFormat: streamFormat, frameCapacity: 4096), let samples = block.floatChannelData,
              let reducer = try? VoiceReducer(format: streamFormat, maximumFrames: Int(block.frameCapacity), level: voiceLevel)
        else { throw VoiceReducerError.unavailable }
        let writer = try AudioWriter(url: destination, format: format)
        var conditioner = OutputConditioner()
        // The reducer runs behind: what it gives first is not music yet.
        var lead = reducer.latency

        func pass(_ channels: [[Float]]) throws {
            let frames = channels[0].count
            for offset in stride(from: 0, to: frames, by: Int(block.frameCapacity)) {
                let count = min(Int(block.frameCapacity), frames - offset)
                block.frameLength = AVAudioFrameCount(count)
                for (channel, input) in channels.enumerated() {
                    input.withUnsafeBufferPointer { samples[channel].update(from: $0.baseAddress! + offset, count: count) }
                }
                try reducer.process(UnsafeMutableAudioBufferListPointer(block.mutableAudioBufferList), frames: count)
                let skipped = min(lead, count)
                lead -= skipped
                try writer.write(conditioner.process(channels.indices.map {
                    Array(UnsafeBufferPointer(start: samples[$0] + skipped, count: count - skipped))
                }))
            }
        }

        var frames = 0
        while let channels = try reader.read() {
            try Task.checkCancellation()
            try pass(channels)
            frames += channels[0].count
            await progress(min(Double(frames) / Double(max(reader.estimatedFrameCount, 1)), 1))
        }
        try pass(Array(repeating: Array(repeating: 0, count: reducer.latency), count: reader.channelCount))
        writer.close()
    }
}
