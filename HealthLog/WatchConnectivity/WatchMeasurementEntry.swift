import Foundation

// MARK: - What the wrist sends (#365)

public extension WatchEntryUnits {
    /// The action for one dialled number: what the readout showed, in the
    /// canonical unit. Not for blood pressure (``WatchBloodPressureEntry``).
    func action(kind: WatchMeasurementKind, dialled: Double, at: Date) -> WatchActionKind {
        let value = switch kind {
        case .weight: weight.canonicalKg(fromDisplayed: WatchMeasureFormat.snapped(dialled, step: weight.entryStep))
        case .bloodPressure:
            bloodPressure.canonicalMmHg(fromDisplayed: WatchMeasureFormat.snapped(dialled, step: bloodPressure.entryStep))
        case .glucose: glucose.canonicalMgdL(fromDisplayed: WatchMeasureFormat.snapped(dialled, step: glucose.entryStep))
        case .pulse: WatchMeasureFormat.snapped(dialled, step: 1)
        }
        return .logMeasurement(kind: kind, value: value, secondary: nil, at: at)
    }

    /// The unit label of `kind`.
    func suffix(of kind: WatchMeasurementKind) -> String {
        switch kind {
        case .weight: weight.suffix
        case .bloodPressure: bloodPressure.suffix
        case .glucose: glucose.suffix
        case .pulse: "bpm"
        }
    }

    /// A sent reading as the wearer dialled it: "72,4" or "128/82". `nil`
    /// for an action that is not a measurement.
    func readingText(_ action: WatchActionKind, locale: Locale = .autoupdatingCurrent) -> String? {
        guard case let .logMeasurement(kind, value, secondary, _, _) = action else { return nil }
        func text(_ displayed: Double, _ step: Double) -> String {
            WatchMeasureFormat.displayValue(displayed, step: step, locale: locale)
        }
        switch kind {
        case .weight: return text(weight.displayed(fromKg: value), weight.entryStep)
        case .glucose: return text(glucose.displayed(fromMgdL: value), glucose.entryStep)
        case .pulse: return text(value, 1)
        case .bloodPressure:
            let parts = [value] + (secondary.map { [$0] } ?? [])
            return parts.map { text(bloodPressure.displayed(fromMmHg: $0), bloodPressure.entryStep) }.joined(separator: "/")
        }
    }
}

// MARK: - Blood pressure, step by step

/// **#365 (P7) — a number the wearer dials.** The crown has to start
/// somewhere, and that number is nobody's reading: it counts only once the
/// crown (or VoiceOver) moved it, a value dialled back to the start included.
public struct WatchDialledValue: Sendable, Equatable {
    /// Where the crown stands before it is turned. Never sent.
    public let start: Double
    public let step: Double
    /// `nil` until the wearer turned the crown.
    public private(set) var value: Double?

    public init(start: Double, step: Double) {
        self.start = start
        self.step = step
    }

    public var crownValue: Double {
        value ?? start
    }

    /// The crown moved. The system also writes the resting value back, so a
    /// number at its start is still none.
    public mutating func dial(_ newValue: Double) {
        guard value != nil || WatchMeasureFormat.snapped(newValue, step: step) != WatchMeasureFormat.snapped(start, step: step) else {
            return
        }
        value = newValue
    }

    /// The number as the readout shows it, what is sent.
    var shown: Double? {
        value.map { WatchMeasureFormat.snapped($0, step: step) }
    }
}

/// **#365 (F3) — a wrist blood-pressure entry.** Systolic, diastolic,
/// then the pair once more with an optional pulse. Each of the three counts
/// only once dialled.
public struct WatchBloodPressureEntry: Sendable, Equatable {
    public enum Stage: Sendable, Equatable {
        case systolic, diastolic, pulse
    }

    /// Where the crown stands before the pulse is dialled. Never sent.
    public static let pulseStart: Double = 70

    public let unit: WatchBloodPressureUnit
    private var systolicDial: WatchDialledValue
    private var diastolicDial: WatchDialledValue
    private var pulseDial = WatchDialledValue(start: pulseStart, step: 1)
    public private(set) var stage: Stage = .systolic

    public init(unit: WatchBloodPressureUnit) {
        self.unit = unit
        systolicDial = WatchDialledValue(start: unit.systolicDefault, step: unit.entryStep)
        diastolicDial = WatchDialledValue(start: unit.diastolicDefault, step: unit.entryStep)
    }

    public var systolic: Double? {
        systolicDial.value
    }

    public var diastolic: Double? {
        diastolicDial.value
    }

    public var pulse: Double? {
        pulseDial.value
    }

    private var current: WatchDialledValue {
        switch stage {
        case .systolic: systolicDial
        case .diastolic: diastolicDial
        case .pulse: pulseDial
        }
    }

    /// Whether the number of this step was dialled.
    public var isDialled: Bool {
        current.value != nil
    }

    /// Both numbers were dialled and systolic is not above diastolic, as
    /// shown: the phone sheet's rule.
    public var isImplausible: Bool {
        guard let systolic = systolicDial.shown, let diastolic = diastolicDial.shown else { return false }
        return systolic <= diastolic
    }

    /// Whether this step may be left for the next one.
    public var canAdvance: Bool {
        switch stage {
        case .systolic: isDialled
        case .diastolic: isDialled && !isImplausible
        case .pulse: false
        }
    }

    /// Whether a double tap may press the prominent button of this step: only
    /// once the number of this very step was dialled (#371). The empty
    /// pulse step can be saved with a tap, but a second double tap meant for
    /// the step before must not save the pair unseen.
    public var gestureMayConfirm: Bool {
        stage == .pulse ? isDialled : canAdvance
    }

    /// The number the crown turns in this step.
    public var crownValue: Double {
        current.crownValue
    }

    public var range: ClosedRange<Double> {
        switch stage {
        case .systolic: unit.systolicRange
        case .diastolic: unit.diastolicRange
        case .pulse: WatchMeasurementKind.pulseRange
        }
    }

    public var step: Double {
        current.step
    }

    /// The crown moved in `target`. A turn that still runs when the step
    /// changes belongs to the step it began in and changes nothing in the
    /// next one (P9).
    public mutating func dial(_ value: Double, in target: Stage) {
        guard target == stage else { return }
        switch stage {
        case .systolic: systolicDial.dial(value)
        case .diastolic: diastolicDial.dial(value)
        case .pulse: pulseDial.dial(value)
        }
    }

    /// The next step, once this one has a number.
    public mutating func advance() {
        guard canAdvance else { return }
        stage = stage == .systolic ? .diastolic : .pulse
    }

    public mutating func goBack() {
        switch stage {
        case .systolic: break
        case .diastolic: stage = .systolic
        case .pulse: stage = .diastolic
        }
    }

    /// What to send, in mmHg. `nil` before the last step and for a pair that
    /// cannot be: nothing leaves the wrist unseen.
    public func action(withPulse: Bool, at: Date) -> WatchActionKind? {
        guard stage == .pulse, !isImplausible, let systolic = systolicDial.shown, let diastolic = diastolicDial.shown else { return nil }
        return .logMeasurement(
            kind: .bloodPressure,
            value: unit.canonicalMmHg(fromDisplayed: systolic),
            secondary: unit.canonicalMmHg(fromDisplayed: diastolic),
            at: at,
            pulse: withPulse ? pulseDial.shown : nil
        )
    }

    /// The pair as the last step shows it: "128/82".
    public func pairText(locale: Locale = .autoupdatingCurrent) -> String {
        [systolicDial.value, diastolicDial.value]
            .map { $0.map { WatchMeasureFormat.displayValue($0, step: unit.entryStep, locale: locale) } ?? WatchMeasureFormat.noValue }
            .joined(separator: "/")
    }
}

// MARK: - What became of the readings

/// **#365 (F5) — the readings sent from the wrist and what the phone said.**
/// "Not saved" stood only inside the next entry, while the wearer was back in
/// the list and had felt a success tap. The list shows it now, and a failed
/// reading stays there until it is sent again.
public struct WatchMeasurementLog: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        public let action: WatchAction
        public internal(set) var state: WatchActionState = .pending
        /// When the phone answered. `nil` while it has not, and for an entry
        /// an older build stored.
        public internal(set) var answeredAt: Date?

        public var id: String {
            action.id
        }
    }

    /// How long "saved" stays in the list.
    public static let savedVisibleFor: TimeInterval = 10 * 60

    /// Oldest first.
    public private(set) var entries: [Entry] = []

    public init() {}

    /// The newest reading.
    public var latest: Entry? {
        entries.last
    }

    /// Adds a reading just sent. Settled older ones of its kind go, open and
    /// failed stay. One of another kind is still the last of that kind
    /// (``WatchSnapshot/lastReading(of:sent:units:at:)``).
    public mutating func record(_ action: WatchAction) {
        let kinds = action.kind.measurementCaptures.map(\.kind)
        entries.removeAll {
            ($0.state == .saved || $0.state == .queued) && $0.action.kind.measurementCaptures.map(\.kind).allSatisfy(kinds.contains)
        }
        entries.append(Entry(action: action))
    }

    /// Applies the phone's answer; other answers are not for this log.
    public mutating func resolve(_ ack: WatchAck) {
        guard let index = entries.firstIndex(where: { $0.id == ack.id }) else { return }
        entries[index].state = WatchActionState(ack.outcome)
        entries[index].answeredAt = ack.at
    }

    /// Replaces a failed reading with the same one to send again, at its
    /// original time. `nil` unless it failed, so nothing is written twice.
    public mutating func retry(_ id: String) -> WatchAction? {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].state == .failed else { return nil }
        let action = entries[index].action.resent()
        entries.remove(at: index)
        entries.append(Entry(action: action))
        return action
    }

    /// Drops what no longer helps after a restart of the watch app: settled
    /// readings, an answer that never came within a day, and a failed reading
    /// nobody sent again within a week.
    public mutating func prune(at now: Date) {
        entries.removeAll { entry in
            let age = now.timeIntervalSince(entry.action.tappedAt)
            return switch entry.state {
            case .saved, .queued: true
            case .pending: age > 24 * 60 * 60
            case .failed: age > 7 * 24 * 60 * 60
            }
        }
    }

    /// What the list shows, newest first: every failed reading and the newest
    /// one, a saved one only for a while.
    public func visible(at now: Date) -> [Entry] {
        entries.reversed().filter { entry in
            if entry.state == .failed { return true }
            guard entry.id == latest?.id else { return false }
            return entry.state != .saved || now.timeIntervalSince(entry.action.tappedAt) < Self.savedVisibleFor
        }
    }
}
