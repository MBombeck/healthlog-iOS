#if canImport(HealthKit) && !SWIFT_PACKAGE
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Testing

    /// **Waist circumference from Apple Health.**
    ///
    /// The server maps `HKQuantityTypeIdentifierWaistCircumference` to
    /// `WAIST_CIRCUMFERENCE` since v1.25.0, with `hkUnit: "m"` and a ×100
    /// conversion to centimetres (`APPLE_HEALTH_TYPE_MAP`,
    /// `src/lib/measurements/apple-health-mapping.ts`, read at v1.43.10). The
    /// app knew the measurement but never read it from Apple Health. It is now
    /// one more server-bound sample type: in the registry, in the read sheet,
    /// on the permission list, sent in metres. Since #374 a waist typed in
    /// HealthLog is written there too.
    @Suite("B5 — waist circumference read from Apple Health")
    struct WaistCircumferenceReadTests {
        private static let identifier = HKQuantityTypeIdentifier.waistCircumference.rawValue

        @Test("waist is a server-bound sample type and is in the read and the write sheet")
        func registryAndSheets() {
            #expect(HealthLogSampleTypeRegistry.contains(Self.identifier))
            #expect(HealthLogSampleTypeRegistry.baseIdentifiers.contains(Self.identifier))
            let read = Set(HealthKitService.defaultReadTypes.map(\.identifier))
            #expect(read.contains(Self.identifier))
            let write = Set(HealthKitService.defaultWriteTypes.map(\.identifier))
            #expect(write.contains(Self.identifier))
        }

        @Test("a waist entry is written once, in metres, with the id that marks it as our own echo (#374)")
        func writtenInMetres() throws {
            let entry = HealthLog.Measurement(
                id: "srv-waist",
                kind: .waistCircumference,
                recordedAt: Date(timeIntervalSince1970: 1_790_000_000),
                value: .scalar(84.5),
                source: .manual
            )
            let samples = HealthKitService.quantitySamples(for: entry, metadata: HealthKitServerMirrorPlanner.metadata(for: entry))
            let sample = try #require(samples.first)
            #expect(samples.count == 1)
            #expect(abs(sample.quantity.doubleValue(for: .meter()) - 0.845) < 0.000_001)
            #expect(sample.metadata?[HKMetadataKeyExternalUUID] as? String == "srv-waist")
            // The read side drops it by that id and this app's source. A test
            // process cannot save a sample as this app, so the source is given.
            let id = sample.metadata?[HKMetadataKeyExternalUUID] as? String
            #expect(HealthKitSampleOwnership.isOwnEcho(externalUUID: id, isFromThisApp: true))
            // Deleting the entry looks for the copy under this type.
            #expect(HealthKitService.copyEdit(removing: entry).typeIdentifiers == [Self.identifier])
        }

        @Test("the person's direction decides about waist as about every other kind")
        func respectsTheDirection() {
            #expect(HealthKitWriteBackPolicy(decisions: [:]).allowsWrite(.waistCircumference))
            #expect(HealthKitWriteBackPolicy.kindByEntryKind["waistCircumference"] == .waistCircumference)
        }

        @Test("a waist sample goes on the wire in metres, as the server's mapping expects")
        func wireUnitIsMetres() throws {
            let sample = HKQuantitySample(
                type: HKQuantityType(.waistCircumference),
                quantity: HKQuantity(unit: .meterUnit(with: .centi), doubleValue: 86),
                start: Date(timeIntervalSince1970: 1_790_000_000),
                end: Date(timeIntervalSince1970: 1_790_000_000)
            )
            let entry = try #require(HealthKitWireConverter.entries(from: sample).first)
            #expect(entry.hkIdentifier == Self.identifier)
            #expect(entry.unit == "m")
            #expect(abs(entry.value - 0.86) < 0.000_001)
        }

        @Test("the permission list names it, and the replay shortcut knows its server type")
        func namedAndMapped() {
            #expect(HealthAccessTypeNaming.localizationKey(for: Self.identifier) != nil)
            #expect(HealthSampleReplayFloor.serverType[Self.identifier] == "WAIST_CIRCUMFERENCE")
            #expect(HealthKitServerTypeGate.serverAccepts(Self.identifier))
        }
    }
#endif
