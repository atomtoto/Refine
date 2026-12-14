#if os(macOS)
import Foundation

/// A Mac has no Live Activities: the progress shows in the window, and the app keeps restoring in the background
/// like any other Mac app, so there is nothing to publish and no extra time to ask for.
///
/// The same interface as the iOS `RestorationActivities`, which `TrackProcessor` drives.
@MainActor
final class RestorationActivities {
    enum Outcome {
        case finished, failed, cancelled
    }

    func start(for track: Track, engine: RestorationSettings.Engine) async {}

    func update(_ id: UUID, fraction: Double, stage: RestorationProgress.Stage) {}

    func end(_ id: UUID, outcome: Outcome) {}

    func didEnterBackground() {}

    func didBecomeActive() {}
}

#endif
