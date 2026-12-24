import Foundation
import Synchronization
import Testing
@testable import Refine

/// Losing the GPU, then everything, as an iPhone app does when it leaves the screen.
struct ComputeAccessTests {
    /// Multiplies what it is given, to tell which model did the work.
    private final class Gain: SpectralModel {
        let frameCount = 8
        let gain: Float
        var isBroken = false
        private(set) var callCount = 0

        init(_ gain: Float) { self.gain = gain }

        func transform(real: inout [Float], imag: inout [Float]) throws {
            callCount += 1
            // Fails with the work half done, like a GPU whose commands are refused.
            real = real.map { $0 * gain }
            if isBroken { throw ApolloError.unexpectedOutput }
            imag = imag.map { $0 * gain }
        }
    }

    private func transform(_ model: some SpectralModel) throws -> [Float] {
        var real: [Float] = [1, 2]
        var imag: [Float] = [3, 4]
        try model.transform(real: &real, imag: &imag)
        return real + imag
    }

    @Test func theProcessorTakesOverWithoutTheGPU() throws {
        let access = ComputeAccess()
        let gpu = Gain(2), processor = Gain(3)
        var loads = 0
        let model = try GPUFirstModel(access: access) { gpu } processor: {
            loads += 1
            return processor
        }
        #expect(try transform(model) == [2, 4, 6, 8])
        #expect(loads == 0)

        access.allow(.processor)
        #expect(try transform(model) == [3, 6, 9, 12])
        #expect(try transform(model) == [3, 6, 9, 12])
        #expect(gpu.callCount == 1)
        #expect(loads == 1)

        access.allow(.everything)
        #expect(try transform(model) == [2, 4, 6, 8])

        // Refused in the middle of a block: the same block is computed again, from the start.
        gpu.isBroken = true
        #expect(try transform(model) == [3, 6, 9, 12])
        #expect(gpu.callCount == 3)
    }

    @Test func aRestorationCanStartWithoutTheGPU() throws {
        struct Refused: Error {}
        let access = ComputeAccess()
        access.allow(.processor)
        let model = try GPUFirstModel(access: access) { throw Refused() } processor: { Gain(3) }
        #expect(try transform(model) == [3, 6, 9, 12])
        // Still refused once allowed.
        access.allow(.everything)
        #expect(try transform(model) == [3, 6, 9, 12])
    }

    @Test func workPausesUntilSomethingIsAllowed() async throws {
        let access = ComputeAccess()
        access.allow(.nothing)
        let passed = Mutex(0)
        let work = Task.detached {
            for _ in 0..<3 {
                try access.checkpoint()
                passed.withLock { $0 += 1 }
            }
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(passed.withLock { $0 } == 0)
        access.allow(.processor)
        try await work.value
        #expect(passed.withLock { $0 } == 3)
    }

    @Test func pausedWorkCanBeCancelled() async {
        let access = ComputeAccess()
        access.allow(.nothing)
        let work = Task.detached { try access.checkpoint() }
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
    }
}

/// Taking up a first pass where it stopped gives the very file an uninterrupted one would have.
struct ResumeTests {
    /// Every frame depends on its neighbours, as in a network, so a missing block would be heard past its end.
    private final class Blur: SpectralModel {
        let frameCount = 32
        private(set) var callCount = 0

        func transform(real: inout [Float], imag: inout [Float]) {
            callCount += 1
            let rows = real.count / frameCount
            func blur(_ matrix: [Float]) -> [Float] {
                var result = matrix
                for row in 0..<rows {
                    for column in 1..<frameCount - 1 {
                        let index = row * frameCount + column
                        result[index] = (matrix[index - 1] + matrix[index] + matrix[index + 1]) / 3
                    }
                }
                return result
            }
            real = blur(real)
            imag = blur(imag)
        }
    }

    @Test(arguments: [0, 1, 5_000, 20_001, 44_100, 70_000, 88_200])
    func knownSamplesSpareTheModel(count: Int) throws {
        let input = SignalFixtures.whiteNoise(seconds: 2)
        let stft = MatrixSTFT(size: ApolloModel.frameSize, hop: ApolloModel.hop)
        func run(knownSamples: Int) throws -> (output: [Float], calls: Int) {
            let model = Blur()
            let processor = SpectralBlockProcessor(stft: stft, model: model, margin: 4, knownSamples: knownSamples)
            var output: [Float] = []
            for start in stride(from: 0, to: input.count, by: 9_000) {
                output += try processor.process(Array(input[start..<min(start + 9_000, input.count)]))
            }
            return (try output + processor.finish(), model.callCount)
        }
        let whole = try run(knownSamples: 0)
        let resumed = try run(knownSamples: count)
        #expect(resumed.output.count == whole.output.count)
        #expect(Array(resumed.output[count...]) == Array(whole.output[count...]))
        // A block keeps 24 frames: all but those that reach past the known samples are spared.
        #expect(whole.calls - resumed.calls >= count / (24 * ApolloModel.hop) - 1)
        #expect(resumed.calls >= 1)
    }

    @Test func savedSamplesReplaceTheMissingOnes() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let unfinished = folder.appending(path: "restoring.pass1.caf")
        let url = folder.appending(path: "restoring.saved.caf")
        #expect(SavedPass(takingUp: unfinished, movedTo: url) == nil)

        let channels = [SignalFixtures.whiteNoise(seconds: 1.5), SignalFixtures.whiteNoise(seconds: 1.5, seed: 7)]
        /// Leaves a file nobody closed, as an ended app does. The latest samples may not have reached the disk.
        func leave(_ count: Int) throws {
            let writing = folder.appending(path: "writing.caf")
            let stage = try IntermediateStage(url: writing, channelCount: 2, expectedFrames: count, share: 1) { _ in }
            try stage.write(channels.map { Array($0[..<count]) })
            try? FileManager.default.removeItem(at: unfinished)
            try FileManager.default.copyItem(at: writing, to: unfinished)
            stage.close()
        }
        try leave(30_000)
        let first = try #require(SavedPass(takingUp: unfinished, movedTo: url)).frameCount
        #expect((1...30_000).contains(first))
        // Ended again soon after it took up the first file, then after it went further: the longer file is kept.
        try leave(500)
        #expect(try #require(SavedPass(takingUp: unfinished, movedTo: url)).frameCount == first)
        try leave(60_000)
        let pass = try #require(SavedPass(takingUp: unfinished, movedTo: url))
        let saved = pass.frameCount
        #expect((30_001...60_000).contains(saved))

        var output: [[Float]] = [[], []]
        for size in [0, 40_000, 7, 50_000] {
            var part = [[Float]](repeating: [Float](repeating: 9, count: size), count: 2)
            try pass.complete(&part)
            for channel in 0..<2 { output[channel] += part[channel] }
        }
        for channel in 0..<2 {
            #expect(Array(output[channel][..<saved]) == Array(channels[channel][..<saved]))
            #expect(output[channel][saved...].allSatisfy { $0 == 9 })
        }
    }
}
