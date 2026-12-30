import Foundation
import SwiftData

/// **What the Bluetooth pairing left on the device** (#316).
///
/// Up to 1.7.4 HealthLog paired Omron monitors itself. A reading the monitor
/// sent waited in a database of its own until the person confirmed it on the
/// devices page, and that page is gone. This is the last reader of the
/// database; ``RetiredCuffHandover`` settles what is in it and then removes
/// the files.
///
/// The model repeats the stored shape of the package that wrote it
/// (SpeziDevices 1.6.1, `StoredMeasurement`). Its names are the names on disk,
/// so they are not ours to improve.
enum RetiredCuffStore {
    static let readingsFile = "edu.stanford.spezidevices.health-measurements.sqlite"
    static let devicesFile = "edu.stanford.spezidevices.paired-devices.sqlite"

    @Model
    final class StoredMeasurement {
        @Attribute(.unique) var associatedMeasurement: UUID
        private(set) var measurement: Record
        private(set) var codableDevice: Device
        private(set) var storageDate: Date

        init(associatedMeasurement: UUID, measurement: Record, codableDevice: Device, storageDate: Date) {
            self.associatedMeasurement = associatedMeasurement
            self.measurement = measurement
            self.codableDevice = codableDevice
            self.storageDate = storageDate
        }
    }

    struct Record: Codable {
        enum MeasurementType: String, Codable {
            case weight, bloodPressure
        }

        let type: MeasurementType
        var bloodPressureMeasurement: BloodPressure?
        var bloodPressureFeatures: UInt16?
        var weightMeasurement: Weight?
        var weightScaleFeatures: UInt32?
    }

    /// Values as the monitor sent them: IEEE 11073 16-bit floats.
    struct BloodPressure: Codable {
        let systolicValue: UInt16
        let diastolicValue: UInt16
        let meanArterialPressure: UInt16
        let unit: String
        let timeStamp: Clock?
        let pulseRate: UInt16?
        let userId: UInt8?
        let measurementStatus: UInt16?
    }

    /// Never written: no scale could be paired. It is part of the shape.
    struct Weight: Codable {
        let weight: UInt16
        let unit: String
        let timestamp: Clock?
        let userId: UInt8?
        let bmi: UInt16?
        let height: UInt16?
    }

    /// The monitor's own clock, in local time.
    struct Clock: Codable {
        /// 0 stands for "not known".
        struct Month: RawRepresentable, Codable {
            let rawValue: UInt8
        }

        let year: UInt16
        let month: Month
        let day: UInt8
        let hours: UInt8
        let minutes: UInt8
        let seconds: UInt8
    }

    struct Device: Codable {
        let name: String?
        let manufacturer: String?
        let model: String?
        let hardwareVersion: String?
        let firmwareVersion: String?
        let softwareVersion: String?
        let localIdentifier: String?
        let udiDeviceIdentifier: String?
    }

    // MARK: - Reading and removing

    /// Every reading in the database, oldest first: the waiting ones, and
    /// answered ones the package failed to delete. Throws when the database cannot be
    /// opened (locked device); it then stays where it is.
    static func waitingReadings(in directory: URL) throws -> [RetiredCuffReading] {
        let url = directory.appending(path: readingsFile)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let container = try ModelContainer(for: StoredMeasurement.self, configurations: ModelConfiguration(url: url))
        let rows = try ModelContext(container).fetch(FetchDescriptor<StoredMeasurement>(sortBy: [SortDescriptor(\.storageDate)]))
        return rows.compactMap { RetiredCuffReading(stored: $0) }
    }

    static func hasReadings(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appending(path: readingsFile).path)
    }

    /// Removes both databases, each with its side files.
    static func removeFiles(in directory: URL) {
        for name in [readingsFile, devicesFile] {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appending(path: name + suffix))
            }
        }
    }
}

/// One waiting reading in the app's own terms.
struct RetiredCuffReading: Equatable {
    let id: UUID
    let systolic: Double
    let diastolic: Double
    let pulse: Double?
    let recordedAt: Date
}

extension RetiredCuffReading {
    /// `nil` for a reading the monitor itself marked as failed (a value that is
    /// not a number), one outside what a cuff can measure, or no blood pressure.
    /// The confirmation page refused the same ones.
    init?(stored: RetiredCuffStore.StoredMeasurement, calendar: Calendar = .current) {
        guard let raw = stored.measurement.bloodPressureMeasurement else { return nil }
        let toMmHg = raw.unit == "kPa" ? 7.500_62 : 1
        guard let systolic = Self.decode(raw.systolicValue).map({ $0 * toMmHg }), (40 ... 300).contains(systolic),
              let diastolic = Self.decode(raw.diastolicValue).map({ $0 * toMmHg }), (20 ... 200).contains(diastolic),
              systolic > diastolic + 5 else { return nil }
        id = stored.associatedMeasurement
        self.systolic = systolic
        self.diastolic = diastolic
        pulse = raw.pulseRate.flatMap(Self.decode).flatMap { (20 ... 250).contains($0) ? $0 : nil }
        recordedAt = Self.date(raw.timeStamp, received: stored.storageDate, calendar: calendar)
    }

    /// IEEE 11073 16-bit float: 4 bits exponent, 12 bits mantissa, both signed.
    /// Mantissas 0x7FE to 0x802 with exponent 0 stand for "no value".
    static func decode(_ bits: UInt16) -> Double? {
        guard !(0x07FE ... 0x0802).contains(bits) else { return nil }
        let mantissa = Int16(bitPattern: bits << 4) >> 4
        let exponent = Int16(bitPattern: bits) >> 12
        return Double(mantissa) * pow(10, Double(exponent))
    }

    /// The monitor's clock, unless it was never set: a time after the reading
    /// arrived, or more than a year before, is replaced by the arrival.
    static func date(_ clock: RetiredCuffStore.Clock?, received: Date, calendar: Calendar) -> Date {
        guard let clock, clock.month.rawValue > 0, clock.day > 0,
              let date = calendar.date(from: DateComponents(
                  year: Int(clock.year), month: Int(clock.month.rawValue), day: Int(clock.day),
                  hour: Int(clock.hours), minute: Int(clock.minutes), second: Int(clock.seconds)
              )),
              (received.addingTimeInterval(-365 * 86400) ... received.addingTimeInterval(86400)).contains(date) else { return received }
        return date
    }
}
