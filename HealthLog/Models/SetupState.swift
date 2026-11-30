import Foundation

/// The feature key of the resolved setup state (server 1.50.0, #203).
///
/// With the key the server says where a person's setup stands and which rows
/// the "Finish setting up" card lists (`GET /api/setup`); the app renders it
/// and decides nothing. Without the key nothing here is asked and the setup
/// runs as it did before.
enum SetupFeature {
    static let key = "setup.resolved-state"

    /// Whether the last `/api/version` answer listed the key.
    static func isOpen(defaults: UserDefaults = .standard) -> Bool {
        KnownServerVersion.hasCapability(key, defaults: defaults)
    }

    /// Whether one version answer lists the key.
    static func isOpen(in features: [String]) -> Bool {
        features.contains(key)
    }
}

/// `GET /api/setup` and the answer of `PATCH /api/setup` (OpenAPI
/// `SetupState`). Every id is kept as the server spelled it: an id this
/// build does not know is skipped where it is read, never refused here.
struct SetupState: Decodable, Sendable, Equatable {
    let person: Person
    let offers: Offers
    /// `firstRunOwed` where the server sends it beside `person`.
    private let topLevelFirstRunOwed: Bool?

    /// Whether the first run is owed, wherever the server put the field;
    /// `nil` when it sends none.
    var firstRunOwed: Bool? {
        person.firstRunOwed ?? topLevelFirstRunOwed
    }

    /// `instance` is `null` on a Bearer token and is not read.
    private enum CodingKeys: String, CodingKey {
        case person, offers
        case topLevelFirstRunOwed = "firstRunOwed"
    }

    init(person: Person, offers: Offers = Offers(relay: .unknown, ai: false)) {
        self.person = person
        self.offers = offers
        topLevelFirstRunOwed = nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        person = try container.decode(Person.self, forKey: .person)
        offers = (try? container.decodeIfPresent(Offers.self, forKey: .offers)) ?? Offers(relay: .unknown, ai: false)
        topLevelFirstRunOwed = try? container.decodeIfPresent(Bool.self, forKey: .topLevelFirstRunOwed)
    }

    enum FlowStatus: String, TolerantServerEnum {
        case pending
        case done
        case unknown

        static let unknownFallback = FlowStatus.unknown
        static let wireVocabulary: StaticString = "setup status"
    }

    enum ScreenStatus: String, TolerantServerEnum {
        case pending
        case done
        case skipped
        case unknown

        static let unknownFallback = ScreenStatus.unknown
        static let wireVocabulary: StaticString = "setup screen status"
    }

    enum TaskStatus: String, TolerantServerEnum {
        case todo
        case done
        case declined
        case warning
        case unknown

        static let unknownFallback = TaskStatus.unknown
        static let wireVocabulary: StaticString = "setup task status"
    }

    enum RelayOffer: String, TolerantServerEnum {
        case on
        case off
        case undecided
        case unknown

        static let unknownFallback = RelayOffer.unknown
        static let wireVocabulary: StaticString = "setup relay offer"
    }

    struct Person: Decodable, Sendable, Equatable {
        let status: FlowStatus
        /// The screen the flow resumes on, `nil` when nothing is owed.
        let currentStep: String?
        let segments: [Segment]
        /// The flow started on 1.50, so its segments are pinned.
        let planned: Bool
        let cardShown: Bool
        let cardDismissed: Bool
        let tasks: [TaskRow]
        /// Whether the first run of the flow is owed after sign-in (server
        /// 1.50, HealthLog#1643). `nil` on a server that does not send it;
        /// the app then falls back to its own completion read.
        let firstRunOwed: Bool?

        private enum CodingKeys: String, CodingKey {
            case status, currentStep, segments, planned, cardShown, cardDismissed, tasks, firstRunOwed
        }

        init(
            status: FlowStatus,
            currentStep: String?,
            segments: [Segment] = [],
            planned: Bool = false,
            cardShown: Bool = false,
            cardDismissed: Bool = false,
            tasks: [TaskRow] = [],
            firstRunOwed: Bool? = nil
        ) {
            self.status = status
            self.currentStep = currentStep
            self.segments = segments
            self.planned = planned
            self.cardShown = cardShown
            self.cardDismissed = cardDismissed
            self.tasks = tasks
            self.firstRunOwed = firstRunOwed
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = try container.decode(FlowStatus.self, forKey: .status)
            currentStep = try container.decodeIfPresent(String.self, forKey: .currentStep)
            segments = try container.decodeLossyArray(Segment.self, forKey: .segments)
            planned = try container.decodeIfPresent(Bool.self, forKey: .planned) ?? false
            cardShown = try container.decodeIfPresent(Bool.self, forKey: .cardShown) ?? false
            cardDismissed = try container.decodeIfPresent(Bool.self, forKey: .cardDismissed) ?? false
            tasks = try container.decodeLossyArray(TaskRow.self, forKey: .tasks)
            firstRunOwed = try? container.decodeIfPresent(Bool.self, forKey: .firstRunOwed)
        }

        /// Every screen of the flow in the server's order.
        var screens: [Screen] {
            segments.flatMap(\.screens)
        }
    }

    struct Segment: Decodable, Sendable, Equatable, Identifiable {
        let id: String
        let screens: [Screen]

        private enum CodingKeys: String, CodingKey {
            case id, screens
        }

        init(id: String, screens: [Screen]) {
            self.id = id
            self.screens = screens
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            screens = try container.decodeLossyArray(Screen.self, forKey: .screens)
        }
    }

    struct Screen: Decodable, Sendable, Equatable, Identifiable {
        let id: String
        let status: ScreenStatus
    }

    /// One row of the setup card.
    struct TaskRow: Decodable, Sendable, Equatable, Identifiable {
        let id: String
        let status: TaskStatus
        /// What a settled row shows, from the server's closed vocabulary.
        let value: String?
        /// The second-factor policy's date, while it applies.
        let deadline: Date?
        /// The deadline as the calendar day (`YYYY-MM-DD`) the server
        /// resolved in `deadlineTimeZone` (HealthLog#1643). Shown as it is;
        /// the app computes no day of its own when this is sent.
        let deadlineDate: String?
        let deadlineTimeZone: String?
        let count: Count?

        struct Count: Decodable, Sendable, Equatable {
            let done: Int
            let total: Int
        }

        private enum CodingKeys: String, CodingKey {
            case id, status, value, deadline, deadlineDate, deadlineTimeZone, count
        }

        init(
            id: String,
            status: TaskStatus,
            value: String? = nil,
            deadline: Date? = nil,
            deadlineDate: String? = nil,
            deadlineTimeZone: String? = nil,
            count: Count? = nil
        ) {
            self.id = id
            self.status = status
            self.value = value
            self.deadline = deadline
            self.deadlineDate = deadlineDate
            self.deadlineTimeZone = deadlineTimeZone
            self.count = count
        }

        /// Whether the row carries a deadline in either form.
        var hasDeadline: Bool {
            deadline != nil || deadlineDate != nil
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            status = try container.decode(TaskStatus.self, forKey: .status)
            value = try? container.decodeIfPresent(String.self, forKey: .value)
            deadline = try? container.decodeIfPresent(Date.self, forKey: .deadline)
            deadlineDate = try? container.decodeIfPresent(String.self, forKey: .deadlineDate)
            deadlineTimeZone = try? container.decodeIfPresent(String.self, forKey: .deadlineTimeZone)
            count = try? container.decodeIfPresent(Count.self, forKey: .count)
        }

        /// Settled rows: a "no" counts as settled.
        var isSettled: Bool {
            status == .done || status == .declined
        }
    }

    struct Offers: Decodable, Sendable, Equatable {
        let relay: RelayOffer
        /// A provider can serve the Coach for this record now.
        let ai: Bool
    }
}

/// `PATCH /api/setup` body (OpenAPI `SetupPatchRequest`).
struct SetupPatchRequest: Encodable, Sendable, Equatable {
    let cardDismissed: Bool
}
