import Foundation

/// **What the person asked for comes before what the app loads.**
///
/// A tap on a dose reminder, a widget or a Spotlight hit that starts the app
/// parks its destination until the stored session is known. It used to be
/// opened at the end of one chain with the profile, the module map, the
/// Apple Health activation and the launch gates, each waiting for the
/// server: with a slow or unreachable one the destination opened after 20 to
/// 40 seconds, and took the person out of whatever they had gone on to. The
/// dose card it leads to needs no server.
@MainActor
enum RootLaunchSequence {
    /// One authentication phase: unlock, open what was asked for, then load.
    static func run(
        unlock: () async -> Void,
        openRequested: () -> Void,
        load: () async -> Void
    ) async {
        await unlock()
        openRequested()
        await load()
    }

    /// The pending "Erfassen" marker, taken off the disk only once it is
    /// clear what becomes of it. While the stored session is still being
    /// read it stays: the first `.active` of a cold start can come before
    /// that, and used to throw the request away. Without a session it is
    /// dropped, capturing needs the signed-in shell.
    static func captureRequest(
        phase: AuthStore.Phase,
        store: CaptureRequestStore = CaptureRequestStore(),
        now: Date = .now
    ) -> CaptureRequestStore.Request? {
        switch phase {
        case .unknown:
            return nil
        case .authenticated:
            return store.consume(now: now)
        case .unauthenticated, .authenticating:
            _ = store.consume(now: now)
            return nil
        }
    }
}
