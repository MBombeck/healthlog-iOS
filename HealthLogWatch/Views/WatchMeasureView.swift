import SwiftUI
import WatchKit

// MARK: - Watch quick-capture for manual measurements

/// Per-kind wrist entry metadata — title, unit, the Digital Crown range/step,
/// and a sensible default starting value. Kept thin + watch-local (the watch
/// target never imports the phone's `MetricKind` / `MetricKindDescriptor`). The
/// phone owns validation + the canonical write; these bounds just keep the
/// crown in a humane range so the user lands near the value fast.
struct WatchMeasureKindMeta: Identifiable {
    /// Crown bounds + default for one numeric field.
    struct Field {
        let range: ClosedRange<Double>
        let step: Double
        let defaultValue: Double
    }

    let kind: WatchMeasurementKind
    let title: LocalizedStringKey
    let unit: LocalizedStringKey
    let systemImage: String
    let range: ClosedRange<Double>
    let step: Double
    let defaultValue: Double
    /// For blood pressure: the diastolic field metadata. `nil` for scalar kinds.
    var diastolic: Field?
    /// For blood pressure: the optional pulse after the diastolic (#51), in
    /// the phone's pulse bounds. `nil` for scalar kinds.
    var pulse: Field?
    /// For glucose: the account unit the crown dials in. The value is
    /// converted to canonical mg/dL before it leaves the wrist. `nil` otherwise.
    var glucoseUnit: WatchGlucoseUnit?

    var id: String {
        kind.id
    }

    /// The fixed, ordered set the wrist offers — the four numeric, manual
    /// kinds the Digital Crown enters in seconds. `@MainActor` because
    /// `LocalizedStringKey` isn't `Sendable`; the only readers are SwiftUI
    /// view bodies (already MainActor-isolated).
    ///
    /// Glucose dials in the account's unit (from the phone's
    /// snapshot); every other kind is fixed.
    @MainActor static func all(glucoseUnit: WatchGlucoseUnit) -> [WatchMeasureKindMeta] {
        [weight, bloodPressure, glucose(in: glucoseUnit), pulse]
    }

    @MainActor private static let weight = WatchMeasureKindMeta(
        kind: .weight,
        title: "Weight",
        unit: "kg",
        systemImage: "scalemass",
        range: 20 ... 300,
        step: 0.1,
        defaultValue: 70,
        diastolic: nil
    )

    @MainActor private static let bloodPressure = WatchMeasureKindMeta(
        kind: .bloodPressure,
        title: "Blood pressure",
        unit: "mmHg",
        systemImage: "heart.text.square",
        range: 60 ... 260,
        step: 1,
        defaultValue: 120,
        diastolic: Field(range: 40 ... 160, step: 1, defaultValue: 80),
        pulse: Field(range: WatchMeasurementKind.pulseRange, step: 1, defaultValue: 70)
    )

    @MainActor private static func glucose(in unit: WatchGlucoseUnit) -> WatchMeasureKindMeta {
        WatchMeasureKindMeta(
            kind: .glucose,
            title: "Glucose",
            unit: LocalizedStringKey(unit.suffix),
            systemImage: "drop",
            range: unit.entryRange,
            step: unit.entryStep,
            defaultValue: unit.entryDefault,
            diastolic: nil,
            glucoseUnit: unit
        )
    }

    @MainActor private static let pulse = WatchMeasureKindMeta(
        kind: .pulse,
        title: "Pulse",
        unit: "bpm",
        systemImage: "waveform.path.ecg",
        range: 30 ... 220,
        step: 1,
        defaultValue: 70,
        diastolic: nil
    )
}

/// Wrist quick-capture: pick one of the four manual kinds, dial the value with
/// the Digital Crown, log it. The phone records it through the SAME server-first
/// `MeasurementsStore` path the app's `MeasureSheet` uses, so it syncs to the
/// server + Apple Health identically. Offline-safe: an unreachable phone queues
/// the action durably (same `transferUserInfo` channel as med-intake), and the
/// wrist shows an honest "will sync" / "not saved — retry" state.
struct WatchMeasureView: View {
    @Environment(WatchConnectivityClient.self) private var client

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Log")
        }
    }

    @ViewBuilder
    private var content: some View {
        if !client.hasReceived {
            WatchMessageState(title: "Syncing…", systemImage: "arrow.triangle.2.circlepath")
        } else if !client.signedIn {
            WatchMessageState(title: "Sign in on your iPhone", systemImage: "iphone")
        } else {
            List(WatchMeasureKindMeta.all(glucoseUnit: client.snapshot.glucoseUnit)) { meta in
                NavigationLink {
                    WatchMeasureEntryView(meta: meta)
                } label: {
                    Label {
                        Text(meta.title)
                            .font(.hlBody)
                            .foregroundStyle(LAColor.text)
                    } icon: {
                        Image(systemName: meta.systemImage)
                            .foregroundStyle(LAColor.text)
                            .frame(width: WatchMetrics.rowIconSide, height: WatchMetrics.rowIconSide)
                    }
                }
            }
        }
    }
}

/// Digital-Crown value entry for a single kind. Scalar kinds dial one number;
/// blood pressure dials systolic, diastolic, then an optional pulse the wearer
/// can skip with one tap (#51). Logging mints a durable action
/// and pops back to the kind list; the quiet footer reflects the last result.
struct WatchMeasureEntryView: View {
    @Environment(WatchConnectivityClient.self) private var client
    @Environment(\.dismiss) private var dismiss

    let meta: WatchMeasureKindMeta

    @State private var value: Double
    @State private var diastolic: Double
    @State private var pulse: Double
    /// Which BP field the crown dials (BP only).
    @State private var bpStage: BPStage = .systolic

    enum BPStage { case systolic, diastolic, pulse }

    init(meta: WatchMeasureKindMeta) {
        self.meta = meta
        _value = State(initialValue: meta.defaultValue)
        _diastolic = State(initialValue: meta.diastolic?.defaultValue ?? 0)
        _pulse = State(initialValue: meta.pulse?.defaultValue ?? 0)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: HLSpace.sm) {
                Text(fieldTitle)
                    .font(.hlCaption)
                    .foregroundStyle(LAColor.textSecondary)
                    // The readout below names its field for VoiceOver.
                    .accessibilityHidden(true)

                Text(displayValue)
                    .privacySensitive()
                    .font(.hlLargeTitle)
                    .foregroundStyle(LAColor.text)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.default, value: activeValue)
                    .focusable()
                    .digitalCrownRotation(
                        activeBinding,
                        from: activeRange.lowerBound,
                        through: activeRange.upperBound,
                        by: activeStep,
                        sensitivity: .medium,
                        isContinuous: false
                    )
                    // #305 — with VoiceOver on, the crown moves between
                    // elements, so the readout is one adjustable element:
                    // field name, value with unit, and a swipe up or down
                    // steps it within the crown's range.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(fieldTitle))
                    .accessibilityValue(Text("\(displayValue) \(Text(activeUnit))"))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: adjust(increment: true)
                        case .decrement: adjust(increment: false)
                        @unknown default: break
                        }
                    }

                Text(activeUnit)
                    .font(.hlCaption)
                    .foregroundStyle(LAColor.textSecondary)
                    .accessibilityHidden(true)

                primaryButton
                    .padding(.top, HLSpace.xs)
                footer
            }
            .padding(.vertical, HLSpace.sm)
        }
        .navigationTitle(meta.title)
    }

    // MARK: - Active field (BP has three stages; scalars one)

    private var isBloodPressure: Bool {
        meta.diastolic != nil
    }

    /// The BP stage in effect; scalars always dial the primary field.
    private var stage: BPStage {
        isBloodPressure ? bpStage : .systolic
    }

    /// The extra field metadata for the diastolic / pulse stage, `nil` on
    /// the primary field.
    private var activeField: WatchMeasureKindMeta.Field? {
        switch stage {
        case .systolic: nil
        case .diastolic: meta.diastolic
        case .pulse: meta.pulse
        }
    }

    private var activeValue: Double {
        switch stage {
        case .systolic: value
        case .diastolic: diastolic
        case .pulse: pulse
        }
    }

    private var activeBinding: Binding<Double> {
        switch stage {
        case .systolic: $value
        case .diastolic: $diastolic
        case .pulse: $pulse
        }
    }

    private var activeRange: ClosedRange<Double> {
        activeField?.range ?? meta.range
    }

    private var activeStep: Double {
        activeField?.step ?? meta.step
    }

    private var activeUnit: LocalizedStringKey {
        stage == .pulse ? "bpm" : meta.unit
    }

    private var fieldTitle: LocalizedStringKey {
        guard isBloodPressure else { return meta.title }
        return switch bpStage {
        case .systolic: "Systolic"
        case .diastolic: "Diastolic"
        case .pulse: "Pulse (optional)"
        }
    }

    private var displayValue: String {
        // Weight keeps one decimal; the integer kinds round to whole numbers.
        // N9: in the wearer's locale ("70,5" on a German watch).
        WatchMeasureFormat.displayValue(activeValue, step: activeStep)
    }

    // MARK: - Actions

    /// One VoiceOver swipe on the readout: the same step the crown takes.
    private func adjust(increment: Bool) {
        activeBinding.wrappedValue = WatchMeasureFormat.adjusted(
            activeValue, step: activeStep, increment: increment, in: activeRange
        )
    }

    @ViewBuilder
    private var primaryButton: some View {
        if isBloodPressure, bpStage != .pulse {
            Button {
                bpStage = bpStage == .systolic ? .diastolic : .pulse
                WKInterfaceDevice.current().play(.click)
            } label: {
                Label("Next", systemImage: "arrow.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(LAColor.text)
        } else {
            Button {
                log(withPulse: true)
            } label: {
                Label("Log", systemImage: "checkmark")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(LAColor.text)
            if isBloodPressure {
                // #51 — the pulse is optional: one tap logs the reading
                // without it, exactly as before the pulse step existed.
                Button {
                    log(withPulse: false)
                } label: {
                    Text("Log without pulse")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("watch.measure.skipPulse")
            }
        }
    }

    private func log(withPulse: Bool) {
        if isBloodPressure {
            client.logMeasurement(
                kind: meta.kind, value: value, secondary: diastolic, pulse: withPulse ? pulse : nil
            )
        } else {
            // The wire is canonical mg/dL whatever the wrist dialled.
            let canonical = meta.glucoseUnit?.canonicalMgdL(fromDisplayed: value) ?? value
            client.logMeasurement(kind: meta.kind, value: canonical)
        }
        WKInterfaceDevice.current().play(.success)
        dismiss()
    }

    /// Quiet, non-blocking last-action footer — only surfaces when the most
    /// recent capture is queued ("will sync") or failed ("not saved — retry").
    @ViewBuilder
    private var footer: some View {
        switch client.lastMeasurementActionState {
        case .queued:
            Label("Last: will sync", systemImage: "clock.badge.checkmark")
                .font(.hlCaption)
                .foregroundStyle(LAColor.warn)
                .labelStyle(.titleAndIcon)
        case .failed:
            Button {
                client.retryMeasurement()
                WKInterfaceDevice.current().play(.retry)
            } label: {
                Label("Last: not saved — retry", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                    .font(.hlCaption)
            }
            .buttonStyle(.borderless)
            .tint(LAColor.warn)
        default:
            EmptyView()
        }
    }
}
