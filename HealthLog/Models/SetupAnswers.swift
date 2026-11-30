import Foundation

/// The answers of the person setup, as `GET /api/auth/me` publishes them
/// under `onboarding` and as `PATCH /api/onboarding/answers` answers them
/// (server 1.39, unchanged in 1.50). Read only for the answers a later
/// screen builds on; where the flow stands is `GET /api/setup`.
struct SetupLedger: Decodable, Sendable, Equatable {
    let needs: Needs

    struct Needs: Decodable, Sendable, Equatable {
        let recordTarget: String?
        let areas: [String]
        let units: Units

        private enum CodingKeys: String, CodingKey {
            case recordTarget, areas, units
        }

        init(recordTarget: String? = nil, areas: [String] = [], units: Units = Units()) {
            self.recordTarget = recordTarget
            self.areas = areas
            self.units = units
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            recordTarget = try? container.decodeIfPresent(String.self, forKey: .recordTarget)
            areas = (try? container.decodeLossyArray(String.self, forKey: .areas)) ?? []
            units = (try? container.decodeIfPresent(Units.self, forKey: .units)) ?? Units()
        }
    }

    struct Units: Decodable, Sendable, Equatable {
        var glucoseUnit: String?
        var unitPreference: String?
    }

    private enum CodingKeys: String, CodingKey {
        case needs
    }

    init(needs: Needs = Needs()) {
        self.needs = needs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        needs = (try? container.decodeIfPresent(Needs.self, forKey: .needs)) ?? Needs()
    }
}

/// `onboarding` of `GET /api/auth/me`; absent on a server before 1.39.
struct AuthMeSetupLedger: Decodable, Sendable {
    let onboarding: SetupLedger?

    private enum CodingKeys: String, CodingKey {
        case onboarding
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        onboarding = try? container.decodeIfPresent(SetupLedger.self, forKey: .onboarding)
    }
}

/// The answer of `PATCH /api/onboarding/answers`.
struct SetupLedgerEnvelope: Decodable, Sendable {
    let onboarding: SetupLedger
}

/// One body of `PATCH /api/onboarding/answers`: a step with its answer, or
/// a step passed on purpose. The server's schema is strict, so each case
/// encodes exactly the fields its step takes. The app sends answers only:
/// the server confirms the flow itself once the last owed step is answered
/// (HealthLog#1643), and a repeated `sources` adds to the stored list.
enum SetupAnswer: Encodable, Sendable, Equatable {
    case who(recordTarget: String)
    case areas([String])
    case units(unitPreference: String, glucoseUnit: String?, timezone: String?)
    case sources([String])
    case reminders
    case ai
    /// The `profile` screen: confirms the flow. The managed profile itself
    /// is created later; `managedRecordId` names one that already exists.
    case confirm(managedRecordId: String?)
    case skipped(step: String)

    /// The ledger step this body writes.
    var step: String {
        switch self {
        case .who: "who"
        case .areas: "areas"
        case .units: "units"
        case .sources: "sources"
        case .reminders: "reminders"
        case .ai: "ai"
        case .confirm: "confirm"
        case let .skipped(step): step
        }
    }

    private enum CodingKeys: String, CodingKey {
        case step, status, recordTarget, areas, units, sources, managedRecordId
    }

    private struct UnitsBody: Encodable {
        let unitPreference: String
        let glucoseUnit: String?
        let timezone: String?

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: Keys.self)
            try container.encode(unitPreference, forKey: .unitPreference)
            try container.encodeIfPresent(glucoseUnit, forKey: .glucoseUnit)
            try container.encodeIfPresent(timezone, forKey: .timezone)
        }

        private enum Keys: String, CodingKey {
            case unitPreference, glucoseUnit, timezone
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(step, forKey: .step)
        switch self {
        case let .who(recordTarget):
            try container.encode(recordTarget, forKey: .recordTarget)
        case let .areas(areas):
            try container.encode(areas, forKey: .areas)
        case let .units(unitPreference, glucoseUnit, timezone):
            try container.encode(
                UnitsBody(unitPreference: unitPreference, glucoseUnit: glucoseUnit, timezone: timezone),
                forKey: .units
            )
        case let .sources(sources):
            try container.encode(sources, forKey: .sources)
        case let .confirm(managedRecordId):
            try container.encodeIfPresent(managedRecordId, forKey: .managedRecordId)
        case .reminders, .ai:
            break
        case .skipped:
            try container.encode("skipped", forKey: .status)
        }
    }
}
