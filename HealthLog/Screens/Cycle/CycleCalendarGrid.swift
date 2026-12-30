import SwiftUI

/// **Phase C5 — the cycle calendar (one month).**
///
/// A monochrome month grid of logged + predicted cycle days. Warm phase tints
/// are sparse highlights only: a logged period day gets a filled warm dot, a
/// predicted period day a soft ringed dot, the fertile window a delicate tinted
/// underline, predicted ovulation a small ring accent. Logged symptoms / flow
/// surface as a tiny marker. Tapping a day calls `onSelectDay` (→ the C4 capture
/// sheet seeded to that date).
///
/// Pure-presentation: it owns no store, only the `[CalendarDayDTO]` for the
/// month + the visible month. The parent drives month paging.
struct CycleCalendarGrid: View {
    /// All calendar days (any range) — the grid filters to `month`.
    let days: [CalendarDayDTO]
    /// First day of the visible month (any time on that day).
    let month: Date
    let today: String
    /// When true (still learning, `< CycleMaturity.minCyclesForFertility`
    /// confirmed cycles) the fertile-window wash and the predicted-ovulation ring
    /// are NOT painted, and their a11y labels are dropped — those are
    /// population-prior guesses, not facts. Period markers + logged symptoms
    /// always stay. Defaults to `false` so other call sites keep full markers.
    var suppressFertility: Bool = false
    let onSelectDay: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// The column the week starts in: Monday as always, or from server 1.51
    /// the account's first day of the week (``HLWeekStart``).
    private var firstWeekday: Int {
        HLWeekStart.observedDisplayFirstWeekday(fallback: 2)
    }

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: HLSpace.xs), count: 7)

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.md) {
            weekdayHeader
            LazyVGrid(columns: Self.columns, spacing: HLSpace.sm) {
                ForEach(gridCells, id: \.id) { cell in
                    cellView(cell)
                }
            }
        }
    }

    private var weekdayHeader: some View {
        HStack(spacing: HLSpace.xs) {
            // By position: in German two days share "D" and two "S".
            ForEach(Array(headerSymbols.enumerated()), id: \.offset) { _, symbol in
                // Decorative, not content: weekday letters over the grid.
                // swiftlint:disable:next hl_tertiary_dynamic_text
                Text(symbol)
                    .font(.hlCaption)
                    .foregroundStyle(HLText.tertiary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func cellView(_ cell: GridCell) -> some View {
        switch cell.kind {
        case .blank:
            Color.clear.frame(height: 40)
        case let .day(key, dto):
            CycleDayCell(
                dayNumber: cell.dayNumber,
                key: key,
                dto: dto,
                isToday: key == today,
                suppressFertility: suppressFertility,
                scheme: colorScheme
            )
            .frame(height: 40)
            .contentShape(Rectangle())
            .onTapGesture { onSelectDay(key) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(Self.accessibilityLabel(
                key: key, isToday: key == today, dto: dto, suppressFertility: suppressFertility
            )))
            .accessibilityAddTraits(.isButton)
        }
    }

    // MARK: - Grid model

    struct GridCell: Identifiable {
        enum Kind {
            case blank
            case day(key: String, dto: CalendarDayDTO?)
        }

        let id: String
        let dayNumber: Int
        let kind: Kind
    }

    private var byDate: [String: CalendarDayDTO] {
        Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { _, b in b })
    }

    private var gridCells: [GridCell] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .person
        cal.firstWeekday = firstWeekday // Matches the weekday header above.
        let comps = cal.dateComponents([.year, .month], from: month)
        guard let first = cal.date(from: comps),
              let range = cal.range(of: .day, in: .month, for: first) else { return [] }
        let leading = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let lookup = byDate
        var cells: [GridCell] = []
        for i in 0 ..< leading {
            cells.append(GridCell(id: "blank-\(i)", dayNumber: 0, kind: .blank))
        }
        for day in range {
            guard let date = cal.date(byAdding: .day, value: day - 1, to: first) else { continue }
            let key = Self.dayKey(date)
            cells.append(GridCell(id: key, dayNumber: day, kind: .day(key: key, dto: lookup[key])))
        }
        return cells
    }

    // MARK: - Helpers

    /// A day as VoiceOver says it: "Thursday, 24 Dec, today, period logged".
    ///
    /// Built from the day's key, not from the number in the cell: swiping
    /// through "13, 14, 15" said neither the weekday nor the month, and the
    /// ring around today was for the eye only. The year stands in the head of
    /// the month.
    static func accessibilityLabel(
        key: String,
        isToday: Bool,
        dto: CalendarDayDTO?,
        suppressFertility: Bool = false,
        locale: Locale = .current,
        calendar: Calendar = .person
    ) -> String {
        let day = CalendarDate.localDay(key, calendar: calendar)
        var parts = [day.map { HLDateFormat.weekdayDayMonth($0, locale: locale, calendar: calendar) } ?? key]
        if isToday { parts.append(String(localized: "cycle.legend.today")) }
        guard let dto else { return parts.joined(separator: ", ") }
        if dto.isPeriodLogged {
            parts.append(String(localized: "cycle.calendar.a11y.periodLogged"))
        } else if dto.isPredictedPeriod {
            parts.append(String(localized: "cycle.calendar.a11y.predictedPeriod"))
        }
        // Fertile/ovulation a11y labels follow the painted markers: dropped while
        // still learning so VoiceOver doesn't announce a guess as a fact.
        if !suppressFertility {
            if dto.isPredictedOvulation {
                parts.append(String(localized: "cycle.calendar.a11y.ovulation"))
            } else if dto.isFertileWindow {
                parts.append(String(localized: "cycle.calendar.a11y.fertile"))
            }
        }
        if dto.hasSymptoms {
            parts.append(String(localized: "cycle.calendar.a11y.symptoms"))
        }
        // v1.39.1 — intercourse has its own marker, and every other
        // entry the day log holds is named, so VoiceOver reads what the
        // markers under the number show.
        if dto.sexualActivity {
            parts.append(String(localized: "cycle.calendar.a11y.intercourse"))
        }
        parts.append(contentsOf: otherEntryLabels(dto))
        return parts.joined(separator: ", ")
    }

    /// **v1.39.1** — the entries a day holds beyond period, symptoms,
    /// intercourse and the predictions, each named for VoiceOver. Non-empty
    /// lights the "other entries" ring, so a day with only a test, a
    /// temperature or a note logged no longer looks like an empty day. Mirrors
    /// the web grid's `otherEntryLabels` (server v1.39.1).
    static func otherEntryLabels(_ dto: CalendarDayDTO) -> [String] {
        var labels: [String] = []
        if dto.intermenstrualBleeding {
            labels.append(String(localized: "cycle.capture.intermenstrualBleeding.label"))
        }
        if dto.basalBodyTempC != nil { labels.append(String(localized: "cycle.capture.bbt.label")) }
        if dto.ovulationTest != nil { labels.append(String(localized: "cycle.capture.ovulation.label")) }
        if dto.cervicalMucus != nil { labels.append(String(localized: "cycle.capture.mucus.label")) }
        if dto.cervixPosition != nil || dto.cervixFirmness != nil || dto.cervixOpening != nil {
            labels.append(String(localized: "cycle.capture.cervix.header"))
        }
        if dto.pregnancyTest != nil { labels.append(String(localized: "cycle.capture.pregnancyTest.label")) }
        if dto.progesteroneTest != nil { labels.append(String(localized: "cycle.capture.progesteroneTest.label")) }
        if dto.contraceptive != nil { labels.append(String(localized: "cycle.capture.contraceptive.label")) }
        if dto.hasNote { labels.append(String(localized: "cycle.capture.note.header")) }
        return labels
    }

    static func dayKey(_ date: Date) -> String {
        ProfileDay.key(for: date, timeZone: .person)
    }

    /// In the reader's language. A bare Gregorian calendar has no
    /// locale and answered "M T W T F S S" on a German phone.
    private var headerSymbols: [String] {
        Self.weekdaySymbols(locale: .autoupdatingCurrent, firstWeekday: firstWeekday)
    }

    static func weekdaySymbols(locale: Locale, firstWeekday: Int = 2) -> [String] {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = locale
        // Rotate so the first day of the week leads (Monday by default).
        return HLWeekStart.rotated(cal.veryShortStandaloneWeekdaySymbols, first: firstWeekday)
    }
}

// MARK: - Day cell

/// One calendar day: the number, plus sparse warm markers for its state.
private struct CycleDayCell: View {
    let dayNumber: Int
    let key: String
    let dto: CalendarDayDTO?
    let isToday: Bool
    /// While still learning, the fertile wash + predicted-ovulation ring are not
    /// drawn (population-prior guess, not the user's data). Period + symptom
    /// markers are unaffected.
    let suppressFertility: Bool
    let scheme: ColorScheme

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                background
                Text("\(dayNumber)")
                    .font(.hlSubhead.monospacedDigit())
                    .foregroundStyle(isToday ? HLText.primary : HLText.secondary)
                    .fontWeight(isToday ? .bold : .regular)
                    // #270 — the digit stays inside its 30 pt circle at
                    // the accessibility sizes; VoiceOver reads the full date.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(width: 30, height: 30)
            markers
        }
    }

    @ViewBuilder
    private var background: some View {
        // The day's background marker is drawn by the SHARED `CycleMarkerSwatch`
        // primitive so the legend swatch and the calendar cell are pixel-identical.
        // Period = clay fill (logged) or dashed clay ring (predicted); ovulation =
        // solid honey ring; fertile = soft honey wash (with a deeper edge in light).
        if dto?.isPeriodLogged == true {
            CycleMarkerSwatch.shape(.periodLogged, scheme: scheme)
        } else if dto?.isPredictedPeriod == true {
            CycleMarkerSwatch.shape(.predictedPeriod, scheme: scheme)
        } else if !suppressFertility, dto?.isPredictedOvulation == true {
            CycleMarkerSwatch.shape(.ovulation, scheme: scheme)
        } else if !suppressFertility, dto?.isFertileWindow == true {
            CycleMarkerSwatch.shape(.fertile, scheme: scheme)
        }
        if isToday {
            CycleMarkerSwatch.shape(.today, scheme: scheme)
        }
    }

    /// Symptoms surface as a hollow grey diamond below the number — a different
    /// SHAPE (not a dot), so it never blends into the round period/fertile markers
    /// and stays distinct under colour-blindness. v1.39.1: intercourse
    /// adds a FILLED mauve diamond and any other logged entry a hollow grey ring,
    /// each drawn by the shared swatch so the legend shows the same mark.
    @ViewBuilder
    private var markers: some View {
        let symptoms = dto?.hasSymptoms == true
        let intercourse = dto?.sexualActivity == true
        let others = dto.map { !CycleCalendarGrid.otherEntryLabels($0).isEmpty } ?? false
        if symptoms || intercourse || others {
            HStack(spacing: 2) {
                if symptoms {
                    SymptomGlyph()
                        .stroke(HLText.secondary, lineWidth: 1)
                        .frame(width: 6, height: 6)
                }
                if intercourse {
                    CycleMarkerSwatch.shape(.intercourse, scheme: scheme).frame(width: 6, height: 6)
                }
                if others {
                    CycleMarkerSwatch.shape(.otherEntries, scheme: scheme).frame(width: 6, height: 6)
                }
            }
            .frame(height: 6)
        } else {
            Color.clear.frame(height: 6)
        }
    }
}

// MARK: - Shared marker swatch

/// The single source of truth for how each cycle marker looks. Both the calendar
/// day cell and the legend render through this, so a legend swatch is guaranteed
/// to be the exact shape / colour / dash the calendar paints — no drift.
struct CycleMarkerSwatch: View {
    enum Kind: CaseIterable {
        case periodLogged
        case predictedPeriod
        case fertile
        case ovulation
        case symptoms
        /// v1.39.1 — intercourse logged: a FILLED diamond, apart from
        /// the hollow symptom diamond by fill and hue.
        case intercourse
        /// v1.39.1 — anything else logged that day: a hollow ring.
        case otherEntries
        case today
    }

    let kind: Kind
    let scheme: ColorScheme

    var body: some View {
        Self.shape(kind, scheme: scheme)
    }

    /// Draws the marker filling the available space. Diamond (symptoms) is the
    /// only non-circular marker — a deliberately different SHAPE.
    @ViewBuilder
    static func shape(_ kind: Kind, scheme: ColorScheme) -> some View {
        switch kind {
        case .periodLogged:
            Circle().fill(menstrual(scheme).opacity(scheme == .dark ? 0.42 : 0.32))
        case .predictedPeriod:
            Circle().stroke(menstrual(scheme).opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2.5]))
        case .fertile:
            if scheme == .dark {
                Circle().fill(fertile(scheme).opacity(0.24))
            } else {
                // Light: a fuller wash with a deeper honey edge, so the window
                // stands on the cream card (3:1 at the edge) like the period days.
                ZStack {
                    Circle().fill(fertile(scheme).opacity(0.36))
                    Circle().stroke(CyclePhasePalette.fertileEdgeLight, lineWidth: 1.2)
                }
            }
        case .ovulation:
            Circle().stroke(fertile(scheme).opacity(0.95), lineWidth: 1.8)
        case .symptoms:
            SymptomGlyph().stroke(HLText.secondary, lineWidth: 1.2).padding(2)
        case .intercourse:
            SymptomGlyph().fill(CyclePhasePalette.tint(for: .luteal, scheme: scheme))
        case .otherEntries:
            Circle().stroke(HLText.secondary, lineWidth: 1)
        case .today:
            Circle().stroke(HLText.primary.opacity(0.6), lineWidth: 1.3)
        }
    }

    private static func menstrual(_ scheme: ColorScheme) -> Color {
        CyclePhasePalette.tint(for: .menstrual, scheme: scheme)
    }

    private static func fertile(_ scheme: ColorScheme) -> Color {
        // Honey / follicular tint — the warm yellow family for the whole fertile
        // window, deliberately apart from the clay period and the grey symptom glyph.
        CyclePhasePalette.tint(for: .follicular, scheme: scheme)
    }
}

// MARK: - Symptom glyph

/// A small diamond outline — the distinct SHAPE used for a "symptoms logged"
/// marker so it never blends into the round fertile/period dots (also reads under
/// colour-blindness, where hue alone wouldn't separate the markers).
struct SymptomGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.closeSubpath()
        return path
    }
}
