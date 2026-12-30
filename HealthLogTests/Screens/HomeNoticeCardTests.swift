// App-target symbols aren't in the SPM library; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing
    import UIKit

    /// **#250**: every notice of the start page is the same row, with a
    /// title, a line and compact buttons whose labels fit.
    @MainActor
    @Suite("The start page's notices")
    struct HomeNoticeCardTests {
        private static let date = Date(timeIntervalSince1970: 1_798_000_000)

        /// What guards something or asks for a consent: it stays until its
        /// reason is gone or it is answered. A notice moves into or out of
        /// this list only on purpose (#250).
        private static var standing: [DailyAsk] {
            var degraded = RelayCapability()
            degraded.state = .degraded
            degraded.since = date
            return [
                MfaEnrollmentGraceCard.required(since: date),
                MfaEnrollmentGraceCard.required(since: nil),
                PushRelayQuestionCard.ask(notOnThisDevice: false),
                PushRelayQuestionCard.ask(notOnThisDevice: true),
                PushRelayConsentChangedCard.ask,
                PushRelayCopy.degraded(capability: RelayCapability()),
                PushRelayCopy.degraded(capability: degraded, now: date.addingTimeInterval(60)),
                PushDeviceSignedInElsewhereNotice.ask,
                RetiredCuffNoticeCard.question(about: cuffReadings(1), units: .standard),
                RetiredCuffNoticeCard.question(about: cuffReadings(5), units: .standard),
                RetiredCuffNoticeCard.whoseQuestion(),
                UnsentEntriesNoticeCard.ask(count: 1)
            ]
        }

        private static func cuffReadings(_ count: Int) -> [RetiredCuffReading] {
            (0 ..< count).map { index in
                RetiredCuffReading(
                    id: UUID(),
                    systolic: 120 + Double(index),
                    diastolic: 80,
                    pulse: nil,
                    recordedAt: date.addingTimeInterval(Double(index) * 86400)
                )
            }
        }

        /// What a swipe puts away.
        private static var hideable: [DailyAsk] {
            [
                HealthKitConnectBanner.ask(for: .notRequested),
                HealthKitConnectBanner.ask(for: .partiallyGranted(missing: ["a"])),
                HealthKitConnectBanner.ask(for: .denied),
                MfaEnrollmentGraceCard.grace(until: date),
                RetiredCuffNoticeCard.ask(handedOver: false, offersPath: true),
                RetiredCuffNoticeCard.ask(handedOver: true, offersPath: true),
                RetiredCuffNoticeCard.ask(handedOver: false, offersPath: false),
                PushRelayOperatorCard.ask,
                PushRelayRefusedActionCard.ask(.dose),
                PushRelayRefusedActionCard.ask(.snooze),
                PushRelayRefusedActionCard.ask(.other),
                ModuleOffBanner.ask(.init(module: .mood, sequence: 1), reason: nil, offersModuleSettings: true),
                ModuleOffBanner.ask(.init(module: .mood, sequence: 1), reason: "x", offersModuleSettings: false)
            ]
        }

        private static var notices: [DailyAsk] {
            standing + hideable
        }

        /// The two the app words with a "later" of its own: a row of the ask
        /// card that the swipe puts off as its button does.
        private static var asksWithLater: [DailyAsk] {
            [
                HealthKitNewReadTypesCard.ask(for: HealthKitServer144Types.lateReadIdentifiers),
                SessionEndingNoticeCard.ask(endsAt: Date(timeIntervalSince1970: 1_798_000_000))
            ]
        }

        /// The keys the notices put on their buttons.
        nonisolated static let labelKeys = [
            "daily.action.ok", "daily.action.open", "daily.action.reconnectShort", "daily.action.setUp",
            "daily.action.signIn", "daily.action.viewMilestone", "healthkit.newTypes.continue",
            "admin.pushRelay.question.no", "daily.action.later", "healthkit.newTypes.notNow",
            "daily.action.save", "daily.action.discard"
        ]

        @Test("what guards something stays, everything else goes with a swipe")
        func whatMayBePutAway() {
            for ask in Self.standing {
                #expect(!ask.mayBePutAway, "\(ask.kind) can be swiped away")
            }
            for ask in Self.hideable {
                #expect(ask.mayBePutAway, "\(ask.kind) cannot be put away")
            }
        }

        @Test("VoiceOver hears \"To do today\" over today's asks only")
        func groupName() {
            #expect(TodayAsksGroup.asks.name == "daily.morning.toDo")
            #expect(TodayAsksGroup.asks.identifier == "dashboard.asks")
            #expect(TodayAsksGroup.notice.name == nil)
            #expect(TodayAsksGroup.notice.identifier != TodayAsksGroup.asks.identifier)
        }

        @Test("a device that came from a backup says so on the card, before the person answers")
        func notOnThisDevice() {
            #expect(PushRelayQuestionCard.ask(notOnThisDevice: true).body == String(localized: "pushRelay.question.notOnThisDevice"))
            #expect(PushRelayQuestionCard.ask(notOnThisDevice: false).body == String(localized: "pushRelay.question.body"))
        }

        @Test("a title and a line of its own, at most two sentences, and only known labels")
        func content() {
            for ask in Self.notices + Self.asksWithLater {
                #expect(!ask.title.isEmpty && !ask.title.contains(".body"), "\(ask.kind)")
                #expect(ask.body?.isEmpty == false, "\(ask.kind)")
                #expect(ask.body != ask.title, "\(ask.kind)")
                #expect(Self.sentences(in: ask.body ?? "") <= 2, "\(ask.kind): \(ask.body ?? "")")
                #expect(ask.actions.count <= 2)
                #expect(ask.actions.allSatisfy { Self.labelKeys.contains($0.labelKey) }, "\(ask.kind)")
            }
        }

        /// Ends of sentences; the point of a day ("22. Dezember") is none.
        private static func sentences(in text: String) -> Int {
            text.matches(of: /[^\s.!?]+[.!?](?=\s|$)/).count { match in
                match.output.dropLast().count > 2 || !match.output.dropLast().allSatisfy(\.isNumber)
            }
        }

        @Test("a notice is never drawn as a safety ask and never answers a server's later")
        func noServerActions() {
            for ask in Self.notices {
                #expect(!TodayAsksPresentation.isSafety(ask))
                #expect(TodayAskRoute.laterAction(of: ask) == nil)
            }
            for ask in Self.asksWithLater {
                #expect(!TodayAsksPresentation.isSafety(ask))
                #expect(TodayAskRoute.laterAction(of: ask) != nil)
            }
        }

        @Test("the question of the removed pairing shows the newest three readings and counts the rest (#316)")
        func cuffQuestion() throws {
            let line = try #require(RetiredCuffNoticeCard.question(about: Self.cuffReadings(5), units: .standard).body)
            #expect(["124/80", "123/80", "122/80", "+2"].allSatisfy(line.contains))
            #expect(!line.contains("121/80"))
            let one = try #require(RetiredCuffNoticeCard.question(about: Self.cuffReadings(1), units: .standard).body)
            #expect(one.contains("120/80") && !one.contains("+"))
        }

        @Test("an account that may not be the one is shown no value, time or number")
        func whoseMonitor() {
            let ask = RetiredCuffNoticeCard.whoseQuestion()
            #expect((ask.title + (ask.body ?? "")).allSatisfy { !$0.isNumber })
        }

        @Test("the second button runs its own action")
        func secondaryIntent() {
            let question = PushRelayQuestionCard.ask(notOnThisDevice: false)
            #expect(question.secondaryAction?.intent == DailyAsk.noticeSecondaryIntent)
            #expect(question.primaryAction?.intent != DailyAsk.noticeSecondaryIntent)
            // The notice about late doses only informs.
            #expect(PushRelayCopy.degraded(capability: RelayCapability()).actions.isEmpty)
        }

        @Test("every label fits the fixed button, unshrunk", arguments: ["de", "en", "nl", "es", "ko", "ru", "zh-Hans"])
        func labelsFit(language: String) throws {
            let traits = UITraitCollection(preferredContentSizeCategory: .large)
            let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
            let font = UIFont.systemFont(ofSize: caption.pointSize, weight: .semibold)
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"), "no \(language) catalog")
            let bundle = try #require(Bundle(path: path))
            for key in Self.labelKeys {
                let label = bundle.localizedString(forKey: key, value: nil, table: nil)
                #expect(label != key, "\(key) is missing in \(language)")
                let width = (label as NSString).size(withAttributes: [.font: font]).width
                #expect(HLCompactActionPair.labelFits(width: width), "\(language): \(label) is \(width) pt")
            }
        }
    }

#endif
