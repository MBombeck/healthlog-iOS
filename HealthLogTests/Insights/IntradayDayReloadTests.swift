import Foundation
@testable import HealthLog
import SwiftUI
import Testing
import UIKit

/// The day curve of the pulse, SpO2 and HRV page is read again when the page
/// comes back. It used to be read once: a page opened on a morning without
/// readings showed no curve until the app was started anew, and a curve on
/// screen stayed at the hour of the first look.
@Suite("The day curve is read again when the page comes back")
@MainActor
struct IntradayDayReloadTests {
    private let zone = TimeZone.gmt

    /// The answers in order; the last one stays. A `nil` is a dropped line.
    private actor Answers {
        private var list: [Int?]
        private(set) var dates: [String] = []
        private var parked: CheckedContinuation<Void, Never>?
        private var parksFirst: Bool

        init(_ list: [Int?], parksFirst: Bool = false) {
            self.list = list
            self.parksFirst = parksFirst
        }

        func next(query: String) async throws -> Int {
            dates.append(query)
            let answer = list.count > 1 ? list.removeFirst() : list[0]
            if parksFirst {
                parksFirst = false
                await withCheckedContinuation { parked = $0 }
            }
            guard let answer else { throw HLError.offline }
            return answer
        }

        func parkNext() {
            parksFirst = true
        }

        var isParked: Bool {
            parked != nil
        }

        func release() {
            parked?.resume()
            parked = nil
        }
    }

    private func pulseStore(_ answers: Answers) async -> IntradayPulseStore {
        let today = IntradayPulseMath.dayKey(in: zone)
        let api = StubAPIClient()
        await api.setHandler { request in
            guard let request = request as? APIRequest<IntradayPulseDTO> else { throw HLError.unknown("unexpected") }
            let date = request.query.first { $0.0 == "date" }?.1
            let count = try await answers.next(query: date ?? "today")
            return IntradayPulseDTO(
                dateKey: date ?? today, timezone: "GMT", bucketMinutes: 10,
                series: (0 ..< count).map { .init(startMinute: $0 * 10, mean: 60, count: 1) },
                baseline: nil, baselineSource: "none", tension: nil, resolution: "tenMin"
            )
        }
        return IntradayPulseStore(repo: IntradayPulseRepository(api: api))
    }

    private func vitalStore(_ answers: Answers) async -> IntradayVitalStore {
        let today = IntradayPulseMath.dayKey(in: zone)
        let api = StubAPIClient()
        await api.setHandler { request in
            guard let request = request as? APIRequest<IntradayVitalDTO> else { throw HLError.unknown("unexpected") }
            let date = request.query.first { $0.0 == "date" }?.1
            let count = try await answers.next(query: date ?? "today")
            return IntradayVitalDTO(
                dateKey: date ?? today, timezone: "GMT", kind: "spo2",
                type: "OXYGEN_SATURATION", source: "GARMIN", unit: "%",
                bucketMinutes: 10, resolution: "tenMin",
                series: (0 ..< count).map { .init(startMinute: $0 * 10, mean: 96, count: 1) }
            )
        }
        return IntradayVitalStore(kind: .spo2, repo: IntradayVitalRepository(api: api))
    }

    @Test("A day that was empty in the morning brings its curve when the page comes back")
    func emptyMorningFillsUp() async {
        let pulse = await pulseStore(Answers([0, 4]))
        #expect(await pulse.load(in: zone))
        #expect(!pulse.hasContent)
        #expect(await pulse.load(in: zone))
        #expect(pulse.hasContent)

        let vital = await vitalStore(Answers([0, 4]))
        #expect(await vital.load(in: zone))
        #expect(vital.hidesCard)
        #expect(await vital.load(in: zone))
        #expect(!vital.hidesCard)
        #expect(vital.day?.series.count == 4)
    }

    @Test("A re-read that gets no answer keeps today's curve and is asked again")
    func failedReReadKeepsTheDay() async {
        let pulse = await pulseStore(Answers([3, nil]))
        await pulse.load(in: zone)
        #expect(await pulse.load(in: zone) == false, "it did not arrive, so the next appearance asks again")
        #expect(pulse.day?.series.count == 3)

        let vital = await vitalStore(Answers([3, nil]))
        await vital.load(in: zone)
        #expect(await vital.load(in: zone) == false)
        #expect(vital.day?.series.count == 3)
    }

    @Test("A failed step to another day never leaves today's curve under that day")
    func failedStepDropsTheOtherDay() async {
        let pulse = await pulseStore(Answers([3, nil]))
        await pulse.load(in: zone)
        await pulse.goToPreviousDay(in: zone)
        #expect(pulse.day == nil)
        #expect(pulse.loadFailed)

        let vital = await vitalStore(Answers([3, nil]))
        await vital.load(in: zone)
        await vital.goToPreviousDay(in: zone)
        #expect(vital.day == nil)
        #expect(vital.loadFailed)
    }

    @Test("Today's curve never stands under another day's name while that day is read")
    func curveOfTheOldDayIsNotShownDuringAStep() async {
        let answers = Answers([5, 2])
        let pulse = await pulseStore(answers)
        await pulse.load(in: zone)
        #expect(pulse.dayOnScreen(in: zone)?.series.count == 5)
        await answers.parkNext()
        let zone = zone
        let step = Task { await pulse.goToPreviousDay(in: zone) }
        #expect(await eventually { await answers.isParked })
        #expect(pulse.dayOnScreen(in: zone) == nil)
        #expect(pulse.isLoading)
        await answers.release()
        await step.value
        #expect(pulse.dayOnScreen(in: zone)?.series.count == 2)

        // The same past midnight: the held day is yesterday's by then. A zone
        // half a day on or back stands for the clock here.
        let vital = await vitalStore(Answers([3]))
        let here = IntradayPulseMath.dayKey(in: zone)
        await vital.load(in: zone)
        #expect(vital.dayOnScreen(in: zone)?.series.count == 3)
        let elsewhere = [14, -12].compactMap { TimeZone(secondsFromGMT: $0 * 3600) }
            .first { IntradayPulseMath.dayKey(in: $0) != here }
        if let elsewhere { #expect(vital.dayOnScreen(in: elsewhere) == nil) }
    }

    @Test("Today's answer that arrives after a step back does not land on yesterday")
    func lateAnswerIsDropped() async {
        let answers = Answers([5, 2], parksFirst: true)
        let pulse = await pulseStore(answers)
        let zone = zone
        let first = Task { await pulse.load(in: zone) }
        #expect(await eventually { await answers.isParked })
        await pulse.goToPreviousDay(in: zone)
        #expect(pulse.day?.series.count == 2)
        await answers.release()
        #expect(await first.value == false)
        #expect(pulse.day?.series.count == 2)
        #expect(!pulse.isLoading)
        #expect(pulse.isPinnedToPastDay)
    }

    @Test("A page that lies open over midnight asks for the new day by itself")
    func openPageOverMidnight() async throws {
        let answers = Answers([3])
        let pulse = await pulseStore(answers)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "the test host has no window scene"
        )
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: Color.clear.modifier(IntradayDayLoad(kind: .pulse, vital: .constant(nil))).environment(pulse)
        )
        window.isHidden = false
        window.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        #expect(await eventually { await answers.dates.count == 1 })
        // The page listens from a task of its own, so the turn of the day is
        // announced until it has heard it.
        #expect(await eventually {
            NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
            return await answers.dates.count > 1
        })
    }

    @Test("A read cut off because the page went away says neither empty nor failed")
    func cancelledReadChangesNothing() async {
        let answers = Answers([nil], parksFirst: true)
        let pulse = await pulseStore(answers)
        let zone = zone
        let read = Task { await pulse.load(in: zone) }
        #expect(await eventually { await answers.isParked })
        read.cancel()
        await answers.release()
        #expect(await read.value == false)
        #expect(!pulse.loadFailed)
        #expect(!pulse.hasSettledOnce)
        #expect(!pulse.isLoading)
    }
}
