import Accelerate
import AVFoundation

enum VoiceReducerError: LocalizedError {
    case unavailable

    var errorDescription: String? { String(localized: "La voix de ce morceau ne peut pas être isolée sur cet appareil.") }
}

/// Turns the singer down in a finished mix, with the sound isolation model built into the system: nothing to
/// download, and nothing leaves the device.
///
/// The model gives the voice alone, a little later than the music it was in. Taking it away from the same music, held
/// back by as much, leaves the instruments; at full level, the mix comes out exactly as it went in.
final class VoiceReducer {
    static let isAvailable: Bool = {
        var description = componentDescription
        return AudioComponentFindNext(nil, &description) != nil
    }()

    /// How much of the voice stays, from 0 (none) to 1 (all of it). A change is spread over the next block.
    var level: Float
    /// How many frames the output runs behind the input.
    let latency: Int

    private let unit: AUAudioUnit
    private let input: Input
    private let voice: AVAudioPCMBuffer
    private var render: AURenderBlock
    private let pullInput: AURenderPullInputBlock
    /// Share of the voice taken away at the end of the last block.
    private var removed: Float

    /// The music still waiting for its voice, `latency` frames of it, then the block being processed.
    private final class Input {
        let buffer: AVAudioPCMBuffer
        var sampleTime = 0.0

        init(buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    }

    private static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)

    /// - Parameter maximumFrames: longest block `process` will be given.
    init(format: AVAudioFormat, maximumFrames: Int, level: Float) throws {
        unit = try AUAudioUnit(componentDescription: Self.componentDescription)
        try unit.inputBusses[0].setFormat(format)
        try unit.outputBusses[0].setFormat(format)
        unit.inputBusses[0].isEnabled = true
        unit.maximumFramesToRender = AUAudioFrameCount(maximumFrames)
        // The standard model, the default, leaves most of a singer in the music.
        let parameters = [
            (kAUSoundIsolationParam_SoundToIsolate, AUValue(kAUSoundIsolationSoundType_HighQualityVoice)),
            (kAUSoundIsolationParam_WetDryMixPercent, 100),
        ]
        for (address, value) in parameters {
            guard let parameter = unit.parameterTree?.parameter(withAddress: AUParameterAddress(address)) else {
                throw VoiceReducerError.unavailable
            }
            parameter.value = value
        }
        try unit.allocateRenderResources()

        let latency = Int((unit.latency * format.sampleRate).rounded())
        guard let held = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(latency + maximumFrames)),
              let voice = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(maximumFrames)),
              held.floatChannelData != nil, !format.isInterleaved
        else { throw VoiceReducerError.unavailable }
        held.frameLength = held.frameCapacity
        let input = Input(buffer: held)
        self.latency = latency
        self.input = input
        self.voice = voice
        self.level = level
        removed = 1 - level
        render = unit.renderBlock
        pullInput = { _, timestamp, frames, _, list in
            let offset = latency + Int(timestamp.pointee.mSampleTime - input.sampleTime)
            for (channel, target) in UnsafeMutableAudioBufferListPointer(list).enumerated() {
                target.mData?.copyMemory(
                    from: input.buffer.floatChannelData![channel] + offset,
                    byteCount: Int(frames) * MemoryLayout<Float>.stride)
            }
            return noErr
        }
        clearInput()
    }

    /// Forgets what came before, for a jump in the track. The unit's own `reset` lets a trace of the last voice through.
    func restart() throws {
        guard input.sampleTime > 0 else { return }
        unit.deallocateRenderResources()
        try unit.allocateRenderResources()
        render = unit.renderBlock
        removed = 1 - level
        clearInput()
    }

    /// Replaces a block with the music from `latency` frames earlier, its voice at `level`.
    func process(_ block: UnsafeMutableAudioBufferListPointer, frames: Int) throws {
        guard frames > 0, let held = input.buffer.floatChannelData, let voices = voice.floatChannelData else { return }
        let channels = 0..<min(block.count, Int(voice.format.channelCount))
        for channel in channels {
            guard let samples = block[channel].mData?.assumingMemoryBound(to: Float.self) else { return }
            (held[channel] + latency).update(from: samples, count: frames)
        }

        var flags = AudioUnitRenderActionFlags()
        var timestamp = AudioTimeStamp()
        timestamp.mSampleTime = input.sampleTime
        timestamp.mFlags = .sampleTimeValid
        voice.frameLength = AVAudioFrameCount(frames)
        let status = render(&flags, &timestamp, AUAudioFrameCount(frames), 0, voice.mutableAudioBufferList, pullInput)
        guard status == noErr else { throw VoiceReducerError.unavailable }
        input.sampleTime += Double(frames)

        let target = 1 - level
        for channel in channels {
            guard let output = block[channel].mData?.assumingMemoryBound(to: Float.self) else { return }
            var gain = removed
            var step = (target - removed) / Float(frames)
            vDSP_vrampmul(voices[channel], 1, &gain, &step, voices[channel], 1, vDSP_Length(frames))
            vDSP_vsub(voices[channel], 1, held[channel], 1, output, 1, vDSP_Length(frames))
            held[channel].update(from: held[channel] + frames, count: latency)
        }
        removed = target
    }

    private func clearInput() {
        for channel in 0..<Int(input.buffer.format.channelCount) {
            input.buffer.floatChannelData?[channel].update(repeating: 0, count: Int(input.buffer.frameCapacity))
        }
        input.sampleTime = 0
    }
}
