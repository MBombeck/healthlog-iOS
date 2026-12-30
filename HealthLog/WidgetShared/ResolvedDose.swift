import Foundation

// **#189 — one dose resolved elsewhere, and the push that tells it.**
//
// Foundation-only, beside `ResolvedDoseLedger.swift` (the App Group file
// these entries live in) and shared by the same targets: the entry model, the
// `MEDICATION_INTAKE_RECORDED` parser and the gate the app opens.

/// One resolved dose: the medication, the slot instant, and what is known
/// about the take. `outcome` and `intakeId` came with server 1.49.0 (#191); a
/// ledger written before them decodes with both `nil` (read as a take).
///
/// An entry whose `outcome` is `reopened` is no resolved dose but the note
/// that the slot is open again (``isReopened``). ``ResolvedDoseLedger/read()``
/// never returns such a note; ``ResolvedDoseLedger/reopenings()`` does.
public struct ResolvedDose: Codable, Sendable, Equatable {
    public let medicationId: String
    public let slotAt: Date
    public let slotId: String?
    public let takenAt: Date?
    /// `takenVia` of the push (`WEB`, `IOS`, `TELEGRAM`, `INTEGRATION`, `AUTO`).
    public let source: String?
    public let recordedAt: Date
    public let intakeId: String?
    public let outcome: MedicationIntakeOutcome?
    /// **1.7 (F2)** — where the entry came from. `nil` is a confirmation push
    /// (every entry a build before this one wrote); ``ownWriteOrigin`` is a
    /// take or skip this device recorded itself.
    public let origin: String?
    /// The idempotency key of the own write, so the outbox can settle exactly
    /// this entry once the write landed or was given up.
    public let writeKey: String?
    /// `true` while the own write still waits in the outbox. Such an entry is
    /// the only place the dose is known as resolved: no server answer can
    /// supersede it, so it is neither pruned nor filtered by age of the state.
    public let awaitsUpload: Bool?
    /// **Server 1.49.0** — `asOf` of the confirmation push: the server instant
    /// the outcome was recorded. Held against `HealthLog-As-Of` of the today
    /// read it orders the push and the list on one clock. `nil` for an own
    /// write, an older server and every entry an earlier build wrote; those
    /// are ordered by the local ``recordedAt`` as before.
    public var asOf: Date? {
        asOfMs.map { Date(timeIntervalSince1970: $0 / 1000) }
    }

    /// ``asOf`` as it is kept on disk: milliseconds since 1970. The ledger
    /// file writes its dates in whole seconds (the format every build reads),
    /// which is too coarse for an order on the server's clock.
    let asOfMs: Double?

    /// ``recordedAt`` to the millisecond, for the same reason: held against a
    /// state read a moment earlier in the same second, the whole second was
    /// the older one, and a dose just taken stayed open. `nil` in entries an
    /// earlier build wrote.
    let recordedAtMs: Double?

    public static let ownWriteOrigin = "own"

    /// How far before the list's `HealthLog-As-Of` a take or skip may have
    /// been recorded and still speak: the stamp of a write can lie a moment
    /// before its commit, and a dose shown open that was taken is the costly
    /// mistake. A reopening gets no such margin.
    public static let serverOrderMargin: TimeInterval = 1

    public var isAwaitingUpload: Bool {
        awaitsUpload == true
    }

    public init(
        medicationId: String,
        slotAt: Date,
        slotId: String? = nil,
        takenAt: Date? = nil,
        source: String? = nil,
        recordedAt: Date = .now,
        intakeId: String? = nil,
        outcome: MedicationIntakeOutcome? = nil,
        origin: String? = nil,
        writeKey: String? = nil,
        awaitsUpload: Bool? = nil,
        asOf: Date? = nil
    ) {
        self.medicationId = medicationId
        self.slotAt = slotAt
        self.slotId = slotId
        self.takenAt = takenAt
        self.source = source
        self.recordedAt = recordedAt
        recordedAtMs = recordedAt.timeIntervalSince1970 * 1000
        self.intakeId = intakeId
        self.outcome = outcome
        self.origin = origin
        self.writeKey = writeKey
        self.awaitsUpload = awaitsUpload
        asOfMs = asOf.map { ($0.timeIntervalSince1970 * 1000).rounded() }
    }

    /// Whether the entry speaks against a state from `instant`: it is newer
    /// (``isNewer(than:listAsOf:)``), or it is an own write the server has not
    /// seen yet. `listAsOf` is `HealthLog-As-Of` of the today read the state
    /// came from, when it is known.
    public func speaks(after instant: Date?, listAsOf: Date? = nil) -> Bool {
        isAwaitingUpload || isNewer(than: instant, listAsOf: listAsOf)
    }

    /// **Push against list, on the server's clock where both carry it.** With
    /// ``asOf`` and `listAsOf` the entry is newer when the server recorded it
    /// after the rows were read, whenever the push was delivered: a
    /// confirmation that arrives late never outvotes a list that already
    /// holds the later state. Without one of the two, the local times decide
    /// as before (`recordedAt` against `instant`; no `instant`, every entry).
    public func isNewer(than instant: Date?, listAsOf: Date?) -> Bool {
        if let asOf, let listAsOf {
            return asOf > listAsOf.addingTimeInterval(isReopened ? 0 : -Self.serverOrderMargin)
        }
        guard let instant else { return true }
        return (recordedAtMs.map { Date(timeIntervalSince1970: $0 / 1000) } ?? recordedAt) > instant
    }

    /// When the person took the dose, for the quarter of an hour after it
    /// (``DoseTakeRule/isSecondTap(for:lastTakenAt:now:)``). A server before
    /// 1.49.0 is sent the slot as `takenAt` of a late take; the moment of the
    /// tap is when this phone wrote the entry.
    public var tappedAt: Date? {
        guard wasTaken, let takenAt else { return nil }
        return origin == Self.ownWriteOrigin && abs(takenAt.timeIntervalSince(slotAt)) < 1 ? max(takenAt, recordedAt) : takenAt
    }

    /// `true` for a take (and for an entry of a build that knew no outcome).
    public var wasTaken: Bool {
        outcome == nil || outcome == .taken
    }

    /// The slot is open again; the entry resolves nothing.
    public var isReopened: Bool {
        outcome == .reopened
    }

    /// Same medication, slot within ``ResolvedReminderPlan/driftTolerance``.
    public func isSameSlot(medicationId: String, slotAt: Date) -> Bool {
        self.medicationId == medicationId
            && abs(self.slotAt.timeIntervalSince(slotAt)) <= ResolvedReminderPlan.driftTolerance
    }
}

/// **The `MEDICATION_INTAKE_RECORDED` confirmation push (#189, final in #191).**
///
/// Flat fields, exactly these: `medicationId`, `intakeId`, `slotInstant`
/// (ISO 8601), `outcome` (`taken`, `skipped` or `reopened`), `takenAt` (ISO
/// 8601, null on a skip and on a reopening), `takenVia` and `asOf` (ISO 8601,
/// the server instant the outcome was recorded; absent before 1.49.0). There
/// is no nested slot and no `source`. No medication name travels. A payload
/// without a medication, a slot instant or a known outcome is no confirmation
/// and yields `nil`.
///
/// Takes a plain dictionary, so the push relay's decrypted plaintext (#190)
/// goes through the same parser as `userInfo`.
public enum MedicationIntakeRecordedPush {
    public static let eventType = "MEDICATION_INTAKE_RECORDED"

    public static func parse(userInfo: [AnyHashable: Any], now: Date = .now) -> ResolvedDose? {
        guard userInfo["eventType"] as? String == eventType,
              let medicationId = string(userInfo["medicationId"]), medicationId.count <= 128,
              let slotAt = date(userInfo["slotInstant"]),
              let rawOutcome = userInfo["outcome"] as? String,
              let outcome = MedicationIntakeOutcome(rawValue: rawOutcome.lowercased()) else { return nil }
        return ResolvedDose(
            medicationId: medicationId,
            slotAt: slotAt,
            takenAt: outcome == .taken ? date(userInfo["takenAt"]) : nil,
            source: outcome == .reopened ? nil : string(userInfo["takenVia"]),
            recordedAt: now,
            intakeId: string(userInfo["intakeId"]).flatMap { $0.count <= 128 ? $0 : nil },
            outcome: outcome,
            asOf: date(userInfo["asOf"])
        )
    }

    /// The notification thread the server sets (`thread-id`), rebuilt for a
    /// relayed push whose `aps` the extension discards (#190 §5.3).
    public static func threadIdentifier(medicationId: String) -> String {
        "medication-\(medicationId)"
    }

    private static func string(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty else { return nil }
        return value
    }

    static func date(_ value: Any?) -> Date? {
        if let seconds = value as? Double { return Date(timeIntervalSince1970: seconds > 10_000_000_000 ? seconds / 1000 : seconds) }
        guard let text = value as? String else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

/// **Capability gate for the confirmation push.** Open once `/api/auth/me`
/// `features` reported ``MedicationCapability/intakeRecordedPush``; the
/// extension reads it from the App Group, because it cannot ask the server.
/// The 1.7 draft opened it by server version; that key is removed on the
/// first record (``MedicationCapabilities/record(_:defaults:)``).
public enum MedicationIntakeRecordedGate {
    public static func isOpen(defaults: UserDefaults? = MedicationCapabilities.appGroupDefaults) -> Bool {
        MedicationCapabilities.isOpen(.intakeRecordedPush, defaults: defaults)
    }
}
