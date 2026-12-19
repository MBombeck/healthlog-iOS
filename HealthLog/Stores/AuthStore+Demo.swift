import Foundation

/// **Sign-out and account deletion inside the demonstration** (``DemoMode``).
///
/// The demo account lives only on this device: signing out of it and deleting
/// it are both ending the demo. The composition root sets ``onDemoEnd`` to
/// `AppContainer.endDemo`, which runs the full teardown and returns to the
/// onboarding. App Review walks "Delete account" (5.1.1(v)), so that path must
/// work in the demo as well.
extension AuthStore {
    /// The teardown sign-out and deletion run in the demo, set by the
    /// composition root. One app has one container, so the hook lives on the
    /// type (the class body is at its length budget).
    static var demoEndHook: (@Sendable () async -> Void)?

    var onDemoEnd: (@Sendable () async -> Void)? {
        get { Self.demoEndHook }
        set { Self.demoEndHook = newValue }
    }

    /// Runs ``onDemoEnd`` when the demo is on.
    ///
    /// - Returns: `true` when the demo was ended, so the caller stops.
    func endDemoInstead() async -> Bool {
        guard DemoMode.isActive, let endDemo = onDemoEnd else { return false }
        await endDemo()
        return true
    }
}
