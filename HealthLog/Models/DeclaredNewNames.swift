import Foundation

/// **The newer names this build can show, told to the server in one place.**
///
/// Server 1.51 serves readiness parts and nutrients that no app before 1.8
/// has a word for. It holds them back until a Bearer read names their feature
/// key in `X-HealthLog-Hero-Item-Kinds` (contract `alte-apps-neue-namen.md`,
/// server PR #2277). ``APIClient`` puts
/// the line on every read, so a route that starts to carry such parts needs
/// nothing of its own; an entry a route does not know is ignored there.
///
/// Only what the app has a name for belongs in ``readable``.
/// `health-connect.screen-time` is missing on purpose: the app has no screen
/// for the Android screen time types, and naming the key would fill the list
/// of readings with rows without a name. Whoever adds it also names it on
/// `POST /api/measurements/delete-matching`, should the app ever call that:
/// the server deletes what the same app's list shows.
public enum DeclaredNewNames {
    /// The keys whose names this build shows.
    static let readable: [ServerFeatureKey] = [ServerFeatureKey.readinessNightParts, ServerFeatureKey.nutrientMealCodes]

    /// The line a read carries, `nil` while the server lists no key that
    /// reads it. The kinds of Home come first, as on a layout save, then the
    /// offer of the blood pressure week, then the names above.
    static func readValue(featureKeys: String?) -> String? {
        let names = readable.filter { ServerFeatureKeys.isOpen($0, in: featureKeys) }.map(\.rawValue)
        let offersWeek = ServerFeatureKeys.isOpen(.bloodPressureWeek, in: featureKeys)
        guard !names.isEmpty || offersWeek || ServerFeatureKeys.isOpen(.sleepNightRating, in: featureKeys) else { return nil }
        let offer = offersWeek ? [DailyAsk.Kind.bloodPressureWeekOffer.rawValue] : []
        return ([HeroItemKind.declaredHeaderValue(featureKeys: featureKeys)] + offer + names).joined(separator: ",")
    }

    /// Puts the line on a read. A write keeps what its repository set: the
    /// layout save names the switches it carries, and nothing else reads it.
    static func declare(on request: inout URLRequest, method: HTTPMethod, featureKeys: String? = ServerFeatureKeys.storedValue()) {
        guard method == .get, let value = readValue(featureKeys: featureKeys) else { return }
        request.setValue(value, forHTTPHeaderField: HeroItemKind.declaredHeader)
    }

    /// What a stored answer was asked with, for the key of its cache row. The
    /// same route answers differently once a name is declared, so a row from
    /// before the update, or from before the server had the key, is not read
    /// again. Empty as long as nothing is declared: those rows stay valid.
    static func cacheMark(_ key: ServerFeatureKey, featureKeys: String? = ServerFeatureKeys.storedValue()) -> String {
        readable.contains(key) && ServerFeatureKeys.isOpen(key, in: featureKeys) ? "+\(key.rawValue)" : ""
    }
}

/// **What stands for a name the server sent.** The app's own word where it
/// has one, in the app's language, else the server's `label`, else nothing:
/// the caller leaves the row out. The raw word is never shown.
///
/// Only a row the server worked out may be left out. What the person entered
/// or picked (a mood tag, a symptom, a category, a nutrient of a supplement)
/// always stays on screen: without a name it reads as ``readable(_:)``.
public enum ServerName {
    /// `raw` is the word the label stands for: the server sends the code
    /// itself where it has no name either, and that is none.
    static func shown(own: String?, label: String?, raw: String? = nil) -> String? {
        if let own, !own.isEmpty { return own }
        guard let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty, label != raw else { return nil }
        return label
    }

    /// The app's name for a measurement type of the server.
    static func measurement(_ type: String) -> String? {
        guard let kind = ServerMeasurementType(rawValue: type.uppercased())?.metricKind, kind != .unknown else { return nil }
        return kind.displayName
    }

    /// The key itself as words ("mood.tag.night_shift", "Night shift"), for
    /// what the person entered and nobody has named yet.
    static func readable(_ key: String) -> String {
        let last = key.split(separator: ".").last.map(String.init) ?? key
        let words = last.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return String(localized: "Unknown") }
        let calm = words == words.uppercased() ? words.lowercased() : words
        return calm.prefix(1).uppercased() + calm.dropFirst()
    }

    /// The catalog's text behind a key put together from a server word, `nil`
    /// where the catalog has none (`String(localized:)` then echoes the key).
    static func catalog(_ key: String) -> String? {
        let text = String(localized: String.LocalizationValue(key))
        return text == key || text.isEmpty ? nil : text
    }
}
