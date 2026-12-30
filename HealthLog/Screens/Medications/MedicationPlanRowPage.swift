import SwiftUI

/// One schedule of a medication with more than one rhythm: how often and when,
/// for a stored one or a new one. Pushed inside the medication editor and saved
/// on its own, like the page of a past course (``MedicationCourseEditPage``).
struct MedicationPlanRowPage: View {
    enum Target: Hashable {
        case row(Int)
        case add
    }

    let target: Target
    let model: MedicationPlanRowsModel
    let onChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var edit: MedicationPlanRowEdit
    @State private var times: [ScheduleTimeRow]
    @State private var errorText: String?
    @State private var isStored = false
    /// The edit as the page opened with it, what a change is measured
    /// against. Kept as state: a new row starts from the present moment, and
    /// the parent's next pass would start another one.
    @State private var opened: MedicationPlanRowEdit
    /// The row as it opened; `nil` for a new one.
    private let openedRow: MedicationScheduleDTO?

    init(target: Target, model: MedicationPlanRowsModel, onChanged: @escaping () -> Void) {
        self.target = target
        self.model = model
        self.onChanged = onChanged
        openedRow = Self.row(target, in: model.plan)
        let start = openedRow.flatMap { MedicationPlanRowEdit($0) } ?? .new()
        let rows = ScheduleTimeRow.rows(start.times)
        _opened = State(initialValue: MedicationPlanRowEdit(kind: start.kind, sub: start.sub, times: ScheduleTimeRow.times(rows)))
        _edit = State(initialValue: start)
        _times = State(initialValue: rows)
    }

    var body: some View {
        Form {
            Section {
                if let fixedRhythm {
                    HLRowTitle(Text(verbatim: fixedRhythm))
                        .accessibilityIdentifier("med.plan.rhythm.fixed")
                } else {
                    CadencePicker(kind: $edit.kind, sub: $edit.sub, kinds: MedicationPlanRowEdit.kinds)
                }
            } header: {
                HLSectionHeader("med.schedule.cadence.section")
            } footer: {
                if fixedRhythm != nil {
                    Text("med.plan.rhythm.fixed.footer")
                        .hlText(.note)
                }
            }
            .hlFormRowSurface()
            MedicationTimesSection(times: $times, maxTimes: MedicationCadenceLogic.maxTimes(for: edit.kind), footer: "med.plan.footer")
            if let message = errorText ?? clashText {
                Section { HLFormErrorText(message) }
                    .hlFormRowSurface()
            }
            deleteSection
        }
        .hlPageMargins()
        .navigationTitle(Text(target == .add ? "med.plan.add" : "med.plan.edit.title"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: edit.kind) { _, kind in
            times = Array(times.prefix(max(MedicationCadenceLogic.maxTimes(for: kind), 1)))
        }
        .hlConfirmBar(
            .save(isEnabled: canSave) { await save() },
            identifier: "med.plan.save",
            isDirty: !isStored && current != opened,
            isBusy: model.isWorking
        )
    }

    private static func row(_ target: Target, in plan: MedicationPlanRows?) -> MedicationScheduleDTO? {
        guard case let .row(index) = target, let rows = plan?.rows, rows.indices.contains(index) else { return nil }
        return rows[index]
    }

    /// The row still stands where it was opened. After a change from elsewhere
    /// another one may stand there, and this page must not write into it.
    private var isCurrent: Bool {
        target == .add || (openedRow != nil && Self.row(target, in: model.plan) == openedRow)
    }

    /// The rhythm in words where only the times can be changed here.
    private var fixedRhythm: String? {
        openedRow.flatMap(MedicationPlanRowEdit.fixedRhythm)
    }

    /// The edit with the times as they stand in the list.
    private var current: MedicationPlanRowEdit {
        MedicationPlanRowEdit(kind: edit.kind, sub: edit.sub, times: ScheduleTimeRow.times(times))
    }

    private var change: MedicationPlanChange {
        switch target {
        case let .row(index): .edit(index: index, current)
        case .add: .add(current)
        }
    }

    private var canSave: Bool {
        guard !model.isWorking, isCurrent, let plan = model.plan else { return false }
        return (try? plan.applying(change)) != nil
    }

    /// Said while the times are set, so the greyed out check mark has a reason.
    private var clashText: String? {
        guard !isStored, isCurrent else { return nil }
        do {
            _ = try model.plan?.applying(change)
            return nil
        } catch {
            return error == .clash ? MedicationPlanRowsModel.sentence(error) : nil
        }
    }

    @ViewBuilder
    private var deleteSection: some View {
        if case let .row(index) = target, isCurrent, model.plan?.canRemove(index) == true {
            Section {
                HLDeleteButton(
                    "med.plan.delete.action",
                    form: .row,
                    action: .confirmed(title: "med.plan.delete.question") { await remove(index) }
                )
                .disabled(model.isWorking)
                .accessibilityIdentifier("med.plan.delete")
            }
            .hlFormRowSurface()
        }
    }

    private func save() async -> Bool {
        errorText = await model.write(change)
        guard errorText == nil else { return false }
        isStored = true
        onChanged()
        return true
    }

    private func remove(_ index: Int) async {
        errorText = await model.write(.remove(index: index))
        guard errorText == nil else { return }
        onChanged()
        dismiss()
    }
}

/// The times of a schedule: one line each with its minus, and one more.
struct MedicationTimesSection: View {
    @Binding var times: [ScheduleTimeRow]
    let maxTimes: Int
    var footer: LocalizedStringKey?

    var body: some View {
        Section {
            ForEach(Array(times.enumerated()), id: \.element.id) { index, row in
                HStack {
                    // The red minus stands first, as in the system's edit mode.
                    if times.count > 1 {
                        HLDeleteButton("Remove time", form: .remove, action: .undoable {
                            times.removeAll { $0.id == row.id }
                        })
                    }
                    DatePicker(selection: time(of: row.id), displayedComponents: [.hourAndMinute]) {
                        HLRowTitle("med.form.time.label \(index + 1)")
                    }
                    .labelsHidden()
                    Spacer()
                }
            }
            if times.count < maxTimes {
                HLSettingsActionRow(title: "med.schedule.times.add", presents: .create) {
                    times.append(ScheduleTimeRow(time: TimeOfDay(hour: 12, minute: 0)))
                }
            }
        } header: {
            HLSectionHeader("med.schedule.times.header")
        } footer: {
            if let footer {
                Text(footer)
                    .hlText(.note)
            }
        }
        .hlFormRowSurface()
    }

    /// Bound by the row's id, not its place: a removed line above can never
    /// point an open time wheel at another time.
    private func time(of id: UUID) -> Binding<Date> {
        Binding(
            get: {
                let now = Date.now
                guard let time = times.first(where: { $0.id == id })?.time else { return now }
                return Calendar.current.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: now) ?? now
            },
            set: { date in
                guard let index = times.firstIndex(where: { $0.id == id }) else { return }
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                times[index].time = TimeOfDay(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
            }
        )
    }
}
