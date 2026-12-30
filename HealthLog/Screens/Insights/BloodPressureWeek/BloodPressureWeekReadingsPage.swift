import SwiftUI

/// The single readings of a blood pressure week, day by day in the order they
/// were taken. A reading that does not count says why in one line.
struct BloodPressureWeekReadingsPage: View {
    let week: BloodPressureWeek

    @Environment(\.unitPreferences) private var units

    var body: some View {
        HLPage {
            ForEach(Self.days(week)) { day in
                HLSectionHeader(verbatim: BloodPressureWeekWording.weekday(day, abbreviated: false))
                HLCard(layout: .rows) {
                    ForEach(Self.readings(day)) { reading in
                        HLRow(
                            title: Text(verbatim: time(reading.at)),
                            detail: BloodPressureWeekWording.reason(reading).map { Text(verbatim: $0) },
                            value: Text(verbatim: value(reading))
                        )
                    }
                }
            }
        }
        .navigationTitle(Text("bpWeek.title"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("bpWeek.readingsPage")
    }

    /// The days that hold a reading.
    nonisolated static func days(_ week: BloodPressureWeek) -> [BloodPressureWeek.Day] {
        week.days.filter { !readings($0).isEmpty }
    }

    nonisolated static func readings(_ day: BloodPressureWeek.Day) -> [BloodPressureWeek.Reading] {
        (day.morning.readings + day.evening.readings).sorted { $0.at < $1.at }
    }

    private func value(_ reading: BloodPressureWeek.Reading) -> String {
        let pair = BloodPressureWeekWording.pair(systolic: reading.systolic, diastolic: reading.diastolic, units: units)
        return "\(pair) \(units.bloodPressure.unitSuffix)"
    }

    /// In the week's own zone, where its mornings and evenings are.
    private func time(_ date: Date) -> String {
        HLTimeFormat.shortTime(
            date,
            locale: HLTimeFormat.current().formattingLocale,
            timeZone: TimeZone(identifier: week.timeZone) ?? .current
        )
    }
}
