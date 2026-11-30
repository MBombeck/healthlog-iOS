// Sibling of `LogoutCompletenessTests.swift`: the "Später" holds of "To do
// today" (28 Nov 2026). App-Target-only, so skipped in the SPM-library build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    // MARK: - To do today: holds cleared on logout

    @MainActor
    extension LogoutCompletenessTests {
        /// A row put off on Home says which of the person's things are due
        /// (a dose, a check-up). The holds sit in the user defaults so they
        /// outlive a restart; the next account on the device must not
        /// inherit them.
        @Test("logout clears the To do today holds, in memory and in the user defaults")
        func logoutClearsToDoHolds() async throws {
            let container = try makeContainer(
                keychain: InMemoryKeychain(),
                healthKit: MockHealthKitWriter()
            )
            let store = container.serverStatsStores.dailyDigest
            store.snoozeToDo(key: "fact:Medikamente", until: .now.addingTimeInterval(3600))
            #expect(UserDefaults.standard.object(forKey: DailyDigestStore.toDoHoldsKey) != nil)

            await container.performFullLocalLogout(reason: .userInitiated)

            #expect(store.toDoHolds.isEmpty)
            #expect(UserDefaults.standard.object(forKey: DailyDigestStore.toDoHoldsKey) == nil)
        }
    }

#endif // !SWIFT_PACKAGE
