import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// #51 — the optional pulse after a wrist blood-pressure reading reaches the
/// server exactly like a phone or web entry: the reading through the capture
/// path, then a PULSE row of its own at the reading's time.
@Suite("Watch blood pressure with optional pulse, phone side (#51)")
@MainActor
struct WatchBloodPressurePulsePhoneTests {
    static let tappedAt = Date(timeIntervalSince1970: 1_790_000_000)

    private struct Call: Equatable {
        let kind: WatchMeasurementKind
        let value: Double
        let secondary: Double?
        let at: Date
    }

    private final class CallLog: Sendable {
        let calls = Mutex<[Call]>([])
        var recorded: [Call] {
            calls.withLock { $0 }
        }
    }

    private func coordinator(
        recording log: CallLog,
        answer: @escaping @Sendable (WatchMeasurementKind) -> WatchAckOutcome = { _ in .saved }
    ) -> WatchSessionCoordinator {
        let coordinator = WatchSessionCoordinator()
        coordinator.ownerHashProvider = { nil }
        coordinator.onLogMeasurement = { kind, value, secondary, at in
            log.calls.withLock { $0.append(Call(kind: kind, value: value, secondary: secondary, at: at)) }
            return answer(kind)
        }
        return coordinator
    }

    @Test("with a pulse: the reading, then the pulse, both at the tap time")
    func readingThenPulse() async {
        let calls = CallLog()
        let outcome = await coordinator(recording: calls).outcome(of: .logMeasurement(
            kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt, pulse: 66
        ))
        #expect(outcome == .saved)
        #expect(calls.recorded == [
            Call(kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt),
            Call(kind: .pulse, value: 66, secondary: nil, at: Self.tappedAt)
        ])
    }

    @Test("without a pulse: only the reading, as before")
    func readingAlone() async {
        let calls = CallLog()
        let outcome = await coordinator(recording: calls).outcome(of: .logMeasurement(
            kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt
        ))
        #expect(outcome == .saved)
        #expect(calls.recorded == [Call(kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt)])
    }

    @Test("a reading that was not saved takes no pulse with it")
    func failedReadingWritesNoPulse() async {
        let calls = CallLog()
        let outcome = await coordinator(recording: calls, answer: { _ in .failed }).outcome(of: .logMeasurement(
            kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt, pulse: 66
        ))
        #expect(outcome == .failed)
        #expect(calls.recorded.map(\.kind) == [.bloodPressure])
    }

    @Test("a queued pulse makes the wrist say will-sync; a failed pulse leaves the saved reading")
    func pulseOutcomeFoldsIn() async {
        let queued = await coordinator(
            recording: CallLog(), answer: { $0 == .pulse ? .queued : .saved }
        ).outcome(of: .logMeasurement(kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt, pulse: 66))
        #expect(queued == .queued)

        let failed = await coordinator(
            recording: CallLog(), answer: { $0 == .pulse ? .failed : .saved }
        ).outcome(of: .logMeasurement(kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt, pulse: 66))
        #expect(failed == .saved, "a retry would write the landed reading twice")
    }

    @Test("the wire matches a phone entry: SYS and DIA rows, then a manual PULSE row at the same instant")
    func wireMatchesThePhone() {
        let action = WatchAction.logMeasurement(
            kind: .bloodPressure, value: 128, secondary: 82, at: Self.tappedAt, pulse: 66
        )
        let rows = action.kind.measurementCaptures.flatMap { capture in
            Measurement(
                id: "local-\(capture.kind.rawValue)",
                kind: capture.kind.metricKind,
                recordedAt: Self.tappedAt,
                value: capture.kind.measurementValue(value: capture.value, secondary: capture.secondary),
                note: nil,
                source: .manual,
                glucoseContext: nil
            ).toCreateDTOs()
        }
        #expect(rows.map(\.type) == [.bloodPressureSystolic, .bloodPressureDiastolic, .pulse])
        #expect(rows.map(\.value) == [128, 82, 66])
        #expect(Set(rows.map(\.measuredAt)) == [Self.tappedAt], "one instant: the server pairs the pulse with the reading")
        #expect(Set(rows.map(\.source)).count == 1)

        let phonePulse = Measurement(
            id: "local-phone", kind: .pulse, recordedAt: Self.tappedAt, value: .scalar(66),
            note: nil, source: .manual, glucoseContext: nil
        ).toCreateDTOs()
        #expect(rows.last?.type == phonePulse.first?.type)
        #expect(rows.last?.source == phonePulse.first?.source)
    }

    @Test("the wrist's pulse bounds are the phone's")
    func pulseBoundsMatchThePhone() {
        #expect(MeasurementRanges.range(for: .pulse) == WatchMeasurementKind.pulseRange)
    }
}
