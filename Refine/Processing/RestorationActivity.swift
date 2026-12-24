#if os(iOS)
import ActivityKit
import SwiftUI
import UIKit

/// The restorations seen from outside the app: a Live Activity says where they are, and `BackgroundTime` keeps them
/// going. One activity follows the whole queue, as iOS doesn't let an app in the background start another for its next
/// track.
@MainActor
final class RestorationActivity {
    typealias State = RestorationActivityAttributes.ContentState

    /// The app leaves the screen, and may be ended before it is back.
    var onLeave: () -> Void {
        get { time.onLeave }
        set { time.onLeave = newValue }
    }
    var onReturn: () -> Void {
        get { time.onReturn }
        set { time.onReturn = newValue }
    }

    private let time: BackgroundTime
    private var isWorking = false
    private var state: State?
    private var published: (state: State, date: Date)?
    /// Its identifier: `Activity` isn't `Sendable`, so each update looks it up again.
    private var activity: String?
    private var lastUpdate: Task<Void, Never>?

    /// Without an update for this long, the activity shows the work as paused (the app was suspended or closed).
    private static let staleness: TimeInterval = 90

    init(access: ComputeAccess) {
        time = BackgroundTime(access: access)
        // Close the activity a killed process left behind: the restorations it left take a new one.
        let orphans = Activity<RestorationActivityAttributes>.activities.map(\.id)
        Task {
            for id in orphans { await Self.end(id, content: nil, dismissalPolicy: .immediate) }
        }
        time.onPause = { [weak self] in await self?.setPhase(.paused).value }
        time.onResume = { [weak self] in self?.setPhase(.restoring) }
    }

    /// The queue starts, from a person's action.
    func begin(with title: String, progress: TrackProcessor.QueueProgress) {
        guard !isWorking else { return }
        isWorking = true
        report(title, progress)
        time.begin()
    }

    /// Moves on to the next track.
    func show(_ track: Track, engine: RestorationSettings.Engine, progress: TrackProcessor.QueueProgress) async {
        let (title, artist) = (track.title, track.artist)
        let labelColors = await Self.labelColors(id: track.id, artwork: track.thumbnailData ?? track.artworkData)
        report(title, progress)
        let next = State(
            phase: state?.phase ?? .restoring, stage: .engine, fraction: 0, place: progress.place, total: progress.total,
            title: title, artist: artist, engine: .init(engine), labelColors: labelColors)
        state = next
        if activity != nil {
            publish(next)
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            // A bonus: the restorations run the same without it.
            activity = try? Activity.request(attributes: RestorationActivityAttributes(), content: Self.content(next)).id
            published = (next, .now)
        }
    }

    func update(fraction: Double, stage: RestorationProgress.Stage, progress: TrackProcessor.QueueProgress) {
        guard var next = state else { return }
        next.fraction = fraction
        next.stage = stage == .engine ? .engine : .finishing
        next.place = progress.place
        next.total = progress.total
        state = next
        report(next.title, progress)
        // Every percent at most twice a second, at least every 20 s so the activity doesn't go stale.
        if let published {
            var last = published.state
            let step = abs(last.fraction - fraction)
            last.fraction = fraction
            let elapsed = Date.now.timeIntervalSince(published.date)
            if last == next, elapsed < 20, step < 0.01 || elapsed < 0.5 { return }
        }
        publish(next)
    }

    /// The queue is over.
    func end(restored: Int, failed: Int) {
        guard isWorking else { return }
        isWorking = false
        let id = activity
        var last = state
        last?.phase = restored > 0 ? .finished : .failed
        last?.total = restored + failed
        last?.failed = failed
        activity = nil
        published = nil
        state = nil
        // Nothing to say when everything was cancelled. In the app the result is already on screen; elsewhere it stays on
        // the Lock Screen for a while.
        let content = restored + failed > 0 ? last.map { ActivityContent(state: $0, staleDate: nil) } : nil
        let isSeen = UIApplication.shared.applicationState == .active
        let dismissal: ActivityUIDismissalPolicy = content == nil || isSeen ? .immediate : .after(.now.addingTimeInterval(15 * 60))
        time.end(success: failed == 0) { [self] in
            guard let id else { return }
            await send { await Self.end(id, content: content, dismissalPolicy: dismissal) }.value
        }
    }

    // MARK: - Helpers

    private func report(_ title: String, _ progress: TrackProcessor.QueueProgress) {
        time.report(
            title: progress.total == 1
                ? String(localized: "Restauration") : String(localized: "Restauration : \(progress.place) sur \(progress.total)"),
            subtitle: title, done: progress.fraction * Double(progress.total), of: progress.total)
    }

    @discardableResult
    private func setPhase(_ phase: State.Phase) -> Task<Void, Never> {
        state?.phase = phase
        return state.map(publish) ?? Task {}
    }

    @discardableResult
    private func publish(_ state: State) -> Task<Void, Never> {
        guard let activity else { return Task {} }
        published = (state, .now)
        let content = Self.content(state)
        return send { await Self.update(activity, with: content) }
    }

    /// One after the other: an update overtaken by an older one would leave the activity wrong.
    private func send(_ update: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let task = Task { [lastUpdate] in
            await lastUpdate?.value
            await update()
        }
        lastUpdate = task
        return task
    }

    private nonisolated static func activity(_ id: String) -> Activity<RestorationActivityAttributes>? {
        Activity<RestorationActivityAttributes>.activities.first { $0.id == id }
    }

    private nonisolated static func update(_ id: String, with content: ActivityContent<State>) async {
        await activity(id)?.update(content)
    }

    private nonisolated static func end(
        _ id: String, content: ActivityContent<State>?, dismissalPolicy: ActivityUIDismissalPolicy
    ) async {
        await activity(id)?.end(content, dismissalPolicy: dismissalPolicy)
    }

    private static func content(_ state: State) -> ActivityContent<State> {
        ActivityContent(state: state, staleDate: .now.addingTimeInterval(staleness))
    }

    /// The vinyl label's colours: the cover's diagonal, as on the record in the app, or the track's own hue.
    private static func labelColors(id: UUID, artwork: Data?) async -> [Color.Resolved] {
        let environment = EnvironmentValues()
        let colors = if let palette = await ArtworkPalette.colors(from: artwork) {
            [palette[0], palette[2]]
        } else {
            VinylView.labelColors(hue: VinylView.hue(for: id))
        }
        return colors.map { $0.resolve(in: environment) }
    }
}

private extension RestorationActivityAttributes.Engine {
    init(_ engine: RestorationSettings.Engine) {
        self = switch engine {
        case .signal: .signal
        case .apollo: .apollo
        case .enhancementsOnly: .enhancementsOnly
        }
    }
}
#endif
