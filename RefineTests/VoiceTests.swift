import AVFoundation
import Testing
@testable import Refine

@Suite(.enabled(if: VoiceReducer.isAvailable))
struct VoiceTests {
    private static let format = AVAudioFormat(standardFormatWithSampleRate: SignalFixtures.sampleRate, channels: 2)!
    private static let singer = makeSinger(seconds: 4)
    private static let band = makeBand(seconds: 4)
    /// Both together, briefly.
    private static let song = Array(zip(singer, band).map(+).prefix(60_000))

    @Test func fullLevelGivesTheMixBack() throws {
        #expect(try Self.reduce(Self.song, level: 1) == Self.song)
    }

    @Test func removesTheSingerAndKeepsTheBand() throws {
        let singer = Self.singer, band = Self.band
        let reduced = try Self.reduce(zip(singer, band).map(+), level: 0)
        // The model needs a moment to settle on what it hears.
        let heard = 44_100..<singer.count
        let leftover = Self.rms(heard.map { reduced[$0] - band[$0] })
        #expect(leftover < Self.rms(Array(singer[heard])) * 0.56, "At least 5 dB less voice")

        let instrumental = try Self.reduce(band, level: 0)
        #expect(Self.rms(heard.map { instrumental[$0] - band[$0] }) < Self.rms(Array(band[heard])) * 0.25)
    }

    @Test func levelIsAShareOfTheVoice() throws {
        let song = Self.song
        let half = try Self.reduce(song, level: 0.5), none = try Self.reduce(song, level: 0)
        // The system's model has two ways to compute, picked at each pass: their voices differ by up to 8e-4.
        // The voice peaks at 0.19 here, so this still catches a level that is off by 0.02.
        #expect(song.indices.allSatisfy { abs(half[$0] - (song[$0] + none[$0]) / 2) < 2e-3 })
    }

    /// A jump in the track must not let the voice from before through.
    @Test func restartForgetsWhatCameBefore() throws {
        let reducer = try VoiceReducer(format: Self.format, maximumFrames: 4096, level: 0)
        _ = try Self.process(Self.song, with: reducer)
        try reducer.restart()
        #expect(try Self.process([Float](repeating: 0, count: 20_000), with: reducer).allSatisfy { $0 == 0 })
    }

    @Test(arguments: [RestorationSettings.ExportFormat.alac, .wav])
    func rendersACopyInStepWithTheSong(format: RestorationSettings.ExportFormat) async throws {
        let song = Self.song
        let source = try Self.write(song)
        let destination = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(format.fileExtension)")
        try await VoicelessRenderer.render(source, to: destination, format: format, voiceLevel: 1) { _ in }

        let reader = try AudioReader(url: destination)
        var copy: [Float] = []
        while let block = try reader.read() { copy += block[0] }
        #expect(copy.count == song.count)
        // As close as 16 bits and their dither allow.
        #expect(zip(copy, song).allSatisfy { abs($0 - $1) < 3 / 32_768 })
    }

    @MainActor
    @Test func turningTheVoiceDownKeepsThePlaceInTheTrack() async throws {
        let file = try Self.write(Self.band)
        let player = ABPlayer()
        try await player.load(original: file, restored: file)
        player.seek(to: 2.5)
        player.isVoiceReduced = true
        #expect(player.isVoiceChanging)
        while player.isVoiceChanging { try await Task.sleep(for: .milliseconds(20)) }
        #expect(player.isVoiceReduced)
        #expect(player.voiceFailure == nil)
        #expect(player.currentTime == 2.5)
    }

    // MARK: - Fixtures

    /// A melody sung on changing vowels: the harmonics of a gliding note with vibrato, shaped by the resonances of a
    /// mouth, with an "s" before each syllable. Real enough for the model, and nobody's recording.
    private static func makeSinger(seconds: Double) -> [Float] {
        let vowels: [[Double]] = [[800, 1_150, 2_900], [350, 2_000, 2_800], [450, 800, 2_830], [400, 1_600, 2_700]]
        let melody = [0.0, 2, 3, 5, 7, 5, 3, -2]
        let syllable = 0.25
        let breath = SignalFixtures.whiteNoise(seconds: seconds, amplitude: 1)
        var phase = 0.0
        return breath.indices.map { i in
            let time = Double(i) / SignalFixtures.sampleRate
            let index = Int(time / syllable)
            let elapsed = time - Double(index) * syllable
            let glide = min(elapsed / 0.12, 1)
            let note = melody[(index + 7) % 8] * (1 - glide) + melody[index % 8] * glide
            let pitch = 130 * pow(2, note / 12) * (1 + 0.012 * sin(2 * .pi * 5.5 * time))
            phase += 2 * .pi * pitch / SignalFixtures.sampleRate

            let hiss = elapsed < 0.07 && i > 0 ? Double(breath[i] - breath[i - 1]) * sin(.pi * elapsed / 0.07) : 0
            let loudness = min(max(elapsed - 0.06, 0) / 0.04, 1, (syllable - elapsed) / 0.05)
            guard loudness > 0 else { return Float(0.03 * hiss) }
            var sample = 0.0
            for harmonic in 1...Int(9_000 / pitch) {
                let frequency = Double(harmonic) * pitch
                var strength = 0.02
                for (before, now) in zip(vowels[(index + 3) % 4], vowels[index % 4]) {
                    strength += 1 / (1 + pow((frequency - before * (1 - glide) - now * glide) / 90, 2))
                }
                sample += sin(Double(harmonic) * phase) * strength / pow(Double(harmonic), 0.4)
            }
            return Float(0.08 * (sample * loudness + 0.4 * hiss))
        }
    }

    /// A held chord, a bass note, and a drum on each beat.
    private static func makeBand(seconds: Double) -> [Float] {
        let noise = SignalFixtures.whiteNoise(seconds: seconds, amplitude: 0.25, seed: 7)
        return noise.indices.map { i in
            let time = Double(i) / SignalFixtures.sampleRate
            let chord = [261.6, 329.6, 392].reduce(0) { $0 + sin(2 * .pi * $1 * time) + 0.3 * sin(4 * .pi * $1 * time) }
            let bass = sin(2 * .pi * 65.4 * time)
            let drum = Double(noise[i]) * exp(-time.truncatingRemainder(dividingBy: 0.5) * 30)
            return Float(0.05 * chord + 0.15 * bass + drum)
        }
    }

    private static func rms(_ samples: [Float]) -> Float {
        (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }

    /// Runs a whole song through a new reducer, back in step with the source.
    private static func reduce(_ samples: [Float], level: Float) throws -> [Float] {
        let reducer = try VoiceReducer(format: format, maximumFrames: 4096, level: level)
        let padded = samples + [Float](repeating: 0, count: reducer.latency)
        return Array(try process(padded, with: reducer).dropFirst(reducer.latency))
    }

    private static func process(_ samples: [Float], with reducer: VoiceReducer) throws -> [Float] {
        let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        var output: [Float] = []
        for start in stride(from: 0, to: samples.count, by: 4096) {
            let part = samples[start..<min(start + 4096, samples.count)]
            block.frameLength = AVAudioFrameCount(part.count)
            for channel in 0..<2 {
                part.withUnsafeBufferPointer { block.floatChannelData![channel].update(from: $0.baseAddress!, count: $0.count) }
            }
            try reducer.process(UnsafeMutableAudioBufferListPointer(block.mutableAudioBufferList), frames: part.count)
            output += UnsafeBufferPointer(start: block.floatChannelData![0], count: part.count)
        }
        return output
    }

    private static func write(_ samples: [Float]) throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for channel in 0..<2 {
            samples.withUnsafeBufferPointer { buffer.floatChannelData![channel].update(from: $0.baseAddress!, count: samples.count) }
        }
        try file.write(from: buffer)
        file.close()
        return url
    }
}
