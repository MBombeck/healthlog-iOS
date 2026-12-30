import SwiftUI

/// Contextual, single-metric target-band editor.
///
/// Replaces the retired multi-metric `TargetEditorSheet`. The editor
/// now opens from the metric it belongs to — the header gear on
/// `InsightsMetricScreen` — mirroring the web, where the `/targets` page was
/// dropped and `MetricTargetSummary` mounts a per-metric `TargetEditSheet`
/// inline.
///
/// **Scope:** one editable band per sheet (BP carries the systolic + diastolic
/// pair). Seeded from `UserThresholdsStore`, validated against the metric's
/// physiological `bounds` + `min < max`, persisted server-first through
/// `updateThreshold(_:to:)` (optimistic + outbox replay). On save the
/// `InsightsTargetsStore` is refreshed by the host so the panel repaints
/// against the new band.
///
/// **Why a Form sheet:** matches the iOS settings idiom + the prior
/// `EditMeasurementSheet`, so the muscle memory carries over. Glass discipline:
/// the sheet is system chrome — no glass on its content rows.
struct InsightsTargetBandEditorSheet: View {
    /// The editable threshold metrics this sheet drives. One entry for most
    /// metrics; two for blood pressure (systolic + diastolic).
    let metrics: [ThresholdMetric]
    /// The LOCALIZED metric title for the sheet heading. Hosts pass
    /// `kind.displayName` (localized, `Measurement.swift:240`), NOT the server
    /// `TargetItem.label` (an English wire string, `InsightsTargetsDTO.swift:46`)
    /// the sheet used to render — the operator saw "Blood Pressure" on a German
    /// device. Rendered as the large in-content heading (`metricHeader` style),
    /// replacing the truncating inline `.navigationTitle`.
    let titleText: String
    /// The metric's CURRENT measured reference value(s), keyed by
    /// `metric.rawValue` (typically the 30-day average). Rendered as a faint
    /// greyed hint beneath the fields so the operator sees where their values
    /// currently sit — NOT pre-filled into the inputs. Empty hides the hint.
    var currentValues: [String: Double] = [:]

    @Environment(UserThresholdsStore.self) private var store
    /// The account's display units. Fields, hints and bounds read in
    /// them; the save inverts to canonical (``ThresholdUnitAdapter``).
    @Environment(\.unitPreferences) private var unitPreferences
    @Environment(\.hlPresentingSizeClass) private var presentingSizeClass

    @State private var drafts: [String: Draft] = [:]
    /// The seeded draft snapshot; `drafts != seededDrafts`
    /// means the operator typed a band they haven't persisted via the per-metric
    /// Save button yet.
    @State private var seededDrafts: [String: Draft] = [:]
    @State private var saveTick: Int = 0
    /// Initial focus onto the first metric's Min field
    /// (keyed by the field's accessibility identifier).
    @FocusState private var focusedField: String?

    /// Any editable draft diverges from what was seeded from the store.
    private var isDirty: Bool {
        drafts != seededDrafts
    }

    /// The metric whose save is running; its save row shows the progress.
    @State private var savingMetric: ThresholdMetric?
    /// M2 — the reset-to-default question is showing.
    @State private var confirmReset = false

    /// Closing asks first while a typed band is unsaved and while a save is
    /// still running, so neither a swipe nor the close button drops a write.
    nonisolated static func closeAsksFirst(hasUnsavedDraft: Bool, isSaving: Bool) -> Bool {
        hasUnsavedDraft || isSaving
    }

    var body: some View {
        // Each metric keeps its own save in the form; the bar only closes,
        // and asks first while a typed band is not saved yet.
        HLSheetScaffold(
            verbatim: titleText,
            isDirty: Self.closeAsksFirst(hasUnsavedDraft: isDirty, isSaving: store.isSaving)
        ) {
            form
                // The banner below still presents as this overlay; this
                // reserves its height at the top so it covers nothing.
                .hlReserveErrorBannerSpace(store.error)
                .overlay(alignment: .top) {
                    ErrorBanner(error: store.error) {
                        Task {
                            await store.refresh()
                            seedDrafts()
                        }
                    }
                }
                .sensoryFeedback(.success, trigger: saveTick)
                .task {
                    if store.lastLoadedAt == nil { await store.load() }
                    seedDrafts()
                    // Focus the first metric's Min field once seeded, in a
                    // bottom sheet only: the iPad's number pad covers a popover.
                    guard HLSheet.focusesOnOpen(presentingSizeClass: presentingSizeClass) else { return }
                    try? await Task.sleep(for: HLSheet.focusDelay)
                    if let first = metrics.first {
                        focusedField = "target-editor.\(first.rawValue).min"
                    }
                }
        }
    }

    // MARK: - Form

    private var form: some View {
        Form {
            ForEach(metrics, id: \.rawValue) { metric in
                metricSection(metric)
                    .hlFormRowSurface()
            }
            // M2 — only a band the person set has a default to go back to.
            if metrics.contains(where: { store.overrides[$0.rawValue] != nil }) {
                Section {
                    Button("targets.edit.resetToDefault") { confirmReset = true }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .disabled(store.isSaving)
                        .accessibilityIdentifier("target-editor.reset")
                }
                .hlFormRowSurface()
            }
        }
        .hlPageMargins()
        .hlConfirmDestructive(
            Text("targets.edit.resetTitle"),
            isPresented: $confirmReset,
            message: Text(metrics.count > 1 ? "targets.edit.resetBodyBp" : "targets.edit.resetBody"),
            confirm: Text("targets.edit.resetConfirm")
        ) {
            Task {
                var ok = true
                for metric in metrics where store.overrides[metric.rawValue] != nil {
                    ok = await store.resetThreshold(metric) && ok
                }
                seedDrafts()
                if ok { saveTick &+= 1 }
            }
        }
    }

    private func metricSection(_ metric: ThresholdMetric) -> some View {
        let adapter = metric.unitAdapter(unitPreferences)
        let draft = drafts[metric.rawValue] ?? Draft(min: "", max: "")
        return Section {
            HStack(spacing: HLSpace.sm) {
                fieldColumn(
                    titleKey: "Min",
                    text: bindingFor(metric, keyPath: \.min),
                    accessibilityID: "target-editor.\(metric.rawValue).min"
                )
                Text(String(localized: "range.separator.to"))
                    .foregroundStyle(HLText.tertiary)
                    .accessibilityHidden(true)
                fieldColumn(
                    titleKey: "Max",
                    text: bindingFor(metric, keyPath: \.max),
                    accessibilityID: "target-editor.\(metric.rawValue).max"
                )
                Text(adapter.unit)
                    .hlText(.rowSubtitle)
                    .frame(minWidth: HLHitTarget.minimum, alignment: .leading)
            }
            saveRow(metric: metric, draft: draft)
        } header: {
            // Where the value stands now sits with the fields it
            // helps to fill, not in a faint footer under them.
            HStack(alignment: .firstTextBaseline) {
                Text(LocalizedStringKey(metric.displayNameKey))
                Spacer(minLength: HLSpace.sm)
                if let currentHint = currentValueHint(metric) {
                    Text(currentHint)
                        .monospacedDigit()
                }
            }
            .textCase(nil)
        } footer: {
            // The allowed range only once an entry falls outside it.
            if isOutOfBounds(draft, metric: metric) {
                Text(boundsHint(metric))
                    .font(.hlCaption)
                    .foregroundStyle(HLColor.statusBad)
                    .accessibilityIdentifier("target-editor.\(metric.rawValue).bounds")
            }
        }
    }

    /// A faint greyed reference to where the metric's measured value
    /// currently sits ("Currently: 72.8 mg/dL"), so the operator can place
    /// their target band against the real series. `nil` when no current value
    /// was supplied (hides the hint).
    private func currentValueHint(_ metric: ThresholdMetric) -> String? {
        guard let value = currentValues[metric.rawValue] else { return nil }
        let adapter = metric.unitAdapter(unitPreferences)
        return String(
            format: String(localized: "Currently: %@ %@"),
            Self.format(adapter.toDisplay(value)),
            adapter.unit
        )
    }

    private func fieldColumn(
        titleKey: LocalizedStringKey,
        text: Binding<String>,
        accessibilityID: String
    ) -> some View {
        VStack(alignment: .leading, spacing: HLSpace.xxs) {
            Text(titleKey)
                .hlText(.footnote)
            TextField(titleKey, text: text)
                .keyboardType(.decimalPad)
                .monospacedDigit()
                .focused($focusedField, equals: accessibilityID)
                .accessibilityIdentifier(accessibilityID)
        }
    }

    @ViewBuilder
    private func saveRow(metric: ThresholdMetric, draft: Draft) -> some View {
        let parsed = parsedBand(draft, metric: metric)
        let isValid = parsed.flatMap { UserThresholdsStore.validate($0, for: metric) } != nil
        // N4 — dirty against the seeded text: an untouched lb draft shows
        // 159,61 for a stored 159,6147 and is no edit.
        let isDirty = Self.rowIsDirty(draft: draft, seeded: seededDrafts[metric.rawValue])
        Button {
            guard let band = parsed else { return }
            Task {
                savingMetric = metric
                defer { savingMetric = nil }
                let ok = await store.updateThreshold(metric, to: band)
                if ok {
                    saveTick &+= 1
                    // The saved band is the new baseline: closing asks nothing.
                    seededDrafts[metric.rawValue] = draft
                }
            }
        } label: {
            // The progress stands where the save was tapped.
            Group {
                if savingMetric == metric {
                    ProgressView()
                        .accessibilityLabel(Text("Saving"))
                } else {
                    Text("Save")
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .disabled(!isValid || !isDirty || store.isSaving)
        .accessibilityIdentifier("target-editor.\(metric.rawValue).save")
    }

    // MARK: - Drafts + parsing

    nonisolated static func rowIsDirty(draft: Draft, seeded: Draft?) -> Bool {
        draft != seeded
    }

    struct Draft: Equatable {
        var min: String
        var max: String
    }

    private func seedDrafts() {
        var seeded: [String: Draft] = [:]
        for metric in metrics {
            guard let band = store.band(for: metric) else { continue }
            let adapter = metric.unitAdapter(unitPreferences)
            seeded[metric.rawValue] = Draft(
                min: Self.format(adapter.toDisplay(band.min)),
                max: Self.format(adapter.toDisplay(band.max))
            )
        }
        drafts = seeded
        // Remember the seeded baseline so we can detect unsaved edits.
        seededDrafts = seeded
    }

    private func bindingFor(
        _ metric: ThresholdMetric,
        keyPath: WritableKeyPath<Draft, String>
    ) -> Binding<String> {
        Binding(
            get: { drafts[metric.rawValue]?[keyPath: keyPath] ?? "" },
            set: { newValue in
                var draft = drafts[metric.rawValue] ?? Draft(min: "", max: "")
                draft[keyPath: keyPath] = newValue
                drafts[metric.rawValue] = draft
            }
        )
    }

    /// The draft inverted to the canonical band the store validates and saves.
    /// A bound left as it opened keeps its stored value: the field shows it
    /// converted and at two decimals.
    private func parsedBand(_ draft: Draft, metric: ThresholdMetric) -> ThresholdRange? {
        Self.canonicalBand(
            draft,
            seeded: seededDrafts[metric.rawValue],
            stored: store.band(for: metric),
            adapter: metric.unitAdapter(unitPreferences)
        )
    }

    nonisolated static func canonicalBand(
        _ draft: Draft,
        seeded: Draft?,
        stored: ThresholdRange?,
        adapter: ThresholdUnitAdapter
    ) -> ThresholdRange? {
        func bound(_ typed: String, _ prefilled: String?, _ kept: Double?) -> Double? {
            RecordedNumber.entryValue(
                typed: typed,
                prefilled: prefilled ?? "",
                stored: kept,
                parsed: LocaleDecimalParser.parse(typed).map(adapter.toCanonical)
            )
        }
        guard let min = bound(draft.min, seeded?.min, stored?.min),
              let max = bound(draft.max, seeded?.max, stored?.max) else { return nil }
        return ThresholdRange(min: min, max: max)
    }

    /// A filled-in draft that does not parse into a band the store accepts.
    /// An empty or half-typed field is not an error yet.
    private func isOutOfBounds(_ draft: Draft, metric: ThresholdMetric) -> Bool {
        guard !draft.min.isEmpty, !draft.max.isEmpty else { return false }
        return parsedBand(draft, metric: metric).flatMap { UserThresholdsStore.validate($0, for: metric) } == nil
    }

    private func boundsHint(_ metric: ThresholdMetric) -> String {
        let adapter = metric.unitAdapter(unitPreferences)
        let window = adapter.bounds(metric.bounds)
        return String(
            format: String(localized: "Allowed range: %@ – %@ %@"),
            Self.format(window.min),
            Self.format(window.max),
            adapter.unit
        )
    }

    private static func format(_ value: Double) -> String {
        HLValueFormat.number(value, fractionDigits: 0 ... 2)
    }
}

extension InsightsTargetBandEditorSheet {
    /// Maps an `InsightsTargetsResponseDTO.TargetItem.type` to the editable
    /// `ThresholdMetric`(s) behind it. Blood pressure fans out to the
    /// systolic + diastolic pair; types with no editable band (mood,
    /// compliance, BMI — derived / not directly editable) return `[]`, in which
    /// case the host suppresses the adjust affordance entirely.
    nonisolated static func editableMetrics(forTargetType type: String) -> [ThresholdMetric] {
        switch type {
        case "WEIGHT": [.weight]
        case "PULSE", "RESTING_HR": [.pulse]
        case "BODY_FAT": [.bodyFat]
        case "SLEEP_DURATION": [.sleepDuration]
        case "ACTIVITY_STEPS": [.activitySteps]
        case "BLOOD_PRESSURE": [.bloodPressureSys, .bloodPressureDia]
        default: []
        }
    }
}

private extension ThresholdMetric {
    /// Localized section title key for the editor. Glucose contexts + body
    /// composition need their own keys beyond `MetricTypeLocalisation`.
    var displayNameKey: String {
        switch self {
        case .weight: "Weight"
        case .bloodPressureSys: "Blood pressure (systolic)"
        case .bloodPressureDia: "Blood pressure (diastolic)"
        case .pulse: "Pulse"
        case .bodyFat: "Body fat"
        case .sleepDuration: "Sleep duration"
        case .activitySteps: "Steps"
        case .bloodGlucoseFasting: "Blood glucose (fasting)"
        case .bloodGlucosePostprandial: "Blood glucose (postprandial)"
        case .bloodGlucoseRandom: "Blood glucose (random)"
        case .bloodGlucoseBedtime: "Blood glucose (bedtime)"
        case .totalBodyWater: "Body water"
        case .boneMass: "Bone mass"
        case .oxygenSaturation: "Oxygen saturation"
        }
    }
}
