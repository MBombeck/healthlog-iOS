import SwiftUI

/// **The one date and time picker** (HealthLog #2279, the same rule on web,
/// iPhone and Android).
///
/// Picked and shown is always the person's zone, the profile's
/// (``Foundation/TimeZone/person``). Where the phone runs on another clock, the
/// zone stands small under the picker; otherwise nothing is added. A raw
/// `DatePicker` reads the phone's zone and is refused by
/// `PersonZoneGuardTests`.
///
/// The zone is the one the picker opened with. The profile's can change under
/// an open form (another device, "follow this phone", a fresh read): the time
/// shown would jump, and the next touch would settle in another zone than the
/// one it was read in. The zone note names the zone held.
///
/// A plain day (a birthday, a dose, an onset) is no moment: it goes through
/// ``init(day:min:max:label:)`` as a ``CalendarDay`` and knows no zone.
struct HLDatePicker<Label: View>: View {
    /// What the picked `Date` stands for.
    enum Kind {
        /// A moment. `stored` is the entry's own while it is edited, `nil` for
        /// a new entry; it never jumps (``HLPickedMoment``).
        case moment(stored: Date?)
        /// A day whose `Date` is read back in `zone`: a bound of a list, an
        /// instant the server keeps. A plain day is a ``CalendarDay``.
        case dayIn(TimeZone)
        /// A time of day without a date (``HLClockTime``).
        case clock

        static var day: Kind {
            .dayIn(.person)
        }
    }

    @Binding private var selection: Date
    private let bounds: (min: Date?, max: Date?)
    private let kind: Kind
    private let components: DatePickerComponents
    private let label: Label
    /// Held from the moment the picker opened, see the type's notes.
    @State private var zone: TimeZone

    init(
        selection: Binding<Date>,
        min: Date? = nil,
        max: Date? = nil,
        kind: Kind,
        @ViewBuilder label: () -> Label
    ) {
        _selection = selection
        bounds = (min, max)
        self.kind = kind
        components = kind.components
        _zone = State(initialValue: kind.zone)
        self.label = label()
    }

    /// A plain day. The wheel runs in UTC on the day's own anchor, so no zone,
    /// and no change of zone while the form is open, can move it.
    init(
        day: Binding<CalendarDay>,
        min: CalendarDay? = nil,
        max: CalendarDay? = nil,
        @ViewBuilder label: () -> Label
    ) {
        self.init(
            selection: Binding(
                get: { day.wrappedValue.anchor },
                set: { day.wrappedValue = CalendarDay(anchor: $0) }
            ),
            min: min?.anchor,
            max: max?.anchor,
            kind: .dayIn(.gmt),
            label: label
        )
    }

    init(
        day: Binding<CalendarDay>,
        in range: ClosedRange<CalendarDay>,
        @ViewBuilder label: () -> Label
    ) {
        self.init(day: day, min: range.lowerBound, max: range.upperBound, label: label)
    }

    init(
        selection: Binding<Date>,
        in range: ClosedRange<Date>,
        kind: Kind,
        @ViewBuilder label: () -> Label
    ) {
        self.init(
            selection: selection, min: range.lowerBound, max: range.upperBound, kind: kind, label: label
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            picker.environment(\.timeZone, zone)
            if case .moment = kind { HLZoneNote(at: selection, in: zone) }
        }
    }

    private var picked: Binding<Date> {
        guard case let .moment(stored) = kind else { return $selection }
        let zone = zone
        return Binding(
            get: { selection },
            set: { selection = HLPickedMoment.settled($0, stored: stored, in: zone) }
        )
    }

    @ViewBuilder
    private var picker: some View {
        switch (bounds.min, bounds.max) {
        case let (min?, max?):
            DatePicker(selection: picked, in: min ... Swift.max(min, max), displayedComponents: components) { label }
        case let (min?, nil):
            DatePicker(selection: picked, in: min..., displayedComponents: components) { label }
        case let (nil, max?):
            DatePicker(selection: picked, in: ...max, displayedComponents: components) { label }
        case (nil, nil):
            DatePicker(selection: picked, displayedComponents: components) { label }
        }
    }
}

private extension HLDatePicker.Kind {
    var zone: TimeZone {
        switch self {
        case .moment: .person
        case let .dayIn(zone): zone
        case .clock: HLClockTime.zone
        }
    }

    var components: DatePickerComponents {
        switch self {
        case .moment: [.date, .hourAndMinute]
        case .dayIn: [.date]
        case .clock: [.hourAndMinute]
        }
    }
}

/// The profile's zone by its place and the time there, "New York, 12:05", only
/// while the phone's clock says something else.
struct HLZoneNote: View {
    private let date: Date?
    private let zone: TimeZone

    /// `date` is the moment picked or shown: Phoenix and Denver differ only in
    /// summer. `zone` is the one it is shown in.
    init(at date: Date? = nil, in zone: TimeZone = .person) {
        self.date = date
        self.zone = zone
    }

    private var words: String? {
        ReadingTimeZone.note(at: date, person: zone) { HLTimeFormat.time($0) }
    }

    var body: some View {
        if words != nil {
            TimelineView(.everyMinute) { _ in
                Text(verbatim: words ?? "")
                    .hlText(.note)
                    .accessibilityIdentifier("hl.zoneNote")
            }
        }
    }
}
