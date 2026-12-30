import Foundation
#if canImport(UserNotifications)
    import UserNotifications
#endif

// **#189 — a dose taken elsewhere, as the phone learns it.**
//
// Foundation-only and shared by the app, the widget extension and the
// Notification Service Extension: the push parser, the App Group ledger the
// extension writes, the gate the app opens, and the pure decision which
// reminders a resolved dose withdraws. Nothing here touches the network.

/// **The App Group ledger of resolved doses.** The extension writes every
/// confirmation here; the app's foreground presentation and the widget read
/// it. Entries older than a day and a half are dropped on write.
///
/// **Server 1.49.0 — one clock for push and list.** Beside the resolved doses
/// the file holds the notes of slots that are open again (``reopenings()``)
/// and, in a file of its own beside it, ``listAsOf``: the `HealthLog-As-Of`
/// of the newest today read the app applied. The entries stay the bare array
/// with whole-second dates that every build since 319 reads. A confirmation the server recorded before that instant is already
/// in the list and is not written (``record(_:now:)``).
public struct ResolvedDoseLedger: Sendable {
    public static let filename = "resolved-doses.json"
    /// The file beside ``filename`` that holds ``listAsOf``. Account data
    /// like the ledger: removed with it on logout.
    public static let listInstantFilename = filename + ".asof"
    static let maxAge: TimeInterval = 36 * 60 * 60

    /// What ``record(_:now:)`` did with an entry.
    public enum RecordOutcome: Equatable, Sendable {
        /// Written; it speaks for its slot now.
        case recorded
        /// Not written: the today read the app holds is newer on the server's
        /// clock and already says what is true for the slot.
        case knownToList
        /// Not written: the ledger holds a newer word on the same slot (the
        /// entry returned), so this one arrived late.
        case superseded(by: ResolvedDose)
    }

    /// What the two files hold: the entries, and the server instant of the
    /// newest today read.
    private struct Stored: Equatable {
        var entries: [ResolvedDose] = []
        var listAsOf: Date?
    }

    private let url: URL?

    public init(url: URL? = ResolvedDoseLedger.sharedURL) {
        self.url = url
    }

    /// The App Group file. `nil` in a test process: since the app records its
    /// own writes here (F2), one test's take would otherwise resolve another
    /// test's dose. Tests hand in a file of their own.
    public static var sharedURL: URL? {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return nil }
        return FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: WidgetAppGroup.identifier)?
            .appendingPathComponent(filename, isDirectory: false)
    }

    /// Writes `dose` as the word on its slot, replacing what the ledger held
    /// for it.
    ///
    /// A push that carries `asOf` is ordered on the server's clock first: one
    /// recorded before ``listAsOf`` is known to the list, and one older than
    /// the entry or the reopening the ledger holds for the slot arrived late;
    /// neither is written. A reopening (`outcome: reopened`) takes the slot's
    /// take or skip away and leaves its note; an own write still waiting in
    /// the outbox stays, the server has not seen it.
    @discardableResult
    public func record(_ dose: ResolvedDose, now: Date = .now) -> RecordOutcome {
        var outcome = RecordOutcome.recorded
        mutate { stored in
            stored.entries.removeAll { now.timeIntervalSince($0.recordedAt) > Self.maxAge }
            let sameSlot: (ResolvedDose) -> Bool = { $0.isSameSlot(medicationId: dose.medicationId, slotAt: dose.slotAt) }
            if let asOf = dose.asOf {
                if let newer = stored.entries.last(where: { entry in
                    sameSlot(entry) && entry.asOf.map { $0 > asOf } == true
                }) {
                    outcome = .superseded(by: newer)
                    return
                }
                if let listAsOf = stored.listAsOf, !dose.isNewer(than: nil, listAsOf: listAsOf) {
                    // The list holds the slot's later state; what the ledger
                    // still says about an earlier one goes with it.
                    stored.entries.removeAll { sameSlot($0) && $0.asOf != nil && !$0.isAwaitingUpload }
                    outcome = .knownToList
                    return
                }
            }
            if dose.isReopened {
                stored.entries.removeAll { sameSlot($0) && !$0.isAwaitingUpload }
            } else {
                stored.entries.removeAll { entry in
                    if entry.isReopened { return sameSlot(entry) }
                    return entry.medicationId == dose.medicationId && abs(entry.slotAt.timeIntervalSince(dose.slotAt)) < 1
                }
            }
            stored.entries.append(dose)
        }
        return outcome
    }

    /// **1.7 (F2) — the outbox settled an own write.** Landed: the entry
    /// stays, stamped `now` and no longer waiting, so the next server answer
    /// supersedes it like any other. Given up (discarded, dead-lettered,
    /// undone): the entry goes and the dose is open again everywhere; a dose
    /// that was never saved must not count as resolved. Returns whether an
    /// entry carried `writeKey`.
    @discardableResult
    public func settleOwnWrite(writeKey: String, landed: Bool, now: Date = .now) -> Bool {
        var found = false
        mutate { stored in
            guard let index = stored.entries.firstIndex(where: { $0.writeKey == writeKey }) else { return }
            found = true
            let entry = stored.entries.remove(at: index)
            guard landed else { return }
            stored.entries.append(ResolvedDose(
                medicationId: entry.medicationId, slotAt: entry.slotAt, slotId: entry.slotId,
                takenAt: entry.takenAt, source: entry.source, recordedAt: now,
                intakeId: entry.intakeId, outcome: entry.outcome,
                origin: entry.origin, writeKey: entry.writeKey, asOf: entry.asOf
            ))
        }
        return found
    }

    /// Drops this device's own entries of one slot: the take was undone here.
    public func removeOwnWrites(medicationId: String, slotAt: Date) {
        mutate { stored in
            stored.entries.removeAll {
                $0.origin == ResolvedDose.ownWriteOrigin && $0.isSameSlot(medicationId: medicationId, slotAt: slotAt)
            }
        }
    }

    /// Drops every take and skip of one slot, whoever wrote it: the take
    /// was taken back on this device, so nothing the ledger heard about the
    /// slot before holds any more. A reopening the server reported stays, it
    /// says the same.
    public func forgetSlot(medicationId: String, slotAt: Date) {
        mutate { stored in
            stored.entries.removeAll { !$0.isReopened && $0.isSameSlot(medicationId: medicationId, slotAt: slotAt) }
        }
    }

    /// The resolved doses (takes and skips). A slot that is open again is
    /// never among them.
    public func read() -> [ResolvedDose] {
        stored().entries.filter { !$0.isReopened }
    }

    /// **Server 1.49.0** — the slots a confirmation push reported open again
    /// (`outcome: reopened`), kept until a today read that is newer carries
    /// the open row itself.
    public func reopenings() -> [ResolvedDose] {
        stored().entries.filter(\.isReopened)
    }

    /// `HealthLog-As-Of` of the newest today read the app applied, or `nil`
    /// before the first one (and against a server that sends none).
    public var listAsOf: Date? {
        stored().listAsOf
    }

    /// Whether `medicationId`'s slot at `slotAt` is in the ledger.
    ///
    /// **1.7:** an entry speaks only when it is newer than the state it is
    /// held against (`recordedAfter`, e.g. the widget snapshot's
    /// `generatedAt`): a newer snapshot already carries the server's answer,
    /// and a take deleted on the web must not stay "taken" for 36 hours.
    /// `listAsOf` is that state's `HealthLog-As-Of`, when the caller has it.
    public func contains(medicationId: String, slotAt: Date, recordedAfter: Date? = nil, listAsOf: Date? = nil) -> Bool {
        read().contains { dose in
            dose.isSameSlot(medicationId: medicationId, slotAt: slotAt)
                && dose.speaks(after: recordedAfter, listAsOf: listAsOf)
        }
    }

    /// Entries newer than `instant`, or all of them without one.
    public func entries(recordedAfter instant: Date?, listAsOf: Date? = nil) -> [ResolvedDose] {
        read().filter { $0.speaks(after: instant, listAsOf: listAsOf) }
    }

    /// **1.7:** drops every entry recorded before `instant`, the moment a
    /// fresh today answer from the server superseded them: a dose that is
    /// open again on the server (a take deleted on the web) is open again
    /// everywhere. Returns how many were dropped.
    ///
    /// **Server 1.49.0:** with `listAsOf` (the answer's `HealthLog-As-Of`) an
    /// entry that carries `asOf` is cut on the server's clock instead: it
    /// stays exactly when the server recorded it after the rows were read.
    /// The instant is kept as ``listAsOf`` (it only moves forward), so a
    /// confirmation delivered later is held against it too.
    @discardableResult
    public func prune(recordedBefore instant: Date, listAsOf: Date? = nil) -> Int {
        var dropped = 0
        mutate { stored in
            let before = stored.entries.count
            // An own write still in the outbox is unknown to the server.
            stored.entries.removeAll { !$0.speaks(after: instant, listAsOf: listAsOf) }
            dropped = before - stored.entries.count
            if let listAsOf { stored.listAsOf = max(stored.listAsOf ?? listAsOf, listAsOf) }
        }
        return dropped
    }

    /// Read, change, write as one step under `flock` on `<file>.lock`: the
    /// app, the widget extension and the notification extension all write.
    /// Without the lock file the change still happens, unlocked as before.
    private func mutate(_ change: (inout Stored) -> Void) {
        guard let url else { return }
        let descriptor = open(url.path + ".lock", O_CREAT | O_RDWR, 0o600)
        if descriptor >= 0 { flock(descriptor, LOCK_EX) }
        defer {
            if descriptor >= 0 {
                flock(descriptor, LOCK_UN)
                close(descriptor)
            }
        }
        let before = stored()
        var after = before
        change(&after)
        if after.entries != before.entries { write(after.entries) }
        if after.listAsOf != before.listAsOf { write(listAsOf: after.listAsOf) }
    }

    private func stored() -> Stored {
        guard let url else { return Stored() }
        var stored = Stored()
        if let data = try? Data(contentsOf: url) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            stored.entries = (try? decoder.decode([ResolvedDose].self, from: data)) ?? []
        }
        if let text = try? String(contentsOf: Self.listInstantURL(for: url), encoding: .utf8),
           let milliseconds = Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        {
            stored.listAsOf = Date(timeIntervalSince1970: milliseconds / 1000)
        }
        return stored
    }

    private static func listInstantURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".asof", isDirectory: false)
    }

    private func write(_ entries: [ResolvedDose]) {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        Self.write(data, to: url)
    }

    /// Milliseconds since 1970 as text; no instant, no file.
    private func write(listAsOf: Date?) {
        guard let url else { return }
        let target = Self.listInstantURL(for: url)
        guard let listAsOf else {
            try? FileManager.default.removeItem(at: target)
            return
        }
        Self.write(Data(String(Int64((listAsOf.timeIntervalSince1970 * 1000).rounded())).utf8), to: target)
    }

    private static func write(_ data: Data, to url: URL) {
        var url = url
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

public extension ResolvedDoseLedger.RecordOutcome {
    /// Pure: whether the push `dose` leaves its slot open. A reopening does,
    /// and so does a take or skip the ledger refused because a newer
    /// reopening of the same slot is already there. Then nothing is
    /// withdrawn and the banner says the neutral line.
    func leavesSlotOpen(_ dose: ResolvedDose) -> Bool {
        if dose.isReopened { return true }
        if case let .superseded(by: newer) = self { return newer.isReopened }
        return false
    }
}

/// **#189 (1, 2, 3) — which reminders a resolved dose withdraws.**
///
/// A reminder of a resolved slot is any banner or pending request of that
/// medication whose slot lies within ``driftTolerance`` of the resolved slot:
/// the Spezi reminder (its slot is the delivery or trigger date), a snooze or
/// a reopen reminder (their slot travels in `userInfo.scheduledFor`). A
/// repeating Spezi trigger whose next date is the resolved slot cannot skip
/// one day; it is replaced by single requests for the following occurrences,
/// which the app's next scheduler pass replaces again.
public enum ResolvedReminderPlan {
    /// Same tolerance as the reminder completion: two doses of one
    /// medication can lie half an hour apart.
    public static let driftTolerance: TimeInterval = 5 * 60

    /// How far ahead a replaced repeating reminder is planned as single
    /// requests at least. The app re-plans the repeating one on its next run.
    public static let carryHorizonDays = 7

    /// **1.7 (D3 #7)** — how far the single requests may reach when the
    /// pending budget allows. Without an app run nothing refills them, so a
    /// pill box that records every dose used to empty the seven requests and
    /// leave day 8 on silent.
    public static let carryMaximumDays = 60

    /// iOS keeps at most this many pending requests per app.
    public static let pendingRequestLimit = 64

    /// Requests kept free for whatever else the app plans.
    public static let pendingReserve = 4

    /// **Pure — how many single requests each withdrawn repeating trigger may
    /// use:** the free pending budget (limit minus what stays pending, minus
    /// the reserve), shared evenly, at least one, never more than
    /// ``carryMaximumDays`` per trigger.
    public static func carryBudget(pendingAfterWithdrawal: Int, repeatingWithdrawn: Int) -> Int {
        guard repeatingWithdrawn > 0 else { return 0 }
        let free = max(0, pendingRequestLimit - pendingReserve - pendingAfterWithdrawal)
        return min(carryMaximumDays, max(1, free / repeatingWithdrawn))
    }

    /// One notification or pending request, reduced to what matching reads.
    public struct Reminder: Equatable, Sendable {
        public let identifier: String
        public let medicationId: String?
        /// The slot the reminder stands for; `nil` when it cannot be told.
        public let slotAt: Date?
        /// `true` for a repeating calendar trigger.
        public let repeats: Bool

        public init(identifier: String, medicationId: String?, slotAt: Date?, repeats: Bool = false) {
            self.identifier = identifier
            self.medicationId = medicationId
            self.slotAt = slotAt
            self.repeats = repeats
        }
    }

    /// Builds the descriptor from a notification's content: `userInfo`
    /// carries `medicationId` and `scheduledFor`; Spezi-built banners
    /// (`speziScheduled`) carry the slot they were planned for
    /// (``plannedSlotKey``) or, when they repeat, stand for their delivery or
    /// trigger date read on the account's clock (``accountTimeZoneKey``).
    public static func reminder(
        identifier: String,
        userInfo: [AnyHashable: Any],
        firesAt: Date?,
        repeats: Bool = false,
        deviceTimeZone: TimeZone = .current
    ) -> Reminder {
        let medicationId = userInfo["medicationId"] as? String
        let isSpezi = userInfo["speziScheduled"] as? Bool == true
        let slot: Date? = if isSpezi || repeats {
            plannedSlot(in: userInfo) ?? firesAt.map { ring in
                guard let account = (userInfo[accountTimeZoneKey] as? String).flatMap(TimeZone.init(identifier:)) else { return ring }
                return MedicationReminderClock(account: account, device: deviceTimeZone).slot(ringing: ring)
            }
        } else {
            MedicationIntakeRecordedPush.date(userInfo["scheduledFor"]) ?? firesAt
        }
        return Reminder(identifier: identifier, medicationId: medicationId, slotAt: slot, repeats: repeats)
    }

    /// `userInfo`: the server's slot a single reminder was planned for.
    public static let plannedSlotKey = "accountSlot"
    /// `userInfo`: the account's zone when the reminder was built.
    public static let accountTimeZoneKey = "accountTimeZone"

    /// The slot the plan gave a reminder; `nil` for a repeating one and for
    /// one an older build armed.
    public static func plannedSlot(in userInfo: [AnyHashable: Any]) -> Date? {
        MedicationIntakeRecordedPush.date(userInfo[plannedSlotKey])
    }

    public static func isResolved(_ reminder: Reminder, by doses: [ResolvedDose]) -> Bool {
        guard let medicationId = reminder.medicationId, let slotAt = reminder.slotAt else { return false }
        return doses.contains {
            $0.medicationId == medicationId && abs($0.slotAt.timeIntervalSince(slotAt)) <= driftTolerance
        }
    }

    /// The identifiers of `reminders` that `doses` withdraw.
    public static func identifiersToRemove(_ reminders: [Reminder], doses: [ResolvedDose]) -> [String] {
        reminders.filter { isResolved($0, by: doses) }.map(\.identifier)
    }

    /// The body of the last single request: the reminder's own line, then
    /// the hint to open the app (the same words as the runway's end).
    public static func carryTailBody(_ body: String, hint: String) -> String {
        body.isEmpty ? hint : "\(body)\n\(hint)"
    }

    /// The single-request dates that replace a withdrawn repeating trigger:
    /// its matches after `slotAt`, at most `limit` of them and within
    /// ``carryMaximumDays`` (1.7: the budget decides the reach, not a week).
    /// The last one carries the hint to open the app (``carryTailBody(_:hint:)``).
    public static func carryDates(
        matching components: DateComponents,
        after slotAt: Date,
        calendar: Calendar,
        limit: Int = 14
    ) -> [Date] {
        guard let horizon = calendar.date(byAdding: .day, value: carryMaximumDays, to: slotAt) else { return [] }
        var dates: [Date] = []
        var cursor = slotAt
        while dates.count < limit,
              let next = calendar.nextDate(after: cursor, matching: components, matchingPolicy: .nextTime),
              next <= horizon
        {
            dates.append(next)
            cursor = next
        }
        return dates
    }
}

#if canImport(UserNotifications)
    /// **#189 (1, 2, 3) — withdraw the reminders of resolved doses.**
    ///
    /// Removes the delivered banners of `doses` (Spezi reminder, snooze,
    /// reopen) and their pending requests. `.includingScheduler` (the
    /// extension, no app process) also withdraws SpeziScheduler's own pending
    /// request and replaces a repeating one with single requests for the
    /// following occurrences, under an identifier with Spezi's prefix, so the
    /// app's next scheduler pass purges them. `.outsideScheduler` (the app)
    /// leaves Spezi's requests to the reminder completion, which re-plans them.
    ///
    /// Callback APIs, with the closures built here outside any actor: they run
    /// on the notification center's queue.
    public enum ResolvedReminderWithdrawal {
        public enum PendingScope: Sendable {
            case includingScheduler
            case outsideScheduler
        }

        static let schedulerPrefix = "edu.stanford.spezi.scheduler.notification"

        public static func withdraw(
            doses: [ResolvedDose],
            pending scope: PendingScope,
            done: @escaping @Sendable () -> Void = {}
        ) {
            guard !doses.isEmpty else {
                done()
                return
            }
            // The center is fetched inside each callback rather than captured:
            // it is not `Sendable`, and `current()` is the same object.
            UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
                let reminders = delivered.map {
                    ResolvedReminderPlan.reminder(
                        identifier: $0.request.identifier,
                        userInfo: $0.request.content.userInfo,
                        firesAt: $0.date
                    )
                }
                let gone = ResolvedReminderPlan.identifiersToRemove(reminders, doses: doses)
                if !gone.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: gone) }
                UNUserNotificationCenter.current().getPendingNotificationRequests { pending in
                    replacePending(pending, of: doses, scope: scope, center: .current())
                    done()
                }
            }
        }

        private static func replacePending(
            _ pending: [UNNotificationRequest],
            of doses: [ResolvedDose],
            scope: PendingScope,
            center: UNUserNotificationCenter
        ) {
            var withdrawn: [String] = []
            var carried: [Carried] = []
            for request in pending {
                let isScheduler = request.identifier.hasPrefix(schedulerPrefix)
                if isScheduler, scope == .outsideScheduler { continue }
                let calendarTrigger = request.trigger as? UNCalendarNotificationTrigger
                let firesAt = calendarTrigger?.nextTriggerDate()
                    ?? (request.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate()
                let reminder = ResolvedReminderPlan.reminder(
                    identifier: request.identifier,
                    userInfo: request.content.userInfo,
                    firesAt: firesAt,
                    repeats: calendarTrigger?.repeats == true
                )
                guard let dose = doses.first(where: { ResolvedReminderPlan.isResolved(reminder, by: [$0]) }) else { continue }
                withdrawn.append(request.identifier)
                guard let calendarTrigger, calendarTrigger.repeats else { continue }
                carried.append(Carried(request: request, trigger: calendarTrigger, rings: firesAt ?? dose.slotAt))
            }
            if !withdrawn.isEmpty { center.removePendingNotificationRequests(withIdentifiers: withdrawn) }
            // 1.7 (D3 #7): the free budget decides how far the single requests
            // reach; the last one asks to open the app, like the runway's end.
            let budget = ResolvedReminderPlan.carryBudget(
                pendingAfterWithdrawal: pending.count - withdrawn.count,
                repeatingWithdrawn: carried.count
            )
            let calendar = Calendar.current
            for item in carried {
                let request = item.request
                let dates = ResolvedReminderPlan.carryDates(
                    matching: item.trigger.dateComponents, after: item.rings, calendar: calendar, limit: budget
                )
                for date in dates {
                    let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
                    center.add(UNNotificationRequest(
                        identifier: "\(request.identifier).carry-\(Int(date.timeIntervalSince1970))",
                        content: date == dates.last ? tailContent(request.content) : request.content,
                        trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                    ))
                }
            }
        }

        /// A withdrawn repeating request and when it would have rung.
        private struct Carried {
            let request: UNNotificationRequest
            let trigger: UNCalendarNotificationTrigger
            let rings: Date
        }

        /// The last single request: the reminder plus the line that asks to
        /// open the app (``ResolvedReminderPlan/carryTailBody(_:hint:)``).
        static func tailContent(_ content: UNNotificationContent) -> UNNotificationContent {
            guard let tail = content.mutableCopy() as? UNMutableNotificationContent else { return content }
            tail.body = ResolvedReminderPlan.carryTailBody(content.body, hint: String(localized: "notif.med.runwayTail.hint"))
            return tail
        }
    }
#endif
