import Foundation

// MARK: - "My value" on the wrist (#369)

extension WatchSnapshot {
    /// What the widget and the value sheet show for one choice.
    enum ValueState: Equatable {
        case reading(WatchReading)
        /// Nothing recorded, or the iPhone has not said. The name is there
        /// when the phone sent one.
        case missing
        /// The module of the choice is switched off on the account.
        case switchedOff
    }

    /// The reading of `choice`, the last one of all for `nil`. A choice the
    /// snapshot does not hold is missing; no other reading stands in for it.
    func value(for choice: String?) -> ValueState {
        guard let choice, choice != WidgetValueChoice.latest else {
            guard let latest = latestMeasurement else { return .missing }
            return .reading(WatchReading(latest: latest, trend: readings(of: latest.kindRaw).first?.trend ?? []))
        }
        if let module = WidgetValueChoice.module(of: choice), !isModuleOn(module) { return .switchedOff }
        // An older iPhone sends the last reading only; it may be the chosen one.
        let known = readings(of: choice) + [latestMeasurement].compactMap { latest in
            latest.flatMap { $0.kindRaw == choice ? WatchReading(latest: $0, trend: []) : nil }
        }
        guard let newest = known.max(by: { $0.latest.recordedAt < $1.latest.recordedAt }) else { return .missing }
        return .reading(WatchReading(latest: newest.latest, trend: known.first?.trend ?? []))
    }

    /// Name and symbol of `choice`, whatever its state: a value that is missing
    /// or switched off is still called what the person picked. `nil` when the
    /// phone named none; the mood has its name on the wrist.
    func valueName(of choice: String) -> WatchValueKind? {
        let latest = (readings(of: choice).map(\.latest) + [latestMeasurement].compactMap(\.self))
            .first { $0.kindRaw == choice && !$0.title.isEmpty }
        return latest.map { WatchValueKind(id: choice, title: $0.title, symbol: $0.symbol) }
            ?? extras?.kindsWithoutReading?.first { $0.id == choice }
    }

    /// The readings to choose from, under their headings, in the phone's order.
    var choosableValues: [(group: WidgetValueChoice.Group, items: [WatchReading])] {
        let all = (extras?.readings ?? []) + (extras?.personal ?? [])
        return WidgetValueChoice.grouped(all.filter { reading in
            WidgetValueChoice.module(of: reading.id).map(isModuleOn) ?? true
        }) { $0.id }
    }

    private func readings(of choice: String) -> [WatchReading] {
        ((extras?.readings ?? []) + (extras?.personal ?? [])).filter { $0.id == choice }
    }
}

// MARK: - Where a tap leads

extension WatchRoute {
    /// Where a tap on "My value" leads. Logging the last reading of all, `nil`,
    /// opens the list of kinds, as the widget always did; which one is due next
    /// is for the wearer to say. What the wrist cannot record is shown.
    static func value(_ choice: String?, tap: WidgetValueTap) -> WatchRoute {
        if tap == .log {
            guard let choice else { return .measure(nil) }
            if choice == WidgetValueChoice.mood { return .mood }
            if let kind = WatchMeasurementKind(rawValue: choice) { return .measure(kind) }
        }
        return .value(choice ?? WidgetValueChoice.latest)
    }
}
