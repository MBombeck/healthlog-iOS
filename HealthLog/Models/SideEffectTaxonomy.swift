import Foundation

/// `taxonomy` on `GET /api/medications/{id}/side-effects` (server 1.51.0, dev
/// #302, behind ``ServerFeatureKey/sideEffectTaxonomy``): what the server
/// offers to log for this medication, worded in the reader's language. The
/// picker draws it as it comes, so an entry the server adds later needs no new
/// build.
public struct SideEffectTaxonomy: Codable, Sendable, Hashable {
    public struct Group: Codable, Sendable, Hashable, Identifiable {
        /// A stable name for the page, not the category of its entries.
        public let key: String
        /// `nil`: no heading over the group.
        public let label: String?
        public let entries: [Entry]

        public var id: String {
            key
        }

        public init(key: String, label: String?, entries: [Entry]) {
            self.key = key
            self.label = label
            self.entries = entries
        }
    }

    public struct Entry: Codable, Sendable, Hashable, Identifiable {
        /// Goes back to the server as it came, also when the app does not
        /// know it.
        public let entry: String
        public let label: String
        /// A note has to be typed before the entry can be saved.
        public let noteRequired: Bool

        public var id: String {
            entry
        }

        public init(entry: String, label: String, noteRequired: Bool = false) {
            self.entry = entry
            self.label = label
            self.noteRequired = noteRequired
        }
    }

    /// The length of a note in UTF-16 units on every server.
    public static let noteLimit = 280

    /// The entries every server up to 1.50 takes. Any other one is refused
    /// there with a `422`, so it waits for a server that lists
    /// ``ServerFeatureKey/sideEffectTaxonomy``.
    static let entriesBeforeTaxonomy: Set<String> = [
        "NAUSEA", "VOMITING", "DIARRHEA", "CONSTIPATION", "ABDOMINAL_PAIN",
        "HYPOGLYCEMIA_SYMPTOMS", "DEHYDRATION", "ANOREXIA", "ELECTROLYTE_FATIGUE",
        "INJECTION_REDNESS", "INJECTION_SWELLING", "INJECTION_BRUISING", "INJECTION_INDURATION",
        "BRAIN_FOG", "DIZZINESS", "HEADACHE", "LOW_MOOD", "LOW_ENERGY",
        "EARLY_SATIETY", "GASTROPARESIS_LIKE", "DYSGEUSIA", "GALLBLADDER_DISCOMFORT"
    ]

    public let groups: [Group]
    public let noteMaxLength: Int

    public init(groups: [Group], noteMaxLength: Int = Self.noteLimit) {
        self.groups = groups
        self.noteMaxLength = noteMaxLength
    }

    var entries: [Entry] {
        groups.flatMap(\.entries)
    }

    func entry(_ name: String) -> Entry? {
        entries.first { $0.entry == name }
    }
}
