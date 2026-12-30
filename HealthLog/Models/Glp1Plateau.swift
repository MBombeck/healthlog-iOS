import Foundation

/// **`GET /api/insights/glp1-plateau`** (server v1.28.21, #283).
///
/// The server compares the weight over a fixed window once a GLP-1 medication
/// has been taken at one dose for at least that long, and answers `null` in
/// every other case. The app reads the figures as they come and works out none
/// of them itself.
public struct Glp1Plateau: Codable, Sendable, Equatable {
    /// The medication the figures are about (server 1.51.0,
    /// `insights.glp1-plateau-medication`); `nil` from an older server.
    public let medicationId: String?
    /// The first word of the medication's name. Before 1.51.0 it is all that
    /// ties the answer to a page (``belongs(to:among:)``).
    public let drug: String
    public let doseValue: Double
    public let doseUnit: String
    /// `YYYY-MM-DD`.
    public let doseSince: String
    /// Kilograms over the window, negative for a loss.
    public let weightDeltaKg: Double
    public let readingsCount: Int

    public init(
        medicationId: String? = nil,
        drug: String,
        doseValue: Double,
        doseUnit: String,
        doseSince: String,
        weightDeltaKg: Double,
        readingsCount: Int
    ) {
        self.medicationId = medicationId
        self.drug = drug
        self.doseValue = doseValue
        self.doseUnit = doseUnit
        self.doseSince = doseSince
        self.weightDeltaKg = weightDeltaKg
        self.readingsCount = readingsCount
    }

    /// The route's answer: the comparison, or `null`, and the window it uses.
    public struct Answer: Codable, Sendable, Equatable {
        public let plateau: Glp1Plateau?
        public let windowDays: Int

        public init(plateau: Glp1Plateau?, windowDays: Int) {
            self.plateau = plateau
            self.windowDays = windowDays
        }
    }

    /// Whether the figures are those of `medication`: the one the server names
    /// by its id. Without an id it is one of the active GLP-1 medications,
    /// named by its first word; with two of the same first word nobody can say
    /// which, and neither page shows them.
    public func belongs(to medication: Medication, among medications: [Medication]) -> Bool {
        if let medicationId { return medicationId == medication.id }
        guard Self.isCandidate(medication), Self.firstWord(medication.name) == drug else { return false }
        return !medications.contains {
            $0.id != medication.id && Self.isCandidate($0) && Self.firstWord($0.name) == drug
        }
    }

    private static func isCandidate(_ medication: Medication) -> Bool {
        medication.active && medication.treatmentClass == "GLP1"
    }

    /// The server's own split: whitespace or an underscore ends the word.
    static func firstWord(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace || $0 == "_" }).first.map(String.init) ?? trimmed
    }
}
