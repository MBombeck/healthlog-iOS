import Observation
import SwiftUI

/// M1 — the read that fills a day-log form (illness, cycle).
///
/// Saving a day replaces the whole day on the server. A form that took a
/// failed read for an empty day therefore wiped the day on save, and a late
/// answer for the day picked before overwrote the day picked now. This keeps
/// three states apart (loading, ready, failed), lets only the answer for the
/// current day through, and the form saves only when `canSave` holds.
///
/// It guards the person's input the same way. The fields open with the day
/// (`canEdit`), so no late answer can replace what was typed, and another day
/// picked over changes asks first (``pick(_:isDirty:)``).
@MainActor
@Observable
final class DayLogPrefill {
    enum State: Equatable {
        case loading
        case ready
        case failed
    }

    enum Outcome<Row> {
        /// The day has nothing logged.
        case empty
        case row(Row)
        /// The read failed; the form keeps what it shows and may not save.
        case failed
        /// Another day was picked meanwhile; drop the answer.
        case superseded
    }

    private(set) var state: State = .loading
    private var currentKey: String?

    /// The day picked while the form holds changes, until the person has said
    /// what becomes of them.
    var pendingDay: CalendarDay?

    var canSave: Bool {
        state == .ready
    }

    /// Whether the fields of the day may be filled in.
    var canEdit: Bool {
        state == .ready
    }

    /// `day` when the form may move to it now. With changes in the form it is
    /// kept back and the question comes up; taking the input along silently
    /// would write one day's entry over another.
    func pick(_ day: CalendarDay, isDirty: Bool) -> CalendarDay? {
        guard isDirty else { return day }
        pendingDay = day
        return nil
    }

    func load<Row>(key: String, read: () async throws -> Row?) async -> Outcome<Row> {
        currentKey = key
        state = .loading
        do {
            let row = try await read()
            guard currentKey == key else { return .superseded }
            state = .ready
            return row.map { .row($0) } ?? .empty
        } catch {
            guard currentKey == key else { return .superseded }
            state = .failed
            return .failed
        }
    }
}

extension View {
    /// The question before a day-log form moves to another day over changes.
    func dayLogChangeGuard(_ load: DayLogPrefill, day: Binding<CalendarDay>) -> some View {
        @Bindable var load = load
        return hlConfirmDestructive(
            Text("form.discard.confirm.title"),
            presenting: $load.pendingDay,
            message: { _ in Text("form.discard.confirm.message") },
            confirm: Text("form.discard.confirm.discard"),
            cancel: Text("form.discard.confirm.keep"),
            action: { day.wrappedValue = $0 }
        )
    }
}

/// The note under a day-log form whose read failed, with the way to read
/// it again.
struct DayLogLoadFailedSection: View {
    let retry: () -> Void

    var body: some View {
        Section {
            HLBlockFailure("daylog.loadFailed", retryIdentifier: "daylog.loadFailed.retry") { retry() }
        }
    }
}
