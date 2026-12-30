import Foundation
import Synchronization

/// The undo window of a write that has no way back on the server.
///
/// The window sits behind the outbox row, not in front of it: the write is on
/// disk from the first tap, and only its request waits. Closing the app in the
/// window therefore loses nothing, the next replay sends it, and an undo takes
/// the row away before anything has left the phone.
final class UndoHold: Sendable {
    private enum State {
        case holding, released, takenBack, postponed
    }

    private let state = Mutex(State.holding)
    private let asked = Mutex(false)
    private let gate: AsyncStream<Never>
    private let open: AsyncStream<Never>.Continuation

    init(window: Duration) {
        (gate, open) = AsyncStream.makeStream(of: Never.self)
        Task { [self] in
            try? await Task.sleep(for: window)
            release()
        }
    }

    /// Returns once the window is over. Throws when the write was taken back,
    /// and `.offline`, which keeps the row, when it was postponed.
    func wait() async throws {
        asked.withLock { $0 = true }
        for await _ in gate {}
        switch state.withLock({ $0 }) {
        case .released: return
        case .postponed: throw HLError.offline
        case .holding, .takenBack: throw CancellationError()
        }
    }

    /// Whether anyone has asked for the window yet. A write the queue keeps
    /// without trying to send it has not.
    var wasAsked: Bool {
        asked.withLock { $0 }
    }

    /// The window ends now and the write goes out.
    func release() {
        settle(.released)
    }

    /// Nothing is sent now: the row stays and goes out on a later replay.
    func postpone() {
        settle(.postponed)
    }

    /// Takes the write back. `false` when it is already on its way.
    func takeBack() -> Bool {
        settle(.takenBack)
        return state.withLock { $0 } == .takenBack
    }

    private func settle(_ verdict: State) {
        state.withLock { if $0 == .holding { $0 = verdict } }
        open.finish()
    }
}

extension OutboxQueue {
    /// ``writeAhead(_:now:send:)`` with an undo window: the row is stored now,
    /// the request leaves when `hold` lets it. A write taken back removes its
    /// row and throws `CancellationError`.
    func writeAhead<Result: Sendable>(
        _ op: Operation,
        after hold: UndoHold?,
        send: @Sendable () async throws -> Result
    ) async throws -> Result {
        guard let hold else { return try await writeAhead(op, send: send) }
        do {
            return try await writeAhead(op) {
                try await hold.wait()
                return try await send()
            }
        } catch let queued as HLError where queued.shouldPersistToOutbox && !hold.wasAsked {
            // Stored without asking the hold: about a record that waits itself,
            // or behind an older change of it (`OutboxQueue+WriteOrder.swift`).
            // No replay takes the row inside the window.
            liveSendIDs.insert(op.id)
            defer { liveSendIDs.remove(op.id) }
            do {
                try await hold.wait()
            } catch let postponed as HLError {
                throw postponed
            } catch {
                liveSendIDs.remove(op.id)
                _ = await withdrawPending { $0.id == op.id }
                throw error
            }
            requestReplay()
            throw queued
        }
    }

    /// The records a waiting write of `kind` names, sent or not. A list read
    /// before the replay has caught up still carries a record deleted here.
    func entities(waitingFor kind: Operation.Kind) async -> Set<String> {
        await Set(snapshot.filter { $0.kind == kind && !$0.delivered }.compactMap(\.clientEntityId))
    }
}
