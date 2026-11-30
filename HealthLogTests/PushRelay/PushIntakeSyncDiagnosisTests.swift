import Foundation
@testable import HealthLog
import SwiftUI
import Testing

/// `push.device.intakeSync: { state, reason }` in the notification and relay
/// settings: one line while it is not `ok`, nothing while it is. The older
/// plain string is still read.
@Suite("Push diagnosis: intake sync state and reason")
struct PushIntakeSyncDiagnosisTests {
    private static func device(_ intakeSync: Any) -> RelayCapability.Device? {
        RelayCapability.parseDevice(["transport": "relay", "relayState": "bound", "intakeSync": intakeSync])
    }

    @Test(
        "the object form carries state and reason",
        arguments: [
            ("relay", RelayCapability.IntakeSyncReason.relay),
            ("intake_recorded_dropped", .intakeRecordedDropped),
            ("alert_unconfirmed", .alertUnconfirmed)
        ]
    )
    func objectForm(reason: String, expected: RelayCapability.IntakeSyncReason) throws {
        let device = try #require(Self.device(["state": "degraded", "reason": reason]))
        #expect(device.intakeSync == .degraded)
        #expect(device.intakeSyncReason == expected)
    }

    @Test("a null or unknown reason is no reason; the state still counts")
    func unknownReason() throws {
        let nullReason = try #require(Self.device(["state": "degraded", "reason": NSNull()]))
        #expect(nullReason.intakeSync == .degraded)
        #expect(nullReason.intakeSyncReason == nil)
        let unknown = try #require(Self.device(["state": "degraded", "reason": "something_new"]))
        #expect(unknown.intakeSyncReason == nil)
    }

    @Test("ok never carries a reason, and an unreadable value is ok")
    func okAndUnreadable() throws {
        let ok = try #require(Self.device(["state": "ok", "reason": "relay"]))
        #expect(ok.intakeSync == .ok)
        #expect(ok.intakeSyncReason == nil)
        #expect(try #require(Self.device(42)).intakeSync == .ok)
        #expect(try #require(Self.device(["reason": "relay"])).intakeSync == .ok)
    }

    @Test("update path: the plain string of the 1.49 contract is still read")
    func legacyString() throws {
        #expect(try #require(Self.device("degraded")).intakeSync == .degraded)
        #expect(try #require(Self.device("degraded")).intakeSyncReason == nil)
        #expect(try #require(Self.device("ok")).intakeSync == .ok)
    }

    @Test("the object form feeds the existing disrupted line")
    func objectFormIsDegraded() {
        var capability = RelayCapability.notOffered
        capability.offered = true
        capability.state = .ok
        capability.device = Self.device(["state": "degraded", "reason": "alert_unconfirmed"])
        #expect(capability.isDegraded)
    }

    @Test("the settings line: nothing while ok, one explanation per reason")
    func settingsLine() {
        #expect(PushRelayCopy.intakeSync(nil) == nil)
        #expect(PushRelayCopy.intakeSync(Self.device(["state": "ok", "reason": NSNull()])) == nil)
        #expect(PushRelayCopy.intakeSync(Self.device("ok")) == nil)
        #expect(PushRelayCopy.intakeSync(Self.device(["state": "degraded", "reason": "relay"])) == "pushRelay.intakeSync.relay")
        #expect(
            PushRelayCopy.intakeSync(Self.device(["state": "degraded", "reason": "intake_recorded_dropped"]))
                == "pushRelay.intakeSync.intakeRecordedDropped"
        )
        #expect(
            PushRelayCopy.intakeSync(Self.device(["state": "degraded", "reason": "alert_unconfirmed"]))
                == "pushRelay.intakeSync.alertUnconfirmed"
        )
        #expect(PushRelayCopy.intakeSync(Self.device("degraded")) == "pushRelay.intakeSync.degraded")
    }

    @Test("every line is in the catalog in every language, without the banned marks")
    func catalogCoverage() throws {
        let keys = [
            "pushRelay.intakeSync.relay",
            "pushRelay.intakeSync.intakeRecordedDropped",
            "pushRelay.intakeSync.alertUnconfirmed",
            "pushRelay.intakeSync.degraded"
        ]
        for language in ["de", "en", "nl", "ko", "es"] {
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            for key in keys {
                let value = bundle.localizedString(forKey: key, value: "\u{0}", table: nil)
                #expect(value != "\u{0}" && value != key, "\(key) missing in \(language)")
                #expect(!value.contains(where: { "\u{00B7}\u{2013}\u{2014}\u{2192}".contains($0) }), "\(key) in \(language)")
            }
        }
    }
}
