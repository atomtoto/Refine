import Foundation
import Observation

/// Runs work in the order it was added, never more than a limit at once. What waits and what runs can both be cancelled.
@MainActor
@Observable
final class WorkQueue {
    private struct Piece {
        var id: UUID
        /// Share of the limit it takes.
        var weight: Int
        var isReady: @MainActor () -> Bool
        var work: @MainActor () async -> Void
    }

    private(set) var running: [UUID] = []
    private var waiting: [Piece] = []
    /// What takes up room, including what was cancelled and hasn't stopped yet.
    @ObservationIgnored private var started: [UUID: (weight: Int, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private let limit: Int
    /// Called each time the queue is found empty, once everything has stopped.
    @ObservationIgnored var onIdle: @MainActor () -> Void = {}

    init(limit: Int) {
        self.limit = limit
    }

    /// What runs, then what waits, in order.
    var ids: [UUID] { running + waiting.map(\.id) }

    func contains(_ id: UUID) -> Bool {
        running.contains(id) || waiting.contains { $0.id == id }
    }

    /// Adds work at the end of the queue, unless it already holds some under this identifier.
    /// - Parameters:
    ///   - alone: whether nothing else may run at the same time.
    ///   - isReady: whether it can start. Call `advance()` when that changes.
    func add(
        _ id: UUID, alone: Bool = false, when isReady: @escaping @MainActor () -> Bool = { true },
        work: @escaping @MainActor () async -> Void
    ) {
        guard !contains(id) else { return }
        waiting.append(Piece(id: id, weight: alone ? limit : 1, isReady: isReady, work: work))
        advance()
    }

    func cancel(_ id: UUID) {
        waiting.removeAll { $0.id == id }
        running.removeAll { $0 == id }
        // It keeps its place until it has really stopped, so that the next one doesn't start on top of it.
        started[id]?.task.cancel()
        advance()
    }

    func cancelAll() {
        waiting = []
        running = []
        for piece in started.values { piece.task.cancel() }
        advance()
    }

    /// Starts what there is room for. The order is strict: work that isn't ready holds back what comes after it.
    func advance() {
        while let next = waiting.first, next.isReady(), started[next.id] == nil,
              started.values.reduce(next.weight, { $0 + $1.weight }) <= limit {
            waiting.removeFirst()
            running.append(next.id)
            started[next.id] = (next.weight, Task {
                await next.work()
                started[next.id] = nil
                running.removeAll { $0 == next.id }
                advance()
            })
        }
        if started.isEmpty, waiting.isEmpty { onIdle() }
    }
}
