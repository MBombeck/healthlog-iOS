import Foundation
import SwiftData

// Local-only SwiftData entities for the GLP-1 detail stack.
//
// **Scope:** these entries live **on-device only**. The server
// already authoritatively serves the *aggregate* views that overlap (dose
// changes via `Glp1DetailsDTO.doseChanges`, pen-inventory totals via
// `Glp1InventoryDTO`, and the per-intake injection-site via
// `PaginatedIntakeEvent.injectionSite`); the local entries augment those
// with user-editable journal-style state the server does not yet store.
//
// **Future server-sync (post-v0.5.x):** when SB-T5-side-effects /
// SB-T5-inventory / SB-T5-titration-edit / SB-T5-site-rotation land
// server-side, these entities become the iOS cache layer in front of the
// new endpoints (`POST /api/medications/[id]/side-effect`, etc.) with the
// same optimistic-write + outbox-fallback pattern the T-0 foundation
// established for medications proper. The local rows then carry a
// nullable `serverID: String?` and a `syncedAt: Date?` to track which
// rows have been mirrored. We keep the schema "ready" for that:
// `serverID` + `syncedAt` are already on each entity, both currently
// always `nil`.
//
// **MDR boundary reminder:** every copy that surfaces these entries must
// be journal/informational only. No "if X then do Y" prescriptive
// language, no autonomous titration recommendation. Since 1.0.3 (Apple
// Guideline 1.4.2) the titration ladder surfaces *historical* dose changes
// only: the catalog timeline is truncated at the dose the user recorded, and
// the former "next step" label is gone — the app names no upcoming rung at
// all, personal or standard.

// MARK: - Titration ladder

/// Per-medication titration step entry. Used by the titration ladder view
/// for *local* dose-change journaling. Server-authoritative dose history
/// (`Glp1DetailsDTO.doseChanges`) is rendered alongside these — local
/// entries take precedence when timestamps overlap (user just edited).
@Model
public final class TitrationStepEntry {
    /// Stable identifier; UUID.uuidString so we can mirror into wire-shape
    /// once an upload path exists.
    @Attribute(.unique) public var id: String
    /// Foreign key to `Medication.id` (server-issued string). Indexed for
    /// the by-medication query path.
    public var medicationID: String
    /// When the user moved to this dose. Indexed for chronological queries.
    public var effectiveFrom: Date
    /// Recorded dose in milligrams. Matches the catalog's
    /// `titrationStepsMg` unit so a UI step "1.0 mg" reads cleanly.
    public var doseMg: Double
    /// Free-text journal note. Optional; capped at 512 chars at the
    /// service-layer boundary (validation happens before insertion).
    public var note: String?
    /// Wall-clock creation timestamp.
    public var createdAt: Date
    /// #169 upload marker: the server step's id once uploaded, `nil` while
    /// the step waits (every row a 1.7 build wrote).
    public var serverID: String?
    /// #169: when the upload was confirmed.
    public var syncedAt: Date?

    public init(
        id: String = UUID().uuidString,
        medicationID: String,
        effectiveFrom: Date,
        doseMg: Double,
        note: String? = nil,
        createdAt: Date = .now,
        serverID: String? = nil,
        syncedAt: Date? = nil
    ) {
        self.id = id
        self.medicationID = medicationID
        self.effectiveFrom = effectiveFrom
        self.doseMg = doseMg
        self.note = note
        self.createdAt = createdAt
        self.serverID = serverID
        self.syncedAt = syncedAt
    }
}

// MARK: - Side-effects logbook

/// GI / systemic side-effects journal entry. One row per logging event
/// (the UI logs per-day, not per-intake — the per-intake granularity
/// surfaces later only if the operator asks). `kind` is the raw of
/// `SideEffectKind`; `severity` is the server's 1 to 5 scale for a row whose
/// raw is a taxonomy entry, and the old 0 to 3 slider for a row written
/// before M10 (`SideEffectKind.isLegacyRaw`), read through
/// `SideEffectEntrySnapshot.likertSeverity`.
@Model
public final class SideEffectEntry {
    @Attribute(.unique) public var id: String
    public var medicationID: String
    /// When the side-effect was experienced (user-supplied). May be
    /// "today" or backdated.
    public var loggedAt: Date
    /// Canonical raw string of `SideEffectKind`. Storing the raw keeps
    /// the schema forward-compatible with future kinds without a
    /// migration (mirrors `OutboxOperation.kindRaw` pattern).
    public var kindRaw: String
    /// 1 to 5 (server Likert), or 0 to 3 on a pre-M10 row. Validated at the
    /// service boundary.
    public var severity: Int
    /// Optional free-text journal note. Capped at 512 chars at insert.
    public var note: String?
    public var createdAt: Date
    public var serverID: String?
    public var syncedAt: Date?

    public init(
        id: String = UUID().uuidString,
        medicationID: String,
        loggedAt: Date,
        kindRaw: String,
        severity: Int,
        note: String? = nil,
        createdAt: Date = .now,
        serverID: String? = nil,
        syncedAt: Date? = nil
    ) {
        self.id = id
        self.medicationID = medicationID
        self.loggedAt = loggedAt
        self.kindRaw = kindRaw
        self.severity = max(0, min(5, severity))
        self.note = note
        self.createdAt = createdAt
        self.serverID = serverID
        self.syncedAt = syncedAt
    }
}

// MARK: - Pen inventory

/// User-recorded pen inventory entry — "I just opened a new pen on
/// 2026-05-12, dispense date 2026-05-10, X mg per dose, 4 doses". The
/// server already publishes the *aggregate* via `Glp1InventoryDTO`;
/// these local entries let the user log pens explicitly without round-
/// tripping the server (which currently has no write endpoint for this).
@Model
public final class PenInventoryEntry {
    @Attribute(.unique) public var id: String
    public var medicationID: String
    /// Manufacturer / brand label. Free-text so the user can record
    /// generic names; UI prefills from the resolved catalog brand when
    /// available.
    public var manufacturer: String
    /// Strength as a free-text label ("1.0 mg / dose", "0.25 mg"). Free-
    /// text lets us mirror the pre-existing `medication.dose` shape.
    public var doseStrength: String
    /// When the user obtained the pen.
    public var dispensedAt: Date
    /// When the user first used the pen — optional, populated when the
    /// user marks the pen as "started".
    public var firstUsedAt: Date?
    /// When the user marked the pen as "finished" / empty.
    public var finishedAt: Date?
    public var notes: String?
    public var createdAt: Date
    public var serverID: String?
    public var syncedAt: Date?

    public init(
        id: String = UUID().uuidString,
        medicationID: String,
        manufacturer: String,
        doseStrength: String,
        dispensedAt: Date,
        firstUsedAt: Date? = nil,
        finishedAt: Date? = nil,
        notes: String? = nil,
        createdAt: Date = .now,
        serverID: String? = nil,
        syncedAt: Date? = nil
    ) {
        self.id = id
        self.medicationID = medicationID
        self.manufacturer = manufacturer
        self.doseStrength = doseStrength
        self.dispensedAt = dispensedAt
        self.firstUsedAt = firstUsedAt
        self.finishedAt = finishedAt
        self.notes = notes
        self.createdAt = createdAt
        self.serverID = serverID
        self.syncedAt = syncedAt
    }
}

// MARK: - Injection-site picker

/// One row per injection event the user records via the iOS site-picker.
/// The server-side aggregate (`PaginatedIntakeEvent.injectionSite` on the
/// intake history) covers what *was* logged at intake time; this local
/// table covers the "I just injected at site X" UX action that does not
/// yet round-trip a server intake row (server intake rows are created on
/// the `record(intake:)` flow which is separate from "let me pick a site
/// for next time"). The site-rotation suggestion algorithm reads the
/// union of local + server rows.
@Model
public final class InjectionSiteEntry {
    @Attribute(.unique) public var id: String
    public var medicationID: String
    /// When the injection was administered (user-supplied; may be
    /// backdated).
    public var injectedAt: Date
    /// Canonical raw of `InjectionSite`. Storing raw keeps the schema
    /// forward-compatible.
    public var siteRaw: String
    public var note: String?
    public var createdAt: Date
    public var serverID: String?
    public var syncedAt: Date?

    public init(
        id: String = UUID().uuidString,
        medicationID: String,
        injectedAt: Date,
        siteRaw: String,
        note: String? = nil,
        createdAt: Date = .now,
        serverID: String? = nil,
        syncedAt: Date? = nil
    ) {
        self.id = id
        self.medicationID = medicationID
        self.injectedAt = injectedAt
        self.siteRaw = siteRaw
        self.note = note
        self.createdAt = createdAt
        self.serverID = serverID
        self.syncedAt = syncedAt
    }
}

// `InjectionSite` (+ `InjectionSiteEffectiveSet`) moved to
// `Models/InjectionSite.swift` so the plattform-free Core /
// widget-extension targets can reference it from the medications repo +
// wire bodies. The SwiftData entities here keep using it unchanged.

// MARK: - Schema v1

/// Schema versioning seed for the GLP-1 local store. Mirrors the
/// `OutboxSchemaV1` pattern — start from a named version rather than
/// "anonymous v0" so the first migration is explicit. When the server-
/// sync work lands, a v2 schema will add `serverID` indexing + a
/// `dirtyFlag` row for replay-on-reachability.
public enum GLP1SchemaV1: VersionedSchema {
    public static let versionIdentifier = Schema.Version(1, 0, 0)
    public static var models: [any PersistentModel.Type] {
        [
            TitrationStepEntry.self,
            SideEffectEntry.self,
            PenInventoryEntry.self,
            InjectionSiteEntry.self
        ]
    }
}
