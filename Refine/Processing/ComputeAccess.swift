import Foundation
import Synchronization

/// What restorations may compute with at the moment. iOS refuses the GPU to an app in the background, then stops the
/// app altogether: `BackgroundTime` follows that. Everywhere else, everything is allowed.
final class ComputeAccess: Sendable {
    enum Level {
        case everything
        /// The processor alone.
        case processor
        /// Work pauses where it is.
        case nothing
    }

    private let level = Mutex(Level.everything)

    /// Returns once the GPU block under way is over, so that none is left when iOS starts refusing them.
    func allow(_ newLevel: Level) {
        level.withLock { $0 = newLevel }
    }

    var allowsGPU: Bool { level.withLock { $0 == .everything } }

    /// Runs `work` if the GPU is allowed, and keeps it so until the end. Gives `nil` otherwise.
    func withGPU<Result>(_ work: () throws -> Result) rethrows -> Result? {
        try level.withLock { $0 == .everything ? try work() : nil }
    }

    /// For blocking work, between two blocks: waits for as long as nothing is allowed, and throws once cancelled.
    func checkpoint() throws {
        try Task.checkCancellation()
        while level.withLock({ $0 == .nothing }) {
            Thread.sleep(forTimeInterval: 0.2)
            try Task.checkCancellation()
        }
    }
}
