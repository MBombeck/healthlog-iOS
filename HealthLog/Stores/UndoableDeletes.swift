import Foundation

/// Deletes with an undo window, for the stores whose records the server cannot
/// bring back (allergies, family history). One place for the window, the undo
/// and the end of a session; see ``UndoHold`` for why nothing is lost.
@MainActor
final class UndoableDeletes {
    private struct Running {
        let hold: UndoHold
        let task: Task<Void, Never>
    }

    private var running: [String: Running] = [:]

    /// Starts the delete of `id`. Its request waits for `window`: the time the
    /// undo hint really stands (``UndoCoordinator/Action/ttl``), which is
    /// longer while VoiceOver runs. `refused` runs when the server will not
    /// have it; a delete that waits for a connection stands.
    func start(
        _ id: String,
        for window: TimeInterval,
        delete: @escaping @MainActor (UndoHold) async throws -> Void,
        refused: @escaping @MainActor (Error) -> Void
    ) {
        let hold = UndoHold(window: .seconds(window))
        let task = Task { @MainActor [weak self] in
            do {
                _ = try await WriteDelivery.of { try await delete(hold) }
            } catch is CancellationError {
                // Taken back: the undo shows the row again.
            } catch {
                refused(error)
            }
            self?.running[id] = nil
        }
        running[id] = Running(hold: hold, task: task)
    }

    /// `true` when the delete is gone and nothing reached the server.
    func takeBack(_ id: String) async -> Bool {
        guard let delete = running[id], delete.hold.takeBack() else { return false }
        await delete.task.value
        return true
    }

    /// The session is over. Nothing goes out any more, neither without a bearer
    /// nor with the next account's; the rows stay with theirs.
    func postponeAll() {
        running.values.forEach { $0.hold.postpone() }
    }

    /// The person signs out: what is still in its window goes out while the
    /// account may write. A server that does not answer keeps nobody signed in;
    /// the rows then go out at the account's next sign-in.
    func sendNow(waitingAtMost limit: Duration = .seconds(3)) async {
        let deletes = Array(running.values)
        guard !deletes.isEmpty else { return }
        deletes.forEach { $0.hold.release() }
        // Not a task group: it would wait for the slow delete after all.
        let (settled, finish) = AsyncStream.makeStream(of: Never.self)
        Task {
            for delete in deletes {
                await delete.task.value
            }
            finish.finish()
        }
        Task {
            try? await Task.sleep(for: limit)
            finish.finish()
        }
        for await _ in settled {}
    }
}
