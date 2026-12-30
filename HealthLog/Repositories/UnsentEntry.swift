import Foundation

/// **An entry the queue no longer sends by itself** (#390): a dose, a
/// reading or a mood that is not on the server, because its retries ran out,
/// because the server refused it, or because a build up to 1.7.3 set it aside
/// after a day without a connection. Only the person decides what becomes of it.
public struct UnsentEntry: Sendable, Equatable, Identifiable {
    public enum Content: Sendable, Equatable {
        /// A take or skip, at the dose's own time, else at the moment it was taken.
        case dose(medicationId: String, at: Date)
        /// A reading as it would arrive: with the correction made since. A
        /// blood pressure is one entry with both values.
        case reading(Measurement)
        case mood(MoodEntry)
    }

    /// Why nothing sends it.
    public enum Reason: Sendable, Equatable {
        case retriesSpent
        case waitedTooLong
        /// The server has an entry for the same moment.
        case timeTaken
        case refused(status: Int)
        case unreadable
    }

    /// The outbox row of the entry itself; a correction has one of its own.
    public let id: UUID
    public let content: Content
    public let reason: Reason

    public var at: Date {
        switch content {
        case let .dose(_, at): at
        case let .reading(reading): reading.recordedAt
        case let .mood(mood): mood.moodLoggedAt
        }
    }
}

extension UnsentEntry.Reason {
    /// The replay keeps its last note on the row.
    init(_ op: OutboxQueue.Operation) {
        let note = op.lastError ?? ""
        if note.contains("duplicate_timestamp") {
            self = .timeTaken
        } else if OutboxReplayService.unconfirmedSince(note) != nil, !OutboxQueue.resendSafeAtAnyAge.contains(op.kind) {
            self = .waitedTooLong
        } else if let status = note.firstMatch(of: /status: (4\d\d)/).flatMap({ Int($0.1) }) {
            self = .refused(status: status)
        } else {
            self = op.attempts > 0 ? .retriesSpent : .unreadable
        }
    }
}

extension OutboxQueue.Operation {
    /// `nil` for "later", which records no dose, for a row of an older build
    /// that names only the id of its row, and for every other kind.
    var unsentContent: UnsentEntry.Content? {
        switch kind {
        case .takeMedication, .logMedicationIntake:
            guard let mark = intakeMark, mark.skipped || mark.takenAt != nil, let at = mark.slotAt ?? mark.takenAt else { return nil }
            return .dose(medicationId: mark.medicationId, at: at)
        case .createMeasurement:
            return (try? JSONDecoder.hlDefault.decode(Measurement.self, from: payload)).map { .reading($0) }
        case .logMood:
            return (try? JSONDecoder.hlDefault.decode(MoodEntry.self, from: payload)).map { .mood($0) }
        default:
            return nil
        }
    }

    /// `content` with this row's correction of it.
    func correcting(_ content: UnsentEntry.Content) -> UnsentEntry.Content {
        let decoder = JSONDecoder.hlDefault
        switch (content, kind) {
        case let (.reading(reading), .updateMeasurement):
            guard let edit = try? decoder.decode(OutboxQueue.Payloads.UpdateMeasurement.self, from: payload) else { return content }
            var next = reading.applyingCreatePatch(edit.patch)
            if case let .bloodPressure(systolic, diastolic) = next.value {
                next.value = .bloodPressure(systolic: systolic, diastolic: edit.diastolicValue ?? diastolic)
            }
            return .reading(next)
        case let (.mood(mood), .updateMood):
            guard let edit = try? decoder.decode(OutboxQueue.Payloads.UpdateMood.self, from: payload) else { return content }
            return .mood(mood.applyingCreatePatch(edit.patch) ?? mood)
        default:
            return content
        }
    }
}
