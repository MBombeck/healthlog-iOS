import SwiftUI
import WatchKit

// MARK: - Watch quick-capture for manual measurements

/// Per-kind wrist entry metadata — title, symbol, unit, the Digital Crown
/// range/step. Kept thin + watch-local (the watch
/// target never imports the phone's `MetricKind` / `MetricKindDescriptor`). The
/// phone owns validation + the canonical write; these bounds just keep the
/// crown in a humane range so the user lands near the value fast.
struct WatchMeasureKindMeta: Identifiable {
    let kind: WatchMeasurementKind
    /// The units the crown dials in (from the phone's snapshot). The value is
    /// converted to the canonical unit before it leaves the wrist.
    let units: WatchEntryUnits

    var id: String {
        kind.id
    }

    /// The fixed, ordered set the wrist offers — the four numeric, manual
    /// kinds the Digital Crown enters in seconds.
    static func all(units: WatchEntryUnits) -> [WatchMeasureKindMeta] {
        [WatchMeasurementKind.weight, .bloodPressure, .glucose, .pulse].map { WatchMeasureKindMeta(kind: $0, units: units) }
    }

    var title: LocalizedStringKey {
        switch kind {
        case .weight: "Weight"
        case .bloodPressure: "Blood pressure"
        case .glucose: "Glucose"
        case .pulse: "Pulse"
        }
    }

    var systemImage: String {
        kind.symbol
    }

    var unit: LocalizedStringKey {
        LocalizedStringKey(units.suffix(of: kind))
    }

    /// Crown bounds of a single number; blood pressure brings its own
    /// (``WatchBloodPressureEntry``).
    var range: ClosedRange<Double> {
        switch kind {
        case .weight: units.weight.entryRange
        case .bloodPressure: units.bloodPressure.systolicRange
        case .glucose: units.glucose.entryRange
        case .pulse: 30 ... 220
        }
    }

    var step: Double {
        switch kind {
        case .weight: units.weight.entryStep
        case .bloodPressure: units.bloodPressure.entryStep
        case .glucose: units.glucose.entryStep
        case .pulse: 1
        }
    }
}

/// Wrist quick-capture: pick one of the four manual kinds, dial the value with
/// the Digital Crown, log it. The phone records it through the SAME server-first
/// `MeasurementsStore` path the app's `MeasureSheet` uses, so it syncs to the
/// server + Apple Health identically. Offline-safe: an unreachable phone queues
/// the action durably (same `transferUserInfo` channel as med-intake), and the
/// top of the list says what became of the last reading (#365).
struct WatchMeasureView: View {
    @Environment(WatchConnectivityClient.self) private var client
    @Environment(WatchNavigator.self) private var navigator

    var body: some View {
        @Bindable var navigator = navigator
        NavigationStack(path: $navigator.entries) {
            content
                .navigationTitle("Log")
                .navigationDestination(for: WatchEntryVisit.self) { entry($0) }
        }
        // A number dialled for one account is not logged in the next.
        .onChange(of: client.snapshot.ownerHash) { old, _ in
            if old != nil { navigator.entries = [] }
        }
        // The tap only clicks; success or failure is felt once the phone said so.
        .onChange(of: client.measurementLog.latest?.state) { _, state in
            switch state {
            case .saved, .queued: WKInterfaceDevice.current().play(.success)
            case .failed: WKInterfaceDevice.current().play(.failure)
            case .pending, nil: break
            }
        }
    }

    private var content: some View {
        whenReady {
            let units = client.snapshot.entryUnits
            List {
                ForEach(client.measurementLog.visible(at: Date())) { entry in
                    WatchMeasurementStatusRow(entry: entry, units: units) {
                        client.retryMeasurement(entry.id)
                        WKInterfaceDevice.current().play(.retry)
                    }
                }
                ForEach(WatchMeasureKindMeta.all(units: units)) { meta in
                    Button {
                        navigator.openEntry(meta.kind)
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

    /// An entry, also when a control opened it before the list was there.
    private func entry(_ visit: WatchEntryVisit) -> some View {
        whenReady {
            let meta = WatchMeasureKindMeta(kind: visit.kind, units: client.snapshot.entryUnits)
            let last = client.snapshot.lastReading(of: visit.kind, sent: client.measurementLog, units: meta.units, at: Date())
            WatchMeasureEntryView(meta: meta, last: last)
                // A unit change while the entry is open starts it over: 180 lb
                // must never turn into 180 kg. So does a new visit.
                .id(meta.units)
                .id(visit)
        }
    }

    @ViewBuilder
    private func whenReady(@ViewBuilder _ ready: () -> some View) -> some View {
        if !client.hasReceived {
            WatchMessageState(title: "Syncing…", systemImage: "arrow.triangle.2.circlepath")
        } else if !client.signedIn {
            WatchMessageState(title: "Sign in on your iPhone", systemImage: "iphone")
        } else {
            ready()
        }
    }
}

/// One reading sent from the wrist: what it was and what the phone said. A
/// failed one is a button that sends it again.
private struct WatchMeasurementStatusRow: View {
    let entry: WatchMeasurementLog.Entry
    let units: WatchEntryUnits
    let retry: () -> Void

    var body: some View {
        if let meta {
            if entry.state == .failed {
                Button(action: retry) { row(meta) }
                    .accessibilityHint(Text("Retry"))
                    .accessibilityIdentifier("watch.measure.retry")
            } else {
                row(meta)
                    .listRowBackground(Color.clear)
            }
        }
    }

    private var meta: WatchMeasureKindMeta? {
        guard case let .logMeasurement(kind, _, _, _, _) = entry.action.kind else { return nil }
        return WatchMeasureKindMeta(kind: kind, units: units)
    }

    private func row(_ meta: WatchMeasureKindMeta) -> some View {
        HStack(spacing: WatchMetrics.rowSpacing) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(tint)
                .frame(width: WatchMetrics.rowIconSide, height: WatchMetrics.rowIconSide)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: HLSpace.xxs) {
                Text(meta.title)
                    .font(.hlCaption)
                    .foregroundStyle(LAColor.textSecondary)
                Text("\(units.readingText(entry.action.kind) ?? "") \(Text(meta.unit))")
                    .privacySensitive()
                    .font(.hlBody)
                    .foregroundStyle(LAColor.text)
                    .monospacedDigit()
                Text(status)
                    .font(.hlCaption)
                    .foregroundStyle(entry.state == .failed ? LAColor.warn : LAColor.textSecondary)
                if entry.state == .failed {
                    Text("Retry")
                        .font(.hlCaption)
                        .foregroundStyle(LAColor.text)
                        .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var status: LocalizedStringKey {
        switch entry.state {
        case .pending: "Sending…"
        case .saved: "Saved"
        case .queued: "Will be saved later"
        case .failed: "Not saved"
        }
    }

    private var symbol: String {
        switch entry.state {
        case .pending: "arrow.triangle.2.circlepath"
        case .saved: "checkmark.circle.fill"
        case .queued: "clock.badge.checkmark"
        case .failed: "exclamationmark.triangle"
        }
    }

    private var tint: Color {
        switch entry.state {
        case .pending: LAColor.textSecondary
        case .saved: LAColor.success
        case .queued, .failed: LAColor.warn
        }
    }
}

/// Digital-Crown value entry for a single kind. Scalar kinds dial one number;
/// blood pressure dials systolic and diastolic, then shows the pair with an
/// optional pulse (#51, #365). Logging mints a durable action and pops back
/// to the kind list, which says what became of it.
struct WatchMeasureEntryView: View {
    @Environment(WatchConnectivityClient.self) private var client
    @Environment(WatchNavigator.self) private var navigator
    @Environment(\.dismiss) private var dismiss

    let meta: WatchMeasureKindMeta
    let last: WatchLastReading?

    @State private var single: WatchDialledValue
    /// The readout holds the crown, also right after a step.
    @FocusState private var hasCrown: Bool
    /// The blood-pressure steps (BP only).
    @State private var pressure: WatchBloodPressureEntry
    /// Sent once: a second press while the page closes does nothing.
    @State private var isSent = false

    init(meta: WatchMeasureKindMeta, last: WatchLastReading?) {
        self.meta = meta
        self.last = last
        _single = State(initialValue: WatchDialledValue(start: meta.units.start(of: meta.kind, last: last), step: meta.step))
        _pressure = State(initialValue: WatchBloodPressureEntry(unit: meta.units.bloodPressure))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: HLSpace.sm) {
                if isPulseStep { pairLine }

                // A single number has its name in the title above, and so
                // has the pulse: the pair takes this line there.
                if isBloodPressure, !isPulseStep {
                    Text(fieldTitle)
                        .font(.hlCaption)
                        .foregroundStyle(LAColor.textSecondary)
                        // The readout below names its field for VoiceOver.
                        .accessibilityHidden(true)
                }

                readout

                // Only while the number is empty: once it is dialled, number and
                // button stand alone and both are in sight on the smallest
                // watch. The pulse is optional, as its button says.
                if isEmpty, !isPulseStep {
                    lastLine
                    Text("Turn the crown to set the value.")
                        .font(.hlCaption)
                        .foregroundStyle(LAColor.textSecondary)
                        .multilineTextAlignment(.center)
                }

                if isImplausible {
                    Text("Systolic must be higher than diastolic. Please check the values.")
                        .font(.hlCaption)
                        .foregroundStyle(LAColor.warn)
                        .multilineTextAlignment(.center)
                }

                buttons
                    // One word never breaks in two; it gets a little smaller.
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.top, HLSpace.xs)
            }
            .padding(.vertical, HLSpace.sm)
        }
        .navigationTitle(isPulseStep ? "Pulse" : meta.title)
        // An entry nobody touches for a while is closed when the app comes
        // back (``WatchNavigator/returned(at:)``).
        .onChange(of: single) { navigator.entryWasDialled() }
        .onChange(of: pressure) { navigator.entryWasDialled() }
    }

    /// The number and its unit on one line, so the button below stays in
    /// sight on the smallest watch.
    private var readout: some View {
        HStack(alignment: .firstTextBaseline, spacing: HLSpace.xs) {
            Text(displayValue)
                .privacySensitive()
                .font(.hlLargeTitle)
                .foregroundStyle(isEmpty ? LAColor.textSecondary : LAColor.text)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.default, value: activeValue)
            Text(activeUnit)
                .font(.hlCaption)
                .foregroundStyle(LAColor.textSecondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .focusable()
        .focused($hasCrown)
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
        .accessibilityValue(spokenValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(increment: true)
            case .decrement: adjust(increment: false)
            @unknown default: break
            }
        }
        // A readout per step: a crown still turning at "Next"
        // does not carry its number into the next step (P9).
        .id(pressure.stage)
        .onAppear { hasCrown = true }
    }

    // MARK: - Active field (BP has three steps; scalars one)

    private var isBloodPressure: Bool {
        meta.kind == .bloodPressure
    }

    private var isPulseStep: Bool {
        isBloodPressure && pressure.stage == .pulse
    }

    /// The number nobody dialled yet: shown as no value, never sent.
    private var isEmpty: Bool {
        isBloodPressure ? !pressure.isDialled : single.value == nil
    }

    private var isImplausible: Bool {
        isBloodPressure && pressure.stage == .diastolic && pressure.isImplausible
    }

    private var activeValue: Double {
        isBloodPressure ? pressure.crownValue : single.crownValue
    }

    private var activeBinding: Binding<Double> {
        guard isBloodPressure else { return Binding(get: { single.crownValue }, set: { single.dial($0) }) }
        let stage = pressure.stage
        return Binding(get: { pressure.crownValue }, set: { pressure.dial($0, in: stage) })
    }

    private var activeRange: ClosedRange<Double> {
        isBloodPressure ? pressure.range : meta.range
    }

    private var activeStep: Double {
        isBloodPressure ? pressure.step : meta.step
    }

    private var activeUnit: LocalizedStringKey {
        isPulseStep ? "bpm" : meta.unit
    }

    private var fieldTitle: LocalizedStringKey {
        guard isBloodPressure else { return meta.title }
        return switch pressure.stage {
        case .systolic: "Systolic"
        case .diastolic: "Diastolic"
        case .pulse: "Pulse (optional)"
        }
    }

    private var displayValue: String {
        // Weight keeps one decimal; the integer kinds round to whole numbers.
        // N9: in the wearer's locale ("70,5" on a German watch).
        isEmpty ? WatchMeasureFormat.noValue : WatchMeasureFormat.displayValue(activeValue, step: activeStep)
    }

    private var spokenValue: Text {
        isEmpty ? Text(verbatim: "") : Text("\(displayValue) \(Text(activeUnit))")
    }

    /// The pair on the last step, to check before it is logged.
    private var pairLine: some View {
        Text("\(pressure.pairText()) \(Text(meta.unit))")
            .privacySensitive()
            .font(.hlHeadline)
            .foregroundStyle(LAColor.text)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityLabel(Text(meta.title))
            .accessibilityValue(Text("\(pressure.pairText()) \(Text(meta.unit))"))
            .accessibilityIdentifier("watch.measure.pair")
    }

    /// The last reading, to compare with. Never a number that is entered.
    @ViewBuilder
    private var lastLine: some View {
        if let last {
            VStack(spacing: 0) {
                Text("Last: \(last.text(enteredIn: meta.units.suffix(of: meta.kind)))")
                    .monospacedDigit()
                Text(WatchValueDate.text(last.recordedAt, at: Date()))
            }
            .privacySensitive()
            .font(.hlCaption)
            .foregroundStyle(LAColor.textSecondary)
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("watch.measure.last")
        }
    }

    // MARK: - Actions

    /// Double tap presses the one prominent button of the step, once its
    /// number was dialled (#371): it can never save a number nobody set,
    /// nor a pair without its pulse that nobody looked at.
    private var takesDoubleTap: Bool {
        navigator.tab == .measure && (isBloodPressure ? pressure.gestureMayConfirm : !isEmpty)
    }

    /// One VoiceOver swipe on the readout: the same step the crown takes.
    private func adjust(increment: Bool) {
        activeBinding.wrappedValue = WatchMeasureFormat.adjusted(
            activeValue, step: activeStep, increment: increment, in: activeRange
        )
    }

    @ViewBuilder
    private var buttons: some View {
        if !isBloodPressure {
            logButton("Log", isReady: !isEmpty) {
                guard let value = single.value else { return }
                client.logMeasurement(meta.units.action(kind: meta.kind, dialled: value, at: Date()))
            }
        } else if pressure.stage == .pulse {
            if isEmpty {
                // Words only, as in the button below "Log": with a symbol
                // they take a third line on the smallest watch.
                logButton("Log without pulse") { logPressure(withPulse: false) }
                    .labelStyle(.titleOnly)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("watch.measure.skipPulse")
            } else {
                logButton("Log") { logPressure(withPulse: true) }
                // #51 — the pulse is optional: one tap logs the reading without it.
                Button {
                    finish { logPressure(withPulse: false) }
                } label: {
                    Text("Log without pulse")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("watch.measure.skipPulse")
            }
            backButton
        } else {
            Button {
                pressure.advance()
                WKInterfaceDevice.current().play(.click)
            } label: {
                Label("Next", systemImage: "arrow.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(LAColor.text)
            .disabled(!pressure.canAdvance)
            .handGestureShortcut(.primaryAction, isEnabled: takesDoubleTap)
            if pressure.stage == .diastolic { backButton }
        }
    }

    private func logButton(_ title: LocalizedStringKey, isReady: Bool = true, action: @escaping () -> Void) -> some View {
        Button {
            finish(action)
        } label: {
            Label(title, systemImage: "checkmark")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(LAColor.text)
        .disabled(!isReady)
        .handGestureShortcut(.primaryAction, isEnabled: takesDoubleTap)
    }

    /// One step back, to correct the pair.
    private var backButton: some View {
        Button {
            pressure.goBack()
            WKInterfaceDevice.current().play(.click)
        } label: {
            Label("Back", systemImage: "arrow.left")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("watch.measure.back")
    }

    private func logPressure(withPulse: Bool) {
        guard let action = pressure.action(withPulse: withPulse, at: Date()) else { return }
        client.logMeasurement(action)
    }

    /// Sends and goes back to the list. A plain click: whether it was saved
    /// is not known yet.
    private func finish(_ send: () -> Void) {
        guard !isSent else { return }
        isSent = true
        send()
        WKInterfaceDevice.current().play(.click)
        dismiss()
    }
}
