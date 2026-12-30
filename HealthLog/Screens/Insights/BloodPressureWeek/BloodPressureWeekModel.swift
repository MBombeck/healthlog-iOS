import Foundation
import Observation

/// Where the blood pressure week shows and who may change it (#308).
enum BloodPressureWeekGate {
    /// The blood pressure page of a server that lists the feature. Without
    /// the key nothing is drawn and nothing is asked.
    static func isOpen(kind: MetricKind, featureKeys: String?) -> Bool {
        kind == .bloodPressure && ServerFeatureKeys.isOpen(.bloodPressureWeek, in: featureKeys)
    }

    /// Starting and ending take the right to write the record's measurements.
    static func mayChange(active: AccountAccessEntry?) -> Bool {
        active?.allows(section: .measurements, write: true) ?? true
    }
}

/// The week of the open blood pressure page: read, started and ended. Owned
/// by the page, so it never outlives an account switch.
@MainActor
@Observable
final class BloodPressureWeekModel {
    /// The running or finished week; `nil` without one, and nothing shows.
    private(set) var week: BloodPressureWeek?
    private(set) var isChanging = false
    /// The last attempt to end the week did not go through.
    private(set) var endFailed = false

    /// Moves with every write, so a read that began before it cannot put the
    /// old week back.
    @ObservationIgnored private var revision = 0

    /// A new week can start: none runs.
    var canStart: Bool {
        week?.status != .active
    }

    /// Reads the week. A failed read keeps the one on screen. Returns whether
    /// the read arrived (``LoadFreshness``).
    @discardableResult
    func load(from service: some BloodPressureWeekServing) async -> Bool {
        let started = revision
        do {
            let answer = try await service.current()
            if started == revision { show(answer) }
            return true
        } catch {
            return LoadFreshness.arrived(despite: error)
        }
    }

    /// Starts a week. A week that already runs (started on another device) is
    /// shown instead of an error. Returns whether a week runs now.
    func start(
        _ start: BloodPressureWeekStart,
        idempotencyKey: IdempotencyKey,
        with service: some BloodPressureWeekServing
    ) async -> Bool {
        guard !isChanging else { return false }
        isChanging = true
        defer { isChanging = false }
        do {
            let answer = try await service.start(start, idempotencyKey: idempotencyKey)
            revision += 1
            // Started from Home: the page's last read has no week yet.
            DataChangeEpoch.bump()
            endFailed = false
            show(answer)
            return true
        } catch {
            guard Self.isAlreadyActive(error) else { return false }
            await load(from: service)
            return week?.status == .active
        }
    }

    /// Ends the running week. The readings stay; the week is read again
    /// because an earlier finished one may show in its place.
    func end(with service: some BloodPressureWeekServing) async {
        guard !isChanging, let running = week, running.status == .active else { return }
        isChanging = true
        defer { isChanging = false }
        do {
            try await service.end(id: running.id)
            revision += 1
            endFailed = false
            week = nil
            await load(from: service)
        } catch {
            endFailed = true
        }
    }

    /// The feature went away (another server): nothing shows.
    func clear() {
        revision += 1
        week = nil
        endFailed = false
    }

    private func show(_ answer: BloodPressureWeek?) {
        week = answer.flatMap { $0.isShown ? $0 : nil }
    }

    nonisolated static func isAlreadyActive(_ error: Error) -> Bool {
        guard case let HLError.server(status, code, _) = error else { return false }
        return status == 409 && code == BloodPressureWeekRepository.alreadyActiveCode
    }
}

/// The second reading after a saved one, for the capture sheet.
enum BloodPressureWeekFollowUp {
    /// The longest the sheet waits for the answer before it closes as usual.
    static let patience: Duration = .seconds(1)

    /// Whether a week has begun and still runs. No answer reads as none: the
    /// sheet then closes as usual, and the blood pressure page still names
    /// the second reading.
    static func isRunning(_ service: some BloodPressureWeekServing) async -> Bool {
        guard let week = try? await service.current() else { return false }
        return week.status == .active && week.dayIndexToday != nil
    }

    /// The step the server names once the reading is saved, or `nil`: no
    /// week, the pair is complete, or no answer in time.
    static func step(
        from service: some BloodPressureWeekServing,
        now: @escaping @Sendable () -> Date = { Date() },
        patience: Duration = patience
    ) async -> BloodPressureWeek.NextStep? {
        await withTaskGroup(of: BloodPressureWeek.NextStep?.self) { group in
            group.addTask {
                let week = try? await service.current()
                return week?.dueStep(at: now())
            }
            group.addTask {
                try? await Task.sleep(for: patience)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next().flatMap(\.self)
        }
    }

    /// The time a second reading is filed under: the moment of its save while
    /// the person left the time alone, else the time they set. The sheet was
    /// opened for the first reading, whose time would make both one.
    static func recordedAt(chosen: Date, prefilled: Date?, now: Date) -> Date {
        chosen == prefilled ? now : chosen
    }

    /// Fixes that time with the first attempt to save. An attempt that failed
    /// may stand in the outbox already: under the same time the server knows
    /// the next one as the same reading and keeps one of them.
    static func fixTime(chosen: inout Date, prefilled: inout Date?, now: Date) -> Date {
        chosen = recordedAt(chosen: chosen, prefilled: prefilled, now: now)
        prefilled = nil
        return chosen
    }
}
