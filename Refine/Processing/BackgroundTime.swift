#if os(iOS)
import BackgroundTasks
import OSLog
import UIKit

/// Keeps the restorations going once Refine leaves the screen, for as long as iOS lets it. Until then, the screen stays
/// on for them: turning off by itself, it would send Refine to the background.
///
/// iOS is asked for a continued processing task, made for work a person started: it shows how far that is, with a button
/// to stop it. Until it begins, or if iOS refuses it, an app only gets a few more seconds. The GPU is out of reach either
/// way, so the work goes on with the processor alone. Out of time, it pauses until Refine is back.
@MainActor
final class BackgroundTime {
    var onLeave: () -> Void = {}
    var onReturn: () -> Void = {}
    /// Out of time. iOS suspends the app soon after this returns.
    var onPause: () async -> Void = {}
    var onResume: () -> Void = {}

    private let access: ComputeAccess
    private var level = ComputeAccess.Level.everything
    private var observers: [NotificationCenter.ObservationToken] = []
    private var isInFront = true

    private var isWorking = false {
        // SwiftUI has nothing for this. iOS only heeds it while Refine is in front.
        didSet { UIApplication.shared.isIdleTimerDisabled = isWorking }
    }
    private var title = ""
    private var subtitle = ""
    private var progress = (done: Int64(0), total: Int64(1))

    private var task: BGContinuedProcessingTask?
    /// The request iOS hasn't answered yet.
    private var request: String?
    /// The few seconds any app is given.
    private var grace = UIBackgroundTaskIdentifier.invalid

    init(access: ComputeAccess) {
        self.access = access
        // Rather than the scene phase, which only changes with SwiftUI's next update: iOS refuses the GPU from here on.
        let center = NotificationCenter.default
        observers = [
            center.addObserver(of: UIApplication.self, for: .didEnterBackground) { [weak self] _ in self?.leave() },
            center.addObserver(of: UIApplication.self, for: .didBecomeActive) { [weak self] _ in self?.comeBack() },
            // Closed from the app switcher.
            center.addObserver(of: UIApplication.self, for: .willTerminate) { [weak self] _ in self?.onLeave() },
        ]
    }

    // MARK: - Work

    /// Tells iOS how far the work is. It ends the tasks that seem stuck.
    func report(title: String, subtitle: String, done: Double, of total: Int) {
        self.title = title
        self.subtitle = subtitle
        progress = (Int64(done * 1_000), Int64(total * 1_000))
        refresh()
    }

    /// To call from the action that starts the work: iOS only gives time to what someone just asked for.
    func begin() {
        isWorking = true
        askForTime()
    }

    /// - Parameter farewell: what is left to do before iOS suspends the app.
    func end(success: Bool, farewell: @escaping () async -> Void) {
        isWorking = false
        if let request { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: request) }
        request = nil
        giveBack(success: success, after: farewell)
    }

    private func refresh() {
        guard let task else { return }
        task.progress.totalUnitCount = progress.total
        task.progress.completedUnitCount = progress.done
        if (task.title, task.subtitle) != (title, subtitle) { task.updateTitle(title, subtitle: subtitle) }
    }

    // MARK: - App lifecycle

    private func leave() {
        isInFront = false
        onLeave()
        if isWorking, task == nil {
            grace = UIApplication.shared.beginBackgroundTask(withName: "Restauration") { [weak self] in
                MainActor.assumeIsolated { self?.timeIsUp(for: nil) }
            }
        }
        updateAccess()
    }

    private func comeBack() {
        // A banner or Control Center also deactivates the app, without taking it off the screen.
        if !isInFront {
            isInFront = true
            updateAccess()
            endGrace()
            onReturn()
        }
        // The task ended while away, or iOS refused it as the app was launching.
        if isWorking { askForTime() }
    }

    // MARK: - Time

    private func askForTime() {
        guard task == nil, request == nil else { return }
        // Handlers are registered once per identifier and for good: each request takes a new one.
        let identifier = "\(Bundle.main.bundleIdentifier ?? "").restoration.\(UUID().uuidString)"
        let isPermitted = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            nonisolated(unsafe) let task = task
            MainActor.assumeIsolated { self?.start(task) }
        }
        guard isPermitted else { return }
        request = identifier
        Task {
            // Refused, outside the app the work goes on for a few seconds, then waits.
            let isAccepted = await Self.submit(identifier, title: title, subtitle: subtitle)
            if !isAccepted, request == identifier { request = nil }
        }
    }

    /// Off the main thread: iOS may take a while to answer.
    private nonisolated static func submit(_ identifier: String, title: String, subtitle: String) async -> Bool {
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        do {
            try await BGTaskScheduler.shared.submitTaskRequest(request)
            return true
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "Refine", category: "background")
                .notice("No continued processing task: \(error, privacy: .public)")
            return false
        }
    }

    private func start(_ task: BGTask) {
        request = nil
        guard isWorking, self.task == nil, let task = task as? BGContinuedProcessingTask else {
            task.setTaskCompleted(success: true)
            return
        }
        self.task = task
        let identifier = task.identifier
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.timeIsUp(for: identifier) }
        }
        refresh()
        updateAccess()
    }

    /// iOS wants its time back, or the person stopped the work from the Lock Screen: nothing tells one from the other, so
    /// nothing is lost.
    /// - Parameter identifier: the task that expired, `nil` for the few seconds any app is given.
    private func timeIsUp(for identifier: String?) {
        if identifier == nil, task != nil { return endGrace() }
        guard identifier == nil || identifier == task?.identifier else { return }
        giveBack(success: false) { [self] in
            if !isInFront { await onPause() }
        }
    }

    private func giveBack(success: Bool, after update: @escaping () async -> Void) {
        let (task, grace) = (task, grace)
        self.task = nil
        self.grace = .invalid
        updateAccess()
        Task {
            await update()
            task?.setTaskCompleted(success: success)
            if grace != .invalid { UIApplication.shared.endBackgroundTask(grace) }
        }
    }

    private func endGrace() {
        guard grace != .invalid else { return }
        UIApplication.shared.endBackgroundTask(grace)
        grace = .invalid
    }

    private func updateAccess() {
        let allowed: ComputeAccess.Level = isInFront ? .everything : task != nil || grace != .invalid ? .processor : .nothing
        guard allowed != level else { return }
        let wasPaused = level == .nothing
        level = allowed
        access.allow(allowed)
        if wasPaused, isWorking { onResume() }
    }
}
#endif
