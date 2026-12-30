import Foundation

/// What the visit sheet edits: one draft for adding and editing. Only the
/// time is required, as on the server; everything else may stay empty.
struct VisitDraft: Equatable {
    var occurredAt: Date
    /// Asked on an edit only; a new visit is booked when it lies ahead and
    /// done otherwise.
    var status: String
    var kind: String
    var practitionerId: String?
    var seriesId: String?
    var reason: String
    var outcome: String
    var bodySite: String
    var laterality: VisitSide?
    /// What is filed against the visit, in link order. Records the grant
    /// withholds stay in the list, so an edit never unfiles what it cannot
    /// show.
    var documentIds: [String]
    var labResultIds: [String]
    var episodeIds: [String]
    var medicationIds: [String]

    /// A new visit, in a series when it is added from one.
    init(newIn seriesId: String? = nil, kind: String? = nil, at date: Date = .now) {
        // The picker sets minutes; the seconds of "now" mean nothing.
        occurredAt = Calendar.current.dateInterval(of: .minute, for: date)?.start ?? date
        status = "DONE"
        self.kind = kind ?? "OTHER"
        practitionerId = nil
        self.seriesId = seriesId
        reason = ""
        outcome = ""
        bodySite = ""
        laterality = nil
        documentIds = []
        labResultIds = []
        episodeIds = []
        medicationIds = []
    }

    init(visit: Visit) {
        occurredAt = visit.occurredAt
        status = visit.status ?? "DONE"
        kind = visit.kind ?? "OTHER"
        practitionerId = visit.practitioner?.id
        seriesId = visit.series?.id
        reason = visit.reason ?? ""
        outcome = visit.outcome ?? ""
        bodySite = visit.bodySite ?? ""
        laterality = visit.laterality
        documentIds = visit.links?.documents.map(\.id) ?? []
        labResultIds = visit.links?.labResults.map(\.id) ?? []
        episodeIds = visit.links?.conditions.map(\.id) ?? []
        medicationIds = visit.relatedIDs(.medication)
    }

    /// Booked when it lies ahead, done otherwise.
    static func derivedStatus(at date: Date, now: Date = .now) -> String {
        date > now ? "PLANNED" : "DONE"
    }

    /// Whether the visit is still ahead of the person: then there is no
    /// outcome to write yet. A booked visit stays `PLANNED` on the server once
    /// its time has come, so the status alone does not say it.
    func isPlanned(isEditing: Bool, now: Date = .now) -> Bool {
        occurredAt > now && (!isEditing || status == "PLANNED")
    }

    /// The site belongs to a procedure; what a visit already names stays in
    /// view whatever its kind.
    var showsBodySite: Bool {
        kind == "PROCEDURE" || Self.cleaned(bodySite) != nil || laterality != nil
    }

    func createBody(now: Date = .now) -> VisitCreate {
        var body = VisitCreate(occurredAt: occurredAt, status: Self.derivedStatus(at: occurredAt, now: now))
        body.kind = kind
        body.practitionerId = practitionerId
        body.seriesId = seriesId
        body.reason = Self.cleaned(reason)
        body.outcome = Self.cleaned(outcome)
        body.bodySite = Self.cleaned(bodySite)
        body.laterality = laterality
        body.documentIds = documentIds.isEmpty ? nil : documentIds
        body.labResultIds = labResultIds.isEmpty ? nil : labResultIds
        body.episodeIds = episodeIds.isEmpty ? nil : episodeIds
        return body
    }

    /// What changed against `visit`. The medications ride their own route
    /// (``medicationChange(from:)``).
    func patch(for visit: Visit) -> VisitPatch {
        let original = VisitDraft(visit: visit)
        var patch = VisitPatch()
        if occurredAt != original.occurredAt { patch.occurredAt = .set(occurredAt) }
        if status != original.status { patch.status = .set(status) }
        if kind != original.kind { patch.kind = .set(kind) }
        patch.practitionerId = VisitPatch.field(practitionerId, original.practitionerId)
        patch.seriesId = VisitPatch.field(seriesId, original.seriesId)
        patch.reason = VisitPatch.field(Self.cleaned(reason), Self.cleaned(original.reason))
        patch.outcome = VisitPatch.field(Self.cleaned(outcome), Self.cleaned(original.outcome))
        patch.bodySite = VisitPatch.field(Self.cleaned(bodySite), Self.cleaned(original.bodySite))
        patch.laterality = VisitPatch.field(laterality, original.laterality)
        if documentIds != original.documentIds { patch.documentIds = documentIds }
        if labResultIds != original.labResultIds { patch.labResultIds = labResultIds }
        if episodeIds != original.episodeIds { patch.episodeIds = episodeIds }
        return patch
    }

    /// The medications to file and to take off, against the ones filed so far.
    func medicationChange(from filed: [String]) -> (added: [String], removed: [String]) {
        (medicationIds.filter { !filed.contains($0) }, filed.filter { !medicationIds.contains($0) })
    }

    /// Trimmed at both ends, line breaks inside kept; empty becomes `nil`.
    static func cleaned(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// The families of records the visit sheet files, one row each.
enum VisitLinkFamily: String, CaseIterable, Identifiable {
    case documents, labResults, medications, conditions

    var id: String {
        rawValue
    }

    var path: WritableKeyPath<VisitDraft, [String]> {
        switch self {
        case .documents: \.documentIds
        case .labResults: \.labResultIds
        case .medications: \.medicationIds
        case .conditions: \.episodeIds
        }
    }

    var module: ModuleKey {
        switch self {
        case .documents: .inboundDocuments
        case .labResults: .labs
        case .medications: .medications
        case .conditions: .illness
        }
    }

    func isAllowed(by permissions: VisitPermissions, related: Bool) -> Bool {
        switch self {
        case .documents: permissions.canPickDocuments
        case .labResults: permissions.canPickLabs
        case .medications: permissions.canFileDirectly && related
        case .conditions: permissions.canPickConditions
        }
    }

    /// `ids` with `id` added at the end or taken out; a full family takes no
    /// more.
    static func toggling(_ id: String, isOn: Bool, in ids: [String]) -> [String] {
        let without = ids.filter { $0 != id }
        guard isOn else { return without }
        if ids.contains(id) { return ids }
        return without.count < VisitLimit.links ? without + [id] : without
    }
}
