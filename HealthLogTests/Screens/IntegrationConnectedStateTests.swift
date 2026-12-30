@testable import HealthLog
import Testing

/// Locks the per-provider connected-badge derivation for the Settings →
/// Integrations list (`IntegrationConnectedState`). WHOOP must show the
/// "Connected" badge when actually connected and must NOT flash a false
/// "Connected" before status loads. The other providers: `ConnectionTests`.
@Suite("IntegrationConnectedState")
struct IntegrationConnectedStateTests {
    // MARK: - WHOOP (configured && connected)

    @Test("WHOOP configured + connected → badge shown")
    func whoopConfiguredAndConnected() {
        let status = WhoopStatus(
            connected: true,
            configured: true,
            lastSyncedAt: nil,
            connectedAt: nil,
            tokenExpired: nil,
            tokenExpiresAt: nil,
            backfillCompleted: nil,
            scope: nil
        )
        #expect(IntegrationConnectedState.whoop(status) == true)
    }

    @Test("WHOOP configured but not connected → badge hidden")
    func whoopConfiguredNotConnected() {
        let status = WhoopStatus(
            connected: false,
            configured: true,
            lastSyncedAt: nil,
            connectedAt: nil,
            tokenExpired: nil,
            tokenExpiresAt: nil,
            backfillCompleted: nil,
            scope: nil
        )
        #expect(IntegrationConnectedState.whoop(status) == false)
    }

    @Test("WHOOP connected but not configured → not connected")
    func whoopConnectedNotConfigured() {
        let status = WhoopStatus(
            connected: true,
            configured: false,
            lastSyncedAt: nil,
            connectedAt: nil,
            tokenExpired: nil,
            tokenExpiresAt: nil,
            backfillCompleted: nil,
            scope: nil
        )
        #expect(IntegrationConnectedState.whoop(status) == false)
    }

    @Test("WHOOP no status loaded → unknown (nil), no false badge")
    func whoopUnloaded() {
        #expect(IntegrationConnectedState.whoop(nil) == nil)
    }
}
