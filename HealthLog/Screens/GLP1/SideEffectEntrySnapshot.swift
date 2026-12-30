import Foundation

/// One entry of the side-effect log as the pages read it.
public struct SideEffectEntrySnapshot: Sendable, Hashable, Identifiable {
    public let id: String
    public let medicationID: String
    public let loggedAt: Date
    public let kindRaw: String
    public let severity: Int
    public let note: String?
    public let createdAt: Date
    /// Server log id once this row has been mirrored to
    /// `…/side-effects`; `nil` for not-yet-synced
    /// rows and for server-origin rows hydrated by reconcile (where it equals
    /// `id`).
    public let serverID: String?
    /// The server's name for the entry, on a row it sent; never stored.
    public let entryLabel: String?
    /// The server holds a note it cannot read any more. An "Other" without
    /// its words is then explained instead of blank. Never stored.
    public var noteUnreadable = false

    /// Convenience accessor — falls back to `nil` if the persisted raw
    /// string is unknown (forward-compat: a future kind written by a
    /// newer build then read by an older build degrades gracefully).
    public var kind: SideEffectKind? {
        SideEffectKind(storedRaw: kindRaw)
    }

    /// The entry as the server names it, also one this build does not know;
    /// `nil` only for the sentinel an earlier build could have stored.
    public var serverEntry: String? {
        if let kind { return kind.serverEntry }
        return kindRaw
    }

    /// M10 — the severity on the server's 1 to 5 scale, whichever scale the
    /// row was stored in.
    public var likertSeverity: Int {
        SideEffectKind.isLegacyRaw(kindRaw)
            ? SideEffectSeverityBridge.toServer(severity)
            : max(1, min(5, severity))
    }

    /// The same entry, now known to the server as `serverID`.
    func mirrored(as serverID: String) -> SideEffectEntrySnapshot {
        SideEffectEntrySnapshot(
            id: id, medicationID: medicationID, loggedAt: loggedAt, kindRaw: kindRaw,
            severity: severity, note: note, createdAt: createdAt, serverID: serverID, entryLabel: entryLabel
        )
    }

    init(from model: SideEffectEntry) {
        id = model.id
        medicationID = model.medicationID
        loggedAt = model.loggedAt
        kindRaw = model.kindRaw
        severity = model.severity
        note = model.note
        createdAt = model.createdAt
        serverID = model.serverID
        entryLabel = nil
    }

    public init(
        id: String,
        medicationID: String,
        loggedAt: Date,
        kindRaw: String,
        severity: Int,
        note: String?,
        createdAt: Date,
        serverID: String? = nil,
        entryLabel: String? = nil
    ) {
        self.id = id
        self.medicationID = medicationID
        self.loggedAt = loggedAt
        self.kindRaw = kindRaw
        self.severity = severity
        self.note = note
        self.createdAt = createdAt
        self.serverID = serverID
        self.entryLabel = entryLabel
    }
}
