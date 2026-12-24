import Foundation

/// What a restoration had already done when iOS ended the app: the file its first pass was writing. Taking it up spares
/// the neural network, which is nearly all of the work, every block computed before.
final class SavedPass {
    let frameCount: Int
    private let reader: AudioReader
    private var readFrames = 0

    /// `nil` when nothing was left behind.
    /// - Parameters:
    ///   - unfinished: where the first pass writes. The file is moved out of its way.
    ///   - url: where to move it.
    init?(takingUp unfinished: URL, movedTo url: URL) {
        // A run ended while it was itself taking up another got less far than the first: the longer file wins.
        if Self.frames(in: unfinished) > Self.frames(in: url) {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.moveItem(at: unfinished, to: url)
        }
        frameCount = Self.frames(in: url)
        guard frameCount > 0, let reader = try? AudioReader(url: url) else { return nil }
        self.reader = reader
    }

    private static func frames(in url: URL) -> Int {
        (try? AudioReader(url: url))?.estimatedFrameCount ?? 0
    }

    /// Puts the saved samples in place of those that weren't computed again. To call on each part of the output, in order.
    func complete(_ output: inout [[Float]]) throws {
        let count = min(output.first?.count ?? 0, frameCount - readFrames)
        var filled = 0
        while filled < count, let block = try reader.read(maxFrames: count - filled) {
            for channel in output.indices {
                output[channel].replaceSubrange(filled..<filled + block[channel].count, with: block[channel])
            }
            filled += block[0].count
        }
        readFrames += filled
    }
}
