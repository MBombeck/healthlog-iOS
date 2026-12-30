import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

// MARK: - Read types added after the first sheet (1.2 / V4 RMSSD, 1.4 / B5 waist)

/// Moved out of `HKReadinessStore.swift` in B5 (1.4) so the store's own file
/// does not grow; it reads the store's `healthKit`, `defaults` and
/// `currentUserID`, which are internal for that reason.
public extension HKReadinessStore {
    /// The read types that joined after the first sheet of an installation in
    /// the field, by identifier: everything ``lateReadTypes()`` can hold that
    /// is also in the default read set.
    internal nonisolated static let lateReadIdentifiers: Set<String> = Set(
        [HeartRateVariabilityRMSSD.identifier, waistIdentifier, ecgIdentifier, HealthKitServer144Types.stateOfMindRuntimeIdentifier]
            + HealthKitBasalEnergy.announcedLateReadIdentifiers + AppleHealthIngestTypes.allIdentifiers
            + HealthKitWorkoutDistanceTypes.identifiers
    )

    /// The same for the types written to Apple Health.
    internal nonisolated static let lateShareIdentifiers: Set<String> = [
        waistIdentifier, HealthKitServer144Types.stateOfMindRuntimeIdentifier
    ]

    internal nonisolated static let waistIdentifier = "HKQuantityTypeIdentifierWaistCircumference"
    internal nonisolated static let ecgIdentifier = "HKDataTypeIdentifierElectrocardiogram"

    /// One-shot per-user flag: has the RMSSD read request run?
    nonisolated static let rmssdReadRequestedKeyPrefix = "hl.healthkit.rmssdReadRequested."

    nonisolated static func rmssdReadRequestedKey(for userId: String?) -> String {
        rmssdReadRequestedKeyPrefix + partitionToken(for: userId)
    }

    /// One-shot per-user flag: has the waist read request run?
    nonisolated static let waistReadRequestedKeyPrefix = "hl.healthkit.waistReadRequested."

    nonisolated static func waistReadRequestedKey(for userId: String?) -> String {
        waistReadRequestedKeyPrefix + partitionToken(for: userId)
    }

    /// One short authorization sheet for the read types that joined HealthLog
    /// after this installation went through the HealthKit sheet: HRV as RMSSD
    /// (iOS 27, 1.2) and waist circumference (1.4).
    ///
    /// An install onboarded earlier has `requestedAt` set and is never asked
    /// again by the normal paths, and Apple never reports a read grant, so a
    /// new read type would stay unasked forever. This asks for exactly the
    /// new types still open, in ONE sheet, so it lists nothing else and every
    /// earlier decision stays as it was. A denial affects those types alone.
    ///
    /// Each type has its own per-user flag, so a person who already answered
    /// the RMSSD request is still asked once for waist circumference. A type
    /// is asked only when all of this holds: the system resolves it (RMSSD
    /// needs iOS 27), the user has been through the sheet before (a new user
    /// gets every type in the onboarding sheet), the configured server stores
    /// it (otherwise the question waits for a later foreground), and the
    /// system itself says its sheet is still unanswered (`.shouldRequest`).
    /// Grant and deny both turn that into `.unnecessary`, and the flags are set
    /// after the one attempt, so a declined request never comes back.
    ///
    /// - Returns: `true` when the sheet was requested.
    ///
    /// Types that need an explanation first (``LateReadType/announced``)
    /// are left out here. They are asked only from the dashboard card or the
    /// Apple Health settings page, after the person read what is new
    /// (``requestAnnouncedReadAuthorization()``), so an update never opens a
    /// system sheet out of nowhere.
    @discardableResult
    func requestLateReadAuthorizationIfNeeded() async -> Bool {
        #if canImport(HealthKit)
            await requestLateReadAuthorizationIfNeeded(lateReadTypes().filter { !$0.announced })
        #else
            false
        #endif
    }

    /// The per-user flag prefix of one announced type.
    ///
    /// A new key on purpose: up to 1.6 the flags could be set without any
    /// question (an install whose `requestedAt` was missing at that moment), so
    /// a returning user never saw the card. Under the new key the card asks
    /// the system again; a type iOS already calls answered is recorded without
    /// a card, so nobody who answered the sheet is asked twice.
    nonisolated static func announcedReadRequestedKeyPrefix(for identifier: String) -> String {
        "hl.healthkit.lateRead2." + identifier + "."
    }

    /// The key the flags had up to 1.6; only cleared, never read.
    nonisolated static func legacyAnnouncedReadRequestedKeyPrefix(for identifier: String) -> String {
        "hl.healthkit.lateRead." + identifier + "."
    }

    /// The flags of the announced types go with the user, like
    /// the RMSSD and waist flags.
    nonisolated static func clearAnnouncedReadFlags(for userId: String?, in defaults: UserDefaults) {
        let token = partitionToken(for: userId)
        for identifier in HealthKitBasalEnergy.announcedLateReadIdentifiers + AppleHealthIngestTypes.allIdentifiers {
            defaults.removeObject(forKey: announcedReadRequestedKeyPrefix(for: identifier) + token)
            defaults.removeObject(forKey: legacyAnnouncedReadRequestedKeyPrefix(for: identifier) + token)
        }
        #if canImport(HealthKit)
            clearFeatureReadFlags(for: userId, in: defaults)
        #endif
    }

    /// Whether this person went through the first HealthKit sheet: the
    /// recorded request, or a batch that reached the server (which only a
    /// granted sheet makes possible, and which survives a lost `requestedAt`).
    internal var hasAnsweredFirstSheet: Bool {
        hasEverRequestedAuthorization || lastSyncedAt != nil
    }

    /// The announced types this person would be asked for now:
    /// resolved, stored by the server, not yet decided here (``ignoringFlags``
    /// `false`, the dashboard card) or simply still unanswered in iOS
    /// (``ignoringFlags`` `true`, the settings page, which stays a way back
    /// after "Not now"). Identifiers in the order of the table.
    func pendingAnnouncedReadTypes(ignoringFlags: Bool = false) async -> [String] {
        #if canImport(HealthKit)
            // A cycle symptom can be open twice (symptom diary and cycle
            // tracking); the list names it once.
            var seen = Set<String>()
            return await announcedCandidates(ignoringFlags: ignoringFlags)
                .map(\.type.identifier)
                .filter { seen.insert($0).inserted }
        #else
            []
        #endif
    }

    /// "Allow" on the card or the settings link: one system
    /// sheet for the announced types still open. Flags are set after the one
    /// attempt, so the card does not come back.
    @discardableResult
    func requestAnnouncedReadAuthorization(ignoringFlags: Bool = false) async -> Bool {
        #if canImport(HealthKit)
            let ask = await announcedCandidates(ignoringFlags: ignoringFlags)
            guard !ask.isEmpty else { return false }
            return await requestReadSheet(for: ask)
        #else
            false
        #endif
    }

    /// "Not now" on the card: the open announced types count
    /// as decided for the automatic paths. Nothing is asked; the settings page
    /// still offers them while iOS calls them unanswered.
    func declineAnnouncedReadTypes() async {
        #if canImport(HealthKit)
            for entry in await announcedCandidates(ignoringFlags: false) {
                defaults.set(true, forKey: entry.flag)
            }
        #endif
    }

    #if canImport(HealthKit)
        /// A read type that joined after the first sheet, with its flag and
        /// whether the configured server stores it yet.
        internal struct LateReadType {
            /// The resolved type; `nil` where the system does not have it.
            let type: HKObjectType?
            let flagPrefix: String
            let serverAccepts: Bool
            /// Asked only after the person read an explanation
            /// (dashboard card, settings link), never by the foreground path.
            var announced = false
        }

        /// The types this build adds after the first sheet, as this system and
        /// the configured server see them.
        internal func lateReadTypes() -> [LateReadType] {
            [
                LateReadType(
                    type: HeartRateVariabilityRMSSD.sampleType,
                    flagPrefix: Self.rmssdReadRequestedKeyPrefix,
                    serverAccepts: HealthKitServerTypeGate.serverAccepts(HeartRateVariabilityRMSSD.identifier, defaults: defaults)
                ),
                // Every server the app supports maps it (v1.25.0).
                LateReadType(
                    type: HKQuantityType(.waistCircumference),
                    flagPrefix: Self.waistReadRequestedKeyPrefix,
                    serverAccepts: HealthKitServerTypeGate.serverAccepts(
                        HKQuantityTypeIdentifier.waistCircumference.rawValue,
                        defaults: defaults
                    )
                )
            ] + HealthKitBasalEnergy.announcedLateReadIdentifiers.map { identifier in
                // Server v1.44 (resting energy v1.47.1, or its
                // `acceptedTypes`), after an explanation.
                LateReadType(
                    type: HealthKitServer144Types.readType(for: identifier),
                    flagPrefix: Self.announcedReadRequestedKeyPrefix(for: identifier),
                    serverAccepts: HealthKitServerTypeGate.serverAccepts(identifier, defaults: defaults),
                    announced: true
                )
            } + AppleHealthIngestTypes.allIdentifiers.map { identifier in
                // Apple Health ingest v2: asked only once the server takes the
                // type, after the same explanation.
                LateReadType(
                    type: AppleHealthIngestHKTypes.sampleType(for: identifier),
                    flagPrefix: Self.announcedReadRequestedKeyPrefix(for: identifier),
                    serverAccepts: AppleHealthIngestTypes.serverAccepts(identifier, defaults: defaults),
                    announced: true
                )
            }
                // The feature types an installation from before the one
                // sheet may still owe an answer for (ECG, mood, waist for
                // writing, workout distances, nutrients, cycle).
                + featureLateReadTypes()
        }

        /// The announced candidates the system still calls
        /// unanswered. Same rule as the automatic path; `ignoringFlags` lets the
        /// settings page offer a type the card was dismissed for.
        internal func announcedCandidates(
            ignoringFlags: Bool,
            from candidates: [LateReadType]? = nil
        ) async -> [(type: HKObjectType, flag: String)] {
            let announced = (candidates ?? lateReadTypes()).filter(\.announced)
            let token = Self.partitionToken(for: currentUserID)
            let open: [(type: HKObjectType, flag: String)]
            if ignoringFlags {
                guard hasAnsweredFirstSheet else { return [] }
                open = announced.compactMap { candidate in
                    guard let type = candidate.type, candidate.serverAccepts else { return nil }
                    return (type, candidate.flagPrefix + token)
                }
            } else {
                open = openLateReadTypes(announced, token: token)
            }
            guard !open.isEmpty, let service = healthKit as? any HealthKitServiceProtocol else { return [] }
            // Both callers are a tap after an explanation, so a status iOS
            // cannot give still offers the types; the sheet itself skips any
            // type that was answered.
            return await unansweredLateReadTypes(
                open,
                service: service,
                recordAnswered: !ignoringFlags,
                askWhenUnknown: true
            )
        }

        /// The RMSSD half of the rule on its own, with its two platform facts
        /// as parameters, so a test can pin the iOS 27 path on an older
        /// simulator.
        /// - Parameters:
        ///   - type: the resolved RMSSD type; `nil` before iOS 27.
        ///   - serverAccepts: whether the configured server stores the type.
        internal func requestRMSSDReadAuthorizationIfNeeded(type: HKObjectType?, serverAccepts: Bool) async -> Bool {
            await requestLateReadAuthorizationIfNeeded([
                LateReadType(type: type, flagPrefix: Self.rmssdReadRequestedKeyPrefix, serverAccepts: serverAccepts)
            ])
        }

        /// The rule behind ``requestLateReadAuthorizationIfNeeded()``.
        internal func requestLateReadAuthorizationIfNeeded(_ candidates: [LateReadType]) async -> Bool {
            let ownerUserID = currentUserID
            let open = openLateReadTypes(candidates, token: Self.partitionToken(for: ownerUserID))
            guard !open.isEmpty,
                  let service = healthKit as? any HealthKitServiceProtocol,
                  let ownerUserID,
                  !ownerUserID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !Task.isCancelled else { return false }
            let ask = await unansweredLateReadTypes(open, service: service)
            guard !ask.isEmpty, currentUserID == ownerUserID, !Task.isCancelled else { return false }
            return await requestReadSheet(for: ask)
        }

        /// One read-only system sheet for `ask`; the flags are set after the
        /// attempt.
        private func requestReadSheet(for ask: [(type: HKObjectType, flag: String)]) async -> Bool {
            guard let service = healthKit as? any HealthKitServiceProtocol,
                  let owner = currentUserID,
                  !owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !Task.isCancelled else { return false }
            do {
                try await service.requestAuthorization(
                    read: Set(ask.map(\.type)),
                    write: Set(ask.compactMap { lateShareType(for: $0.flag, type: $0.type) })
                )
                for entry in ask {
                    defaults.set(true, forKey: entry.flag)
                }
                // The answer moves the write statuses the settings show.
                await refresh()
                await featureGates?.afterCollectedRequest(Set(ask.map(\.type.identifier)))
                // A count only: no type name, no user.
                // swiftlint:disable:next hllog_public_privacy_interpolation
                HLLog.healthKit.info("late read request ran for \(ask.count, privacy: .public) type(s) (returning user)")
                return true
            } catch {
                HLLog.healthKit.error(
                    "late read request failed: \(error.localizedDescription, privacy: .private)"
                )
                return false
            }
        }

        /// The candidates still to ask: resolved on this system, flag not set,
        /// stored by the server. Nothing before the first sheet: onboarding
        /// asks for these types itself, and afterwards iOS calls them answered,
        /// which records the flag. A flag is never set without that answer or a
        /// request, so a moment without `requestedAt` cannot hide a type.
        private func openLateReadTypes(_ candidates: [LateReadType], token: String) -> [(type: HKObjectType, flag: String)] {
            guard hasAnsweredFirstSheet else { return [] }
            var open: [(type: HKObjectType, flag: String)] = []
            for candidate in candidates {
                guard let type = candidate.type, candidate.serverAccepts else { continue }
                let flag = candidate.flagPrefix + token
                guard !defaults.bool(forKey: flag) else { continue }
                open.append((type, flag))
            }
            return open
        }

        /// Of `open`, the types whose sheet the system still calls unanswered.
        /// An answered one (granted or denied) is flagged without asking. A
        /// status the system cannot give leaves it for a later foreground on
        /// the automatic path; `askWhenUnknown` offers it instead.
        private func unansweredLateReadTypes(
            _ open: [(type: HKObjectType, flag: String)],
            service: any HealthKitServiceProtocol,
            recordAnswered: Bool = true,
            askWhenUnknown: Bool = false
        ) async -> [(type: HKObjectType, flag: String)] {
            var ask: [(type: HKObjectType, flag: String)] = []
            for entry in open {
                let share = lateShareType(for: entry.flag, type: entry.type).map { [$0] } ?? []
                switch await service.authorizationRequestStatus(toShare: Set(share), read: [entry.type]) {
                case .unnecessary:
                    if recordAnswered { defaults.set(true, forKey: entry.flag) }
                case .shouldRequest:
                    ask.append(entry)
                default:
                    if askWhenUnknown { ask.append(entry) }
                }
            }
            return ask
        }
    #endif
}
