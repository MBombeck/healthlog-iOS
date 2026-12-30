import Foundation
@testable import HealthLog
import Testing

private typealias Measurement = HealthLog.Measurement

/// #294: the one wording every list and detail page shows on a tap.
@Suite("Reading background (#294)")
@MainActor
struct ReadingBackgroundTests {
    private func reading(
        _ source: MeasurementSource,
        _ version: String? = nil,
        _ method: String? = nil,
        id: String = "m1"
    ) -> Measurement {
        var reading = Measurement(id: id, kind: .weight, recordedAt: .now, value: .scalar(72), source: source)
        reading.origin = ReadingOrigin(source: source, sourceVersion: version, recordingMethod: method)
        return reading
    }

    @Test("app, device and way of recording stand in one line, the source only where it is not shown")
    func line() {
        let watch = reading(.healthConnect, "com.sec.android.app.shealth|Galaxy Watch6", "AUTOMATIC")
        let method = HealthKitRecordingMethod.automatic.label
        #expect(ReadingBackground.originLine(watch, namesSource: false) == "Samsung Health, Galaxy Watch6, \(method)")
        #expect(ReadingBackground.originLine(watch, namesSource: true)
            == "Health Connect, Samsung Health, Galaxy Watch6, \(method)")
    }

    @Test("a phrase alone starts its line, a product name keeps its spelling")
    func capital() throws {
        let alone = try #require(ReadingBackground.originLine(reading(.external, nil, "MANUAL"), namesSource: false))
        #expect(alone.lowercased() == HealthKitRecordingMethod.manual.label.lowercased())
        #expect(alone.first?.isLowercase != true)
        #expect(ReadingBackground.originLine(reading(.appleHealth, "iPhone15,2"), namesSource: false) == "iPhone")
    }

    @Test("a reading that says nothing more has no note, a locked one has its reason")
    func empty() throws {
        #expect(ReadingBackground(reading(.withings), namesSource: false, explainsLock: true) == nil)
        #expect(ReadingBackground(reading(.withings), namesSource: true, explainsLock: false)?.origin == "Withings")
        let locked = try #require(ReadingBackground(reading(.garmin), namesSource: false, explainsLock: true))
        #expect(locked.origin == nil)
        #expect(locked.lock == String(localized: "measurement.readOnly.explain"))
        let night = try #require(ReadingBackground(
            reading(.appleHealth, "Watch7,1", id: "sleep:2026-12-03"), namesSource: false, explainsLock: true
        ))
        #expect(night.origin == "Apple Watch")
        #expect(night.lock == String(localized: "measurement.readOnly.aggregate"))
        #expect(night.spoken.hasPrefix("Apple Watch. "))
    }

    @Test("VoiceOver hears closed, or open and the lines themselves")
    func spokenState() throws {
        let watch = try #require(ReadingBackground(
            reading(.healthConnect, "com.strava|Watch 2"), namesSource: false, explainsLock: true
        ))
        #expect(watch.spokenState(isOpen: false) == String(localized: "Collapsed"))
        let open = watch.spokenState(isOpen: true)
        #expect(open.hasPrefix(String(localized: "Expanded")))
        #expect(open.contains("Strava, Watch 2"))
        #expect(open.hasSuffix(String(localized: "measurement.readOnly.explain")))
    }

    @Test("the phrases are translated")
    func phrases() {
        for method in [HealthKitRecordingMethod.active, .automatic, .manual] {
            #expect(!method.label.hasPrefix("measurement.recording"))
        }
        #expect(!String(localized: "measurement.background.hint").hasPrefix("measurement."))
    }

    @Test("a search for the app finds the reading that came through Apple Health")
    func search() {
        let rows = [reading(.appleHealth, "com.withings.wiScaleNG|Body+"), reading(.appleHealth, "iPhone15,2", id: "m2")]
        #expect(MeasurementListFilter.apply(rows, source: nil, query: "withings").map(\.id) == ["m1"])
    }
}
