import Foundation
@testable import HealthLog
import Testing

// Server 1.50, feature `medication.efficacy-result` (#205): every target
// of `GET /api/medications/{id}/efficacy` carries `result`, the before/after
// comparison as one sentence in the reader's language plus its direction. The
// effect card shows that sentence as it comes and words none of its own; a
// 1.49 server, which sends no `result`, reads as it did before.

@Suite("Server 1.50: efficacy result sentence")
struct EfficacyResultContractTests {
    private typealias Target = MedicationEfficacyDTO.Target

    private static let comparable = #"""
    {"present":true,"reason":null,
     "before":{"mean":139,"count":6,"from":"2026-01-19T08:00:00Z","to":"2026-02-23T08:00:00Z"},
     "after":{"mean":131,"count":8,"from":"2026-03-02T08:00:00Z","to":"2026-04-20T08:00:00Z"},
     "delta":{"mean":-8,"pct":-5.8}}
    """#

    private static func short(_ reason: String) -> String {
        #"{"present":false,"reason":"\#(reason)"}"#
    }

    /// One target as the wire carries it. `result` is the raw JSON value of
    /// the field, `nil` leaves the field out (a server before 1.50).
    private static func target(beforeAfter: String = comparable, result: String?) throws -> Target {
        var json = #"{"kind":"metric","key":"BLOOD_PRESSURE_SYS","label":"Systolisch","unit":"mmHg","primary":true,"#
            + #""referenceBand":null,"series":[],"beforeAfter":"# + beforeAfter + #","levelShift":null,"segmented":null"#
        if let result { json += #","result":"# + result }
        json += "}"
        return try JSONDecoder.hlDefault.decode(Target.self, from: Data(json.utf8))
    }

    private static let lowerText = "Seit dem Beginn liegt der Durchschnitt 8 mmHg niedriger."
    private static let lower = #"{"direction":"lower","text":"\#(lowerText)"}"#
    private static let shortText = "Vor dem Beginn gibt es noch nicht genug Messwerte für einen Vergleich."
    private static let null = #"{"direction":null,"text":"\#(shortText)"}"#

    /// Every sentence the app words itself for this block, for a comparison
    /// of 139 to 131 mmHg and a floor of two weeks.
    private static var ownSentences: [String] {
        let reasons = ["insufficient_before", "insufficient_after", "no_start", "no_data", "something_new"]
        let summary = String(
            format: String(localized: "med.wirkung.beforeAfter.summary"),
            MedicationEfficacyComparison.format(139, unit: "mmHg"),
            MedicationEfficacyComparison.format(131, unit: "mmHg"),
            MedicationEfficacyComparison.format(-8, unit: "mmHg")
        )
        return [summary] + reasons.map { MedicationEfficacyComparison.insufficientText(reason: $0, minWeeksPerSide: 2) }
    }

    // MARK: - Decoding

    @Test("result decodes with a direction and with direction null")
    func decodesWithField() throws {
        let lower = try Self.target(result: Self.lower)
        #expect(lower.result == Target.EffectResult(direction: "lower", text: Self.lowerText))
        #expect(lower.resultText == Self.lowerText)

        let short = try Self.target(beforeAfter: Self.short("insufficient_before"), result: Self.null)
        #expect(short.result?.direction == nil)
        #expect(short.resultText == Self.shortText)
    }

    @Test("a server before 1.50 sends no result and the target still decodes")
    func decodesWithoutField() throws {
        let old = try Self.target(result: nil)
        #expect(old.result == nil)
        #expect(old.resultText == nil)
        #expect(old.beforeAfter.isRenderable)
        #expect(try Self.target(result: "null").result == nil)
    }

    @Test("an odd result costs the sentence, never the card")
    func decodesOddShape() throws {
        #expect(try Self.target(result: #""broken""#).resultText == nil)
        #expect(try Self.target(result: #"{"direction":7,"text":["a"]}"#).resultText == nil)
        #expect(try Self.target(result: #"{"direction":"lower","text":"  "}"#).resultText == nil)
        // A direction the app does not know keeps the sentence and draws no sign.
        let later = try Self.target(result: #"{"direction":"sideways","text":"\#(Self.lowerText)"}"#)
        let shown = MedicationEfficacyComparison(target: later, minWeeksPerSide: 2, resultOffered: true)
        #expect(shown.sentence == Self.lowerText)
        #expect(shown.direction == nil)
    }

    // MARK: - With the key

    @Test("with the key the block shows the server's sentence as it comes, and both means")
    func withKey() throws {
        let shown = try MedicationEfficacyComparison(
            target: Self.target(result: Self.lower), minWeeksPerSide: 2, resultOffered: true
        )
        #expect(shown.sentence == Self.lowerText)
        #expect(shown.isServerWorded)
        #expect(shown.direction == .lower)
        #expect(shown.isComparison)
        #expect(shown.means == .init(
            before: MedicationEfficacyComparison.format(139, unit: "mmHg"),
            after: MedicationEfficacyComparison.format(131, unit: "mmHg")
        ))
        #expect(shown.means?.before.contains("139") == true)
        #expect(shown.means?.after.contains("131") == true)
        #expect(shown.counts == String(format: String(localized: "med.wirkung.beforeAfter.counts"), 6, 8))
    }

    @Test("each direction picks its sign", arguments: [
        ("lower", MedicationEfficacyComparison.Direction.lower),
        ("higher", .higher),
        ("unchanged", .unchanged)
    ])
    func directionSign(raw: String, expected: MedicationEfficacyComparison.Direction) throws {
        let target = try Self.target(result: #"{"direction":"\#(raw)","text":"\#(Self.lowerText)"}"#)
        let shown = MedicationEfficacyComparison(target: target, minWeeksPerSide: 2, resultOffered: true)
        #expect(shown.direction == expected)
        #expect(shown.sentence == Self.lowerText)
    }

    @Test("the signs are plain arrows and an equals sign, nothing that judges")
    func neutralSigns() {
        typealias Direction = MedicationEfficacyComparison.Direction
        #expect(Direction.lower.symbolName == "arrow.down")
        #expect(Direction.higher.symbolName == "arrow.up")
        #expect(Direction.unchanged.symbolName == "equal")
    }

    // MARK: - direction null

    @Test(
        "with direction null the server's sentence still shows, without sign and without means",
        arguments: ["insufficient_before", "insufficient_after", "no_start", "no_data"]
    )
    func nullDirection(reason: String) throws {
        let target = try Self.target(beforeAfter: Self.short(reason), result: Self.null)
        let shown = MedicationEfficacyComparison(target: target, minWeeksPerSide: 2, resultOffered: true)
        #expect(shown.sentence == Self.shortText)
        #expect(shown.isServerWorded)
        #expect(shown.direction == nil)
        #expect(shown.means == nil)
        #expect(shown.counts == nil)
        #expect(!shown.isComparison)
    }

    // MARK: - No wording of the app's own with the key

    @Test("with the key none of the app's own sentences appears, whatever the server sent")
    func noOwnWordingWithKey() throws {
        let own = Self.ownSentences
        let cases: [(beforeAfter: String, result: String?)] = [
            (Self.comparable, Self.lower),
            (Self.comparable, nil),
            (Self.comparable, "null"),
            (Self.comparable, #"{"direction":"lower","text":""}"#),
            (Self.short("insufficient_before"), Self.null),
            (Self.short("insufficient_after"), nil),
            (Self.short("no_start"), #"{"direction":null,"text":null}"#),
            (Self.short("no_data"), #""broken""#)
        ]
        for entry in cases {
            let target = try Self.target(beforeAfter: entry.beforeAfter, result: entry.result)
            let shown = MedicationEfficacyComparison(target: target, minWeeksPerSide: 2, resultOffered: true)
            #expect(shown.isServerWorded)
            if let sentence = shown.sentence {
                #expect(!own.contains(sentence))
                #expect(sentence == target.resultText)
            } else {
                // No sentence from the server: the block stays without one.
                #expect(target.resultText == nil)
            }
        }
    }

    // MARK: - Without the key

    @Test("without the key the block reads as before, also when a result is on the wire")
    func withoutKey() throws {
        let summary = try #require(Self.ownSentences.first)
        for result in [Self.lower, nil] {
            let shown = try MedicationEfficacyComparison(
                target: Self.target(result: result), minWeeksPerSide: 2, resultOffered: false
            )
            #expect(shown.sentence == summary)
            #expect(!shown.isServerWorded)
            #expect(shown.direction == nil)
            #expect(shown.means == nil)
            #expect(shown.counts == String(format: String(localized: "med.wirkung.beforeAfter.counts"), 6, 8))
            #expect(shown.isComparison)
        }
    }

    @Test("without the key a short side gets the app's reason", arguments: [
        ("insufficient_before", "med.wirkung.beforeAfter.needBefore"),
        ("insufficient_after", "med.wirkung.beforeAfter.needAfter"),
        ("no_data", "med.wirkung.beforeAfter.needData")
    ])
    func withoutKeyShortSide(reason: String, key: String) throws {
        let target = try Self.target(beforeAfter: Self.short(reason), result: Self.null)
        let shown = MedicationEfficacyComparison(target: target, minWeeksPerSide: 2, resultOffered: false)
        let format = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
        #expect(shown.sentence == String(format: format, 2))
        #expect(shown.sentence != Self.shortText)
        #expect(shown.counts == nil)

        let noStart = try Self.target(beforeAfter: Self.short("no_start"), result: Self.null)
        #expect(
            MedicationEfficacyComparison(target: noStart, minWeeksPerSide: 2, resultOffered: false).sentence
                == String(localized: "med.wirkung.beforeAfter.needStart")
        )
    }

    // MARK: - The key and the copy

    @Test("the key is remembered from /api/version and closed without it")
    func featureKey() {
        #expect(ServerFeatureKey.efficacyResult.rawValue == "medication.efficacy-result")
        let listed = ServerFeatureKeys.joined(["medication.efficacy-result", "day.dose-offset"])
        #expect(ServerFeatureKeys.isOpen(.efficacyResult, in: listed))
        #expect(!ServerFeatureKeys.isOpen(.efficacyResult, in: ServerFeatureKeys.joined(["day.dose-offset"])))
        #expect(!ServerFeatureKeys.isOpen(.efficacyResult, in: nil))
    }

    @Test("the two figure labels exist in all five languages", arguments: [
        "med.wirkung.beforeAfter.meanBefore", "med.wirkung.beforeAfter.meanAfter"
    ])
    func labels(key: String) throws {
        let entry = try CatalogProbe.entry(key)
        for language in ["de", "en", "nl", "ko", "es"] {
            #expect(entry[language]?.isEmpty == false, "\(key) lacks \(language)")
        }
    }
}
