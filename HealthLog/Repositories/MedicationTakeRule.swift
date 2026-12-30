import Foundation

// Server 1.49.0, contract part 2 §3.1 to §3.3: the slot an intake answer
// names, and which slot field a take sends. Foundation-only.

/// **The slot an intake answer names (`slotInstant`).**
///
/// 1.49.0 puts `slotInstant: ISO | null` on the single route and on every
/// bulk entry: the canonical slot the answered row is on, `null` for a row on
/// no slot (an extra dose, an ad hoc take). There is no feature key for it;
/// an answer without the field comes from an older server.
public enum IntakeAnsweredSlot: Sendable, Equatable {
    /// The field was missing or unreadable: the answer says nothing.
    case unstated
    /// `slotInstant: null`: the row sits on no slot.
    case noSlot
    /// The canonical slot of the row.
    case slot(Date)

    /// The slot the write resolved. An answer that says nothing falls back
    /// to the slot the write named; an answer that names no slot resolves
    /// none, whatever the write named.
    public func resolved(sent: Date?) -> Date? {
        switch self {
        case .unstated: sent
        case .noSlot: nil
        case let .slot(instant): instant
        }
    }

    /// Whether the answer says the take counts for no dose of the plan.
    public var isExtraDose: Bool {
        self == .noSlot
    }

    /// Reads `key` tolerantly: absent or mistyped is ``unstated``, an
    /// explicit `null` is ``noSlot``.
    static func decode<Key: CodingKey>(
        from container: KeyedDecodingContainer<Key>,
        forKey key: Key
    ) -> IntakeAnsweredSlot {
        guard container.contains(key) else { return .unstated }
        if (try? container.decodeNil(forKey: key)) == true { return .noSlot }
        if let instant = try? container.decode(Date.self, forKey: key) { return .slot(instant) }
        if let raw = try? container.decode(String.self, forKey: key), let instant = Self.parse(raw) {
            return .slot(instant)
        }
        return .unstated
    }

    /// ISO 8601 with or without fractional seconds.
    static func parse(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }
}

/// **The rule for a take that names a dose (contract §3.1, "the 6 hours",
/// and the server's answer in #191, 22.11.2026).**
///
/// Both intake routes follow one rule. `scheduledFor` with a real slot binds
/// when the slot lies behind the take, however late. Ahead of it, it binds only
/// while the take falls into the slot's window, and with windows of one's own
/// or doses close together the server may book the one before. So:
///
/// - a dose whose time has come, or passed, goes out with `scheduledFor`;
/// - one still ahead, by a minute or by six hours, with `forceSlotInstant`;
/// - one further off is an extra dose (`extraDose: true`, single route only)
///   and its slot stays open.
///
/// What a pin meets on a dose that is answered already is settled in
/// `MedicationsRepository+HeldSlot.swift`.
public enum DoseTakeRule {
    /// The reach of a pin ahead of the take, and of the server's
    /// nearest-slot rule.
    public static let pinReach: TimeInterval = IntakeSlotAttribution.nearSlotCeilingMinutes * 60
    /// How long before its time a dose is due by default.
    public static let dueLead: TimeInterval = 60 * 60

    /// Within this time of the last take another tap is likely the same one.
    public static let secondTapWindow: TimeInterval = 15 * 60

    /// **The second tap.** 08:00 is taken, and two minutes later the button is
    /// pressed once more: that must not book 12:00. A tap that names no dose
    /// asks when the last take of the medication (`takenAt`) is at most a
    /// quarter of an hour old and the dose it would mean is still to come and
    /// more than an hour off. One that is due, or was missed, is booked as ever.
    public static func isSecondTap(for slot: Date, lastTakenAt: Date?, now: Date) -> Bool {
        guard let lastTakenAt, now.timeIntervalSince(lastTakenAt) <= secondTapWindow else { return false }
        return slot.timeIntervalSince(now) > dueLead
    }

    public enum Binding: Sendable, Equatable {
        /// Its time has come or passed: `scheduledFor`.
        case scheduledFor
        /// Ahead of the take, within reach: `forceSlotInstant`.
        case pinned
        /// Further ahead: an extra dose, the slot stays open.
        case extraDose
    }

    public static func binding(slot: Date, takenAt: Date) -> Binding {
        let ahead = slot.timeIntervalSince(takenAt)
        if ahead <= 0 { return .scheduledFor }
        return ahead <= pinReach ? .pinned : .extraDose
    }

    /// The slot fields of a single-route write.
    public struct SingleRouteFields: Sendable, Equatable {
        public let scheduledFor: Date?
        public let forceSlotInstant: Date?
        public let extraDose: Bool
    }

    /// What `POST /api/medications/{id}/intake` is sent for a write that
    /// named `scheduledFor`, `forceSlotInstant` or an extra dose.
    ///
    /// A skip names its slot deliberately and goes out unchanged, and so
    /// does a pin. A take that names a slot ahead of itself is turned into
    /// the pin or the extra dose the rule asks for. `extraDose` never rides
    /// with a slot field or a skip (the server answers 422).
    public static func singleRouteFields(
        scheduledFor: Date?,
        forceSlotInstant: Date?,
        takenAt: Date?,
        skipped: Bool,
        extraDose: Bool
    ) -> SingleRouteFields {
        if skipped {
            return SingleRouteFields(scheduledFor: scheduledFor, forceSlotInstant: nil, extraDose: false)
        }
        if let forceSlotInstant {
            return SingleRouteFields(scheduledFor: scheduledFor, forceSlotInstant: forceSlotInstant, extraDose: false)
        }
        guard let scheduledFor else {
            return SingleRouteFields(scheduledFor: nil, forceSlotInstant: nil, extraDose: extraDose)
        }
        guard let takenAt else {
            // The server stamps the take itself; the slot goes out as named.
            return SingleRouteFields(scheduledFor: scheduledFor, forceSlotInstant: nil, extraDose: false)
        }
        switch binding(slot: scheduledFor, takenAt: takenAt) {
        case .scheduledFor:
            return SingleRouteFields(scheduledFor: scheduledFor, forceSlotInstant: nil, extraDose: false)
        case .pinned:
            return SingleRouteFields(scheduledFor: nil, forceSlotInstant: scheduledFor, extraDose: false)
        case .extraDose:
            return SingleRouteFields(scheduledFor: nil, forceSlotInstant: nil, extraDose: true)
        }
    }
}

/// **How a one-tap take that names a slot ahead of it goes out.**
///
/// Every one-tap path (card, widget, Live Activity, Siri, alarm,
/// notification action) writes through `POST /api/medications/intake/bulk`.
/// The server answered in #191 that the bulk route binds like the single
/// route, and that an extra dose can only be said on the single route (the
/// bulk entry has no `extraDose`).
///
/// Either way the ledger follows the answer: `slotInstant: null` resolves no
/// slot, whatever the write named.
public enum BulkAheadSlotPolicy: Sendable, Equatable {
    /// As before 1.49.0: the slot goes out as `scheduledFor`, ahead or not.
    /// Kept as the way back, and for outbox entries an older build queued.
    case scheduledForAsSent
    /// ``DoseTakeRule``: a dose whose time has come keeps `scheduledFor`; one
    /// at most six hours ahead is pinned as well; one further
    /// ahead goes to the single route as an extra dose.
    case takeRule

    /// The one place to switch.
    public static let current: BulkAheadSlotPolicy = .takeRule

    public enum Route: Sendable, Equatable {
        /// The bulk route, with the pin the entry carries.
        case bulk(pin: Date?)
        /// The single route with `extraDose: true`; the slot stays open.
        case singleRouteExtraDose
    }

    /// Where a take of `slot` at `takenAt` goes. A pin the caller chose
    /// always stands.
    public func route(slot: Date, takenAt: Date, callerPin: Date?) -> Route {
        if let callerPin { return .bulk(pin: callerPin) }
        guard self == .takeRule else { return .bulk(pin: nil) }
        switch DoseTakeRule.binding(slot: slot, takenAt: takenAt) {
        case .scheduledFor: return .bulk(pin: nil)
        case .pinned: return .bulk(pin: slot)
        case .extraDose: return .singleRouteExtraDose
        }
    }
}

/// **The one ending of a dose this device recorded (device test 27.11.).**
///
/// The server sends the recording device nothing (contract 1.6): no end for
/// the Live Activity, no confirmation push. Every surface's own write passes
/// the repository (the card, both Live Activity buttons, the notification
/// action, the widget, the control, Siri and shortcuts, the alarm, the
/// Watch), and a write that landed or sits in the outbox is announced here,
/// once, in the process that wrote it. The app ends every Live Activity of
/// that dose then, the relay's and its own. In an extension nobody listens;
/// its intents run in the app's process for that reason.
public enum OwnDoseWrite {
    public struct Dose: Sendable, Equatable {
        public let medicationId: String
        /// Every instant that names the dose: the slot the server answered,
        /// the pin and the planned time the write sent. An Activity of the
        /// app is keyed by the planned time, one of the relay by the
        /// server's slot.
        public let slots: [Date]
        /// Taken; `false` for a skip.
        public let taken: Bool

        public init(medicationId: String, slots: [Date], taken: Bool) {
            self.medicationId = medicationId
            self.slots = slots
            self.taken = taken
        }
    }

    /// Set by the app once its Live Activity owners exist.
    @MainActor public static var onRecorded: (@MainActor (Dose) async -> Void)?
    /// A dose announced as recorded was given up by the outbox: it was never
    /// saved and is open again, or, where the write was to change a take into
    /// a skip (`replacedTake`), taken as before.
    @MainActor public static var onGivenUp: (@MainActor (_ dose: Dose, _ replacedTake: Bool) -> Void)?
    /// A dose answered on a widget, a control or a Live Activity that was not
    /// saved. Those surfaces show little or nothing of it, so the app says it.
    @MainActor public static var onUnsaved: (@MainActor (_ medicationId: String, _ scheduledFor: Date) async -> Void)?
    /// #388 — a corrected time or a released pin that waited in the outbox
    /// was written: its entry, the row as the server answered it, and the dose
    /// it stood on before (`nil` from an older build's queue).
    @MainActor public static var onEdited: (@MainActor (_ eventId: String, _ updated: MedicationIntake, _ slotBefore: Date?) -> Void)?

    /// The dose a write resolved. An answer that names no slot recorded an
    /// extra dose: the planned dose is still open, and nothing ends.
    public static func dose(
        medicationId: String,
        sent: Date?,
        pin: Date?,
        answered: IntakeAnsweredSlot,
        skipped: Bool
    ) -> Dose? {
        guard answered != .noSlot else { return nil }
        var slots: [Date] = []
        for instant in [answered.resolved(sent: nil), pin, sent].compactMap(\.self) where !slots.contains(instant) {
            slots.append(instant)
        }
        guard !slots.isEmpty else { return nil }
        return Dose(medicationId: medicationId, slots: slots, taken: !skipped)
    }

    @MainActor
    public static func announce(_ dose: Dose?) async {
        guard let dose else { return }
        await onRecorded?(dose)
    }
}
