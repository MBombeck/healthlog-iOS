#if DEBUG
    import Foundation

    /// **Server 1.50 B — treatment series and the night's lines.**
    ///
    /// Under `-uitest-s150b` the fixture server answers in the shapes of
    /// `release/v1.50.0`:
    /// - `GET /api/treatment-series`: a running physiotherapy series (3 of 6,
    ///   one booked, one cancelled) and a completed open-ended one;
    /// - `GET /api/treatment-series/ser_physio`: that series with its sessions;
    /// - `GET /api/encounters`: the booked next session, "Sitzung 4 von 6";
    /// - `GET /api/sleep/night`: last night with `overlays` (pulse and room
    ///   temperature as lines, HRV and the skin temperature deviation as
    ///   single values).
    /// Dates are relative to today. Invented values only; no real person.
    enum Server150BFixtures {
        static let argument = "-uitest-s150b"

        static func response(forPath path: String, method: String) -> (status: Int, body: Data)? {
            guard method == "GET", ProcessInfo.processInfo.arguments.contains(argument) else { return nil }
            switch path {
            case "/api/treatment-series":
                return envelope(#"{"series":[\#(physio(detail: false)),\#(finished)]}"#)
            case "/api/treatment-series/ser_physio":
                return envelope(physio(detail: true))
            case "/api/encounters":
                return envelope(#"{"upcoming":[\#(visit("enc_s4", dayOffset: 3, status: "PLANNED", number: "4"))],"past":[]}"#)
            case "/api/sleep/night":
                return envelope(sleepNight)
            default:
                return nil
            }
        }

        private static func envelope(_ data: String) -> (Int, Data) {
            (200, Data(#"{"data":\#(data),"error":null}"#.utf8))
        }

        // MARK: - Series

        private static let performer = #"{"id":"pr_move","name":"Praxis Bewegung","specialty":"Physiotherapie","#
            + #""practice":null,"location":null,"phone":null,"note":null,"createdAt":"2026-01-01T00:00:00.000Z","#
            + #""updatedAt":"2026-01-01T00:00:00.000Z"}"#
        private static let prescriber = #"{"id":"pr_weber","name":"Dr. Weber","specialty":"Orthopädie","#
            + #""practice":null,"location":null,"phone":null,"note":null,"createdAt":"2026-01-01T00:00:00.000Z","#
            + #""updatedAt":"2026-01-01T00:00:00.000Z"}"#

        private static func physio(detail: Bool) -> String {
            let visits = detail
                ? #","visits":[\#(visit("enc_s1", dayOffset: -18, status: "DONE", number: "1")),"#
                + #"\#(visit("enc_s2", dayOffset: -11, status: "DONE", number: "2")),"#
                + #"\#(visit("enc_sx", dayOffset: -7, status: "CANCELLED", number: "null")),"#
                + #"\#(visit("enc_s3", dayOffset: -4, status: "DONE", number: "3")),"#
                + #"\#(visit("enc_s4", dayOffset: 3, status: "PLANNED", number: "4"))]"#
                : ""
            return #"{"id":"ser_physio","title":"Physiotherapie, linkes Knie","kind":"THERAPY","plannedSessions":6,"#
                + #""startsOn":"\#(dayKey(-20))","validUntil":"\#(dayKey(40))","endedOn":null,"status":"ACTIVE","#
                + #""sessions":{"done":3,"booked":1,"cancelled":1,"remaining":3},"#
                + #""firstSessionAt":"\#(instant(-18, 8, 0))","lastSessionAt":"\#(instant(-4, 8, 0))","#
                + #""nextSessionAt":"\#(instant(3, 8, 0))","prescriber":\#(prescriber),"performer":\#(performer),"#
                + #""condition":{"id":"ep_knee","label":"Kniebeschwerden links","date":"\#(dayKey(-30))","redacted":false},"#
                + #""note":"Verordnung 6x KG, Kniegelenk links","createdAt":"\#(instant(-20, 10, 0))","#
                + #""updatedAt":"\#(instant(-4, 10, 0))"\#(visits)}"#
        }

        private static var finished: String {
            #"{"id":"ser_back","title":"Rückenschule","kind":"THERAPY","plannedSessions":null,"#
                + #""startsOn":"\#(dayKey(-120))","validUntil":null,"endedOn":"\#(dayKey(-60))","status":"COMPLETED","#
                + #""sessions":{"done":8,"booked":0,"cancelled":0,"remaining":null},"#
                + #""firstSessionAt":"\#(instant(-118, 17, 0))","lastSessionAt":"\#(instant(-62, 17, 0))","#
                + #""nextSessionAt":null,"prescriber":null,"performer":null,"condition":null,"note":null,"#
                + #""createdAt":"\#(instant(-120, 10, 0))","updatedAt":"\#(instant(-60, 10, 0))"}"#
        }

        private static func visit(_ id: String, dayOffset: Int, status: String, number: String) -> String {
            #"{"id":"\#(id)","occurredAt":"\#(instant(dayOffset, 8, 0))","status":"\#(status)","kind":"THERAPY","#
                + #""practitioner":\#(performer),"reason":null,"outcome":null,"bodySite":null,"laterality":null,"#
                + #""reminderNextDueAt":null,"links":{"documents":[],"labResults":[],"conditions":[]},"#
                + #""series":{"id":"ser_physio","title":"Physiotherapie, linkes Knie","sessionNumber":\#(number),"#
                + #""plannedSessions":6},"createdAt":"2026-10-01T00:00:00.000Z","updatedAt":"2026-10-01T00:00:00.000Z"}"#
        }

        // MARK: - Sleep

        /// 23:00 to 06:40 local, with a pulse line that dips in deep sleep and
        /// leaves a 40-minute gap (the watch off the wrist), and a room that
        /// cools through the night.
        private static var sleepNight: String {
            let start = date(0, 23, 0, dayShift: -1)
            let end = date(0, 6, 40)
            let segments = [
                ("CORE", 0, 40), ("DEEP", 40, 55), ("CORE", 95, 60), ("REM", 155, 30), ("AWAKE", 185, 5),
                ("CORE", 190, 70), ("DEEP", 260, 35), ("CORE", 295, 75), ("REM", 370, 50), ("CORE", 420, 40)
            ].map { stage, from, minutes in
                #"{"stage":"\#(stage)","start":"\#(iso(start, plus: from))","end":"\#(iso(start, plus: from + minutes))","minutes":\#(minutes)}"#
            }
            let gridFrom = start.addingTimeInterval(-15 * 60)
            let buckets = Int(end.timeIntervalSince(gridFrom) / 300) + 3
            let pulse = (3 ..< buckets - 3).compactMap { index -> String? in
                guard !(150 ... 190).contains(index * 5) else { return nil } // off the wrist
                let minute = Double(index * 5)
                let value = 58 - 6 * sin(minute / 460 * .pi) + 2 * sin(minute / 23)
                return point(gridFrom, index, value)
            }
            let room = stride(from: 3, to: buckets - 3, by: 2).map { index in
                point(gridFrom, index, 20.4 - Double(index) * 0.018)
            }
            let overlays = #"{"from":"\#(iso(gridFrom, plus: 0))","to":"\#(iso(end, plus: 15))","bucketMinutes":5,"metrics":["#
                + #"{"kind":"pulse","type":"PULSE","unit":"bpm","source":"APPLE_HEALTH","points":[\#(pulse.joined(separator: ","))],"#
                + #""nightValue":null,"summary":{"min":50,"max":61,"avg":55.2}},"#
                + #"{"kind":"hrv","type":"HEART_RATE_VARIABILITY","unit":"ms","source":"APPLE_HEALTH","points":[],"#
                + #""nightValue":46,"summary":null},"#
                + #"{"kind":"skinTemperature","type":"BODY_TEMPERATURE_DEVIATION","unit":"°C","source":"OURA","points":[],"#
                + #""nightValue":-0.3,"summary":null},"#
                + #"{"kind":"roomTemperature","type":"INDOOR_TEMPERATURE","unit":"°C","source":"NETATMO","#
                + #""points":[\#(room.joined(separator: ","))],"nightValue":null,"summary":{"min":18.8,"max":20.3,"avg":19.5}}]}"#
            return #"{"main":{"night":"\#(dayKey(0))","source":"APPLE_HEALTH","start":"\#(iso(start, plus: 0))","#
                + #""end":"\#(iso(end, plus: 0))","asleepMinutes":455,"inBedMinutes":460,"awakeMinutes":5,"awakenings":1,"#
                + #""reconstructed":false,"stages":{"CORE":285,"DEEP":90,"REM":80,"AWAKE":5},"#
                + #""segments":[\#(segments.joined(separator: ","))]},"naps":[],"overlays":\#(overlays)}"#
        }

        private static func point(_ gridFrom: Date, _ index: Int, _ value: Double) -> String {
            let rounded = (value * 10).rounded() / 10
            return #"{"at":"\#(iso(gridFrom, plus: index * 5))","value":\#(rounded),"min":\#(rounded - 1),"max":\#(rounded + 1)}"#
        }

        // MARK: - Time

        private static let calendar = Calendar.current

        private static func date(_ dayOffset: Int, _ hour: Int, _ minute: Int, dayShift: Int = 0) -> Date {
            let day = calendar.date(byAdding: .day, value: dayOffset + dayShift, to: calendar.startOfDay(for: .now)) ?? .now
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        }

        private static func instant(_ dayOffset: Int, _ hour: Int, _ minute: Int) -> String {
            iso(date(dayOffset, hour, minute), plus: 0)
        }

        private static func iso(_ date: Date, plus minutes: Int) -> String {
            ISO8601DateFormatter().string(from: date.addingTimeInterval(TimeInterval(minutes * 60)))
        }

        private static func dayKey(_ offset: Int) -> String {
            let parts = calendar.dateComponents([.year, .month, .day], from: date(offset, 12, 0))
            return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }
    }
#endif
