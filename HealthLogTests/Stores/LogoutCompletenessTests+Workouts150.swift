// Sibling of `LogoutCompletenessTests.swift`: the workouts page's 1.50
// vocabulary, summary choice and month figures (#203) leave with the
// account. App-Target-only, so skipped in the SPM-library build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    @MainActor
    extension LogoutCompletenessTests {
        @Test("logout clears the workouts vocabulary, summary choice and month")
        func logoutClearsWorkouts150() async throws {
            let container = try makeContainer(
                keychain: InMemoryKeychain(),
                healthKit: MockHealthKitWriter()
            )
            let store = container.serverStatsStores.workouts
            store.seedServer150ForTesting(
                sports: [WorkoutSportCount(sportType: "running", count: 3)],
                sources: ["GARMIN"],
                layout: WorkoutsSummaryLayout(summary: false, measure: .load),
                month: ActivityCalendarSummary(
                    start: "2026-11-01",
                    available: .init(steps: true, activeMinutes: true, load: true),
                    summary: .init(steps: .init(value: 1000, change: 0.1), activeMinutes: nil, load: nil)
                )
            )
            #expect(store.sports != nil)

            await container.performFullLocalLogout(reason: .userInitiated)

            #expect(store.sports == nil)
            #expect(store.sources == nil)
            #expect(store.summaryLayout == nil)
            #expect(store.monthSummary == nil)
        }
    }
#endif
