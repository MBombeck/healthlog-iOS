import Foundation
import Testing

/// **#51 — the optional pulse after a wrist blood-pressure reading**, as
/// compiled for watchOS. The wrist sends the pulse inside the reading's
/// action; the phone turns it into the same two writes a phone or web entry
/// makes: the reading, then a PULSE row of its own at the reading's time.
@Suite("Watch blood pressure with optional pulse (#51)")
struct WatchBloodPressurePulseTests {
    private static let tappedAt = Date(timeIntervalSince1970: 1_790_000_000)

    @Test("with a pulse the reading comes first, then a plain pulse capture")
    func readingWithPulse() {
        let action = WatchAction.logMeasurement(
            kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt, pulse: 66
        )
        #expect(action.kind.measurementCaptures == [
            WatchMeasurementCapture(kind: .bloodPressure, value: 128, secondary: 82),
            WatchMeasurementCapture(kind: .pulse, value: 66)
        ])
    }

    @Test("without a pulse the reading stays a single capture, as before")
    func readingWithoutPulse() {
        let action = WatchAction.logMeasurement(kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt)
        #expect(action.kind.measurementCaptures == [
            WatchMeasurementCapture(kind: .bloodPressure, value: 128, secondary: 82)
        ])
    }

    @Test("the reading's pulse is the same capture a pulse logged on its own makes")
    func pulseMatchesTheScalarPulse() {
        let withPulse = WatchAction.logMeasurement(
            kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt, pulse: 66
        )
        let alone = WatchAction.logMeasurement(kind: .pulse, value: 66, at: Self.tappedAt)
        #expect(withPulse.kind.measurementCaptures.last == alone.kind.measurementCaptures.first)
    }

    @Test("a pulse outside the phone's bounds, or on another kind, is not sent on")
    func pulseOutsideBoundsOrKindIsDropped() {
        #expect(WatchMeasurementKind.pulseRange == 30 ... 250)
        for pulse in [29.0, 251] {
            let action = WatchAction.logMeasurement(
                kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt, pulse: pulse
            )
            #expect(action.kind.measurementCaptures.count == 1)
        }
        for edge in [30.0, 250] {
            let action = WatchAction.logMeasurement(
                kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt, pulse: edge
            )
            #expect(action.kind.measurementCaptures.count == 2)
        }
        let weight = WatchAction.logMeasurement(kind: .weight, value: 72, at: Self.tappedAt, pulse: 66)
        #expect(weight.kind.measurementCaptures == [WatchMeasurementCapture(kind: .weight, value: 72)])
        #expect(WatchActionKind.logMood(score: 3, at: Self.tappedAt).measurementCaptures.isEmpty)
    }

    @Test("the pulse survives the transport; without one the blob carries no pulse key")
    func transportRoundTrip() throws {
        let withPulse = WatchAction.logMeasurement(
            kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt, pulse: 66
        )
        let decoded = try #require(WatchTransport.decodeAction(WatchTransport.encode(action: withPulse)))
        #expect(decoded == withPulse)

        let without = WatchAction.logMeasurement(kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt)
        let blob = try #require(WatchTransport.encode(action: without)[WatchTransport.actionKey])
        let text = try #require(String(data: blob, encoding: .utf8))
        #expect(!text.contains("pulse"), "the old wire shape, unchanged")
    }

    @Test("a reading from an older watch build (no pulse key) decodes without a pulse")
    func legacyBlobDecodes() throws {
        let json = #"""
        {"id":"a-1","kind":{"logMeasurement":{"kind":"bloodPressure","value":128,"secondary":82,"at":"2026-09-21T12:00:00Z"}}}
        """#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let action = try decoder.decode(WatchAction.self, from: Data(json.utf8))
        guard case let .logMeasurement(kind, value, secondary, _, pulse) = action.kind else {
            Issue.record("expected a logMeasurement action")
            return
        }
        #expect(kind == .bloodPressure)
        #expect(value == 128)
        #expect(secondary == 82)
        #expect(pulse == nil)
    }

    @Test("the reading decides the wrist's answer; a queued pulse turns saved into will-sync")
    func combinedOutcome() {
        #expect(WatchAckOutcome.combined(reading: .saved, pulse: nil) == .saved)
        #expect(WatchAckOutcome.combined(reading: .saved, pulse: .saved) == .saved)
        #expect(WatchAckOutcome.combined(reading: .saved, pulse: .queued) == .queued)
        #expect(WatchAckOutcome.combined(reading: .saved, pulse: .failed) == .saved)
        #expect(WatchAckOutcome.combined(reading: .queued, pulse: .saved) == .queued)
        #expect(WatchAckOutcome.combined(reading: .failed, pulse: .saved) == .failed)
    }
}
