import AppIntents
import Foundation

/// "Log blood pressure" Siri / Shortcuts intent.
///
/// Records a systolic/diastolic pair through the same
/// `MeasurementsRepository.create` path the manual-entry sheet uses. The
/// repo splits the pair into the two server wire-rows internally and
/// shares one idempotency key, so an offline log replays exactly-once
/// via the Outbox. No parallel write path.
///
/// **#318** — an optional pulse (the third number every cuff shows) is
/// written beside the pair as a pulse measurement with the same timestamp,
/// under a key derived from the pressure's (``BloodPressureIntentPulse``).
/// Without a pulse the intent does exactly what it did before.
struct LogBloodPressureIntent: AppIntent {
    static let title: LocalizedStringResource = "Log blood pressure"

    static let description = IntentDescription(
        "Record a blood pressure reading (systolic / diastolic) in HealthLog."
    )

    static let openAppWhenRun: Bool = false

    @Parameter(
        title: "Systolic (mmHg)",
        description: "The upper (systolic) value in mmHg.",
        inclusiveRange: (40, 300)
    )
    var systolic: Double

    @Parameter(
        title: "Diastolic (mmHg)",
        description: "The lower (diastolic) value in mmHg.",
        inclusiveRange: (20, 200)
    )
    var diastolic: Double

    @Parameter(
        title: "Pulse (bpm)",
        description: "Your pulse in beats per minute, if your monitor shows it.",
        inclusiveRange: (30, 220)
    )
    var pulse: Double?

    static var parameterSummary: some ParameterSummary {
        Summary("Log blood pressure \(\.$systolic) over \(\.$diastolic)") {
            \.$pulse
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        try await SystemBudget.run { try await performInBudget() }
    }

    /// The intent's work. It runs in the system's time budget (``SystemBudget``),
    /// so a write the system cancels stays queued.
    @MainActor
    private func performInBudget() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let deps = IntentDependencies.resolve()
        guard IntentDependencies.isSignedIn(deps) else {
            return .result(dialog: IntentCopy.signInRequired, view: MeasurementIntentSnippet(glance: nil))
        }

        // Guard the physiological ordering — a systolic below diastolic
        // is a transposed entry. Surface a dialog rather than persisting
        // a nonsensical pair.
        guard systolic > diastolic else {
            return .result(dialog: IntentDialog(IntentCopy.bpOrderInvalid), view: MeasurementIntentSnippet(glance: nil))
        }

        let recordedAt = Date()
        let key = IdempotencyKey()
        let measurement = Measurement(
            id: UUID().uuidString,
            kind: .bloodPressure,
            recordedAt: recordedAt,
            value: .bloodPressure(systolic: systolic, diastolic: diastolic),
            source: .manual
        )
        let snippet = MeasurementIntentSnippet(glance: LatestValue.savedGlance(measurement, units: deps.units()))
        let sys = systolic.formatted(.number.precision(.fractionLength(0)))
        let dia = diastolic.formatted(.number.precision(.fractionLength(0)))

        var queuedBecause: HLError?
        do {
            _ = try await deps.measurementsRepo.create(measurement, idempotencyKey: key)
        } catch let error as HLError where error.shouldPersistToOutbox {
            // Durably enqueued (incl. a transient-refresh 401) — saved, not lost.
            queuedBecause = error
        } catch {
            return .result(dialog: IntentCopy.writeFailed, view: MeasurementIntentSnippet(glance: nil))
        }

        guard let pulse else {
            if let queuedBecause { return .result(dialog: IntentCopy.queued(after: queuedBecause), view: snippet) }
            return .result(
                dialog: IntentDialog(
                    LocalizedStringResource(
                        "Logged \(sys)/\(dia) mmHg blood pressure.",
                        comment: "AppIntents — blood pressure logged confirmation"
                    )
                ),
                view: snippet
            )
        }

        do {
            _ = try await deps.measurementsRepo.create(
                BloodPressureIntentPulse.measurement(bpm: pulse, recordedAt: recordedAt),
                idempotencyKey: BloodPressureIntentPulse.idempotencyKey(for: key)
            )
        } catch let error as HLError where error.shouldPersistToOutbox {
            queuedBecause = queuedBecause ?? error
        } catch {
            return .result(dialog: IntentDialog(IntentCopy.bpPulseNotSaved(systolic: sys, diastolic: dia)), view: snippet)
        }
        if let queuedBecause { return .result(dialog: IntentCopy.queued(after: queuedBecause), view: snippet) }
        let bpm = pulse.formatted(.number.precision(.fractionLength(0)))
        let time = recordedAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: .person))
        return .result(
            dialog: IntentDialog(IntentCopy.bpLoggedWithPulse(systolic: sys, diastolic: dia, pulse: bpm, time: time)),
            view: snippet
        )
    }
}

/// **#318** — the pulse row of a Siri blood pressure log.
enum BloodPressureIntentPulse {
    /// Part 2 of the pressure's key: parts 0 and 1 are the systolic and the
    /// diastolic POST (``IdempotencyKey/part(_:)``), so the pulse gets its
    /// own replay cell, as stable across retries as the pair's.
    static func idempotencyKey(for bloodPressureKey: IdempotencyKey) -> IdempotencyKey {
        bloodPressureKey.part(2)
    }

    /// A manual pulse reading at the pressure's timestamp.
    static func measurement(bpm: Double, recordedAt: Date, id: String = UUID().uuidString) -> Measurement {
        Measurement(id: id, kind: .pulse, recordedAt: recordedAt, value: .scalar(bpm), source: .manual)
    }
}
