import Observation
import SwiftUI

/// **The treatment courses of a medication,
/// under "Erweitert" on its page.**
///
/// A centred text link "Erweitert" (the pattern of the Coach and the report
/// language) folds out the card "Einnahmephasen" (the web's word): every course from
/// `GET /api/medications/{id}/courses`, newest first, with its first and last
/// day and, for a course ended with "End treatment", the moment it ended. A
/// past course opens ``MedicationCourseEditPage`` to correct its days or to
/// delete it; "Neue Einnahmephase starten" appears only where the server says
/// `canStartCourse`. Ending stays the edit sheet's "Behandlung beenden" (MED).
///
/// Shown only with a server whose rows carry the course summary
/// (v1.40, `courseCount`); an older server sees the page as before. The list is read when the person opens it, not on every
/// visit. A refusal (the module off, or a delegate: the read is owner-only)
/// shows ``FeatureDisabledCard``; any other failure one sentence and "Retry".
///
/// Under the courses stands "Dosis ändern" (web 1.50, `medications.course.changeDose`):
/// the dose is edited with the packaging, but people look for it here. The
/// row opens ``EditMedicationSheet`` at its packaging rows and shows only to
/// someone who may change the medication (``MedicationChangeDose``).
struct MedicationCoursesSection: View {
    let medication: Medication
    /// Opens the editor at the packaging; the section offers it only with
    /// the right to change the medication.
    var onChangeDose: (() -> Void)?

    @Environment(\.appContainer) private var container
    @Environment(AuthStore.self) private var authStore: AuthStore?
    @Environment(MedicationsStore.self) private var medicationsStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = MedicationCoursesModel()
    @State private var isExpanded = false
    /// #283: the plans before the one in force; `nil` until read, and with
    /// a server or a record that does not answer.
    @State private var planHistory: MedicationPlanHistory?

    var body: some View {
        if let container, medication.offersCourseHistory {
            VStack(spacing: HLSpace.sm) {
                advancedLink
                if isExpanded {
                    VStack(spacing: HLLayout.cardGap) {
                        content
                            .task(id: medication.id) { await load(container) }
                            .task(id: medication.displaySchedule) {
                                planHistory = await (try? container.medicationsRepo.planHistory(id: medication.id)) ?? planHistory
                            }
                            .transition(.opacity)
                        if case .loaded = model.state, let planHistory {
                            MedicationPlanHistoryCard(history: planHistory, oneShot: medication.oneShot == true)
                                .transition(.opacity)
                        }
                    }
                }
            }
        }
    }

    private func load(_ container: AppContainer) async {
        let repo = container.medicationsRepo
        let id = medication.id
        let gate = container.moduleGate
        let store = medicationsStore
        await model.load(
            medicationID: id,
            repo: repo,
            offReason: { gate.offReason(.medications) },
            afterWrite: { await store.load(force: true) }
        )
    }

    /// The record in use; `nil` while signed out or unknown (the own record,
    /// the server refuses otherwise).
    private var accountAccess: AccountAccess? {
        guard let authStore, case let .authenticated(user) = authStore.phase else { return nil }
        return user.accountAccess
    }

    private var advancedLink: some View {
        HLLinkButton("Advanced", isExpanded: isExpanded) {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { isExpanded.toggle() }
        }
        .accessibilityIdentifier("med.courses.advanced")
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle:
            // A real view, so the `.task` above runs (it never does on `EmptyView`).
            HLCard { HLBlockLoading(rows: 2) }
                .accessibilityLabel(Text("med.courses.loading"))
        case let .loaded(list):
            MedicationCoursesCard(
                list: list,
                medication: medication,
                model: model,
                onChangeDose: MedicationChangeDose.action(access: accountAccess, open: onChangeDose)
            )
        case let .disabled(reason):
            FeatureDisabledCard(variant: .inline, reason: reason)
                .accessibilityIdentifier("med.courses.disabled")
        case .failed:
            HLCard {
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    HLCardLabel("med.courses.title")
                    HLBlockFailure("med.courses.loadFailed", retryIdentifier: "med.courses.retry") {
                        await model.reload()
                    }
                }
            }
        }
    }
}

/// The card: the courses, newest first, and the start action.
struct MedicationCoursesCard: View {
    let list: MedicationCourseList
    let medication: Medication
    let model: MedicationCoursesModel
    /// "Dosis ändern"; `nil` without the right to change the medication.
    var onChangeDose: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HLCard("med.courses.title") {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                if list.courses.isEmpty {
                    HLEmptyNote("med.courses.none")
                } else {
                    ForEach(list.newestFirst) { course in
                        row(course)
                    }
                }
                if let onChangeDose {
                    // A quiet link under the list, no sentence (the web's row).
                    HLLinkButton("medications.course.changeDose", alignment: .leading, action: onChangeDose)
                        .accessibilityIdentifier(MedicationChangeDose.identifier)
                }
                if MedicationCoursesModel.offersStart(list: list, medication: medication) {
                    HLButton("med.lifecycle.start", variant: .secondary, width: .fitted) {
                        Task { await model.start() }
                    }
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("med.courses.start")
                }
                if let message = model.writeError {
                    HLFormErrorText(message)
                        .font(.hlCaption)
                }
            }
        }
        // A containing element, so the rows keep their own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("med.courses.section")
    }

    @ViewBuilder
    private func row(_ course: MedicationCourse) -> some View {
        if course.isCorrectable {
            // A course is an entry, not a menu: the whole row opens it and
            // carries no chevron (Z2+).
            MedicationCourseRowLabel(course: course, stacked: dynamicTypeSize.isAccessibilitySize, opens: true)
                .hlRowLink { MedicationCourseEditPage(course: course, model: model) }
                .accessibilityIdentifier("med.courses.row.\(course.id)")
        } else {
            MedicationCourseRowLabel(course: course, stacked: dynamicTypeSize.isAccessibilitySize, opens: false)
                .accessibilityIdentifier("med.courses.row.\(course.id)")
        }
    }
}

/// **"Dosis ändern" under the courses** (web 1.50, PR 1750).
///
/// Shown to whoever may change the medication: the same right the editor's
/// writes ask for (``AccountAccess/canManageMedications``; the supply has no
/// right of its own in the app). It opens the editor at the packaging rows.
enum MedicationChangeDose {
    static let identifier = "med.courses.changeDose"

    /// Whether the record in use lets the caller change the dose. `nil`
    /// (signed out, unknown) reads as the own record.
    static func isOffered(access: AccountAccess?) -> Bool {
        access?.canManageMedications ?? true
    }

    /// The row's action, or `nil` when the row stays hidden.
    static func action(access: AccountAccess?, open: (() -> Void)?) -> (() -> Void)? {
        guard let open, isOffered(access: access) else { return nil }
        return open
    }
}

/// What the medication page's editor opens with: the medication and where
/// the sheet lands. Identified by the medication, as the sheet was before.
struct MedicationEditRequest: Identifiable, Equatable {
    let medication: Medication
    var landing: EditMedicationSheet.Landing = .top

    var id: String {
        medication.id
    }

    /// The editor at the packaging rows, for "Dosis ändern".
    static func changeDose(_ medication: Medication) -> Self {
        Self(medication: medication, landing: .dose)
    }

    /// The editor at the plan, for a medication from Apple Health that came
    /// without one (HealthLog #1865).
    static func setUpSchedule(_ medication: Medication) -> Self {
        Self(medication: medication, landing: .schedule)
    }
}

/// One course: its days, and under them where it stands.
struct MedicationCourseRowLabel: View {
    let course: MedicationCourse
    let stacked: Bool
    let opens: Bool

    var body: some View {
        HLRowLayout(
            title: Text(verbatim: MedicationCourseFormat.range(course)),
            subtitle: MedicationCourseFormat.status(course).map { Text(verbatim: $0) },
            indicator: .hidden
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: MedicationCourseFormat.accessibilityLabel(course)))
        .accessibilityAddTraits(opens ? .isButton : [])
    }
}

/// How a course reads in the list. Calendar days are printed in UTC, where
/// they are anchored; `endedAt` is an instant and printed in the device zone.
enum MedicationCourseFormat {
    static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt))
    }

    static func range(_ course: MedicationCourse) -> String {
        guard let start = course.startDay.map(day) else { return course.startsOn }
        guard let end = course.endDay.map(day) else {
            return String(localized: "med.courses.since \(start)")
        }
        return String(localized: "med.courses.range \(start) \(end)")
    }

    static func status(_ course: MedicationCourse) -> String? {
        if let endedAt = course.endedAt {
            let date = HLDateFormat.date(endedAt, style: .abbreviated)
            return String(localized: "med.courses.endedAt \(date) \(HLTimeFormat.time(endedAt))")
        }
        switch course.status {
        case .current: return String(localized: "med.courses.status.current")
        case .upcoming: return String(localized: "med.courses.status.upcoming")
        case .ended: return String(localized: "med.courses.status.ended")
        case nil: return nil
        }
    }

    /// One VoiceOver sentence per row: the days, then the status.
    static func accessibilityLabel(_ course: MedicationCourse) -> String {
        [range(course), status(course)].compactMap(\.self).joined(separator: ", ")
    }
}

/// The section's state and its writes. The section holds it in `@State`;
/// ``load(medicationID:repo:offReason:afterWrite:)`` starts when the list is
/// opened, a write calls ``reload()`` and re-reads the medications, whose
/// window (and so every reminder) the server moved with the course.
@MainActor
@Observable
final class MedicationCoursesModel {
    enum State: Equatable {
        case idle
        case loaded(MedicationCourseList)
        case disabled(String?)
        case failed
    }

    private(set) var state: State = .idle
    private(set) var isWorking = false
    /// The sentence under the card after a refused start.
    private(set) var writeError: String?

    @ObservationIgnored private var medicationID: String?
    @ObservationIgnored private var repo: MedicationsRepository?
    @ObservationIgnored private var offReason: (@MainActor () -> String?)?
    @ObservationIgnored private var afterWrite: (@MainActor () async -> Void)?

    func load(
        medicationID: String,
        repo: MedicationsRepository,
        offReason: @escaping @MainActor () -> String? = { nil },
        afterWrite: @escaping @MainActor () async -> Void = {}
    ) async {
        self.medicationID = medicationID
        self.repo = repo
        self.offReason = offReason
        self.afterWrite = afterWrite
        await reload()
    }

    func reload() async {
        guard let repo, let medicationID else { return }
        do {
            state = try await .loaded(repo.courses(medicationID: medicationID))
        } catch {
            state = Self.stateAfter(error, offReason: offReason?()) ?? state
        }
    }

    /// Starts a new open course today (the account's day). Offered only where
    /// ``offersStart(list:medication:)`` says so.
    func start(now: Date = .now) async {
        guard let repo, let medicationID, !isWorking else { return }
        isWorking = true
        writeError = nil
        defer { isWorking = false }
        do {
            try await repo.startCourse(medicationID: medicationID, startsOn: ProfileDay.key(for: now))
            await finishWrite()
        } catch {
            writeError = Self.message(for: error)
        }
    }

    /// Corrects a past course. Throws the server's refusal for the page to say.
    func update(_ course: MedicationCourse, startsOn: String, endsOn: String) async throws {
        guard let repo, let medicationID else { return }
        try await repo.updateCourse(medicationID: medicationID, courseID: course.id, startsOn: startsOn, endsOn: endsOn)
        await finishWrite()
    }

    /// Deletes a course. One already gone counts as deleted.
    func delete(_ course: MedicationCourse) async throws {
        guard let repo, let medicationID else { return }
        do {
            try await repo.deleteCourse(medicationID: medicationID, courseID: course.id)
        } catch where Self.isGone(error) {
            // Nothing left to delete: the list is what needs to change.
        }
        await finishWrite()
    }

    private func finishWrite() async {
        await afterWrite?()
        await reload()
    }

    /// Start only where the server offers it, on an active medication.
    nonisolated static func offersStart(list: MedicationCourseList, medication: Medication) -> Bool {
        list.canStartCourse && medication.active
    }

    /// `nil` keeps the current state (a cancelled read changes nothing).
    nonisolated static func stateAfter(_ error: Error, offReason: String?) -> State? {
        if error is CancellationError { return nil }
        switch error as? HLError {
        case .canceled: return nil
        case .moduleDisabled: return .disabled(offReason)
        case let .server(status, _, _) where status == 403: return .disabled(offReason)
        default: return .failed
        }
    }

    nonisolated static func isGone(_ error: Error) -> Bool {
        if case let HLError.server(status, _, _) = error { return status == 404 }
        return false
    }

    /// What a refused course write says, by the server's code. `nil` for a
    /// cancelled one.
    nonisolated static func message(for error: Error) -> String? {
        if error is CancellationError { return nil }
        if case .canceled? = error as? HLError { return nil }
        switch MedicationsRepository.courseErrorCode(error) {
        case "medications.course.overlap": return String(localized: "med.courses.error.overlap")
        case "medications.course.invalidRange": return String(localized: "med.schedule.course.invalidRange")
        case "medications.course.currentOpen": return String(localized: "med.courses.error.currentOpen")
        case "medications.course.notFound": return String(localized: "med.courses.error.gone")
        default: break
        }
        switch error as? HLError {
        case .moduleDisabled: return String(localized: "med.courses.error.notAllowed")
        case let .server(status, _, _) where status == 403: return String(localized: "med.courses.error.notAllowed")
        case let .server(status, _, _) where status == 404: return String(localized: "med.courses.error.gone")
        default: return String(localized: "med.courses.error.generic")
        }
    }
}
