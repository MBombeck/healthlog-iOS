import Foundation

/// **One `POST /api/devices` at a time, the calls in between gathered.**
///
/// Turning the relay off and on again asked for a registration from the
/// turn-off, the turn-on, the `/me` reading after it, the answer of the post
/// and the Live Activity consent, each before the one before had come back.
/// Every one of them saw "not sent yet" and posted, each with a binding of
/// its own (device test 23.11., five posts in a row).
///
/// Here a call that arrives while a post is in flight posts nothing itself:
/// it leaves its request and waits. When the flight lands, the requests that
/// came in the meantime become one more attempt, built from the state as it
/// is then, so a binding, a challenge or a consent asked for in between is
/// in that body and nothing is lost. The attempt itself still drops a body
/// the server already has. Every caller returns once the attempt that covers
/// its request is done, so what follows a call (a `/me` reading) sees its
/// answer. A call from inside an attempt (its answer handlers) is left for
/// the next attempt and returns at once.
@MainActor
final class RegistrationFlight<Request> {
    private var pending: Request?
    private var drain: Task<Void, Never>?

    /// Whether an attempt is running or waiting.
    var isBusy: Bool {
        drain != nil
    }

    /// Runs `request` now, or with the next attempt if one is in flight.
    /// `merge` folds a newer request into one already waiting. Every attempt
    /// of a flight runs with the `run` of the call that started it.
    func submit(
        _ request: Request,
        merge: (_ waiting: Request, _ newer: Request) -> Request,
        run: @escaping @MainActor (Request) async -> Void
    ) async {
        pending = pending.map { merge($0, request) } ?? request
        // A call made from inside an attempt (a refused body turns the relay
        // off, and the turn-off asks for its post) would wait for itself.
        // It leaves its request for the next attempt and returns. A task
        // started inside an attempt that runs only after the last one ended
        // starts its own.
        if RegistrationFlightScope.current == ObjectIdentifier(self), drain != nil { return }
        if let drain {
            await drain.value
            return
        }
        let id = ObjectIdentifier(self)
        let task = Task { @MainActor [weak self] in
            while let self, let next = pending {
                pending = nil
                await RegistrationFlightScope.$current.withValue(id) {
                    await run(next)
                }
            }
            self?.drain = nil
        }
        drain = task
        await task.value
    }
}

/// The flight whose attempt the current task is part of.
enum RegistrationFlightScope {
    @TaskLocal static var current: ObjectIdentifier?
}
