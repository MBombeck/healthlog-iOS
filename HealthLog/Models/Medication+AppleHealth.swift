import Foundation

/// **GH #47 (server v1.28) — Apple Health mirror source-exclusive policy.**
///
/// Split out of `Medication.swift` (file_length discipline) — the stored
/// `externalSource` / `externalId` provenance fields live on the struct; these
/// derived helpers + the provenance-stamp copy live here.
public extension Medication {
    /// `true` when this medication is a read-only mirror of an Apple Health
    /// (HealthKit) medication. A mirrored med is source-exclusive: its doses
    /// come only from Apple Health, so the app must NOT offer manual dose
    /// logging on it (prevents double-counting — compliance is never recomputed
    /// client-side, PROJECT_GUIDE.md).
    var isAppleHealthMirrored: Bool {
        externalSource == IntakeSource.appleHealth.wireValue
    }

    /// `false` for an Apple-Health-mirrored med — the client hides / disables
    /// every manual dose-logging affordance so a dose is never double-counted
    /// against the Apple Health source of truth. `true` for app-managed meds.
    var allowsManualDoseLogging: Bool {
        // v1.39.1 — a medication kept as a record offers no intake
        // buttons either: nothing about it is tracked. v1.39.4 — nor
        // does one the server calls not actionable today (an ended course).
        !isAppleHealthMirrored && offersIntakeActions
    }

    /// `true` for a mirrored medication that is taken on a plan but has none
    /// in HealthLog (HealthLog #1865). HealthKit shares the medication, its
    /// doses and whether it is taken as needed, never the schedule itself, so
    /// adherence stays unmeasured until the plan is set up once in HealthLog.
    /// Such a medication is not "as needed" and is never called that.
    var needsScheduleFromAppleHealth: Bool {
        isAppleHealthMirrored && !asNeeded && !oneShot && tracksIntake && schedule.entries.isEmpty
    }

    /// Return a copy stamped with Apple-Health provenance. Used by the mirror
    /// upsert (the server GET/POST responses don't echo `externalSource`, so the
    /// importer is the authority on which med it mirrored).
    func withAppleHealthProvenance(externalId: String?) -> Medication {
        // A copy, not a rebuild, so no `var` field is lost.
        var copy = self
        copy.externalSource = IntakeSource.appleHealth.wireValue
        copy.externalId = externalId ?? self.externalId
        return copy
    }
}
