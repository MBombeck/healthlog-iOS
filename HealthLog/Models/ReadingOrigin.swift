import Foundation

/// Where a relayed reading came from, beyond its source (#294).
///
/// Apple Health and Health Connect are relays: some device took the reading,
/// some app wrote it. The server keeps both in one column
/// (`externalSourceVersion`) and how the reading came about in another
/// (`recordingMethod`, server 1.51.0). The rules are those of the server's
/// `src/lib/measurements/reading-origin.ts`, with two differences on purpose:
/// an app without a known name is left out instead of being shown as its
/// package id, and a name the source or the device already says is not said
/// twice.
public struct ReadingOrigin: Codable, Sendable, Hashable {
    /// The app that wrote the reading ("Samsung Health").
    public let app: String?
    /// The device that took it ("Apple Watch", "Withings Body+").
    public let device: String?
    /// How it came about, when the writer said so.
    public let method: HealthKitRecordingMethod?

    /// `nil` when the row says nothing beyond its source.
    init?(source: MeasurementSource, sourceVersion: String?, recordingMethod: String?) {
        let parts = Self.parts(source: source, stored: sourceVersion)
        let method = recordingMethod.flatMap(HealthKitRecordingMethod.init(rawValue:))
        app = parts.app
        device = parts.device
        // "Manual, entered by hand" says one thing twice.
        self.method = source == .manual && method == .manual ? nil : method
        if app == nil, device == nil, self.method == nil { return nil }
    }

    /// App and device as one searchable text.
    var searchText: String {
        [app, device].compactMap(\.self).joined(separator: " ")
    }
}

private extension ReadingOrigin {
    static let separator: Character = "|"

    /// Two shapes are stored: `<package>|<device>`, which Health Connect
    /// writes, and the bare product type of Apple Health (`Watch7,1`). The
    /// shape decides and not the source, so a row of either relay reads right
    /// whichever way the server stores it.
    static func parts(source: MeasurementSource, stored: String?) -> (app: String?, device: String?) {
        guard source == .appleHealth || source == .healthConnect,
              let stored = stored?.trimmingCharacters(in: .whitespacesAndNewlines), !stored.isEmpty else { return (nil, nil) }
        guard let bar = stored.firstIndex(of: separator) else {
            return (nil, source == .appleHealth ? appleDevice(productType: stored) : nil)
        }
        let package = stored[..<bar].trimmingCharacters(in: .whitespaces)
        let device = deviceName(stored[stored.index(after: bar)...].trimmingCharacters(in: .whitespaces))
        var app = appNames[package.lowercased()]
        if let name = app, device?.lowercased().hasPrefix(name.lowercased()) == true { app = nil }
        return (app, device)
    }

    /// `Watch7,1` as the device family; a version number ("17.4") is no device.
    static func appleDevice(productType: String) -> String? {
        let families = [("Watch", "Apple Watch"), ("iPhone", "iPhone"), ("iPad", "iPad")]
        return families.first { prefix, _ in
            productType.hasPrefix(prefix) && productType.dropFirst(prefix.count).first?.isNumber == true
        }?.1
    }

    /// Apple's own maker name is a legal form nobody reads on a device
    /// ("Apple Inc. Watch"); every other device keeps the name it came with.
    static func deviceName(_ stored: String) -> String? {
        let maker = "Apple Inc. "
        guard stored.hasPrefix(maker) else { return stored.isEmpty ? nil : stored }
        let model = String(stored.dropFirst(maker.count))
        return model == "Watch" ? "Apple Watch" : model
    }

    /// Apps by the name people know them by, keyed by package or bundle id in
    /// lower case. The first block is the server's table; Apple Health and
    /// Health Connect themselves are missing, because the source names them.
    static let appNames: [String: String] = [
        "com.sec.android.app.shealth": "Samsung Health",
        "com.samsung.android.wear.shealth": "Samsung Health",
        "com.google.android.apps.fitness": "Google Fit",
        "com.fitbit.fitbitmobile": "Fitbit",
        "com.withings.wiscale2": "Withings",
        "com.garmin.android.apps.connectmobile": "Garmin Connect",
        "com.strava": "Strava",
        "com.xiaomi.wearable": "Mi Fitness",
        "com.huami.watch.hmwatchmanager": "Zepp",
        "com.huawei.health": "Huawei Health",
        "com.ouraring.oura": "Oura",
        "com.polar.polarflow": "Polar Flow",
        "com.whoop.android": "WHOOP",
        "com.myfitnesspal.android": "MyFitnessPal",
        "com.cronometer.android": "Cronometer",
        "com.urbandroid.sleep": "Sleep as Android",
        "com.omronhealthcare.omronconnect": "OMRON connect",
        "nl.appyhapps.healthsync": "Health Sync",
        "com.runtastic.android": "adidas Running",
        "com.nike.plusgps": "Nike Run Club",
        "com.wahoofitness.fitness": "Wahoo",
        // The iPhone apps whose bundle id differs from the Android package.
        "com.withings.wiscaleng": "Withings",
        "com.garmin.connect.mobile": "Garmin Connect",
        "com.strava.stravaride": "Strava",
        "com.myfitnesspal.mfp": "MyFitnessPal",
        "com.nike.nikeplus-gps": "Nike Run Club"
    ]
}

extension MeasurementWireDTO {
    private enum OriginKey: String, CodingKey {
        case externalSourceVersion, recordingMethod
    }

    /// The row's origin. A missing key (an older server), `null` or a value
    /// of another type reads as "not said" and never costs the row.
    static func decodeOrigin(from decoder: Decoder, source: ServerMeasurementSource?) -> ReadingOrigin? {
        guard let source, let row = try? decoder.container(keyedBy: OriginKey.self) else { return nil }
        return ReadingOrigin(
            source: source.toDomain(),
            sourceVersion: try? row.decodeIfPresent(String.self, forKey: .externalSourceVersion),
            recordingMethod: try? row.decodeIfPresent(String.self, forKey: .recordingMethod)
        )
    }

    /// The two wire rows of one blood pressure as one reading: the systolic
    /// row leads, the diastolic row fills in what the first does not say.
    static func pairedBloodPressure(systolic sys: MeasurementWireDTO, diastolic dia: MeasurementWireDTO) -> Measurement {
        // swiftlint:disable:next hl_no_rebuilt_measurement - the one translation of a pair from the wire
        var reading = Measurement(
            id: sys.id, // primary id is systolic
            kind: .bloodPressure,
            recordedAt: sys.measuredAt,
            value: .bloodPressure(systolic: sys.value, diastolic: dia.value),
            note: sys.notes ?? dia.notes,
            source: sys.source?.toDomain() ?? .manual,
            externalUUID: sys.externalId,
            // Both peer ids, so an edit updates BOTH server rows.
            bloodPressureDiastolicId: dia.id
        )
        reading.appleHealthMirror = pairedAppleHealthMirror(sys, dia)
        reading.timeZone = sys.timeZone ?? dia.timeZone
        reading.origin = sys.origin ?? dia.origin
        return reading
    }
}
