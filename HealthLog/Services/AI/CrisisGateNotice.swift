import Foundation

/// **WO-171 — what the app shows instead of a model answer after a
/// ``CrisisGate`` hit.** Data only; ``CoachCrisisCard`` renders it.
///
/// The numbers follow the device region (`Locale.current.region`), not the
/// interface language: a German speaker in the US needs 911 and 988, an
/// English interface in Germany needs 112 and the TelefonSeelsorge.
///
/// - Emergency number: 911 in North America, 999 in the UK, 000 in Australia,
///   111 in New Zealand, 119 in South Korea, Japan and Taiwan, 192 (SAMU) in
///   Brazil, 120 (the ambulance) in mainland China, 999 in Hong Kong and Macau,
///   112 everywhere else (the EU-wide number, which also reaches the
///   emergency services in Russia, and the fallback when the region is
///   unknown).
/// - Crisis lines (suicidality only): the country set the PHQ-9 crisis card
///   already bundles (``CrisisResourceFallback/byRegion``: 988 in the US,
///   TelefonSeelsorge 0800 111 0 111 in Germany, 113 in the Netherlands, 109
///   in South Korea, CVV 188 in Brazil, SNS 24 and SOS Voz Amiga in
///   Portugal, 3114 in France, Telefono Amico in Italy, 116 123 and 116 111
///   in Poland, 12356 in mainland China, …); anywhere else the worldwide
///   directory findahelpline.com. One source for both surfaces, so a number
///   corrected for the PHQ-9 card is corrected here too. Russia has no set in
///   the server's `crisis-resources.ts` (no national line for adults with a
///   primary source), so it gets the directory.
public struct CrisisGateNotice: Sendable, Equatable {
    public let kind: CrisisGate.Kind
    public let emergencyNumber: String
    /// Empty for an emergency; the crisis lines for suicidality.
    public let crisisResources: [CrisisResource]

    public init(kind: CrisisGate.Kind, emergencyNumber: String, crisisResources: [CrisisResource]) {
        self.kind = kind
        self.emergencyNumber = emergencyNumber
        self.crisisResources = crisisResources
    }

    /// The notice for a gate hit in `region` (ISO 3166 code, any case).
    public static func make(
        kind: CrisisGate.Kind,
        region: String? = Locale.current.region?.identifier
    ) -> CrisisGateNotice {
        let code = (region ?? "").lowercased()
        let resources: [CrisisResource] = switch kind {
        case .emergency:
            []
        case .suicidality:
            CrisisResourceFallback.byRegion[code]?.resources
                ?? [CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])]
        }
        return CrisisGateNotice(kind: kind, emergencyNumber: emergencyNumber(forRegion: code), crisisResources: resources)
    }

    /// The notice that stands next to an answer ``MDRSafetyFilter`` held back.
    /// "Call 911 and take two tablets" is refused as a whole, and the call must
    /// not get lost with the dose. Any service counts, whether the answer sent
    /// there or away from it. `nil` when it named none.
    static func forWithheldAnswer(
        _ answer: String,
        region: String? = Locale.current.region?.identifier
    ) -> CrisisGateNotice? {
        if let match = CrisisGate.evaluate(answer) { return make(kind: match.kind, region: region) }
        return MDRSafetyFilter.mentionsEmergencyService(answer) ? make(kind: .emergency, region: region) : nil
    }

    /// Regions whose emergency number is not 112.
    static let emergencyNumbers: [String: String] = [
        "us": "911", "ca": "911", "mx": "911", "pr": "911",
        "gb": "999",
        "au": "000",
        "nz": "111",
        "kr": "119", "jp": "119", "tw": "119",
        "br": "192",
        "cn": "120",
        "hk": "999", "mo": "999"
    ]

    /// The emergency number for a lower-cased region code; 112 when the region
    /// is unknown or uses it.
    static func emergencyNumber(forRegion code: String) -> String {
        emergencyNumbers[code] ?? "112"
    }

    /// The `tel:` URL of a phone number ("0800 111 0 111" → `tel:08001110111`).
    public static func telURL(_ number: String) -> URL? {
        let digits = number.filter(\.isNumber)
        return digits.isEmpty ? nil : URL(string: "tel:\(digits)")
    }

    /// Plain-text form of the notice for a surface without the card (the
    /// Mini-Coach message log): the localized title, the body and the
    /// numbers, in the interface language.
    public var plainText: String {
        var lines = [title, body, String(format: String(localized: "coach.crisis.call"), emergencyNumber)]
        for resource in crisisResources {
            lines.append(resource.contacts.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }

    public var title: String {
        switch kind {
        case .emergency: String(localized: "coach.crisis.emergency.title")
        case .suicidality: String(localized: "coach.crisis.suicidality.title")
        }
    }

    public var body: String {
        switch kind {
        case .emergency:
            String(format: String(localized: "coach.crisis.emergency.body"), emergencyNumber)
        case .suicidality:
            String(format: String(localized: "coach.crisis.suicidality.body"), emergencyNumber)
        }
    }
}
