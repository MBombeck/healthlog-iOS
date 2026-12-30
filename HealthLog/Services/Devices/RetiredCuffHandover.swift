import Foundation
import Observation

/// **The update path of the removed Bluetooth pairing** (#316).
///
/// The database of the pairing says which readings the monitor sent, not what
/// became of them. The package deleted a confirmed or discarded reading
/// without saving, and when the answer came within seconds of the reading, the
/// row stayed on disk. So nothing here is taken over unasked:
///
/// 1. A reading that HealthLog, its queue or Apple Health already has was
///    confirmed. It counts as settled (``unsettled(_:kept:)``).
/// 2. What is left was never answered or was discarded, perhaps because it was
///    a guest's. ``RetiredCuffNoticeCard`` shows the values and asks once.
/// 3. The database stays until every reading is settled or the question is
///    answered, so nothing is lost before that.
enum RetiredCuffHandover {
    /// Set by the package on the first pairing and never cleared by it. It
    /// decides who sees ``RetiredCuffNoticeCard``; closing the card clears it.
    static let everPairedKey = "edu.stanford.spezi.SpeziDevices.ever-paired-once"
    /// Readings were taken over, so the card says that they are saved.
    static let handedOverKey = "retiredCuffReadingsHandedOver"
    /// Starts every id the pairing gave a reading: `omron-bpm:<reading>:sys`.
    static let idPrefix = "omron-bpm"

    /// Which readings still need an answer, oldest first. The files go when
    /// there is none. Empty as well while the record cannot be read (offline,
    /// locked device): the files stay and the next launch looks again.
    ///
    /// - Parameter kept: the blood pressure of a time span, one list for each
    ///   place that holds readings.
    static func openReadings(
        in directory: URL,
        kept: @Sendable (ClosedRange<Date>) async throws -> [[Measurement]]
    ) async -> [RetiredCuffReading] {
        do {
            let waiting = try RetiredCuffStore.waitingReadings(in: directory)
            let times = waiting.map(\.recordedAt)
            var open: [RetiredCuffReading] = []
            if let first = times.min(), let last = times.max() {
                let span = first.addingTimeInterval(-sameReading) ... last.addingTimeInterval(sameReading)
                open = try await unsettled(waiting, kept: kept(span))
            }
            if open.isEmpty { RetiredCuffStore.removeFiles(in: directory) }
            return open
        } catch {
            HLLog.outbox.error("monitor readings of the removed pairing stay on the device until the next launch")
            return []
        }
    }

    /// A confirmed reading was saved under the monitor's own time, or under
    /// the moment it arrived, which is what `recordedAt` falls back to.
    private static let sameReading: TimeInterval = 60

    private struct Pair {
        let distance: TimeInterval
        let reading: UUID
        let entry: Int
    }

    /// The readings no list holds, by values and time: the ids are of no help,
    /// because the pairing made a new one with every save. An entry settles
    /// one reading only, the closest in time, so two equal readings in a row
    /// do not hide each other.
    static func unsettled(_ waiting: [RetiredCuffReading], kept lists: [[Measurement]]) -> [RetiredCuffReading] {
        var settled: Set<UUID> = []
        for list in lists {
            var pairs: [Pair] = []
            for reading in waiting {
                for (index, entry) in list.enumerated() {
                    let distance = abs(entry.recordedAt.timeIntervalSince(reading.recordedAt))
                    guard distance <= sameReading, reading.hasValues(of: entry) else { continue }
                    pairs.append(Pair(distance: distance, reading: reading.id, entry: index))
                }
            }
            var matched: Set<UUID> = []
            var used: Set<Int> = []
            for pair in pairs.sorted(by: { $0.distance < $1.distance })
                where !matched.contains(pair.reading) && !used.contains(pair.entry)
            {
                matched.insert(pair.reading)
                used.insert(pair.entry)
            }
            settled.formUnion(matched)
        }
        return waiting.filter { !settled.contains($0.id) }
    }

    /// One value the pairing saved, to Apple Health or to the queue.
    struct SavedRow {
        let id: String
        let value: Double
        let date: Date
    }

    /// The readings behind rows the pairing saved. It wrote systolic and
    /// diastolic one by one, with the reading in the middle of the id.
    static func readings(fromRows rows: [SavedRow]) -> [Measurement] {
        var parts: [Substring: [Substring: SavedRow]] = [:]
        for row in rows {
            let id = row.id.split(separator: ":")
            guard id.count == 3, id[0] == idPrefix else { continue }
            parts[id[1], default: [:]][id[2]] = row
        }
        return parts.compactMap { reading, values in
            guard let systolic = values["sys"], let diastolic = values["dia"] else { return nil }
            return Measurement(
                id: String(reading),
                kind: .bloodPressure,
                recordedAt: systolic.date,
                value: .bloodPressure(systolic: systolic.value, diastolic: diastolic.value),
                source: .appleHealth
            )
        }
    }

    /// Confirmed readings that still wait for their upload.
    static func queuedReadings(in outbox: OutboxQueue) async -> [Measurement] {
        let rows = await outbox.snapshot
            .filter { $0.kind == .syncHealthKitSample }
            .compactMap { try? JSONDecoder.hlDefault.decode(HealthKitBatchPayload.self, from: $0.payload) }
            .flatMap(\.entries)
        return readings(fromRows: rows.map { SavedRow(id: $0.externalId, value: $0.value, date: $0.startDate) })
    }

    /// The answer "save": the readings join the queue every upload uses, bound
    /// to the account that was asked, and Apple Health gets its copy. The ids
    /// have the format of the pairing, but they are new ones: nothing can
    /// recognise an earlier save by them, that is what ``unsettled(_:kept:)``
    /// is for. They stay the same from here on, so an interrupted save can be
    /// repeated.
    ///
    /// - Returns: whether every reading is in the queue. If not, the files stay.
    static func save(
        _ readings: [RetiredCuffReading],
        in directory: URL,
        outbox: OutboxQueue,
        owner: String,
        copyToHealth: @Sendable (Measurement) async throws -> Void
    ) async -> Bool {
        do {
            for reading in readings {
                let identity = "\(idPrefix):\(reading.id.uuidString)"
                guard let retry = HealthSyncRetryEnvelope(ownerID: owner, source: .speziSamples, stableIdentity: identity) else { return false }
                try await outbox.enqueueHealthKitBatch(
                    reading.entries,
                    encoder: .hlBatch,
                    idempotencyKey: retry.idempotencyKey,
                    requiringCurrentOwner: owner
                )
            }
        } catch {
            HLLog.outbox.error("monitor readings of the removed pairing could not be queued and stay on the device")
            return false
        }
        RetiredCuffStore.removeFiles(in: directory)
        for measurement in readings.flatMap(\.healthCopies) {
            // Best effort, as it always was: without the permission the
            // reading is in HealthLog only.
            do { try await copyToHealth(measurement) } catch {
                HLLog.healthKit.info("a saved monitor reading has no copy in Apple Health")
            }
        }
        return true
    }
}

/// The question about the readings of the removed pairing, while it is open.
@MainActor
@Observable
final class RetiredCuffQuestionStore {
    private(set) var readings: [RetiredCuffReading] = []
    /// The account that is asked. The answer counts for no other.
    private(set) var owner: String?
    /// Readings wait and nobody knows whose they are: the question is about
    /// the monitor, and no value is held here.
    private(set) var asksWhose = false
    /// The readings on this phone belong to an account that is not signed in,
    /// or the one that is said that they are not theirs.
    private(set) var isForAnotherAccount = false
    var isSaving = false

    func ask(about readings: [RetiredCuffReading], owner: String) {
        self.readings = readings
        self.owner = owner
        asksWhose = false
    }

    func askWhose(owner: String) {
        close()
        self.owner = owner
        asksWhose = true
    }

    func leaveToAnotherAccount() {
        close()
        isForAnotherAccount = true
    }

    /// "Not mine": the files stay for whoever they belong to, also when this
    /// account is deleted.
    func decline(defaults: UserDefaults) {
        guard asksWhose, let owner else { return }
        RetiredCuffOwner.decline(by: owner, defaults: defaults)
        leaveToAnotherAccount()
    }

    /// Whether the signed-in account may be asked at all.
    func asks(_ standing: RetiredCuffOwner.Standing) -> Bool {
        switch standing {
        case .own, .unclear: return true
        case .someoneElses, .declined:
            leaveToAnotherAccount()
            return false
        }
    }

    func close() {
        readings = []
        owner = nil
        asksWhose = false
        isForAnotherAccount = false
    }

    func clearOnLogout() {
        close()
    }
}

extension RetiredCuffReading {
    /// Whether an entry has the same blood pressure. Half a mmHg absorbs what
    /// the conversion from kPa and the server's rounding change.
    func hasValues(of entry: Measurement) -> Bool {
        guard case let .bloodPressure(systolic, diastolic) = entry.value else { return false }
        return abs(systolic - self.systolic) < 0.5 && abs(diastolic - self.diastolic) < 0.5
    }

    /// The upload rows, in the shape the confirmation page sent.
    var entries: [HealthKitBatchEntryDTO] {
        var rows = [
            entry("HKQuantityTypeIdentifierBloodPressureSystolic", systolic, "mmHg", "sys"),
            entry("HKQuantityTypeIdentifierBloodPressureDiastolic", diastolic, "mmHg", "dia")
        ]
        if let pulse { rows.append(entry("HKQuantityTypeIdentifierHeartRate", pulse, "bpm", "hr")) }
        return rows
    }

    private func entry(_ identifier: String, _ value: Double, _ unit: String, _ suffix: String) -> HealthKitBatchEntryDTO {
        HealthKitBatchEntryDTO(
            hkIdentifier: identifier,
            value: value,
            unit: unit,
            startDate: recordedAt,
            endDate: recordedAt,
            externalId: "\(RetiredCuffHandover.idPrefix):\(id.uuidString):\(suffix)",
            externalSourceVersion: nil,
            deviceType: .other
        )
    }

    var bloodPressureCopy: Measurement {
        Measurement(
            id: id.uuidString,
            kind: .bloodPressure,
            recordedAt: recordedAt,
            value: .bloodPressure(systolic: systolic, diastolic: diastolic),
            source: .appleHealth
        )
    }

    /// The same reading for Apple Health: the blood pressure as one pair and
    /// the pulse, each under an id of its own.
    var healthCopies: [Measurement] {
        var copies = [bloodPressureCopy]
        if let pulse {
            var bytes = id.uuid
            bytes.15 ^= 1
            copies.append(Measurement(
                id: UUID(uuid: bytes).uuidString,
                kind: .pulse,
                recordedAt: recordedAt,
                value: .scalar(pulse),
                source: .appleHealth
            ))
        }
        return copies
    }
}

extension AppContainer {
    /// Once a session is open: looks for readings the pairing left without an
    /// answer. Does nothing on a device without them, because the files are gone.
    @MainActor
    func reviewRetiredCuffReadings(defaults: UserDefaults = .standard) async {
        guard !DemoMode.isActive, let owner = keychain.getString(forKey: KeychainKey.userID),
              RetiredCuffStore.hasReadings(in: .documentsDirectory) else { return }
        let standing = RetiredCuffOwner.standing(of: owner, defaults: defaults)
        guard retiredCuffQuestionStore.asks(standing) else { return }
        let (repo, outbox, healthKit) = (measurementsRepo, outbox, healthKit)
        let open = await RetiredCuffHandover.openReadings(in: .documentsDirectory) { span in
            // The queue before the server: an upload in between is then in both
            // and never in neither.
            let queued = await RetiredCuffHandover.queuedReadings(in: outbox)
            let health = await healthKit?.pairedMonitorReadings(in: span) ?? []
            return try await [queued, health, repo.bloodPressure(in: span)]
        }
        // Another account may have signed in while the record was read.
        guard !open.isEmpty, keychain.getString(forKey: KeychainKey.userID) == owner else { return }
        if standing == .own {
            retiredCuffQuestionStore.ask(about: open, owner: owner)
        } else {
            retiredCuffQuestionStore.askWhose(owner: owner)
        }
    }

    /// "The monitor was mine": only now the readings are shown.
    @MainActor
    func claimRetiredCuffReadings(defaults: UserDefaults = .standard) async {
        guard retiredCuffQuestionStore.asksWhose, let owner = retiredCuffQuestionStore.owner else { return }
        RetiredCuffOwner.claim(by: owner, defaults: defaults)
        retiredCuffQuestionStore.close()
        await reviewRetiredCuffReadings(defaults: defaults)
    }

    /// "Not mine": the files stay for whoever they belong to.
    @MainActor
    func declineRetiredCuffReadings(defaults: UserDefaults = .standard) {
        retiredCuffQuestionStore.decline(defaults: defaults)
    }

    /// What a sign-out does with readings nobody has answered for: a deleted
    /// account takes its own along, not another one's, and on another server
    /// nobody is known by the old id.
    @MainActor
    func settleRetiredCuffReadings(after reason: LogoutReason, defaults: UserDefaults = .standard) {
        if reason.clearsLocalRepos, !retiredCuffQuestionStore.isForAnotherAccount {
            RetiredCuffStore.removeFiles(in: .documentsDirectory)
        } else if reason == .switchServer {
            RetiredCuffOwner.forget(defaults: defaults)
        }
    }

    /// "Save". A queue that refuses leaves the question open.
    @MainActor
    func saveRetiredCuffReadings(defaults: UserDefaults = .standard) async {
        let question = retiredCuffQuestionStore
        guard let owner = question.owner, !question.isSaving else { return }
        question.isSaving = true
        defer { question.isSaving = false }
        let healthKit = healthKit
        let saved = await RetiredCuffHandover.save(
            question.readings,
            in: .documentsDirectory,
            outbox: outbox,
            owner: owner
        ) { measurement in
            try await healthKit?.writeMeasuredCopy(measurement)
        }
        guard saved else { return }
        defaults.set(true, forKey: RetiredCuffHandover.handedOverKey)
        question.close()
        await foregroundDrainOutboxIfReachable()
    }

    /// "Discard".
    @MainActor
    func discardRetiredCuffReadings() {
        guard !retiredCuffQuestionStore.isSaving else { return }
        RetiredCuffStore.removeFiles(in: .documentsDirectory)
        retiredCuffQuestionStore.close()
    }
}
