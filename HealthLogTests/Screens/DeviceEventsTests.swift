import Foundation
@testable import HealthLog
import Testing

/// #274: notifications of the person's watch are events on a day, with
/// their own name, never a line of ones.
@Suite("Watch notifications as events (#274)")
struct DeviceEventsTests {
    private static let zone = TimeZone(identifier: "Europe/Berlin") ?? .gmt

    private static func at(_ day: Int, _ hour: Int = 12) -> Date {
        ProfileDay.calendar(in: zone).date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour)) ?? .distantPast
    }

    private static func event(_ id: String, _ date: Date, _ type: String = "HYPERTENSION_EVENT") -> RhythmEventsDTO.Event {
        RhythmEventsDTO.Event(
            id: id, type: type, classification: "FIRED", occurredAt: date, source: "APPLE_HEALTH", deviceType: "Apple Watch"
        )
    }

    // MARK: - Names

    @Test("Every type the server lists has a name and no raw server word", arguments: [
        "IRREGULAR_RHYTHM_NOTIFICATION", "HIGH_HEART_RATE_EVENT", "LOW_HEART_RATE_EVENT", "WALKING_STEADINESS_EVENT",
        "BREATHING_DISTURBANCE_EVENT", "HYPERTENSION_EVENT", "LOW_CARDIO_FITNESS_EVENT"
    ])
    func names(type: String) {
        #expect(InsightsRhythmEventsCard.eventLabel(for: type) != type)
        #expect(MetricKind.allCases.contains { $0.deviceEventType == type }, "\(type) has a page that lists its days")
    }

    @Test("The new types carry the metric's own title and symbol")
    func matchesMetric() {
        for kind in [MetricKind.hypertensionEvent, .lowCardioFitnessEvent] {
            let type = kind.deviceEventType ?? ""
            #expect(InsightsRhythmEventsCard.eventLabel(for: type) == String(localized: kind.descriptor.title))
            #expect(InsightsRhythmEventsCard.symbol(for: type) == kind.descriptor.sfSymbol)
            #expect(kind.descriptor.trendPolarity == .neutral)
        }
        #expect(InsightsRhythmEventsCard.verdictLabel(for: "LOW_FITNESS") != nil)
    }

    @Test("A measured metric is no event", arguments: [MetricKind.bloodPressure, .pulse, .breathingDisturbances, .walkingSteadiness])
    func measuredKinds(kind: MetricKind) {
        #expect(kind.deviceEventType == nil)
    }

    // MARK: - List

    @Test("The list holds one type in the chosen period, newest first")
    func list() {
        let events = [
            Self.event("old", Self.at(1)), Self.event("a", Self.at(20)), Self.event("b", Self.at(24)),
            Self.event("other", Self.at(24), "HIGH_HEART_RATE_EVENT")
        ]
        let month = DeviceEventsBlock.events(events, type: "HYPERTENSION_EVENT", range: .month, now: Self.at(25))
        #expect(month.map(\.id) == ["b", "a", "old"])
        let week = DeviceEventsBlock.events(events, type: "HYPERTENSION_EVENT", range: .week, now: Self.at(25))
        #expect(week.map(\.id) == ["b", "a"])
    }

    @Test("Only the pages that show notifications ask for them")
    func reads() {
        #expect(DeviceEventsLoad.reads(.bloodPressure))
        #expect(DeviceEventsLoad.reads(.hypertensionEvent))
        #expect(!DeviceEventsLoad.reads(.weight))
    }

    // MARK: - Marks on the blood pressure chart

    @Test("A notification stands on its day, beside the server's marks")
    func marks() throws {
        let server = ChartContext(
            today: "2026-11-25",
            medications: [ChartContextMedicationMark(
                id: "m", medicationId: "med", kind: .start, date: "2026-11-03", name: "Lisinopril", href: "/medications/med"
            )]
        )
        // Half past midnight in Berlin is still the evening before in UTC.
        let late = Self.at(10, 0).addingTimeInterval(1800)
        let context = try #require(ChartContext.adding(
            hypertensionNoticesFrom: [Self.event("h", late), Self.event("x", late, "HIGH_HEART_RATE_EVENT")],
            to: server,
            timeZone: Self.zone
        ))
        #expect(context.medications == server.medications)
        #expect(context.hypertensionNotices == [ChartContextHypertensionNotice(id: "h", date: "2026-11-10")])

        let marks = try #require(ChartContextLayout.resolve(
            context, window: Self.at(1) ... Self.at(25), rangeDays: 30, showCycle: false, timeZone: Self.zone
        ))
        #expect(marks.lines.map(\.id) == ["m", "h"])
        #expect(marks.lines.last?.at == Self.at(10))
        let entry = try #require(marks.anchors.last?.entry)
        #expect(entry.isHypertensionNotice)
        #expect(!entry.isIllness)
        #expect(ChartContextWording.day(entry) == "2026-11-10")
        #expect(ChartContextWording.text(entry) == String(localized: "Hypertension notification"))
        #expect(ChartContextWording.link(for: entry) == nil)
    }

    @Test("Without the server's context the notification still gets its mark; without one nothing changes")
    func withoutServerContext() {
        let alone = ChartContext.adding(
            hypertensionNoticesFrom: [Self.event("h", Self.at(10))], to: nil, today: Self.at(25), timeZone: Self.zone
        )
        #expect(alone?.today == "2026-11-25")
        #expect(alone?.hypertensionNotices.map(\.date) == ["2026-11-10"])
        #expect(ChartContext.adding(hypertensionNoticesFrom: [], to: nil) == nil)
        let server = ChartContext(today: "2026-11-25")
        #expect(ChartContext.adding(hypertensionNoticesFrom: [], to: server) == server)
    }

    // MARK: - Source

    @Test("The sentence beside a notification has Apple's page as its source")
    func source() {
        #expect(MedicalSourceCatalog.ids(for: HypertensionNoticeNote.topic) == [.appleHypertension])
        #expect(MedicalSourceCatalog.methodologyKey(for: HypertensionNoticeNote.topic) == "sources.method.hypertensionNotification")
        #expect(HLSourcesLink.isRenderable(HypertensionNoticeNote.topic))
    }
}
