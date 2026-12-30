import Foundation

/// Which phone stores have answered in this process. An empty store that has
/// not loaded says nothing about the account (#366, F6).
public struct WatchLoadedParts: Sendable, Equatable {
    public var score: Bool
    public var readings: Bool
    public var mood: Bool
    public var rings: Bool

    public init(score: Bool, readings: Bool, mood: Bool, rings: Bool) {
        self.score = score
        self.readings = readings
        self.mood = mood
        self.rings = rings
    }

    public static let all = WatchLoadedParts(score: true, readings: true, mood: true, rings: true)
}

public extension WatchSnapshot {
    /// **#366 (F6) — "not loaded yet" is not "does not exist".**
    ///
    /// A background run of the phone loads only the medications, but the
    /// snapshot it sends always is the whole state, so score and latest
    /// reading turned empty on the wrist. What a store has not loaded stays
    /// as `known` had it: the last snapshot the phone had sent when this
    /// process began. Only for the same account; a signed-out snapshot keeps
    /// nothing.
    func keepingKnown(from known: WatchSnapshot?, loaded: WatchLoadedParts, calendar: Calendar = .current) -> WatchSnapshot {
        guard signedIn, let known, known.signedIn, ownerHash != nil, known.ownerHash == ownerHash else { return self }
        var kept = self
        if !loaded.score {
            kept.healthScore = healthScore ?? known.healthScore
        }
        if !loaded.readings, let before = known.latestMeasurement {
            // A reading entered on the wrist is in the store before the page is.
            if let now = latestMeasurement, now.recordedAt >= before.recordedAt {
                kept.latestMeasurement = now
            } else {
                kept.latestMeasurement = before
            }
        }
        if !loaded.mood, calendar.isDate(known.generatedAt, inSameDayAs: generatedAt) {
            kept.recentMoodScore = recentMoodScore ?? known.recentMoodScore
            // The store holds only what this process logged on top.
            kept.moodCountToday = known.moodCountToday + moodCountToday
        }
        if !loaded.rings, let rings = known.extras?.rings, extras?.rings == nil {
            kept.extras = extras ?? WatchSnapshotExtras()
            kept.extras?.rings = rings
        }
        return kept
    }

    /// **P11** — this snapshot with doses the phone resolved itself while it
    /// could not read today's list (offline in the morning). Nothing else
    /// changes, its age included: the rest is as old as it was.
    ///
    /// A dose only the phone had resolved (``Dose/isUnsynced``) and that is
    /// no longer in `resolved` was taken back or given up: it is open again.
    func resolving(_ resolved: [(dose: WatchDoseRef, taken: Bool)]) -> WatchSnapshot {
        func applied(_ dose: Dose) -> Dose {
            var open = dose
            if dose.isUnsynced == true {
                open = dose.with(isTaken: false, isActionable: true, snoozedUntil: dose.snoozedUntil)
                open.isUnsynced = nil
            }
            guard open.isActionable, let known = resolved.first(where: { $0.dose.isSameDose(as: dose) }) else { return open }
            var done = open.with(isTaken: known.taken, isActionable: false, snoozedUntil: dose.snoozedUntil)
            done.isUnsynced = true
            return done
        }
        func taken(_ doses: [Dose]) -> Int {
            doses.count(where: { $0.isTaken && $0.isFromDayBefore != true })
        }
        var snapshot = self
        snapshot.doses = doses.map(applied)
        snapshot.takenCount += taken(snapshot.doses) - taken(doses)
        snapshot.extras?.upcomingDoses = extras?.upcomingDoses?.map(applied)
        return snapshot
    }

    /// Marks the doses whose take or skip still waits on the phone, so it can
    /// be taken back from this snapshot when no new list is at hand.
    func markingUnsynced(_ waiting: [WatchDoseRef]) -> WatchSnapshot {
        var snapshot = self
        snapshot.doses = doses.map { dose in
            var dose = dose
            if !dose.isActionable, waiting.contains(where: { $0.isSameDose(as: dose) }) { dose.isUnsynced = true }
            return dose
        }
        return snapshot
    }

    /// Whether `other` says the same, apart from when it was built.
    func saysTheSame(as other: WatchSnapshot) -> Bool {
        guard let mine = Self.withoutStamps(self), let theirs = Self.withoutStamps(other) else { return false }
        return mine == theirs
    }

    /// Whether today's doses stand as in `other`. What only the clock moves
    /// (which dose is next, due or overdue) does not count. Whether the face
    /// may name them does: a name just hidden must not wait on the wrist.
    func hasSameDoseStates(as other: WatchSnapshot) -> Bool {
        func states(_ snapshot: WatchSnapshot) -> [String] {
            snapshot.doses.map { dose in
                let until = dose.snoozedUntil.map { "\(Int($0.timeIntervalSince1970))" } ?? ""
                let isTrusted = dose.asOf.map { $0 >= dose.scheduledAt } ?? true
                return [
                    dose.id, "\(Int(dose.scheduledAt.timeIntervalSince1970))", "\(dose.isTaken)", "\(dose.isActionable)", until,
                    "\(isTrusted)"
                ]
                .joined(separator: "|")
            }
        }
        return ownerHash == other.ownerHash && signedIn == other.signedIn && states(self) == states(other)
            && hidesMedicationNames == other.hidesMedicationNames
    }

    private static func withoutStamps(_ snapshot: WatchSnapshot) -> WatchSnapshot? {
        // Through the wire, so what is compared is what the watch would get.
        guard var glance = WatchTransport.decodeSnapshot(WatchTransport.encode(snapshot: snapshot)) else { return nil }
        glance.generatedAt = .distantPast
        // How old the list is says nothing new, that there is one does: an
        // empty day is only then "Nothing due".
        glance.dosesAsOf = glance.dosesAsOf.map { _ in .distantPast }
        glance.doses = glance.doses.map { dose in
            var dose = dose
            // A dose the server just confirmed again says nothing new.
            if let asOf = dose.asOf, asOf >= dose.scheduledAt { dose.asOf = dose.scheduledAt }
            return dose
        }
        return glance
    }
}

private extension WatchDoseRef {
    func isSameDose(as dose: WatchSnapshot.Dose) -> Bool {
        medicationID == dose.medicationID && abs(slot.timeIntervalSince(dose.scheduledAt)) <= 5 * 60
    }
}
