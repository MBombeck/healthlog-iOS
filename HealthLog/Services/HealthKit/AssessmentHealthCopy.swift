import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

/// One completed PHQ-9 or GAD-7 for Apple Health (#323).
///
/// PHI: holds the answers, so it lives in memory only and is never logged.
struct AssessmentHealthCopy: Sendable, Equatable {
    let instrument: MentalHealthInstrument
    let items: [Int]
    let takenAt: Date
    /// The server's assessment id; the row's own external id while the
    /// check-in still waits to be sent.
    let recordID: String
    /// The client's external id of the check-in, the same before and after it
    /// is sent, so a second save of it adds nothing.
    let externalID: String

    /// `nil` for a questionnaire Apple Health has no type for, and for answers
    /// it would refuse.
    init?(
        instrument: MentalHealthInstrument,
        items: [Int],
        externalID: String,
        assessment: MentalHealthAssessmentDTO?,
        now: Date = .now
    ) {
        guard Self.typeIdentifier(for: instrument) != nil,
              !externalID.isEmpty,
              items.count == instrument.itemCount,
              items.allSatisfy({ (0 ... instrument.itemMax).contains($0) }) else { return nil }
        self.instrument = instrument
        self.items = items
        self.externalID = externalID
        recordID = assessment.flatMap { $0.id.isEmpty ? nil : $0.id } ?? externalID
        // The server's moment, so both places show one time; its clock may
        // run ahead of this phone's.
        takenAt = min(assessment.flatMap { MentalHealthDateFormat.date($0.takenAt) } ?? now, now)
    }

    static func typeIdentifier(for instrument: MentalHealthInstrument) -> String? {
        switch instrument {
        case .phq9: AppleHealthIngestTypes.phq9
        case .gad7: AppleHealthIngestTypes.gad7
        case .who5, .sci: nil
        }
    }
}

/// Writes check-ins into Apple Health. A seam so the store runs without
/// HealthKit in a test.
protocol AssessmentHealthWriting: Sendable {
    /// The system sheet for the two types, sharing only.
    func requestAuthorization() async throws
    /// Whether the person allows at least one of the two.
    func isAllowed() async -> Bool
    func save(_ copy: AssessmentHealthCopy) async throws
}

#if canImport(HealthKit)
    struct AssessmentHealthWriter: AssessmentHealthWriting {
        /// Our own prefix, not the measurement copies' one: deleting this copy
        /// in Apple Health deletes nothing in HealthLog.
        static let syncIdentifierPrefix = "dev.healthlog.assessment/"

        private static var types: Set<HKSampleType> {
            Set(AppleHealthIngestTypes.assessmentIdentifiers.compactMap(AppleHealthIngestHKTypes.sampleType(for:)))
        }

        func requestAuthorization() async throws {
            try await HKHealthStore().requestAuthorization(toShare: Self.types, read: [])
        }

        func isAllowed() async -> Bool {
            await HealthKitBlockingRead.run {
                let store = HKHealthStore()
                return Self.types.contains { store.authorizationStatus(for: $0) == .sharingAuthorized }
            }
        }

        func save(_ copy: AssessmentHealthCopy) async throws {
            guard let sample = Self.sample(for: copy) else { return }
            try await HKHealthStore().save(sample)
        }

        /// The sample with its answers. HealthKit ignores a save whose sync
        /// identifier it already holds, so each check-in appears once.
        static func sample(for copy: AssessmentHealthCopy) -> HKSample? {
            let metadata: [String: Any] = [
                HKMetadataKeyExternalUUID: copy.recordID,
                HKMetadataKeyWasUserEntered: true,
                HKMetadataKeySyncIdentifier: syncIdentifierPrefix + copy.externalID,
                HKMetadataKeySyncVersion: 1,
                HealthKitSampleOwnership.appOriginMetadataKey: HealthKitSampleOwnership.appOriginMetadataValue
            ]
            switch copy.instrument {
            case .phq9:
                let answers = copy.items.compactMap(HKPHQ9Assessment.Answer.init(rawValue:))
                guard answers.count == copy.items.count else { return nil }
                return HKPHQ9Assessment(date: copy.takenAt, answers: answers, metadata: metadata)
            case .gad7:
                let answers = copy.items.compactMap(HKGAD7Assessment.Answer.init(rawValue:))
                guard answers.count == copy.items.count else { return nil }
                return HKGAD7Assessment(date: copy.takenAt, answers: answers, metadata: metadata)
            case .who5, .sci:
                return nil
            }
        }
    }
#endif
