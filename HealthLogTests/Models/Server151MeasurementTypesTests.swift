import Foundation
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// **Server 1.51 (#225): five new `MeasurementType` values.**
///
/// Migration 0665 adds `EXTRACELLULAR_WATER` and `INTRACELLULAR_WATER` (kg) and
/// `NERVE_RESPONSE_SCORE` from the Withings Body Scan, and
/// `MODERATE_ACTIVITY_MINUTES` / `VIGOROUS_ACTIVITY_MINUTES` (minutes) from
/// Garmin. Units from `src/lib/measurements/unit-map.ts`, categories from
/// `categories.ts`, names from the web glossary (`metric.extracellularWater`
/// and its siblings), all on `release/v1.51.0`.
///
/// The page below is a 1.51 list answer for an account with Body Scan and
/// Garmin data, plus one type no build knows yet: nothing in it may break the
/// decode of the whole list, and every row must survive.
@Suite("Server 1.51 — Body Scan water and nerve score, Garmin intensity minutes")
struct Server151MeasurementTypesTests {
    static let page = """
    {
      "measurements": [
        { "id": "w1", "type": "WEIGHT", "value": 81.2, "unit": "kg", "measuredAt": "2027-01-03T07:00:00Z", "source": "WITHINGS" },
        { "id": "e1", "type": "EXTRACELLULAR_WATER", "value": 18.4, "unit": "kg", "measuredAt": "2027-01-03T07:00:00Z", "source": "WITHINGS" },
        { "id": "i1", "type": "INTRACELLULAR_WATER", "value": 24.9, "unit": "kg", "measuredAt": "2027-01-03T07:00:00Z", "source": "WITHINGS" },
        { "id": "n1", "type": "NERVE_RESPONSE_SCORE", "value": 63, "unit": "score", "measuredAt": "2027-01-03T07:00:00Z", "source": "WITHINGS" },
        { "id": "m1", "type": "MODERATE_ACTIVITY_MINUTES", "value": 34, "unit": "minutes", "measuredAt": "2027-01-02T00:00:00Z", "source": "GARMIN" },
        { "id": "v1", "type": "VIGOROUS_ACTIVITY_MINUTES", "value": 12, "unit": "minutes", "measuredAt": "2027-01-02T00:00:00Z", "source": "GARMIN" },
        { "id": "x1", "type": "SOME_TYPE_FROM_1_52", "value": 5, "unit": "widgets", "measuredAt": "2027-01-03T07:00:00Z", "source": "SOME_NEW_SOURCE" }
      ],
      "meta": { "total": 7, "limit": 400, "offset": 0 }
    }
    """

    static let expectedKinds: [String: MetricKind] = [
        "w1": .weight,
        "e1": .extracellularWater,
        "i1": .intracellularWater,
        "n1": .nerveResponseScore,
        "m1": .moderateActivityMinutes,
        "v1": .vigorousActivityMinutes,
        "x1": .unknown
    ]

    static let kinds: [MetricKind] = [
        .extracellularWater, .intracellularWater, .nerveResponseScore, .moderateActivityMinutes, .vigorousActivityMinutes
    ]

    @Test("A 1.51 page decodes whole: the five new types on named kinds, an unknown one kept")
    func decodesWholePage() throws {
        let page = try JSONDecoder.hlDefault.decode(MeasurementListWireResponse.self, from: Data(Self.page.utf8))
        #expect(page.measurements.map(\.id) == ["w1", "e1", "i1", "n1", "m1", "v1", "x1"])
        for row in page.measurements {
            let expected = try #require(Self.expectedKinds[row.id])
            let domain = try #require(row.toDomain(), "row \(row.id)")
            #expect(domain.kind == expected, "row \(row.id)")
        }
        let water = try #require(page.measurements.first { $0.id == "e1" }?.toDomain())
        #expect(water.value.primaryComponent == 18.4)
        let minutes = try #require(page.measurements.first { $0.id == "m1" }?.toDomain())
        #expect(minutes.value.primaryComponent == 34)
    }

    @Test("A single 1.51 row decodes on its own, as a POST or GET-by-id answer would")
    func singleRow() throws {
        let json = #"{"id":"n2","type":"NERVE_RESPONSE_SCORE","value":71,"unit":"score","measuredAt":"2027-01-03T07:00:00Z"}"#
        let row = try JSONDecoder.hlDefault.decode(MeasurementWireDTO.self, from: Data(json.utf8))
        #expect(row.type == .nerveResponseScore)
    }

    @Test("Each wire token maps to its kind and back to the kind-scoped type key")
    func wireMapping() {
        let wires: [ServerMeasurementType] = [
            .extracellularWater, .intracellularWater, .nerveResponseScore, .moderateActivityMinutes, .vigorousActivityMinutes
        ]
        let tokens = [
            "EXTRACELLULAR_WATER", "INTRACELLULAR_WATER", "NERVE_RESPONSE_SCORE",
            "MODERATE_ACTIVITY_MINUTES", "VIGOROUS_ACTIVITY_MINUTES"
        ]
        for (index, wire) in wires.enumerated() {
            let kind = Self.kinds[index]
            #expect(wire.rawValue == tokens[index])
            #expect(wire.metricKind == kind)
            #expect(kind.availabilitySummaryKey == tokens[index])
        }
    }

    @Test("Units and decimals follow the server: kg with one decimal, the score and minutes whole")
    func unitsAndFormats() {
        #expect(MetricKind.extracellularWater.unit == "kg")
        #expect(MetricKind.intracellularWater.unit == "kg")
        #expect(MetricKind.nerveResponseScore.unit.isEmpty)
        #expect(MetricKind.moderateActivityMinutes.unit == "min")
        #expect(MetricKind.vigorousActivityMinutes.unit == "min")
        #expect(MetricKind.extracellularWater.descriptor.formatStyle == .decimal1)
        #expect(MetricKind.nerveResponseScore.descriptor.formatStyle == .integer)
        #expect(MetricKind.moderateActivityMinutes.descriptor.formatStyle == .integer)
    }

    @Test(
        "Names read in each language with the web glossary's terms",
        arguments: [
            ("de", ["Extrazelluläres Wasser", "Intrazelluläres Wasser", "Nervenreaktion", "Mäßige Aktivität", "Intensive Aktivität"]),
            ("en", ["Extracellular water", "Intracellular water", "Nerve response score", "Moderate activity", "Vigorous activity"]),
            ("nl", ["Extracellulair water", "Intracellulair water", "Zenuwresponsscore", "Matige activiteit", "Intensieve activiteit"]),
            (
                "es",
                ["Agua extracelular", "Agua intracelular", "Puntuación de respuesta nerviosa", "Actividad moderada", "Actividad intensa"]
            ),
            ("ko", ["세포외 수분", "세포내 수분", "신경 반응 점수", "보통 활동", "격렬한 활동"])
        ]
    )
    func localizedNames(language: String, names: [String]) {
        let locale = Locale(identifier: language)
        for (index, kind) in Self.kinds.enumerated() {
            var title = kind.descriptor.title
            title.locale = locale
            #expect(String(localized: title) == names[index], "\(language) \(kind)")
        }
    }

    @Test("Read-only: no manual range, named, in the server's categories")
    func readOnlySurfaces() {
        for kind in Self.kinds {
            #expect(MeasurementRanges.range(for: kind) == nil, "\(kind)")
            #expect(kind.descriptor.sfSymbol != "questionmark.circle", "\(kind)")
            #expect(kind.descriptor.trendPolarity == .neutral, "\(kind)")
            #expect(MetricKind.selectableCases.contains(kind), "\(kind)")
        }
        let map = CategoryAssignmentMap.bundledFallback
        #expect(map.categoryId(forRawType: "EXTRACELLULAR_WATER") == "body")
        #expect(map.categoryId(forRawType: "INTRACELLULAR_WATER") == "body")
        #expect(map.categoryId(forRawType: "NERVE_RESPONSE_SCORE") == "body")
        #expect(map.categoryId(forRawType: "MODERATE_ACTIVITY_MINUTES") == "activity")
        #expect(map.categoryId(forRawType: "VIGOROUS_ACTIVITY_MINUTES") == "activity")
        // The Garmin minutes are off the server's coach snapshot; the Body Scan values are on it.
        #expect(MetricKind.moderateActivityMinutes.isModelFenced)
        #expect(MetricKind.vigorousActivityMinutes.isModelFenced)
        #expect(!MetricKind.extracellularWater.isModelFenced)
    }
}
