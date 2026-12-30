import Foundation
@testable import HealthLog
import Testing

/// Every batch follows one rule: only a reason the server really refuses with
/// lets a record go. One this build does not know is a record that was not
/// written.
@Suite("Batch answers: an unknown reason holds")
struct BatchReasonAllowlistTests {
    private static func symptoms(_ reasons: [String?]) throws -> HealthKitBatchResponseDTO {
        let entries = reasons.enumerated().map { index, reason in
            #"{"index":\#(index),"status":"skipped"\#(reason.map { #","reason":"\#($0)""# } ?? "")}"#
        }
        let json = """
        {"processed":\(reasons.count),"inserted":0,"updated":0,"duplicates":0,"skipped":[],"entries":[\(entries.joined(separator: ","))]}
        """
        return try JSONDecoder.hlDefault.decode(HealthKitBatchResponseDTO.self, from: Data(json.utf8))
    }

    @Test("symptoms: known refusals are done, the rest is sent again")
    func symptomPage() throws {
        let known = [
            "unsupported_source",
            "unknown_code",
            "value_out_of_range",
            "implausible_timestamp",
            "unstable_external_id",
            "deleted_in_healthlog", "unwritable"
        ]
        #expect(try AppleHealthSymptomAcceptance.unproven(postedCount: known.count, response: Self.symptoms(known)) == nil)
        let open = try AppleHealthSymptomAcceptance.nonterminalIndexes(
            postedCount: 3, response: Self.symptoms(["unknown_code", "deadlock detected", nil])
        )
        #expect(open == [1, 2])
    }

    @Test("workouts, measurements and cycle days hold on a reason they do not know")
    func alreadyStrict() throws {
        #expect(!CycleRepository.isFinalSkip(reason: "deadlock detected"))
        #expect(!CycleRepository.isFinalSkip(reason: nil))
        // What the database refuses for its content is done, for that row alone.
        #expect(try MeasurementBatchAcceptance.classify(postedCount: 1, response: Self.symptoms(["unwritable"])).isCompletelyAccepted)
        let verdict = try MeasurementBatchAcceptance.classify(postedCount: 1, response: Self.symptoms(["deadlock detected"]))
        #expect(!verdict.isCompletelyAccepted)
        let workout = try JSONDecoder.hlDefault.decode(
            WorkoutBatchResponseDTO.Entry.self, from: Data(#"{"index":0,"status":"skipped","reason":"deadlock detected"}"#.utf8)
        )
        #expect(!WorkoutBatchAcceptance.isSettled(workout))
    }

    #if os(iOS)
        @Test("meals: known refusals are done, the rest is sent again")
        func meals() throws {
            let reasons = MealBatchOutcome.finalSkipReasons.sorted() + ["upsert_failed", "deadlock detected"]
            let batch = reasons.map { MealBatchItem.meal(Self.meal($0)) }
            let results = reasons.enumerated().map { #"{"index":\#($0),"status":"skipped","reason":"\#($1)"}"# }
            let response = try JSONDecoder().decode(
                MealBatchResponse.self, from: Data(#"{"meals":[\#(results.joined(separator: ","))],"deletes":[]}"#.utf8)
            )
            let outcome = MealBatchOutcome.classify(response, batch: batch)
            #expect(outcome.skipped == 8)
            #expect(outcome.resend == ["upsert_failed", "deadlock detected"])
        }

        private static func meal(_ id: String) -> MealEntryPayload {
            MealEntryPayload(
                externalId: id, occurredAt: "2026-12-25T12:00:00Z", endedAt: nil, name: nil, mealType: "LUNCH", nutrients: [:]
            )
        }
    #endif
}
