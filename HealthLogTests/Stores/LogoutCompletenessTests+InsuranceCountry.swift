// Sibling of `LogoutCompletenessTests.swift`: the insurance number's country,
// display form and US group number (server 1.50.0) leave with the account.
// App-Target-only, so skipped in the SPM-library build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    @MainActor
    extension LogoutCompletenessTests {
        @Test("logout clears the insurance country, display form and group number")
        func logoutClearsInsuranceCountryFields() async throws {
            let container = try makeContainer(
                keychain: InMemoryKeychain(),
                healthKit: MockHealthKitWriter()
            )
            container.settingsStore.profile = UserProfile(
                username: "anna", displayName: "Anna", dateOfBirth: nil, gender: nil, heightCm: nil,
                locale: "en", timezone: "America/New_York", insuranceNumber: "XZW123",
                insuranceNumberCountry: "US", insuranceGroupNumber: "G-77",
                insuranceNumberDisplay: "XZW123"
            )
            #expect(container.settingsStore.profile?.insuranceGroupNumber == "G-77")

            await container.performFullLocalLogout(reason: .userInitiated)

            let profile = container.settingsStore.profile
            #expect(profile == nil)
            #expect(profile?.insuranceNumberCountry == nil)
            #expect(profile?.insuranceNumberDisplay == nil)
            #expect(profile?.insuranceGroupNumber == nil)
            #expect(container.settingsStore.rejectedProfileFields.isEmpty)
        }
    }
#endif
