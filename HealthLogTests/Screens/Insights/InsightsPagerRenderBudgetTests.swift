// Hosts the real Insights tab in the test scene; the SPM library build has no
// app scene and no hermetic fixtures.
#if !SWIFT_PACKAGE && canImport(UIKit) && DEBUG

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing

    /// **A page change runs no page that is already built (#204).**
    ///
    /// Paging in Insights stuttered again in 1.7 (328) after the Q2 fix of
    /// 1.6 had made it smooth: a metric page read whether it is the active
    /// one in its own body, so every landing ran the whole body, every chart
    /// included, of the page that was left and of the page that came. The
    /// activation belongs to small modifiers (``InsightsPageScrollReset``,
    /// ``InsightsForegroundReload``, the pinned head), never to the page.
    ///
    /// The real ``InsightsContainerScreen`` on the ``ScreenBudgetRig``: every
    /// page of the walk is visited twice, so it and its neighbours are built
    /// and their data is there. Then each change between two of them, the
    /// way a settled swipe or a pill tap lands, may run no body of a metric
    /// page and none of the overview (``InsightsRenderCounter``).
    @MainActor
    @Suite("Insights page changes run no built page", .serialized, .mockURLSession)
    struct InsightsPagerRenderBudgetTests {
        /// How long the walk is repeated until one round runs no page.
        ///
        /// A span of time, not a number of rounds: what the warm-up waits
        /// for is background work of SwiftUI (see the test), and how many
        /// rounds fit before it is done depends on how busy the machine is.
        /// Eight fixed rounds were used up to the seventh on one release
        /// run and were not enough on the next, under a load of 45 and more.
        static let warmUpLimit: Duration = .seconds(180)

        /// Walks `walk` until one whole round runs no page, at most
        /// ``warmUpLimit`` long and at least twice. The first test says why.
        static func warmUp(_ rig: ScreenBudgetRig, walk: [MetricKind]) async throws -> WarmUp {
            let router = rig.container.appRouter
            var builtAPage = false
            var quietRound = false
            var rounds = 0
            let clock = ContinuousClock()
            let warmUpEnds = clock.now.advanced(by: Self.warmUpLimit)
            while !quietRound, rounds < 2 || clock.now < warmUpEnds {
                // The container mirrors the Health history once per account,
                // in the background, and asks the server for the history
                // while it does. A round counts only once that is over. Its
                // end used to run every built page (the run-once marker it
                // writes to the user defaults reached each page's
                // `@AppStorage`); `historyMirrorEndRunsNoBuiltPage` holds
                // that it no longer does.
                await rig.container.measurementsStore.historicalBackfillTask?.value
                rounds += 1
                let round = rounds
                var ran: [String: Int] = [:]
                for kind in walk {
                    rig.renderCounter.reset()
                    _ = try await rig.measure("warm \(round) \(kind.rawValue)") { router.selectInsightsMetric(kind) }
                    ran.merge(rig.renderCounter.counts) { $0 + $1 }
                }
                builtAPage = builtAPage || ran.keys.contains { $0.hasPrefix("metric.") }
                quietRound = round > 1 && ran.isEmpty
            }
            return WarmUp(builtAPage: builtAPage, quietRound: quietRound, rounds: rounds)
        }

        /// How the warm-up ended.
        struct WarmUp {
            let builtAPage: Bool
            let quietRound: Bool
            let rounds: Int
        }

        @Test("changing between built pages runs neither the page left nor the page shown")
        func pageChangeRunsNoBuiltPage() async throws {
            let rig = try await ScreenBudgetRig { InsightsContainerScreen() }
            defer { rig.tearDown() }
            let router = rig.container.appRouter
            _ = try await rig.measureOpen()
            let walk: [MetricKind] = [.bloodPressure, .pulse, .sleep, .weight]
            // Build every page of the walk and its neighbours, let their data
            // arrive, and walk on until one whole round runs no page.
            //
            // A fixed two rounds were not enough on every run. SwiftUI
            // compares a page with its last value only once it has worked
            // out how to compare that type, and it does that in the
            // background (`AG::LayoutDescriptor::make_layout` on a utility
            // queue). Until then every run of the container counts as a
            // change and runs the page: `_printChanges` reports `@self
            // changed` for a page whose `==` says it is the same. On a cold
            // test process that lasted into the measured walk now and then
            // (counts of 3, 3, 1, 0, 0 along the walk). So the walk warms up
            // first, and only what comes after the first quiet round is
            // measured. The warm-up ends by the clock (`warmUpLimit`). A page
            // that really runs on every change never goes quiet and fails
            // right here.
            let warm = try await Self.warmUp(rig, walk: walk)
            let rounds = warm.rounds
            #expect(warm.builtAPage, "no metric page was built: the pager was not reached")
            #expect(warm.quietRound, "after \(rounds) rounds in \(Self.warmUpLimit) a page change still runs built pages")

            var report: [String] = []
            for kind in walk + [walk[0]] {
                rig.renderCounter.reset()
                _ = try await rig.measure("to \(kind.rawValue)") { router.selectInsightsMetric(kind) }
                let counts = rig.renderCounter.counts
                report.append("\(kind.rawValue): \(counts.sorted { $0.key < $1.key })")
                #expect(counts.isEmpty, "the change to \(kind.rawValue) ran built pages: \(counts)")
            }
            print("INSIGHTS-RENDER warm rounds \(rounds) | \(report.joined(separator: " | "))")
        }

        /// **The end of the Health history mirror runs no built page.**
        ///
        /// The container mirrors the server's history into Apple Health once
        /// per account, in the background
        /// (`MeasurementsStore.historicalBackfillTask`). In the walk above the
        /// end of that pass fell together with a round in which every built
        /// page ran three times. The pass changes no reading the pages show:
        /// it reads the history and writes to Apple Health. So its end may
        /// run no page, and neither may what it leaves behind, one entry in
        /// the user defaults (the run-once marker). Measured red on 28 Nov:
        /// that one write, like any write to the user defaults, ran every
        /// built metric page once, through the page's `@AppStorage` with a
        /// dotted key. The page now reads ``ObservedDefaultsString``.
        ///
        /// The pages are built and quiet first. Then, each for itself: a
        /// write to the user defaults that concerns no page, and the whole
        /// pass once more (marker removed, so it is due again).
        @Test("the end of the Health history mirror runs no built page")
        func historyMirrorEndRunsNoBuiltPage() async throws {
            let rig = try await ScreenBudgetRig { InsightsContainerScreen() }
            defer { rig.tearDown() }
            let store = rig.container.measurementsStore
            _ = try await rig.measureOpen()
            let walk: [MetricKind] = [.bloodPressure, .pulse, .sleep, .weight]
            let warm = try await Self.warmUp(rig, walk: walk)
            #expect(warm.builtAPage, "no metric page was built: the pager was not reached")
            try #require(warm.quietRound, "the pages never went quiet: nothing can be measured")

            // Standing still runs nothing: the measure itself is quiet.
            rig.renderCounter.reset()
            _ = try await rig.measure("stand still") {}
            let still = rig.renderCounter.counts
            #expect(still.isEmpty, "the pages run while nothing happens: \(still)")

            // 1. A user-defaults entry no page reads.
            let probeKey = "hl.tests.insightsRenderBudget.unrelated"
            defer { UserDefaults.standard.removeObject(forKey: probeKey) }
            rig.renderCounter.reset()
            _ = try await rig.measure("unrelated defaults write") {
                UserDefaults.standard.set(UUID().uuidString, forKey: probeKey)
            }
            let afterDefaultsWrite = rig.renderCounter.counts
            #expect(
                afterDefaultsWrite.isEmpty,
                "a user-defaults write no page reads ran built pages: \(afterDefaultsWrite)"
            )

            // 2. The whole pass once more, to its end.
            let healthKit = try #require(store.healthKit, "the rig has no Health writer: the pass cannot run")
            for key in UserDefaults.standard.dictionaryRepresentation().keys
                where key.hasPrefix("hl.healthkit.historicalBackfill.v.")
            {
                UserDefaults.standard.removeObject(forKey: key)
            }
            _ = try await rig.measure("marker removed") {}
            rig.renderCounter.reset()
            store.runHistoricalHealthKitBackfillIfNeeded(healthKit: healthKit)
            let pass = try #require(store.historicalBackfillTask, "the pass did not start: the test proves nothing")
            await pass.value
            _ = try await rig.measure("after the history mirror") {}
            let afterMirror = rig.renderCounter.counts
            let markerWritten = UserDefaults.standard.dictionaryRepresentation().keys
                .contains { $0.hasPrefix("hl.healthkit.historicalBackfill.v.") }
            #expect(markerWritten, "the pass did not complete: its end was not measured")
            print(
                "INSIGHTS-RENDER mirror end | still \(still) | defaults \(afterDefaultsWrite.sorted { $0.key < $1.key })"
                    + " | mirror \(afterMirror.sorted { $0.key < $1.key })"
            )
            #expect(afterMirror.isEmpty, "the end of the history mirror ran built pages: \(afterMirror)")
        }

        /// A jump to a page far from the one on screen builds that page and
        /// its neighbours, none of the pages on the way.
        @Test("a jump across the pager builds the target and its neighbours only")
        func farJumpBuildsNoPageOnTheWay() async throws {
            let rig = try await ScreenBudgetRig { InsightsContainerScreen() }
            defer { rig.tearDown() }
            _ = try await rig.measureOpen()
            rig.renderCounter.reset()
            _ = try await rig.measure("jump to sleep") { rig.container.appRouter.selectInsightsMetric(.sleep) }
            let built = rig.renderCounter.counts.keys.filter { $0.hasPrefix("metric.") }
            print("INSIGHTS-RENDER jump \(built.sorted())")
            #expect(built.contains("metric.sleep"), "the target page was not built: \(built)")
            #expect(built.count <= 3, "the jump built pages on the way: \(built.sorted())")
        }

        /// Two suites host the Insights tab side by side. With one static
        /// table for the process, the pages one host ran were counted against
        /// the other host's page change, and this guard failed now and then
        /// for a change that ran nothing. Each host counts for itself.
        @Test("a second host rendering at the same time is not counted")
        func hostsCountForThemselves() async throws {
            let quiet = try await ScreenBudgetRig { InsightsContainerScreen() }
            defer { quiet.tearDown() }
            _ = try await quiet.measureOpen()
            let busy = try await ScreenBudgetRig { InsightsContainerScreen() }
            defer { busy.tearDown() }
            _ = try await busy.measureOpen()

            quiet.renderCounter.reset()
            busy.renderCounter.reset()
            // The busy host builds a page; the quiet one does nothing.
            _ = try await busy.measure("busy to pulse") { busy.container.appRouter.selectInsightsMetric(.pulse) }
            #expect(
                busy.renderCounter.counts.keys.contains { $0.hasPrefix("metric.") },
                "the busy host built no page: the test proves nothing"
            )
            #expect(
                quiet.renderCounter.counts.isEmpty,
                "the quiet host counted the other host's pages: \(quiet.renderCounter.counts)"
            )
        }

        /// The page that was left goes back to its top only when it is not
        /// there: the write alone runs the whole page.
        @Test("a page left at its top is not sent to its top again")
        func scrollResetOnlyAwayFromTheTop() {
            #expect(InsightsPageScrollReset.isAtTop(ScrollPosition(edge: .top)))
            #expect(!InsightsPageScrollReset.isAtTop(ScrollPosition(edge: .bottom)))
            #expect(!InsightsPageScrollReset.isAtTop(ScrollPosition(y: 400)))
        }
    }

#endif
