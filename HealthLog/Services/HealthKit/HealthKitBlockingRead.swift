import Foundation

/// The one place a **synchronous** HealthKit read runs.
///
/// `HKHealthStore.authorizationStatus(for:)`, `biologicalSex()` and their
/// siblings are synchronous XPC to `healthd`. While `healthd` is still
/// starting (a freshly booted device, a busy simulator) each call waits, for
/// minutes. On the main thread that froze the UI; on the Swift cooperative
/// pool it was worse: the pool has only a few threads, and four such reads
/// (three readiness refreshes, the cycle gate) took all of them, so no async
/// work in the app ran any more, a sign-out included (1.7.1 candidate,
/// AuthJourneyUITest). Here the read runs on its own GCD queue; the caller
/// only awaits a continuation and holds no thread while `healthd` is late.
enum HealthKitBlockingRead {
    /// The queue's label, so a test can see where a read ran.
    static let queueLabel = "dev.healthlog.healthkit.blocking-read"

    private static let queue = DispatchQueue(
        label: queueLabel,
        qos: .userInitiated,
        attributes: .concurrent
    )

    /// Runs `body` on the blocking-read queue and returns its result.
    static func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body()) }
        }
    }
}
