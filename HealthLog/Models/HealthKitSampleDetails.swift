import Foundation

/// How a reading came into Apple Health (#295), in the server's words.
///
/// `ACTIVE` (recorded during a session the person started) is never sent:
/// HealthKit does not say of a single sample that it belongs to a workout, and
/// a guess would be stored as a fact. Such a sample leaves the field out.
public enum HealthKitRecordingMethod: String, Codable, Sendable, Equatable {
    case active = "ACTIVE"
    case automatic = "AUTOMATIC"
    case manual = "MANUAL"
}

/// Apple Health's own two words for the time of a glucose reading (#296).
/// Sent as they are; the server decides what they mean.
public enum HealthKitGlucoseMealTime: String, Codable, Sendable, Equatable {
    case preprandial
    case postprandial
}

/// What a sample says about itself beyond its value: the app that wrote it,
/// the device, how it was recorded, and for glucose the time around a meal.
///
/// Pure rules over plain values; `HealthKitSampleDetails+Sample.swift` reads
/// them off an `HKSample`.
enum HealthKitSampleDetails {
    static let originCapability = "apple-health.record-origin"
    static let mealTimeCapability = "apple-health.glucose-meal-time"

    /// The origin column of the server holds 120 characters. A longer bundle
    /// id is left out (half an id names nothing), a longer name is cut.
    static let maxLength = 120

    /// The writing app's bundle id without what identifies a device or person.
    ///
    /// Apple writes the samples of an iPhone or a Watch under
    /// `com.apple.health.<UUID of the device>`. The UUID goes: it says nothing
    /// about the origin that the device fields do not say, and it is a
    /// permanent mark of one device. The source's NAME is never read, because
    /// it is usually the person's ("Robins Apple Watch").
    static func bundleID(_ raw: String?) -> String? {
        guard var bundle = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !bundle.isEmpty else { return nil }
        while let dot = bundle.lastIndex(of: "."), UUID(uuidString: String(bundle[bundle.index(after: dot)...])) != nil {
            bundle = String(bundle[..<dot])
        }
        guard !bundle.isEmpty, UUID(uuidString: bundle) == nil, bundle.utf16.count <= maxLength else { return nil }
        return bundle
    }

    /// A maker's or model's name on one line, cut to ``maxLength``.
    static func deviceText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let words = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        let text = words.joined(separator: " ").limited(toUTF16: maxLength)
        return text.isEmpty ? nil : text
    }

    /// Types a workout, or a session the person starts, records as well.
    /// Whether one of their samples came from one cannot be told, so they carry
    /// no method unless typed in.
    static let recordedInSessionsToo: Set<String> = [
        "HKQuantityTypeIdentifierHeartRate",
        "HKQuantityTypeIdentifierHeartRateRecoveryOneMinute",
        "HKQuantityTypeIdentifierVO2Max",
        "HKQuantityTypeIdentifierWorkoutEffortScore",
        "HKQuantityTypeIdentifierEstimatedWorkoutEffortScore",
        "HKCategoryTypeIdentifierMindfulSession"
    ]

    /// `MANUAL` when Apple Health says the person typed it, `AUTOMATIC` when a
    /// device took it, `nil` when neither is known. Many apps write typed
    /// values without saying so, therefore no device means no claim.
    static func recordingMethod(typeIdentifier: String, wasUserEntered: Bool?, hasDevice: Bool) -> HealthKitRecordingMethod? {
        if wasUserEntered == true { return .manual }
        guard hasDevice, !recordedInSessionsToo.contains(typeIdentifier) else { return nil }
        return .automatic
    }

    /// A kept row as it may go out now: the server can have changed or lost
    /// the feature since the row was made.
    static func listed(_ entry: HealthKitBatchEntryDTO, defaults: UserDefaults = .standard) -> HealthKitBatchEntryDTO {
        var row = entry
        if !KnownServerVersion.hasCapability(originCapability, defaults: defaults) {
            row.sourceBundleId = nil
            row.deviceManufacturer = nil
            row.deviceModel = nil
            row.recordingMethod = nil
        }
        if !KnownServerVersion.hasCapability(mealTimeCapability, defaults: defaults) { row.glucoseMealTime = nil }
        return row
    }

    /// `HKBloodGlucoseMealTime` as it stands in the metadata.
    static func mealTime(rawValue: Int?) -> HealthKitGlucoseMealTime? {
        switch rawValue {
        case 1: .preprandial
        case 2: .postprandial
        default: nil
        }
    }
}
