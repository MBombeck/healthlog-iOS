import Foundation

/// The words of the ring blocks. Each extension fills them from its own
/// catalog; none are written here.
struct WidgetRingWords: Sendable {
    /// The names for a ring the snapshot does not know, and for the picker.
    let names: [WidgetRingKind: String]
    let today: String
    let lastNight: String
    let noValue: String
    let noGoal: String
    let notToday: String
    /// "of 8,000", with the goal already written as a number.
    let ofGoal: @Sendable (String) -> String
    /// "4,960 of 8,000", as it is spoken.
    let stepsSpoken: @Sendable (String, String) -> String
    /// Said after the health score when its make-up is the person's own.
    let ownSelection: String

    func name(_ kind: WidgetRingKind) -> String {
        names[kind] ?? kind.rawValue
    }
}

/// Which rings a widget shows and what each one says, out of the snapshot
/// (#379). Pure, so the rules are tested without a widget.
enum WidgetRingBoard {
    /// Whether the module a ring belongs to is on. The health score and the
    /// steps belong to none.
    static func module(of kind: WidgetRingKind) -> ModuleKey? {
        switch kind {
        case .sleep: .sleep
        case .readiness, .recovery: .recovery
        case .medications: .medications
        case .cycle: .cycle
        case .health, .steps: nil
        }
    }

    /// The rings the picker offers, in the Home picker's order: the health
    /// score always, the others as the server offers them, the steps with a
    /// goal to draw against.
    static func offered(
        _ snapshot: WidgetSnapshot,
        isModuleOn: (ModuleKey) -> Bool = { _ in true }
    ) -> [WidgetRingKind] {
        let known = Set(snapshot.rings.map(\.kindRaw))
        return WidgetRingKind.allCases.filter { kind in
            guard module(of: kind).map(isModuleOn) ?? true else { return false }
            switch kind {
            case .health: return true
            case .steps: return snapshot.steps?.ringGoal != nil
            case .sleep, .readiness, .recovery, .medications, .cycle: return known.contains(kind.rawValue)
            }
        }
    }

    /// The rings a widget starts with: the first three of the Home row. The
    /// steps and the cycle are never among them; a person adds them.
    static func homeRings(
        _ snapshot: WidgetSnapshot,
        isModuleOn: (ModuleKey) -> Bool = { _ in true }
    ) -> [WidgetRingKind] {
        let offered = offered(snapshot, isModuleOn: isModuleOn)
        let home = snapshot.rings.filter(\.isOnHome)
            .compactMap { WidgetRingKind(rawValue: $0.kindRaw) }
            .filter { $0 != .cycle && offered.contains($0) }
        return home.isEmpty ? [.health] : Array(home.prefix(3))
    }

    /// The rings to draw. `chosen` is what the person picked, in order.
    ///
    /// `startsWithOne`: the sizes the health score widget always had, in the
    /// look it always had. Without a choice they keep to the one ring, so a
    /// widget placed before looks as it did.
    static func kinds(
        chosen: [String],
        startsWithOne: Bool,
        maximum: Int,
        snapshot: WidgetSnapshot,
        isModuleOn: (ModuleKey) -> Bool = { _ in true }
    ) -> [WidgetRingKind] {
        var seen = Set<WidgetRingKind>()
        let picked = chosen.compactMap(WidgetRingKind.init(rawValue:))
            .filter { module(of: $0).map(isModuleOn) ?? true }
            .filter { seen.insert($0).inserted }
        if !picked.isEmpty { return Array(picked.prefix(maximum)) }
        return startsWithOne ? [.health] : Array(homeRings(snapshot, isModuleOn: isModuleOn).prefix(maximum))
    }

    static func item(
        _ kind: WidgetRingKind,
        snapshot: WidgetSnapshot,
        words: WidgetRingWords,
        now: Date,
        calendar: Calendar = .current
    ) -> WidgetRingItem {
        let glance = snapshot.rings.first { $0.kindRaw == kind.rawValue }
        switch kind {
        case .steps:
            return steps(snapshot.steps, words: words, now: now, calendar: calendar)
        case .health:
            // One health score for every widget: the number the health score
            // widget has always shown.
            guard let score = snapshot.healthScore else { return ring(kind, glance, words: words, now: now, calendar: calendar) }
            return ring(
                kind,
                WidgetRingGlance(
                    kindRaw: kind.rawValue,
                    name: glance?.name ?? words.name(kind),
                    shortName: glance?.shortName ?? words.name(kind),
                    value: String(score.score),
                    fraction: score.fraction,
                    bandRaw: score.band,
                    isOnHome: true,
                    readAt: score.resolvedAt
                ),
                words: words, now: now, calendar: calendar,
                addition: score.configured ? words.ownSelection : nil
            )
        case .sleep, .readiness, .recovery, .medications, .cycle:
            return ring(kind, glance, words: words, now: now, calendar: calendar)
        }
    }

    /// A ring of the server: its number while it is about today, else the
    /// bare track, as on Home.
    private static func ring(
        _ kind: WidgetRingKind,
        _ glance: WidgetRingGlance?,
        words: WidgetRingWords,
        now: Date,
        calendar: Calendar,
        addition: String? = nil
    ) -> WidgetRingItem {
        let isFromToday = glance.map { !$0.isStale && calendar.isDate($0.readAt, inSameDayAs: now) } ?? true
        let hasValue = glance?.value != nil || glance?.isStale == true
        let tone = HLScoreRingTone.resolve(serverBand: glance?.bandRaw, hasValue: hasValue, isFromToday: isFromToday)
        let shows = !tone.showsTrackOnly
        let when = kind == .sleep ? words.lastNight : words.today
        let detail = shows ? when : tone == .notToday ? words.notToday : words.noValue
        return WidgetRingItem(
            kind: kind,
            name: glance?.shortName ?? words.name(kind),
            detail: detail,
            value: shows ? glance?.value : nil,
            fraction: glance?.fraction ?? 0,
            tone: tone,
            bandRaw: glance?.bandRaw,
            line: shows ? glance?.line : nil,
            spokenParts: shows
                ? [glance?.spokenValue ?? glance?.value, tone.band == nil ? nil : tone.spokenWord(), detail, addition]
                : [detail]
        )
    }

    /// The steps: neutral, because the server sends no band for them, and
    /// full at the goal. A total of an earlier day is no value of today.
    private static func steps(
        _ steps: WidgetStepsGlance?,
        words: WidgetRingWords,
        now: Date,
        calendar: Calendar
    ) -> WidgetRingItem {
        let name = words.name(.steps)
        guard let steps, steps.isToday(now, calendar: calendar) else {
            return WidgetRingItem(
                kind: .steps, name: name, detail: words.noValue, value: nil, fraction: 0, tone: .empty,
                spokenParts: [words.noValue]
            )
        }
        let total = steps.total.formatted()
        guard let goal = steps.ringGoal?.formatted() else {
            return WidgetRingItem(
                kind: .steps, name: name, detail: words.noGoal, value: total, fraction: 0, tone: .neutral,
                trend: steps.trend.map(\.value), spokenParts: [total, words.noGoal]
            )
        }
        return WidgetRingItem(
            kind: .steps, name: name, detail: words.ofGoal(goal), value: total, fraction: steps.fraction, tone: .neutral,
            trend: steps.trend.map(\.value), spokenParts: [words.stepsSpoken(total, goal)]
        )
    }
}
