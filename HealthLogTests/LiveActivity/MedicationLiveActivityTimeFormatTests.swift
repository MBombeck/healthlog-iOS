#if canImport(ActivityKit)
    import Foundation
    @testable import HealthLog
    import Testing

    /// The relay's content state carries `countdownTarget` in unix seconds, the
    /// app and the direct APNs path in Apple reference-date seconds. An app-started
    /// Activity can receive either; both must land on the same instant.
    @Suite("Live Activity countdownTarget: reference date and unix seconds")
    struct MedicationLiveActivityTimeFormatTests {
        private func decode(_ json: String) throws -> MedicationActivityAttributes.ContentState {
            try JSONDecoder().decode(MedicationActivityAttributes.ContentState.self, from: Data(json.utf8))
        }

        @Test("reference-date seconds decode as before")
        func referenceDate() throws {
            let instant = Date(timeIntervalSinceReferenceDate: 817_102_085)
            let state = try decode(#"{"status":"pending","countdownTarget":817102085}"#)
            #expect(state.countdownTarget == instant)
        }

        @Test("unix seconds from the relay land on the same instant")
        func unixSeconds() throws {
            let instant = Date(timeIntervalSinceReferenceDate: 817_102_085)
            let unix = Int(instant.timeIntervalSince1970)
            let state = try decode(#"{"status":"pending","countdownTarget":\#(unix)}"#)
            #expect(state.countdownTarget == instant)
        }
    }
#endif
