import Foundation

/// `GET /api/devices/me/push-diagnostics` (features key
/// `push.device-diagnostics`, contract 1.49.0 part 2, 6): the server's view
/// of this device's pushes. Read when the diagnostics screen opens, never
/// stored. Tolerant: every part may be missing, an unknown value is kept as
/// its string.
public struct PushServerDiagnostics: Decodable, Sendable, Equatable {
    public struct Relay: Decodable, Sendable, Equatable {
        public let state: String?
        public let reason: String?
    }

    public struct Budget: Decodable, Sendable, Equatable {
        /// `nil` over the server's own APNs key: no cap.
        public let limit: Int?
        public let usedInWindow: Int?
    }

    public struct Reminder: Decodable, Sendable, Equatable {
        /// `server`: the server's dose reminder goes to this device now.
        /// `client`: the app reminds locally until `localUntil`.
        public let delivery: String?
        public let localUntil: String?

        public var remindsLocally: Bool {
            delivery == "client"
        }

        public var localUntilDate: Date? {
            localUntil.flatMap { APNsPayload.parseISO8601($0) }
        }
    }

    public struct Delivery: Decodable, Sendable, Equatable {
        public let outcome: String?
        /// While `outcome` is `pending`: the code the delivery waits on.
        public let reason: String?

        public enum Verdict: Equatable, Sendable {
            case delivered
            case waiting(on: String?)
            case notDelivered
            case skipped
        }

        public var verdict: Verdict {
            switch outcome {
            case "accepted", "opened", "sent": .delivered
            case "pending": .waiting(on: reason.flatMap { $0.isEmpty ? nil : $0 })
            case "skipped": .skipped
            default: .notDelivered
            }
        }
    }

    public struct LastDelivery: Decodable, Sendable, Equatable {
        public let alert: Delivery?
    }

    public let transport: String?
    public let relay: Relay?
    public let budget: Budget?
    public let medicationReminder: Reminder?
    public let lastDelivery: LastDelivery?

    /// Why the relay is not well, as one of three things the screen can say.
    public enum RelayProblem: Equatable, Sendable {
        case maintenance
        case paused
        /// Every other value, also one this build does not know.
        case other
    }

    public var relayProblem: RelayProblem? {
        Self.relayProblem(reason: relay?.reason)
    }

    public static func relayProblem(reason: String?) -> RelayProblem? {
        guard let reason, !reason.isEmpty else { return nil }
        switch reason {
        case "relay_maintenance": return .maintenance
        case "paused", "relay_paused", "registration_paused": return .paused
        default: return .other
        }
    }
}
