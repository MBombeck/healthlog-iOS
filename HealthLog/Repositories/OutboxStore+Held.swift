import Foundation
import SwiftData

// W1 (1.3.0, #126 1.1, HealthLog#1173) — the store half of the rows the
// replay holds back: "Erneut senden" and the one-time 1.2.0 update path. See
// `OutboxQueue+Backlog.swift`.

extension OutboxStore {
    /// **"Erneut senden" for a live row the replay holds back.**
    /// Clears the retry budget, the back-off stamp and the park marker, so the
    /// next pass sends the row again. Dead-lettered rows are not touched here
    /// (they have ``resubmit(id:)``). Returns `true` when a live row matched.
    ///
    /// An `unconfirmed:` marker stays, as in
    /// ``requeueRetriableRowsOverBudget(maxAttempts:keepingMarkers:)``: the
    /// row may already be on the server, and the marker dates the first
    /// unconfirmed send. Cleared, the next unreadable answer restarted the
    /// 23-hour window and a re-send could go out past the server's 24-hour
    /// idempotency cache as a second record.
    @discardableResult
    func rearm(id: UUID) throws -> Bool {
        let descriptor = FetchDescriptor<OutboxOperation>(
            predicate: #Predicate { $0.id == id && !$0.deadLettered }
        )
        guard let op = try modelContext.fetch(descriptor).first else { return false }
        op.attempts = 0
        op.lastAttemptAt = nil
        if OutboxReplayService.unconfirmedSince(op.lastError) == nil {
            op.lastError = nil
        }
        try modelContext.save()
        return true
    }

    /// Whether a marker keeps the row as it is. An unconfirmed row of a kind
    /// that may go out again at any age is only waiting (a dose, an edit).
    private func isKept(_ row: OutboxOperation, markers: [String]) -> Bool {
        guard let note = row.lastError, markers.contains(where: note.hasPrefix) else { return false }
        guard OutboxReplayService.unconfirmedSince(note) != nil,
              let kind = OutboxQueue.Operation.Kind(rawValue: row.kindRaw) else { return true }
        return !OutboxQueue.resendSafeAtAnyAge.contains(kind)
    }

    /// **The update path from 1.2.0.** Up to 1.2.0 a timeout or a
    /// lost connection counted against the retry budget like any other
    /// retriable failure, and a row whose budget ran out was held, unsent, for
    /// the seven days before the dead-letter sweep could act. Every live row
    /// over budget whose last note is not a park or unconfirmed marker got
    /// there through retriable failures only (the server never said no), so it
    /// gets its budget back. The note itself stays for diagnosis. Returns the
    /// number of rows re-queued.
    func requeueRetriableRowsOverBudget(maxAttempts: Int, keepingMarkers markers: [String]) throws -> Int {
        let threshold = maxAttempts
        let descriptor = FetchDescriptor<OutboxOperation>(
            predicate: #Predicate { $0.attempts >= threshold && !$0.deadLettered }
        )
        let due = try modelContext.fetch(descriptor).filter { row in
            !row.delivered && !isKept(row, markers: markers)
        }
        guard !due.isEmpty else { return 0 }
        for row in due {
            row.attempts = 0
            row.lastAttemptAt = nil
        }
        try modelContext.save()
        return due.count
    }

    /// **A sign-in gives the account's rows their budget back (#6).**
    /// Before 1.7 a pass without a session, or with an access token past its
    /// day, counted every 401 as an attempt. The rows of the account that
    /// signs in now start again; another account's rows, delivered rows and
    /// parked or unconfirmed rows keep what they have. Returns the number of
    /// rows reset.
    func resetAttempts(ownedBy owner: String, keepingMarkers markers: [String]) throws -> Int {
        let descriptor = FetchDescriptor<OutboxOperation>(
            predicate: #Predicate { $0.attempts > 0 && !$0.deadLettered }
        )
        let due = try modelContext.fetch(descriptor).filter { row in
            row.ownerUserID == owner && !row.delivered
                && !isKept(row, markers: markers)
        }
        guard !due.isEmpty else { return 0 }
        for row in due {
            row.attempts = 0
            row.lastAttemptAt = nil
        }
        try modelContext.save()
        return due.count
    }
}
