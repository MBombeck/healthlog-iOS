import SwiftUI

/// What the visit sheet opens on.
enum VisitSheetTarget: Identifiable, Hashable {
    /// A new visit, in a treatment series when it is added from one.
    case new(seriesId: String? = nil, kind: String? = nil)
    case edit(String)

    var id: String {
        switch self {
        case let .new(seriesId, _): "new-\(seriesId ?? "")"
        case let .edit(id): "edit-\(id)"
        }
    }
}

/// Add or edit a visit (#279): one form with two titles, as on the web
/// (`encounter-form.tsx`), the same from the visit list, the next visit on
/// Vorsorge and a treatment series.
///
/// An edit always starts from the visit as the server has it now, with
/// everything filed against it, so a save never unfiles a lab result or a
/// document filed since the list was read. The sheet shows the shape of the
/// form meanwhile.
struct VisitSheet: View {
    let store: VisitsStore
    let target: VisitSheetTarget

    @Environment(AuthStore.self) private var authStore: AuthStore?
    /// The visit an edit starts from, read when the sheet opens.
    @State private var opened: Visit?
    @State private var hasFailed = false
    @State private var attempt = 0

    var body: some View {
        switch target {
        case let .new(seriesId, kind):
            VisitForm(store: store, visit: nil, draft: VisitDraft(newIn: seriesId, kind: kind), permissions: permissions)
        case let .edit(id):
            if let opened {
                VisitForm(store: store, visit: opened, draft: VisitDraft(visit: opened), permissions: permissions)
            } else {
                loading(id)
            }
        }
    }

    private var permissions: VisitPermissions {
        .current(authStore)
    }

    /// The visit once its links are known; on a server that names every
    /// related record, once those are too (the medications stand there).
    nonisolated static func editable(_ visit: Visit?, related: Bool = VisitServerSupport.related()) -> Visit? {
        guard let visit, visit.links != nil, visit.related != nil || !related else { return nil }
        return visit
    }

    private func loading(_ id: String) -> some View {
        HLSheetScaffold("visit.form.editTitle") {
            List {
                if hasFailed {
                    HLAsyncListErrorRow(retry: { attempt += 1 })
                } else {
                    HLAsyncListSkeletonRows()
                }
            }
            .hlPageMargins()
        }
        .task(id: attempt) {
            hasFailed = false
            opened = await Self.editable(store.fresh(id: id))
            hasFailed = opened == nil
        }
    }
}

extension VisitPermissions {
    /// What the signed-in account may do with the visits it is looking at.
    @MainActor
    static func current(_ authStore: AuthStore?) -> VisitPermissions {
        guard let authStore, case let .authenticated(user) = authStore.phase else { return .owner }
        return VisitPermissions(active: user.accountAccess.active)
    }
}

/// The form itself. The time, who the visit is with and its kind lead; the
/// reason follows, the outcome once the visit is no longer ahead, then what is
/// filed against it.
///
/// A new visit goes out through one ``CreateAttempt`` for the life of the
/// sheet, so a retry after a lost answer files it once, also when more was
/// typed in between. The medications are filed through
/// a route of their own once the visit stands; when only that fails, the sheet
/// stays open on the saved visit and a second try sends the rest.
private struct VisitForm: View {
    @Environment(\.appContainer) private var container

    let store: VisitsStore
    let permissions: VisitPermissions

    /// The visit as the server has it; `nil` until a new one is saved.
    @State private var saved: Visit?
    @State private var draft: VisitDraft
    @State private var initial: VisitDraft
    @State private var attempt = CreateAttempt<VisitCreate>()
    @State private var saveError: String?
    @State private var series: [TreatmentSeriesDTO] = []
    /// The form's height, so a form sheet stands as tall as its sections.
    @State private var measuredHeight: CGFloat?

    /// Read once per sheet, so an answer arriving meanwhile moves no field.
    private let isEditing: Bool
    private let knowsProcedures = VisitServerSupport.procedures()
    private let knowsRelated = VisitServerSupport.related()

    init(store: VisitsStore, visit: Visit?, draft: VisitDraft, permissions: VisitPermissions) {
        self.store = store
        self.permissions = permissions
        isEditing = visit != nil
        _saved = State(initialValue: visit)
        _draft = State(initialValue: draft)
        _initial = State(initialValue: draft)
    }

    var body: some View {
        HLSheetScaffold(
            isEditing ? "visit.form.editTitle" : "visit.form.createTitle",
            size: .formMeasured(height: measuredHeight),
            action: isEditing ? .save { await save() } : .add { await save() },
            isDirty: draft != initial,
            onClose: store.clearError
        ) {
            Form {
                Group {
                    visitSection
                    notesSection
                    if !families.isEmpty {
                        VisitLinksSection(draft: $draft, families: families)
                    }
                    if let saveError {
                        Section { HLFormErrorText(saveError) }
                            .accessibilityIdentifier("visits.form.error")
                    }
                }
                .hlFormRowSurface()
            }
            .hlPageMargins()
            .hlFormSheetHeight($measuredHeight)
            .accessibilityIdentifier("visits.sheet")
        }
        .task { await loadSeries() }
    }

    // MARK: - Sections

    private var visitSection: some View {
        Section {
            HLDatePicker(
                selection: $draft.occurredAt,
                in: VisitsPresentation.pickerRange(keeping: initial.occurredAt),
                kind: .moment(stored: isEditing ? initial.occurredAt : nil)
            ) {
                HLRowTitle("visit.form.date")
            }
            .accessibilityIdentifier("visits.form.date")
            if isEditing {
                HLFormPicker("visit.form.status", selection: $draft.status, options: statuses) {
                    Text(verbatim: VisitsPresentation.statusName($0) ?? $0)
                }
                .accessibilityIdentifier("visits.form.status")
            }
            PractitionerPickerRow(
                title: "vaccinations.form.practitioner",
                selection: $draft.practitionerId,
                current: saved?.practitioner.flatMap { person in
                    person.id.map {
                        SeriesPractitioner(id: $0, name: person.name, specialty: person.specialty, practice: person.practice)
                    }
                }
            )
            HLFormPicker(
                "visit.form.kind",
                selection: $draft.kind,
                options: VisitChoices.kinds(keeping: initial.kind, procedures: knowsProcedures)
            ) { Text(verbatim: VisitsPresentation.kindName($0)) }
                .accessibilityIdentifier("visits.form.kind")
            if !seriesChoices.isEmpty {
                HLFormPicker(
                    "series.form.series",
                    selection: $draft.seriesId,
                    options: [nil] + seriesChoices.map { Optional($0.id) }
                ) { id in
                    seriesChoices.first { $0.id == id }.map { Text(verbatim: $0.title) } ?? Text("series.form.seriesNone")
                }
                .accessibilityIdentifier("visits.form.series")
            }
            if knowsProcedures, draft.showsBodySite {
                HLFormField("visits.field.bodySite") {
                    TextField(text: capped(\.bodySite, VisitLimit.bodySite), prompt: Text(verbatim: "")) {
                        Text("visits.field.bodySite")
                    }
                    .accessibilityIdentifier("visits.form.bodySite")
                }
                HLFormPicker("imaging.form.side", selection: $draft.laterality, options: [nil] + VisitSide.allCases.map(Optional.some)) {
                    $0.map { Text(verbatim: VisitsPresentation.sideName($0)) } ?? Text("imaging.form.sideNone")
                }
            }
        }
    }

    private var notesSection: some View {
        Section {
            note("visits.field.reason", \.reason, limit: VisitLimit.reason, identifier: "visits.form.reason")
            if !draft.isPlanned(isEditing: isEditing) || VisitDraft.cleaned(draft.outcome) != nil {
                note("visits.field.outcome", \.outcome, limit: VisitLimit.outcome, identifier: "visits.form.outcome")
            }
        }
    }

    private func note(
        _ title: LocalizedStringKey,
        _ path: WritableKeyPath<VisitDraft, String>,
        limit: Int,
        identifier: String
    ) -> some View {
        HLFormField(title) {
            TextField(text: capped(path, limit), prompt: Text("Optional"), axis: .vertical) { Text(title) }
                .lineLimit(2 ... 12)
                .accessibilityIdentifier(identifier)
        }
    }

    // MARK: - Choices

    /// The statuses, a newer one of the visit kept.
    private var statuses: [String] {
        VisitChoices.statuses.contains(initial.status) ? VisitChoices.statuses : VisitChoices.statuses + [initial.status]
    }

    private var seriesChoices: [VisitSeriesChoice] {
        VisitSeriesChoice.options(series, keeping: saved?.series, chosen: draft.seriesId)
    }

    private var families: [VisitLinkFamily] {
        VisitLinkFamily.allCases.filter {
            container?.moduleGate.isEnabled($0.module) != false && $0.isAllowed(by: permissions, related: knowsRelated)
        }
    }

    /// Only on a server known to have series: an older one refuses the key.
    private func loadSeries() async {
        guard TreatmentSeriesCapability.isAvailable(), let api = container?.api,
              let list = try? await TreatmentSeriesRepository(api: api).list() else { return }
        series = list
    }

    private func capped(_ path: WritableKeyPath<VisitDraft, String>, _ limit: Int) -> Binding<String> {
        Binding(
            get: { draft[keyPath: path] },
            set: { draft[keyPath: path] = VaccinationDraft.capped($0, at: limit) }
        )
    }

    // MARK: - Save

    /// `true` when everything went out and the sheet may close.
    private func save() async -> Bool {
        saveError = nil
        if !isEditing { draft.status = VisitDraft.derivedStatus(at: draft.occurredAt) }
        let filed = saved?.relatedIDs(.medication) ?? []
        guard let answer = await send() else {
            saveError = store.lastError
            await dropMissingSeries()
            return false
        }
        // The answer of a write names no related records: what went out is
        // what stands.
        saved = answer.adopting(saved)
        saved?.links = VisitLinks(
            documents: draft.documentIds.map { VisitLinks.Target(id: $0) },
            labResults: draft.labResultIds.map { VisitLinks.Target(id: $0) },
            conditions: draft.episodeIds.map { VisitLinks.Target(id: $0) }
        )
        let change = draft.medicationChange(from: filed)
        guard await store.linkMedications(change.added, removing: change.removed, for: answer.id) else {
            saveError = store.lastError
            return false
        }
        await store.refresh(id: answer.id)
        return true
    }

    /// The visit with what the form holds. An earlier try that had landed after
    /// all stands as it was sent then, and what changed since follows as an
    /// edit.
    private func send() async -> Visit? {
        if let saved { return await store.update(saved, draft.patch(for: saved)) }
        let body = draft.createBody()
        guard let created = await store.create(body, attempt: attempt) else { return nil }
        guard attempt.filed != body else { return created }
        saved = created
        return await store.update(created, draft.patch(for: created))
    }

    /// A series deleted elsewhere while the sheet was open: read the list
    /// again and drop the choice, so the next save can land.
    private func dropMissingSeries() async {
        guard store.lastError == String(localized: "series.notFound") else { return }
        await loadSeries()
        if !series.contains(where: { $0.id == draft.seriesId }) { draft.seriesId = nil }
    }
}

/// One series in the picker.
struct VisitSeriesChoice: Identifiable, Equatable {
    let id: String
    let title: String

    /// Every series the server lists, open ones first, plus the visit's own
    /// one should it be missing from the list.
    static func options(_ series: [TreatmentSeriesDTO], keeping current: EncounterSeriesRef?, chosen: String?) -> [VisitSeriesChoice] {
        var out = series.map { VisitSeriesChoice(id: $0.id, title: TreatmentSeriesWording.title($0.title)) }
        if let current, current.id == chosen, !out.contains(where: { $0.id == current.id }) {
            out.insert(VisitSeriesChoice(id: current.id, title: TreatmentSeriesWording.title(current.title)), at: 0)
        }
        return out
    }
}
