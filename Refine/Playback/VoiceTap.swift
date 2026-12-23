import AVFoundation
import MediaToolbox
import Synchronization

/// Passes what an `AVPlayerItem` plays through a `VoiceReducer`, on its way to the output.
final class VoiceTap: Sendable {
    /// The reducer and where its next block starts if the music goes on: a block from anywhere else follows a jump.
    /// Only the tap's callbacks touch them, and the system makes these one at a time.
    nonisolated(unsafe) private var reducer: VoiceReducer?
    nonisolated(unsafe) private var nextStart = CMTime.invalid
    private let currentLevel: Atomic<Float>
    /// What came of `prepare`: how far the sound comes out behind the item's own clock.
    private let preparation = Mutex<Result<TimeInterval, VoiceReducerError>?>(nil)

    /// How much of the voice stays, from 0 (none) to 1 (all of it).
    var level: Float {
        get { currentLevel.load(ordering: .relaxed) }
        set { currentLevel.store(newValue, ordering: .relaxed) }
    }

    init(level: Float) {
        currentLevel = Atomic(level)
    }

    /// How far the sound comes out behind the item's own clock, once the player has prepared the tap.
    func latency() async throws -> TimeInterval {
        for _ in 0..<250 {
            if let outcome = preparation.withLock({ $0 }) { return try outcome.get() }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw VoiceReducerError.unavailable
    }

    @MainActor
    func attach(to item: AVPlayerItem, track: AVAssetTrack) throws {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(self).toOpaque(),
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: { Unmanaged<VoiceTap>.fromOpaque(MTAudioProcessingTapGetStorage($0)).release() },
            prepare: { VoiceTap.of($0).prepare(maximumFrames: $1, format: $2.pointee) },
            unprepare: { VoiceTap.of($0).unprepare() },
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                var range = CMTimeRange.invalid
                let status = MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, &range, framesOut)
                guard status == noErr else { return }
                VoiceTap.of(tap).process(UnsafeMutableAudioBufferListPointer(buffers), frames: framesOut.pointee, range: range)
            })
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged.passUnretained(self).release()
            throw VoiceReducerError.unavailable
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
    }

    // MARK: - Audio thread

    private static func of(_ tap: MTAudioProcessingTap) -> VoiceTap {
        Unmanaged<VoiceTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    private func prepare(maximumFrames: CMItemCount, format: AudioStreamBasicDescription) {
        var description = format
        // Beyond stereo a layout is required, but here the channels only have to stay in order.
        let layout = format.mChannelsPerFrame > 2
            ? AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | format.mChannelsPerFrame) : nil
        reducer = AVAudioFormat(streamDescription: &description, channelLayout: layout).flatMap {
            try? VoiceReducer(format: $0, maximumFrames: maximumFrames, level: level)
        }
        nextStart = .invalid
        let latency = reducer.map { Double($0.latency) / format.mSampleRate }
        preparation.withLock { $0 = latency.map(Result.success) ?? .failure(.unavailable) }
    }

    private func unprepare() {
        reducer = nil
    }

    private func process(_ block: UnsafeMutableAudioBufferListPointer, frames: CMItemCount, range: CMTimeRange) {
        guard let reducer else { return }
        // A paused player goes on asking for sound: it is handed silence, from nowhere in the track.
        guard range.start.isNumeric, range.duration > .zero else {
            nextStart = .invalid
            return
        }
        do {
            if !nextStart.isNumeric || abs((range.start - nextStart).seconds) > 0.001 { try reducer.restart() }
            reducer.level = level
            try reducer.process(block, frames: frames)
            nextStart = range.end
        } catch {
            nextStart = .invalid
        }
    }
}
