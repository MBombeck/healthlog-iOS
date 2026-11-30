import Observation
import SwiftUI

/// M1 — the read that fills a day-log form (illness, cycle).
///
/// Saving a day replaces the whole day on the server. A form that took a
/// failed read for an empty day therefore wiped the day on save, and a late
/// answer for the day picked before overwrote the day picked now. This keeps
/// three states apart (loading, ready, failed), lets only the answer for the
/// current day through, and the form saves only when `canSave` holds.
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

    var canSave: Bool {
        state == .ready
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

/// The note under a day-log form whose read failed, with the way to read
/// it again.
struct DayLogLoadFailedSection: View {
    let retry: () -> Void

    var body: some View {
        Section {
            HLFormErrorText(String(localized: "daylog.loadFailed"))
            Button(HLControlWord.retry.key, systemImage: "arrow.clockwise", action: retry)
                .accessibilityIdentifier("daylog.loadFailed.retry")
        }
    }
}
