import Foundation
import Testing
#if canImport(HealthKit)
    import HealthKit
#endif
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// #295 and #296: what a row says about its origin and about the meal.
@Suite("Origin and meal time of Apple Health rows (#295, #296)")
struct HealthKitSampleDetailsTests {
    @Test("the id of the device never leaves with the bundle id", arguments: [
        ("com.apple.health.3F2504E0-4F89-11D3-9A0C-0305E82C3301", "com.apple.health"),
        ("com.apple.health.3f2504e0-4f89-11d3-9a0c-0305e82c3301", "com.apple.health"),
        ("com.apple.Health", "com.apple.Health"),
        ("com.withings.wiScaleNG", "com.withings.wiScaleNG"),
        (" com.example.app ", "com.example.app")
    ])
    func bundle(raw: String, expected: String) {
        #expect(HealthKitSampleDetails.bundleID(raw) == expected)
    }

    @Test("a bundle id that names nothing is left out")
    func emptyBundle() {
        #expect(HealthKitSampleDetails.bundleID(nil) == nil)
        #expect(HealthKitSampleDetails.bundleID("  ") == nil)
        #expect(HealthKitSampleDetails.bundleID("3F2504E0-4F89-11D3-9A0C-0305E82C3301") == nil)
        #expect(HealthKitSampleDetails.bundleID(String(repeating: "a", count: 121)) == nil)
    }

    @Test("maker and model fit the server's column, whatever the app wrote")
    func deviceText() {
        #expect(HealthKitSampleDetails.deviceText(" Body\n  Scan ") == "Body Scan")
        #expect(HealthKitSampleDetails.deviceText("") == nil)
        #expect(HealthKitSampleDetails.deviceText(nil) == nil)
        #expect(HealthKitSampleDetails.deviceText(String(repeating: "x", count: 500))?.count == 120)
        #expect(HealthKitSampleDetails.deviceText(String(repeating: "\u{1F44D}", count: 100))?.utf16.count == 120)
    }

    @Test("typed is typed, a device is a device, everything else says nothing")
    func method() {
        let weight = "HKQuantityTypeIdentifierBodyMass"
        #expect(HealthKitSampleDetails.recordingMethod(typeIdentifier: weight, wasUserEntered: true, hasDevice: true) == .manual)
        #expect(HealthKitSampleDetails.recordingMethod(typeIdentifier: weight, wasUserEntered: false, hasDevice: true) == .automatic)
        #expect(HealthKitSampleDetails.recordingMethod(typeIdentifier: weight, wasUserEntered: nil, hasDevice: true) == .automatic)
        #expect(HealthKitSampleDetails.recordingMethod(typeIdentifier: weight, wasUserEntered: nil, hasDevice: false) == nil)
        let pulse = "HKQuantityTypeIdentifierHeartRate"
        #expect(HealthKitSampleDetails.recordingMethod(typeIdentifier: pulse, wasUserEntered: nil, hasDevice: true) == nil)
        #expect(HealthKitSampleDetails.recordingMethod(typeIdentifier: pulse, wasUserEntered: true, hasDevice: false) == .manual)
    }

    @Test("Apple's two meal times, nothing for any other number")
    func mealTime() {
        #expect(HealthKitSampleDetails.mealTime(rawValue: 1) == .preprandial)
        #expect(HealthKitSampleDetails.mealTime(rawValue: 2) == .postprandial)
        #expect(HealthKitSampleDetails.mealTime(rawValue: nil) == nil)
        #expect(HealthKitSampleDetails.mealTime(rawValue: 0) == nil)
        #expect(HealthKitSampleDetails.mealTime(rawValue: 7) == nil)
    }

    private static func row() -> HealthKitBatchEntryDTO {
        HealthKitBatchEntryDTO(
            hkIdentifier: "HKDataTypeStateOfMind",
            value: 1,
            unit: "count",
            startDate: Date(timeIntervalSince1970: 1_790_000_000),
            endDate: Date(timeIntervalSince1970: 1_790_000_000),
            externalId: "row"
        )
    }

    @Test("the keys on the wire, and none of them on a row without")
    func wireNames() throws {
        let plain = try #require(String(bytes: JSONEncoder.hlBatch.encode(Self.row()), encoding: .utf8))
        for key in ["sourceBundleId", "sourceName", "deviceManufacturer", "deviceModel", "recordingMethod", "glucoseMealTime"] {
            #expect(!plain.contains(key))
        }
        var row = Self.row()
        row.sourceBundleId = "com.withings.wiScaleNG"
        row.deviceManufacturer = "Withings"
        row.deviceModel = "Body+"
        row.recordingMethod = .automatic
        row.glucoseMealTime = .preprandial
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder.hlBatch.encode(row)) as? [String: Any])
        #expect(json["sourceBundleId"] as? String == "com.withings.wiScaleNG")
        #expect(json["deviceManufacturer"] as? String == "Withings")
        #expect(json["deviceModel"] as? String == "Body+")
        #expect(json["recordingMethod"] as? String == "AUTOMATIC")
        #expect(json["glucoseMealTime"] as? String == "preprandial")
        #expect(json["sourceName"] == nil)
    }

    @Test("no copy of a row and no way through the outbox loses a field")
    func copiesKeepEverything() throws {
        var row = Self.row()
        row.sourceBundleId = "com.apple.health"
        row.recordingMethod = .manual
        row.glucoseMealTime = .postprandial
        let stamp = Date(timeIntervalSince1970: 1_790_000_100)
        let copy = row.withTimeZone("Europe/Berlin").withComputedAt(stamp).withServerWireName()
        #expect(copy.hkIdentifier == "HKDataTypeIdentifierStateOfMind")
        #expect(copy.sourceBundleId == "com.apple.health")
        #expect(copy.recordingMethod == .manual)
        #expect(copy.glucoseMealTime == .postprandial)
        #expect(copy.timeZone == "Europe/Berlin")
        #expect(copy.computedAt == stamp)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(HealthKitBatchEntryDTO.self, from: JSONEncoder.hlBatch.encode(copy)) == copy)
    }

    #if canImport(HealthKit) && !SWIFT_PACKAGE
        private static func defaults(_ capabilities: [String]) throws -> UserDefaults {
            let defaults = try #require(UserDefaults(suiteName: "details-\(UUID().uuidString)"))
            defaults.set(capabilities, forKey: KnownServerVersion.capabilitiesDefaultsKey)
            return defaults
        }

        private static func glucose(_ metadata: [String: Any]) -> HKQuantitySample {
            let now = Date.now
            return HKQuantitySample(
                type: HKQuantityType(.bloodGlucose),
                quantity: HKQuantity(unit: HKUnit(from: "mg/dL"), doubleValue: 104),
                start: now,
                end: now,
                device: HKDevice(
                    name: "Robins OneTouch",
                    manufacturer: "LifeScan",
                    model: "Verio",
                    hardwareVersion: nil,
                    firmwareVersion: nil,
                    softwareVersion: nil,
                    localIdentifier: nil,
                    udiDeviceIdentifier: nil
                ),
                metadata: metadata
            )
        }

        @Test("each field needs its own key, and the device's name is never sent")
        func sampleRows() throws {
            let sample = Self.glucose([
                HKMetadataKeyBloodGlucoseMealTime: HKBloodGlucoseMealTime.postprandial.rawValue,
                HKMetadataKeyWasUserEntered: true
            ])
            let plain = HealthKitWireConverter.unstampedEntries(from: sample)

            let old = try HealthKitSampleDetails.stamp(plain, from: sample, defaults: Self.defaults([]))
            #expect(old == plain)

            let both = try #require(try HealthKitSampleDetails.stamp(
                plain,
                from: sample,
                defaults: Self.defaults([HealthKitSampleDetails.originCapability, HealthKitSampleDetails.mealTimeCapability])
            ).first)
            #expect(both.deviceManufacturer == "LifeScan")
            #expect(both.deviceModel == "Verio")
            #expect(both.recordingMethod == .manual)
            #expect(both.glucoseMealTime == .postprandial)
            let text = try #require(String(bytes: JSONEncoder.hlBatch.encode(both), encoding: .utf8))
            #expect(!text.contains("Robins"))

            let mealOnly = try #require(try HealthKitSampleDetails.stamp(
                plain,
                from: sample,
                defaults: Self.defaults([HealthKitSampleDetails.mealTimeCapability])
            ).first)
            #expect(mealOnly.glucoseMealTime == .postprandial)
            #expect(mealOnly.sourceBundleId == nil)
            #expect(mealOnly.recordingMethod == nil)
        }

        @Test("a glucose value takes its context to Apple Health where Apple has a word", arguments: [
            (GlucoseContext.fasting, HKBloodGlucoseMealTime.preprandial.rawValue),
            (.afterMeal, HKBloodGlucoseMealTime.postprandial.rawValue)
        ])
        func writtenContext(context: GlucoseContext, expected: Int) throws {
            let sample = try #require(Self.written(context))
            #expect((sample.metadata?[HKMetadataKeyBloodGlucoseMealTime] as? NSNumber)?.intValue == expected)
            #expect(sample.metadata?[HKMetadataKeyExternalUUID] as? String == "m-1")
        }

        @Test("no word, no meal time", arguments: [GlucoseContext.random, .bedtime, nil])
        func writtenWithoutContext(context: GlucoseContext?) throws {
            let sample = try #require(Self.written(context))
            #expect(sample.metadata?[HKMetadataKeyBloodGlucoseMealTime] == nil)
        }

        private static func written(_ context: GlucoseContext?) -> HKQuantitySample? {
            let measurement = Measurement(
                id: "m-1",
                kind: .glucose,
                recordedAt: Date(timeIntervalSince1970: 1_790_000_000),
                value: .scalar(104),
                note: nil,
                source: .manual,
                externalUUID: nil,
                glucoseContext: context
            )
            return HealthKitService.quantitySamples(
                for: measurement,
                metadata: [HKMetadataKeyExternalUUID: measurement.id]
            ).first
        }
    #endif
}
