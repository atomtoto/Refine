import Foundation
import SwiftData
import Synchronization
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Refine

/// Waits for what happens on other threads.
@MainActor
private func eventually(_ what: Comment, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while !condition() {
        try #require(ContinuousClock.now < deadline, what)
        try await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
struct WorkQueueTests {
    /// Work that lasts until it is let go, and notes who runs with whom.
    @MainActor
    private final class Workshop {
        var isOpen = true
        var started: [UUID] = []
        var running: Set<UUID> = []
        var mostAtOnce = 0
        var cancelled: Set<UUID> = []
        private var released: Set<UUID> = []

        func work(_ id: UUID) async {
            started.append(id)
            running.insert(id)
            mostAtOnce = max(mostAtOnce, running.count)
            while !released.contains(id) { await Task.yield() }
            if Task.isCancelled { cancelled.insert(id) }
            running.remove(id)
        }

        func release(_ ids: UUID...) { released.formUnion(ids) }
    }

    /// Lets the tasks that have something to do on the main actor do it.
    private func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }

    private let ids = (0..<5).map { _ in UUID() }

    @Test func startsInOrderWithinTheLimit() async {
        let queue = WorkQueue(limit: 2)
        let shop = Workshop()
        var idleCount = 0
        queue.onIdle = { idleCount += 1 }
        for id in ids { queue.add(id) { await shop.work(id) } }
        // Already there: ignored.
        queue.add(ids[4]) { Issue.record("This ran twice") }
        await settle()
        #expect(shop.started == Array(ids[..<2]))
        #expect(queue.running == Array(ids[..<2]))
        #expect(queue.ids == ids)

        shop.release(ids[1])
        await settle()
        #expect(shop.started == Array(ids[..<3]))
        #expect(queue.ids == [ids[0], ids[2], ids[3], ids[4]])
        #expect(idleCount == 0)

        shop.release(ids[0], ids[2], ids[3], ids[4])
        await settle()
        #expect(shop.started == ids)
        #expect(shop.mostAtOnce == 2)
        #expect(queue.ids.isEmpty)
        #expect(idleCount == 1)
    }

    @Test func workThatIsNotReadyHoldsBackTheRest() async {
        let queue = WorkQueue(limit: 1)
        let shop = Workshop()
        shop.isOpen = false
        queue.add(ids[0], when: { shop.isOpen }) { await shop.work(ids[0]) }
        queue.add(ids[1]) { await shop.work(ids[1]) }
        await settle()
        #expect(shop.started.isEmpty)

        shop.isOpen = true
        queue.advance()
        shop.release(ids[0], ids[1])
        await settle()
        #expect(shop.started == Array(ids[..<2]))
    }

    @Test func workThatWantsToBeAloneIs() async {
        let queue = WorkQueue(limit: 2)
        let shop = Workshop()
        queue.add(ids[0]) { await shop.work(ids[0]) }
        queue.add(ids[1], alone: true) { await shop.work(ids[1]) }
        queue.add(ids[2]) { await shop.work(ids[2]) }
        queue.add(ids[3]) { await shop.work(ids[3]) }
        await settle()
        #expect(shop.running == [ids[0]])
        shop.release(ids[0])
        await settle()
        #expect(shop.running == [ids[1]])
        shop.release(ids[1])
        await settle()
        #expect(shop.running == [ids[2], ids[3]])
        shop.release(ids[2], ids[3])
    }

    /// The next one only starts once the cancelled one has really stopped.
    @Test func cancelledWorkKeepsItsPlaceUntilItStops() async {
        let queue = WorkQueue(limit: 1)
        let shop = Workshop()
        for id in ids[..<3] { queue.add(id) { await shop.work(id) } }
        await settle()
        queue.cancel(ids[1])
        queue.cancel(ids[0])
        #expect(queue.ids == [ids[2]])
        await settle()
        #expect(shop.started == [ids[0]])

        shop.release(ids[0], ids[2])
        await settle()
        #expect(shop.started == [ids[0], ids[2]])
        #expect(shop.cancelled == [ids[0]])
        #expect(shop.mostAtOnce == 1)
    }

    @Test func everythingCanBeCancelledThenAddedAgain() async {
        let queue = WorkQueue(limit: 1)
        let shop = Workshop()
        var idleCount = 0
        queue.onIdle = { idleCount += 1 }
        for id in ids { queue.add(id) { await shop.work(id) } }
        await settle()
        queue.cancelAll()
        #expect(queue.ids.isEmpty)
        #expect(idleCount == 0)
        queue.add(ids[0]) { await shop.work(ids[0]) }
        await settle()
        #expect(shop.started == [ids[0]])

        shop.release(ids[0])
        await settle()
        #expect(shop.started == [ids[0], ids[0]])
        #expect(shop.mostAtOnce == 1)
        #expect(idleCount == 1)
    }
}

/// The queue seen from the library, with an engine that only waits to be let go.
@MainActor
@Suite(.serialized)
final class RestorationQueueTests {
    private final class FakeEngine: RestorationEngine {
        struct State {
            var started: [URL] = []
            var settings: [RestorationSettings] = []
            var running = 0
            var mostAtOnce = 0
            /// How many may finish.
            var permits = 0
            var failing: URL?
        }

        struct Failure: LocalizedError {
            var errorDescription: String? { "No more room" }
        }

        let state = Mutex(State())
        var started: [URL] { state.withLock { $0.started } }
        var mostAtOnce: Int { state.withLock { $0.mostAtOnce } }
        func permit(_ count: Int) { state.withLock { $0.permits += count } }

        func run(_ job: RestorationJob, progress: @escaping (RestorationProgress) -> Void) throws -> RestorationOutput {
            state.withLock {
                $0.started.append(job.source)
                $0.settings.append(job.settings)
                $0.running += 1
                $0.mostAtOnce = max($0.mostAtOnce, $0.running)
            }
            defer {
                // Like a network in the middle of a block, it takes a while to stop.
                Thread.sleep(forTimeInterval: 0.03)
                state.withLock { $0.running -= 1 }
            }
            progress(RestorationProgress(fraction: 0.5, stage: .engine))
            try Data("restored".utf8).write(to: job.destination)
            while !state.withLock({ state in
                guard state.permits > 0 else { return false }
                state.permits -= 1
                return true
            }) {
                try job.access.checkpoint()
                Thread.sleep(forTimeInterval: 0.002)
            }
            if state.withLock({ $0.failing == job.source }) { throw Failure() }
            return RestorationOutput(analysis: job.analysis, engine: "Test")
        }
    }

    private let engine = FakeEngine()
    private let suite = "QueueTests.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }
    private let processor: TrackProcessor
    private var trackIDs: [UUID] = []
    /// Apollo runs alone on every platform.
    private var settings = RestorationSettings()

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        container = try ModelContainer(for: Track.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        processor = TrackProcessor(engine: { [engine] _ in engine }, defaults: defaults)
        settings.engine = .apollo
        settings.vocalLevel = 2
    }

    deinit {
        for id in trackIDs { TrackFiles.removeFiles(for: id) }
        UserDefaults().removePersistentDomain(forName: suite)
    }

    /// Tracks already analysed, with their folder but no audio: the engine doesn't read it.
    private func makeTracks(_ count: Int) throws -> [Track] {
        let analysis = SignalFixtures.analysis(of: [0])
        return try (1...count).map { number in
            let track = Track(title: "Track \(number)", originalFileName: "original.mp3")
            track.analysis = analysis
            try FileManager.default.createDirectory(at: track.directory, withIntermediateDirectories: true)
            context.insert(track)
            trackIDs.append(track.id)
            return track
        }
    }

    private func finishEverything() async throws {
        engine.permit(100)
        try await eventually("The queue never emptied") { processor.queueProgress == nil }
        // What was cancelled may still be stopping.
        try await eventually("The engine never stopped") { engine.state.withLock { $0.running == 0 } }
    }

    @Test func restoresInOrderOneAtATime() async throws {
        let tracks = try makeTracks(20)
        processor.restore(tracks, with: settings)
        #expect(RestorationSettings.lastUsed(in: defaults) == settings)
        #expect(tracks.allSatisfy(processor.isQueued))
        #expect(processor.queueProgress?.total == 20)
        #expect(processor.queueProgress?.place == 1)
        try await eventually("Nothing started") { processor.restoration(of: tracks[0])?.fraction == 0.5 }
        #expect(processor.restoration(of: tracks[1]) == nil)

        engine.permit(2)
        try await eventually("The third never started") { processor.restoration(of: tracks[2])?.fraction == 0.5 }
        #expect(processor.queueProgress?.place == 3)
        #expect(processor.queueProgress?.total == 20)
        #expect(abs((processor.queueProgress?.fraction ?? 0) - 2.5 / 20) < 1e-9)
        #expect(tracks[0].isRestored && tracks[1].isRestored && !tracks[2].isRestored)

        try await finishEverything()
        #expect(engine.started == tracks.map(\.originalURL))
        #expect(engine.mostAtOnce == 1)
        #expect(tracks.allSatisfy { $0.isRestored && $0.settings == settings })
        #expect(tracks.allSatisfy { FileManager.default.fileExists(atPath: $0.restoredURL!.path(percentEncoded: false)) })
        #expect(processor.lastError == nil)
    }

    @Test func oneTrackCanBeCancelled() async throws {
        let tracks = try makeTracks(4)
        processor.restore(tracks, with: settings)
        try await eventually("Nothing started") { engine.started.count == 1 }
        processor.cancelRestoration(of: tracks[2])
        #expect(!processor.isQueued(tracks[2]))
        #expect(processor.queueProgress?.total == 3)
        // The one under way gives its place to the next.
        processor.cancelRestoration(of: tracks[0])
        #expect(processor.restoration(of: tracks[0]) == nil)
        try await eventually("The second never started") { engine.started.count == 2 }

        try await finishEverything()
        #expect(engine.started == [tracks[0], tracks[1], tracks[3]].map(\.originalURL))
        #expect(engine.mostAtOnce == 1)
        #expect(tracks.map(\.isRestored) == [false, true, false, true])
        #expect(try leftovers(of: tracks).isEmpty)
        #expect(processor.lastError == nil)
    }

    @Test func everythingCanBeCancelled() async throws {
        let tracks = try makeTracks(5)
        processor.restore(tracks, with: settings)
        engine.permit(1)
        try await eventually("The second never started") { engine.started.count == 2 }
        processor.cancelAllRestorations()
        #expect(processor.queueProgress == nil)
        #expect(!tracks.contains(where: processor.isQueued))
        try await finishEverything()
        #expect(engine.started.count == 2)
        #expect(tracks.map(\.isRestored) == [true, false, false, false, false])
        #expect(try leftovers(of: tracks).isEmpty)

        // And started again.
        processor.restore(Array(tracks[1...]), with: settings)
        try await finishEverything()
        #expect(tracks.allSatisfy { $0.isRestored })
        #expect(engine.mostAtOnce == 1)
    }

    @Test func aFailureDoesNotStopTheRest() async throws {
        let tracks = try makeTracks(3)
        engine.state.withLock { $0.failing = tracks[1].originalURL }
        processor.restore(tracks, with: settings)
        try await finishEverything()
        #expect(tracks.map(\.isRestored) == [true, false, true])
        let message = try #require(processor.lastError)
        #expect(message.contains("Track 2") && message.contains("No more room"))
        #expect(try leftovers(of: tracks).isEmpty)
    }

    @Test func deletedTracksLeaveTheQueue() async throws {
        let tracks = try makeTracks(3)
        let urls = tracks.map(\.originalURL)
        processor.restore(tracks, with: settings)
        try await eventually("Nothing started") { engine.started.count == 1 }
        processor.delete(tracks[0], from: context)
        processor.delete(tracks[1], from: context)
        try await finishEverything()
        #expect(engine.started == [urls[0], urls[2]])
        #expect(tracks[2].isRestored)
        #expect(!FileManager.default.fileExists(atPath: urls[0].deletingLastPathComponent().path(percentEncoded: false)))
    }

    #if os(iOS)
    /// From the first track to the last, and no longer: left on, it would drain the battery.
    @Test func theScreenStaysOnWhileTracksAreRestored() async throws {
        let app = UIApplication.shared
        let tracks = try makeTracks(3)
        engine.state.withLock { $0.failing = tracks[2].originalURL }
        processor.restore(tracks, with: settings)
        #expect(app.isIdleTimerDisabled)
        engine.permit(1)
        try await eventually("The second never started") { engine.started.count == 2 }
        #expect(app.isIdleTimerDisabled)
        try await finishEverything()
        #expect(processor.lastError != nil)
        try await eventually("The screen was left on") { !app.isIdleTimerDisabled }

        engine.state.withLock { $0.permits = 0 }
        processor.restore(tracks, with: settings)
        #expect(app.isIdleTimerDisabled)
        processor.cancelAllRestorations()
        try await eventually("The screen was left on") { !app.isIdleTimerDisabled }
    }
    #endif

    /// The whole path: files imported, analysed a few at a time, then restored from the top of the library.
    @Test func tracksJustImportedWaitForTheirAnalysis() async throws {
        let folder = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var urls = try (1...20).map { number in
            let url = folder.appending(path: "Song \(number).wav")
            let writer = try AudioWriter(url: url, format: .wav)
            let samples = SignalFixtures.whiteNoise(seconds: 1, seed: UInt64(number)).map { Int16($0 * 32_767) }
            try writer.write([samples, samples])
            writer.close()
            return url
        }
        urls.insert(folder.appending(path: "Broken.mp3"), at: 10)
        try Data("not a song".utf8).write(to: urls[10])

        let tracks = processor.importFiles(urls, into: context)
        trackIDs += tracks.map(\.id)
        #expect(tracks.count == 21)
        #expect(tracks.allSatisfy(processor.isAnalyzing))
        let listed = Array(tracks.reversed())
        processor.restore(listed, with: settings)
        try await finishEverything()

        let readable = listed.filter { $0.title != "Broken" }
        #expect(readable.count == 20)
        #expect(engine.started == readable.map(\.originalURL))
        #expect(engine.mostAtOnce == 1)
        #expect(readable.allSatisfy { $0.analysis != nil && $0.isRestored })
        #expect(tracks[10].failureMessage != nil && !tracks[10].isRestored)
        #expect(!tracks.contains(where: processor.isAnalyzing))
        #expect(processor.lastError == nil)
    }

    /// What quitting leaves is taken up at the next launch, in the same order and with the same settings; what a crash
    /// leaves is only cleaned up.
    @Test func anInterruptedQueueIsTakenUpAtTheNextLaunch() async throws {
        let tracks = try makeTracks(4)
        for track in tracks { try Data().write(to: track.originalSpectrogramURL) }
        processor.restore(tracks, with: settings)
        engine.permit(1)
        try await eventually("The second never started") { processor.restoration(of: tracks[1])?.fraction == 0.5 }
        processor.saveQueue()
        // The app is gone: its working files stay.
        let first = tracks[1].directory.appending(path: "restoring.pass1.caf")
        processor.cancelAllRestorations()
        try await finishEverything()
        for track in tracks[1...] { try Data("saved".utf8).write(to: track.directory.appending(path: "restoring.pass1.caf")) }

        let nextEngine = FakeEngine()
        let next = TrackProcessor(engine: { _ in nextEngine }, defaults: defaults)
        next.resumeInterruptedWork(tracks)
        #expect(tracks.map(next.isQueued) == [false, true, true, true])
        try await eventually("Nothing started") { nextEngine.started.count == 1 }
        #expect(FileManager.default.fileExists(atPath: first.path(percentEncoded: false)))
        nextEngine.permit(100)
        try await eventually("The queue never emptied") { next.queueProgress == nil }
        #expect(nextEngine.started == tracks[1...].map(\.originalURL))
        #expect(nextEngine.state.withLock { $0.settings }.allSatisfy { $0 == settings })
        #expect(tracks.allSatisfy { $0.isRestored })

        // Only once.
        try Data("saved".utf8).write(to: first)
        let last = TrackProcessor(engine: { _ in nextEngine }, defaults: defaults)
        last.resumeInterruptedWork(tracks)
        #expect(last.queueProgress == nil)
        #expect(!FileManager.default.fileExists(atPath: first.path(percentEncoded: false)))
    }

    private func leftovers(of tracks: [Track]) throws -> [String] {
        try tracks.flatMap { track in
            try FileManager.default.contentsOfDirectory(atPath: track.directory.path(percentEncoded: false))
        }.filter { $0.hasPrefix("restoring.") }
    }
}
