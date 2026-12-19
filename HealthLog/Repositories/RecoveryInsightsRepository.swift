import Foundation

/// Builds the Insights **Recovery** family from `GET /api/analytics?slice=summaries`,
/// the same per-`MeasurementType` summaries the web recovery page reads
/// (`src/components/insights/recovery/recovery-section.tsx`).
///
/// **Server-authoritative, no client recompute.** Each item carries the
/// server's `latest` and `avg30` unchanged; strain, load and energy are never
/// derived on-device. The empty reason is the server's `recoveryEmpty`.
///
/// **The 30-day gate.** A type is part of the family only when the
/// server reports an `avg30` for it, which it does exactly when the type has a
/// reading in the last 30 days. Older values (Alex's cardio recovery from
/// 2024) therefore never appear as if they were current. The HRV measure is
/// not gated by it: the family carries which HRV measures have any reading at
/// all, and ``HRVMeasureRule`` picks RMSSD whenever there is one (#2013).
///
/// **Cache strategy:** the family is built from the one SWR row every reader
/// of the slice shares, `.measurementAvailability` (five-minute freshness, see
/// `CacheKey`), so opening Insights asks for the slice once, not once for the
/// strip's availability and again for this family (#204). Pull-to-refresh
/// revalidates.
///
/// **Outcomes.** A built family (possibly empty, then carrying the server's
/// reason) on success; `nil` when the slice is gated or absent (`403`, `404`,
/// `422`), which the page shows as its calm empty state; a thrown error for a
/// transport failure with nothing cached, which the page shows as a retry face
/// instead of claiming there is no data.
public actor RecoveryInsightsRepository {
    private let api: APIClientProtocol
    private let swr: SWRCoordinator?

    public init(api: APIClientProtocol, swr: SWRCoordinator? = nil) {
        self.api = api
        self.swr = swr
    }

    /// Fetches and builds the recovery family. See the type doc for the three
    /// outcomes.
    public func fetch(forceRevalidate: Bool = false) async throws -> RecoveryInsightsDTO? {
        let api = api
        @Sendable func networkFetch() async throws -> MeasurementAvailabilityDTO {
            try await api.send(MeasurementAvailabilityDTO.request)
        }
        do {
            let slice = if let swr {
                try await swr.fetchCachingFirst(
                    .measurementAvailability,
                    decoding: MeasurementAvailabilityDTO.self,
                    forceRevalidate: forceRevalidate,
                    fetch: networkFetch
                )
            } else {
                try await networkFetch()
            }
            return Self.buildFamily(
                from: slice.summaries,
                recoveryEmpty: slice.recoveryEmpty,
                serverHRVMeasure: slice.reportsHRVMeasure ? .some(slice.hrvMeasure) : nil
            )
        } catch let HLError.server(status, _, _) where status == 403 || status == 404 || status == 422 {
            // Analytics gated off / route absent / rejected → calm empty state.
            return nil
        }
    }

    /// Drops the cached slice the family is built from (logout cache-wipe).
    public func invalidateCache() async {
        await swr?.invalidate([.measurementAvailability])
    }

    // MARK: - Family builder

    /// The recovery-family types in page order: the recovery score first (the
    /// number Alex means by "Erholung"), then the web's own order of the
    /// device-native signals — recharge, strain and load, daily heart and
    /// energy (`recovery-section.tsx`). Cardio recovery is not a member: it
    /// has its own Insights page, like on the web.
    static let familyOrder: [MetricKind] = [
        .recoveryScore,
        // Garmin's scores sit with the recharge signals and its
        // acute load with the loads, in the web's order. A server before
        // v1.47.0 never summarises them, so they never become members there.
        .ansCharge, .bodyBattery, .trainingReadiness, .stressLevel,
        .dayStrain, .workoutStrain, .cardioLoad, .acuteTrainingLoad,
        .averageHeartRate, .maxHeartRate, .energyExpenditureKJ
    ]

    /// Pure: the family from the summaries map. A type is a member only when
    /// the server summarised a reading in the last 30 days (`avg30`) and has a
    /// `latest`; both values pass through unchanged. `recoveryEmpty` rides
    /// along as sent, and so do the HRV measures with readings and, from server
    /// 1.51.0, the server's own HRV decision (`serverHRVMeasure`: outer `nil`
    /// when the slice did not carry it, inner `nil` for "no HRV").
    nonisolated static func buildFamily(
        from summaries: [String: MeasurementAvailabilityDTO.CountSummary],
        recoveryEmpty: String? = nil,
        serverHRVMeasure: MetricKind?? = nil
    ) -> RecoveryInsightsDTO {
        let items = familyOrder.compactMap { kind -> RecoveryInsightsDTO.Item? in
            guard let key = kind.availabilitySummaryKey,
                  let stat = summaries[key],
                  let latest = stat.latest, latest.isFinite,
                  let average = stat.avg30, average.isFinite else { return nil }
            return RecoveryInsightsDTO.Item(id: key, latest: latest, average30: average)
        }
        return RecoveryInsightsDTO(
            items: items,
            emptyReason: recoveryEmpty,
            hrvMeasuresWithReadings: HRVMeasureRule.measures(in: summaries),
            serverHRVMeasure: serverHRVMeasure.flatMap(\.self),
            serverReportsHRVMeasure: serverHRVMeasure != nil
        )
    }
}
