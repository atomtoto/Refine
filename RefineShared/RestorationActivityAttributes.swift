#if os(iOS)
import ActivityKit
import SwiftUI

/// The Live Activity shown while Refine restores tracks. Compiled into both the app and the widget extension.
///
/// Everything is in the state, which goes from one track of the queue to the next: iOS doesn't let an app in the
/// background start another activity.
struct RestorationActivityAttributes: ActivityAttributes {
    enum Engine: String, Codable, Hashable {
        case signal, apollo, enhancementsOnly
    }

    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable {
            case restoring
            /// iOS suspended the app: the work resumes when Refine comes back to the foreground.
            case paused
            case finished
            case failed
        }

        enum Stage: String, Codable, Hashable {
            /// The engine itself: band replication or the neural network.
            case engine
            /// Finishing stages: highs, stereo image, attacks.
            case finishing
        }

        var phase: Phase
        var stage: Stage
        /// How far the track below is.
        var fraction: Double
        /// Its place in the queue, counted from 1.
        var place: Int
        /// How many tracks are in the queue, or were in it at the end.
        var total: Int
        /// How many of them couldn't be restored, once it is over.
        var failed = 0

        var title: String
        var artist: String?
        var engine: Engine
        /// Colours of the vinyl's label: the cover's, or the track's own hue when it has none.
        var labelColors: [Color.Resolved]
    }
}
#endif
