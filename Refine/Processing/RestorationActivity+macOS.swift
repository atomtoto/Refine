#if os(macOS)
import AppKit

/// A Mac has no Live Activities: the progress shows in the window, and the app keeps restoring in the background
/// like any other Mac app, so there is nothing to publish and no extra time to ask for. Only quitting interrupts it.
///
/// The same interface as the iOS `RestorationActivity`, which `TrackProcessor` drives.
@MainActor
final class RestorationActivity {
    var onLeave: () -> Void = {}
    var onReturn: () -> Void = {}

    init(access: ComputeAccess) {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onLeave() }
        }
    }

    func begin(with title: String, progress: TrackProcessor.QueueProgress) {}

    func show(_ track: Track, engine: RestorationSettings.Engine, progress: TrackProcessor.QueueProgress) async {}

    func update(fraction: Double, stage: RestorationProgress.Stage, progress: TrackProcessor.QueueProgress) {}

    func end(restored: Int, failed: Int) {}
}
#endif
