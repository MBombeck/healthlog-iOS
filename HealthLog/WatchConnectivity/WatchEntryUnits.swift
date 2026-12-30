import Foundation

/// **The unit the wrist enters glucose in: the account's.** Raw values
/// match the app's `GlucoseUnit`. The WIRE stays canonical: the watch converts
/// to mg/dL itself (``canonicalMgdL(fromDisplayed:)``) before it sends, so a
/// phone on any build stores what the wrist showed. A unit flag on the action
/// instead would let an older phone file 5.3 mmol/L as 5.3 mg/dL.
public enum WatchGlucoseUnit: String, Codable, Sendable, Hashable {
    case mgdL
    case mmolL

    /// mg/dL per mmol/L — the app's `UnitPreferences.mgdLToMmolL` factor
    /// inverted, and the server's `MGDL_PER_MMOL`.
    public static let mgdlPerMmol = 18.0182

    /// The unit label under the dialled value.
    public var suffix: String {
        switch self {
        case .mgdL: "mg/dL"
        case .mmolL: "mmol/L"
        }
    }

    /// Digital Crown bounds: the same 20…600 mg/dL band in either unit.
    public var entryRange: ClosedRange<Double> {
        switch self {
        case .mgdL: 20 ... 600
        case .mmolL: 1.1 ... 33.3
        }
    }

    /// Crown step: whole mg/dL, tenths of mmol/L.
    public var entryStep: Double {
        switch self {
        case .mgdL: 1
        case .mmolL: 0.1
        }
    }

    /// Where the crown starts.
    public var entryDefault: Double {
        switch self {
        case .mgdL: 100
        case .mmolL: 5.5
        }
    }

    /// The dialled value in canonical mg/dL — the phone entry path's arithmetic
    /// (`UnitPreferences.canonicalGlucose`: divide by `1 / 18.0182`), unrounded,
    /// so wrist and sheet store the identical number and it reads back as dialled.
    public func canonicalMgdL(fromDisplayed displayed: Double) -> Double {
        switch self {
        case .mgdL: displayed
        case .mmolL: displayed / (1.0 / Self.mgdlPerMmol)
        }
    }

    public func displayed(fromMgdL mgdL: Double) -> Double {
        switch self {
        case .mgdL: mgdL
        case .mmolL: mgdL * (1.0 / Self.mgdlPerMmol)
        }
    }
}

/// **#365 (F4) — the unit the wrist enters weight in: the one the app
/// shows.** The watch only knew kilograms, so 180 pounds went out as 180 kg.
/// The wire stays kilograms, like ``WatchGlucoseUnit`` stays mg/dL.
public enum WatchWeightUnit: String, Codable, Sendable, Hashable {
    case kg
    case lb

    /// Pounds per kilogram, the app's `UnitPreferences.kgToLb`.
    public static let poundsPerKg = 2.2046226218

    public var suffix: String {
        rawValue
    }

    /// Digital Crown bounds: the same 20…300 kg band in either unit.
    public var entryRange: ClosedRange<Double> {
        switch self {
        case .kg: 20 ... 300
        case .lb: 44 ... 660
        }
    }

    public var entryStep: Double {
        0.1
    }

    /// Where the crown starts.
    public var entryDefault: Double {
        switch self {
        case .kg: 70
        case .lb: 154
        }
    }

    /// The dialled value in canonical kilograms, the phone's own arithmetic.
    public func canonicalKg(fromDisplayed displayed: Double) -> Double {
        switch self {
        case .kg: displayed
        case .lb: displayed / Self.poundsPerKg
        }
    }

    public func displayed(fromKg kg: Double) -> Double {
        switch self {
        case .kg: kg
        case .lb: kg * Self.poundsPerKg
        }
    }
}

/// **#365 (F4) — the unit the wrist enters blood pressure in.** The wire
/// stays mmHg.
public enum WatchBloodPressureUnit: String, Codable, Sendable, Hashable {
    case mmHg
    case kPa

    /// kPa per mmHg, the app's `UnitPreferences.mmHgToKPa`.
    public static let kPaPerMmHg = 0.133322387415

    public var suffix: String {
        rawValue
    }

    /// Digital Crown bounds: the same 60…260 mmHg band in either unit.
    public var systolicRange: ClosedRange<Double> {
        switch self {
        case .mmHg: 60 ... 260
        case .kPa: 8 ... 34.6
        }
    }

    /// The same 40…160 mmHg band in either unit.
    public var diastolicRange: ClosedRange<Double> {
        switch self {
        case .mmHg: 40 ... 160
        case .kPa: 5.4 ... 21.3
        }
    }

    public var entryStep: Double {
        switch self {
        case .mmHg: 1
        case .kPa: 0.1
        }
    }

    public var systolicDefault: Double {
        switch self {
        case .mmHg: 120
        case .kPa: 16
        }
    }

    public var diastolicDefault: Double {
        switch self {
        case .mmHg: 80
        case .kPa: 10.7
        }
    }

    /// The dialled value in canonical mmHg, the phone's own arithmetic.
    public func canonicalMmHg(fromDisplayed displayed: Double) -> Double {
        switch self {
        case .mmHg: displayed
        case .kPa: displayed / Self.kPaPerMmHg
        }
    }

    public func displayed(fromMmHg mmHg: Double) -> Double {
        switch self {
        case .mmHg: mmHg
        case .kPa: mmHg * Self.kPaPerMmHg
        }
    }
}

/// The units every wrist entry is dialled in.
public struct WatchEntryUnits: Sendable, Hashable {
    public let weight: WatchWeightUnit
    public let bloodPressure: WatchBloodPressureUnit
    public let glucose: WatchGlucoseUnit

    public init(
        weight: WatchWeightUnit = .kg, bloodPressure: WatchBloodPressureUnit = .mmHg, glucose: WatchGlucoseUnit = .mgdL
    ) {
        self.weight = weight
        self.bloodPressure = bloodPressure
        self.glucose = glucose
    }
}

public extension WatchSnapshot {
    var entryUnits: WatchEntryUnits {
        WatchEntryUnits(weight: weightUnit, bloodPressure: bloodPressureUnit, glucose: glucoseUnit)
    }
}
