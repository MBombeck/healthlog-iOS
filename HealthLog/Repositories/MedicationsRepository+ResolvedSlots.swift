import Foundation

// Server 1.49.0, contract part 2 §3.4: `GET /api/medications/resolved-slots`.
// Every scheduled dose of the record's medications over a window, each with
// its resolved state: one request for what the app read per medication from
// `dose-history`.

/// **The feature key of the route** (`medication.resolved-slots`).
///
/// The key came with the last commit of the 1.49.0 release head, later than
/// the route itself, so a server may have the route and not report the key
/// yet. The app gates on the key alone and keeps reading `dose-history`
/// until it is reported. Kept in the standard defaults: only the app reads
/// the window.
public enum ResolvedSlotsRoute {
    public static let featureKey = "medication.resolved-slots"
    static let defaultsKey = "hl.server.resolvedSlotsRoute"

    /// Remembers whether the last `/api/version` answer listed the key.
    public static func record(_ features: [String], defaults: UserDefaults = .standard) {
        defaults.set(features.contains(featureKey), forKey: defaultsKey)
    }

    /// The server changed: unknown is closed.
    public static func forget(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }

    public static func isOpen(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }
}

/// The answer of `GET /api/medications/resolved-slots`.
public struct ResolvedSlotsWindow: Decodable, Sendable, Equatable {
    public struct Slot: Decodable, Sendable, Equatable {
        /// The canonical slot; goes out as `scheduledFor` or `forceSlotInstant`.
        public let slotInstant: Date
        /// `upcoming`, `due`, `overdue`, `taken`, `skipped`, `missed`, or a
        /// word this build does not know (then the slot is not resolved).
        public let state: String
        public let takenAt: Date?
        public let takenVia: String?
        /// The row on the slot, if one exists.
        public let intakeId: String?
        /// The row was bound to the slot by the person's choice.
        public let pinned: Bool

        private enum CodingKeys: String, CodingKey {
            case slotInstant, state, takenAt, takenVia, intakeId, pinned
        }

        public init(
            slotInstant: Date,
            state: String,
            takenAt: Date? = nil,
            takenVia: String? = nil,
            intakeId: String? = nil,
            pinned: Bool = false
        ) {
            self.slotInstant = slotInstant
            self.state = state
            self.takenAt = takenAt
            self.takenVia = takenVia
            self.intakeId = intakeId
            self.pinned = pinned
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            slotInstant = try c.decode(Date.self, forKey: .slotInstant)
            state = (try? c.decode(String.self, forKey: .state)) ?? ""
            takenAt = try? c.decodeIfPresent(Date.self, forKey: .takenAt)
            takenVia = try? c.decodeIfPresent(String.self, forKey: .takenVia)
            intakeId = try? c.decodeIfPresent(String.self, forKey: .intakeId)
            pinned = (try? c.decodeIfPresent(Bool.self, forKey: .pinned)) == true
        }

        /// Taken or skipped: nothing is left to remind of.
        public var isResolved: Bool {
            let said = state.lowercased()
            return said == "taken" || said == "skipped"
        }
    }

    public struct MedicationSlots: Decodable, Sendable, Equatable {
        public let medicationId: String
        public let slots: [Slot]

        private enum CodingKeys: String, CodingKey {
            case medicationId, slots
        }

        public init(medicationId: String, slots: [Slot]) {
            self.medicationId = medicationId
            self.slots = slots
        }

        /// One unreadable slot costs that slot, never the medication.
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            medicationId = try c.decode(String.self, forKey: .medicationId)
            let tolerant = (try? c.decodeIfPresent([Tolerant<Slot>].self, forKey: .slots)) ?? []
            slots = tolerant.compactMap(\.value)
        }
    }

    public let medications: [MedicationSlots]

    private enum CodingKeys: String, CodingKey {
        case medications
    }

    public init(medications: [MedicationSlots]) {
        self.medications = medications
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let tolerant = try c.decode([Tolerant<MedicationSlots>].self, forKey: .medications)
        medications = tolerant.compactMap(\.value)
    }

    /// The taken or skipped slots of `medicationId`; empty for a medication
    /// the answer does not list (not active, as needed, intake not tracked).
    public func resolvedSlots(of medicationId: String) -> [Date] {
        medications
            .filter { $0.medicationId == medicationId }
            .flatMap(\.slots)
            .filter(\.isResolved)
            .map(\.slotInstant)
    }

    /// An element that decodes to `nil` instead of failing the array.
    private struct Tolerant<Value: Decodable & Sendable>: Decodable, Sendable {
        let value: Value?

        init(from decoder: any Decoder) throws {
            value = try? Value(from: decoder)
        }
    }
}

public extension MedicationsRepository {
    /// `GET /api/medications/resolved-slots` over the server's default
    /// window (2 days back to 8 days ahead), the one the app's window read
    /// uses. No server cache; 60 calls a minute per caller.
    func resolvedSlots() async throws -> ResolvedSlotsWindow {
        let req: APIRequest<ResolvedSlotsWindow> = .get("/api/medications/resolved-slots")
        return try await api.send(req)
    }
}
