import Foundation

/// **Vaccinations, for the demo and the picture walk** (HealthLog#2057).
///
/// Under `-uitest-vaccinations` the fixture server answers
/// `GET /api/vaccinations` with three doses in the 1.51 shape: this season's
/// flu shot with lot, batch expiry, practice and a note, the third COVID-19
/// dose with its place in the series, and a Tdap booster a few years back.
/// A POST, PATCH or DELETE outside the demo is answered as the server would
/// (the demonstration never sends one: the store stops it at the demo
/// notice). Dates are relative to today. Everything is invented; no value of
/// any real person appears here.
enum VaccinationsFixtures {
    static let argument = "-uitest-vaccinations"

    static var isActive: Bool {
        FixtureSwitches.arguments.contains(argument)
    }

    private nonisolated(unsafe) static var deleted: Set<String> = []

    static func response(for request: URLRequest) -> (status: Int, body: Data)? {
        guard isActive, let url = request.url else { return nil }
        let method = request.httpMethod ?? "GET"
        let path = url.path
        if method == "GET", path == "/api/vaccinations/custom" { return envelope([Any]()) }
        guard path == "/api/vaccinations" || path.hasPrefix("/api/vaccinations/") else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        let id = parts.count >= 3 ? parts[2] : nil
        if parts.count == 4, method == "POST", let id { return action(parts[3], id: id) }
        let doses = doses.filter { !deleted.contains($0["id"] as? String ?? "") }
        switch (method, id) {
        case ("GET", nil):
            return envelope(["vaccinations": doses, "renewals": [Any]()], meta: ["truncated": false, "limit": 300])
        case let ("GET", id?), let ("PATCH", id?):
            guard let dose = doses.first(where: { $0["id"] as? String == id }) else { return notFound }
            return envelope(dose.merging(["documents": [Any]()]) { $1 })
        case let ("DELETE", id?):
            deleted.insert(id)
            return envelope(["deleted": true])
        case ("POST", nil):
            guard let first = doses.first else { return notFound }
            return (201, serialize(["data": first, "error": NSNull()]))
        default:
            return notFound
        }
    }

    /// The undo of a delete, and the booster of a dose.
    private static func action(_ name: String, id: String) -> (status: Int, body: Data) {
        guard let dose = doses.first(where: { $0["id"] as? String == id }) else { return notFound }
        switch name {
        case "restore":
            deleted.remove(id)
            return envelope(dose.merging(["documents": [Any]()]) { $1 })
        case "booster":
            return envelope(["reminder": ["id": "rem-\(id)"], "minted": true])
        default:
            return notFound
        }
    }

    private static var notFound: (status: Int, body: Data) {
        (404, serialize(["data": NSNull(), "error": "Vaccination not found"]))
    }

    private static func envelope(_ data: Any, meta: [String: Any] = [:]) -> (status: Int, body: Data) {
        (200, serialize(["data": data, "error": NSNull(), "meta": meta]))
    }

    private static func serialize(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8)
    }

    /// A day relative to today, as the server stores a dose: noon UTC.
    private static func day(_ offset: DateComponents) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let date = calendar.date(byAdding: offset, to: calendar.startOfDay(for: .now)) ?? .now
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02dT12:00:00.000Z", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static var doses: [[String: Any]] {
        let text = Self.text
        let practice: [String: Any] = [
            "id": "vacc-practice", "name": "Dr. Brandt", "specialty": text.specialty, "practice": text.practice,
            "location": NSNull(), "phone": NSNull(), "note": NSNull(),
            "createdAt": "2026-01-01T00:00:00.000Z", "updatedAt": "2026-01-01T00:00:00.000Z"
        ]
        return [
            dose(
                id: "vacc-flu", at: day(DateComponents(day: -54)), slug: "influenza", atc: "J07BB02", name: nil,
                doseNumber: nil, lot: "FL4821", expiry: String(day(DateComponents(month: 7)).prefix(10)),
                site: "LEFT_ARM", practitioner: practice, note: text.fluNote,
                series: [["antigen": "influenza", "position": 4, "total": NSNull(), "booster": false]]
            ),
            dose(
                id: "vacc-covid", at: day(DateComponents(year: -2, month: -3)), slug: "covid-19", atc: "J07BN01",
                name: "Comirnaty", doseNumber: 3, lot: "GH7391", expiry: nil, site: "RIGHT_ARM", practitioner: NSNull(),
                note: nil, series: [["antigen": "covid-19", "position": 3, "total": 2, "booster": true]]
            ),
            dose(
                id: "vacc-tdap", at: day(DateComponents(year: -4, month: -5)), slug: "tdap", atc: "J07AJ52", name: nil,
                doseNumber: nil, lot: nil, expiry: nil, site: nil, practitioner: practice, note: nil,
                series: [
                    ["antigen": "tetanus", "position": 4, "total": 3, "booster": true],
                    ["antigen": "diphtheria", "position": 4, "total": 3, "booster": true],
                    ["antigen": "pertussis", "position": 2, "total": 3, "booster": false]
                ]
            )
        ]
    }

    // swiftlint:disable:next function_parameter_count
    private static func dose(
        id: String,
        at: String,
        slug: String,
        atc: String,
        name: String?,
        doseNumber: Int?,
        lot: String?,
        expiry: String?,
        site: String?,
        practitioner: Any,
        note: String?,
        series: [[String: Any]]
    ) -> [String: Any] {
        [
            "id": id,
            "occurredAt": at,
            "antigenSlug": slug,
            "vaccineName": name as Any? ?? NSNull(),
            "doseNumber": doseNumber as Any? ?? NSNull(),
            "seriesDoses": NSNull(),
            "lotNumber": lot as Any? ?? NSNull(),
            "lotExpiresOn": expiry as Any? ?? NSNull(),
            "site": site as Any? ?? NSNull(),
            "catalogEntry": ["slug": slug, "atc": atc, "category": "standard"],
            "customVaccineId": NSNull(),
            "customVaccine": NSNull(),
            "series": series,
            "practitioner": practitioner,
            "encounter": NSNull(),
            "reminderId": NSNull(),
            "note": note as Any? ?? NSNull(),
            "createdAt": at,
            "updatedAt": at
        ]
    }

    /// The record's own words in the app's language.
    private struct Words {
        let practice, specialty, fluNote: String
    }

    private static var text: Words {
        switch AppLanguage.current.rawValue {
        case "en":
            Words(
                practice: "Linden Street Family Practice",
                specialty: "General practice",
                fluNote: "Arm a little sore for a day, otherwise fine."
            )
        case "nl":
            Words(
                practice: "Huisartsenpraktijk Lindenlaan",
                specialty: "Huisarts",
                fluNote: "Arm een dag wat pijnlijk, verder prima."
            )
        case "es":
            Words(
                practice: "Consultorio Calle de los Tilos",
                specialty: "Medicina general",
                fluNote: "El brazo algo dolorido un día, por lo demás bien."
            )
        case "ko":
            Words(practice: "린덴 가정의원", specialty: "가정의학과", fluNote: "하루 동안 팔이 조금 아팠고 그 외에는 괜찮음.")
        case "ru":
            Words(
                practice: "Семейная практика на Липовой",
                specialty: "Общая практика",
                fluNote: "Рука день немного болела, в остальном всё хорошо."
            )
        case "zh-Hans":
            Words(practice: "林登街家庭诊所", specialty: "全科", fluNote: "手臂酸痛了一天，其他都好。")
        default:
            Words(
                practice: "Hausarztpraxis Lindenstraße",
                specialty: "Allgemeinmedizin",
                fluNote: "Arm einen Tag lang etwas schmerzhaft, sonst gut vertragen."
            )
        }
    }
}
