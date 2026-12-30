import Foundation

/// **The visit list, for the demo and the picture walk** (HealthLog#2043).
///
/// Under `-uitest-visits` the fixture server answers `GET /api/encounters`
/// with three visits: a booked one at the dermatologist in nine days with a
/// checklist as its reason, a done one at the family practice three weeks ago
/// with reason and outcome over several lines, and a cancelled one. With
/// `status=PLANNED` (the "Nächster Termin" section on Vorsorge) only the
/// booked one comes back, as the server filters. One visit by its id carries
/// its related records, `/procedures` and `/suggest` answer empty, and `GET
/// /api/practitioners` lists the three doctors. Dates are relative to today.
/// Everything is invented; no value of any real person appears here.
enum VisitsFixtures {
    static let argument = "-uitest-visits"

    static var isActive: Bool {
        FixtureSwitches.arguments.contains(argument)
    }

    static func response(for request: URLRequest) -> (status: Int, body: Data)? {
        guard isActive, let url = request.url, (request.httpMethod ?? "GET") == "GET" else { return nil }
        switch url.path {
        case "/api/encounters":
            return list(url)
        case "/api/encounters/procedures":
            return answer(["procedures": [Any](), "bodySites": [Any](), "total": 0])
        case "/api/encounters/suggest":
            return answer(["kind": "none"])
        case "/api/practitioners":
            return answer(visits.compactMap { $0["practitioner"] })
        default:
            guard url.path.hasPrefix("/api/encounters/"),
                  var visit = visits.first(where: { $0["id"] as? String == url.lastPathComponent }) else { return nil }
            visit["related"] = [Any]()
            return answer(visit)
        }
    }

    private static func answer(_ data: Any) -> (status: Int, body: Data)? {
        let body: [String: Any] = ["data": data, "error": NSNull(), "meta": [String: Any]()]
        return (try? JSONSerialization.data(withJSONObject: body)).map { (200, $0) }
    }

    private static func list(_ url: URL) -> (status: Int, body: Data)? {
        let status = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "status" }?.value
        let all = visits
        return answer([
            "upcoming": Array(all.prefix(1)),
            "past": status == "PLANNED" ? [] : Array(all.dropFirst())
        ])
    }

    /// The booked visit, then the past ones, newest first.
    private static var visits: [[String: Any]] {
        let text = Self.text
        return [
            visit(
                id: "visit-derma", dayOffset: 9, hour: 9, minute: 30, status: "PLANNED", kind: "SPECIALIST",
                practitioner: Who(name: text.dermaName, specialty: text.dermaSpecialty, practice: text.dermaPractice),
                reason: text.dermaReason, outcome: nil
            ),
            visit(
                id: "visit-family", dayOffset: -21, hour: 10, minute: 15, status: "DONE", kind: "ROUTINE",
                practitioner: Who(name: text.familyName, specialty: text.familySpecialty, practice: text.familyPractice),
                reason: text.familyReason, outcome: text.familyOutcome
            ),
            visit(
                id: "visit-eyes", dayOffset: -64, hour: 14, minute: 0, status: "CANCELLED", kind: "SPECIALIST",
                practitioner: Who(name: text.eyesName, specialty: text.eyesSpecialty, practice: nil),
                reason: text.eyesReason, outcome: nil
            )
        ]
    }

    /// Who a visit is with, as the address book holds it.
    private struct Who {
        let name: String
        let specialty: String
        let practice: String?
    }

    private static func visit(
        id: String,
        dayOffset: Int,
        hour: Int,
        minute: Int,
        status: String,
        kind: String,
        practitioner: Who,
        reason: String?,
        outcome: String?
    ) -> [String: Any] {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: .now)) ?? .now
        let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        let stamp = ISO8601DateFormatter().string(from: date)
        return [
            "id": id,
            "occurredAt": stamp,
            "status": status,
            "kind": kind,
            "practitioner": [
                "id": "\(id)-practitioner",
                "name": practitioner.name,
                "specialty": practitioner.specialty,
                "practice": practitioner.practice as Any? ?? NSNull(),
                "location": NSNull(), "phone": NSNull(), "note": NSNull(),
                "createdAt": "2026-01-01T00:00:00.000Z", "updatedAt": "2026-01-01T00:00:00.000Z"
            ],
            "reason": reason as Any? ?? NSNull(),
            "outcome": outcome as Any? ?? NSNull(),
            "bodySite": NSNull(),
            "laterality": NSNull(),
            "reminderNextDueAt": NSNull(),
            "links": ["documents": [Any](), "labResults": [Any](), "conditions": [Any]()],
            "preparation": NSNull(),
            "series": NSNull(),
            "createdAt": stamp,
            "updatedAt": stamp
        ]
    }

    /// The record's own words in the app's language, so a store picture in
    /// another language does not carry German notes.
    private struct Words {
        let dermaName, dermaSpecialty, dermaPractice, dermaReason: String
        let familyName, familySpecialty, familyPractice, familyReason, familyOutcome: String
        let eyesName, eyesSpecialty, eyesReason: String
    }

    private static var text: Words {
        switch AppLanguage.current.rawValue {
        case "en":
            Words(
                dermaName: "Dr. Weber", dermaSpecialty: "Dermatology", dermaPractice: "Market Square Skin Clinic",
                dermaReason: "Questions to ask:\n"
                    + "- Is the mole on my left shoulder worth a closer look?\n"
                    + "- Can the cream be used every day?\n"
                    + "- Next skin check, when?",
                familyName: "Dr. Brandt", familySpecialty: "General practice", familyPractice: "Linden Street Family Practice",
                familyReason: "Annual check-up, blood pressure readings from the last weeks.",
                familyOutcome: "Blood pressure slightly above target.\nKeep measuring twice a day for two weeks.\nFollow-up visit with the readings.",
                eyesName: "Dr. Ohlsen", eyesSpecialty: "Ophthalmology", eyesReason: "Eye pressure check."
            )
        case "nl":
            Words(
                dermaName: "Dr. Weber", dermaSpecialty: "Dermatologie", dermaPractice: "Huidkliniek aan de Markt",
                dermaReason: "Vragen om te stellen:\n"
                    + "- Moet de moedervlek op mijn linkerschouder beter bekeken worden?\n"
                    + "- Mag ik de crème elke dag gebruiken?\n"
                    + "- Wanneer de volgende huidcontrole?",
                familyName: "Dr. Brandt", familySpecialty: "Huisarts", familyPractice: "Huisartsenpraktijk Lindenlaan",
                familyReason: "Jaarlijkse controle, bloeddrukmetingen van de afgelopen weken.",
                familyOutcome: "Bloeddruk iets boven het doel.\nTwee weken lang twee keer per dag blijven meten.\nControlebezoek met de metingen.",
                eyesName: "Dr. Ohlsen", eyesSpecialty: "Oogheelkunde", eyesReason: "Controle van de oogdruk."
            )
        case "es":
            Words(
                dermaName: "Dra. Weber", dermaSpecialty: "Dermatología", dermaPractice: "Clínica Dermatológica de la Plaza",
                dermaReason: "Preguntas para la consulta:\n"
                    + "- ¿Conviene revisar el lunar del hombro izquierdo?\n"
                    + "- ¿Puedo usar la crema a diario?\n"
                    + "- ¿Cuándo es la próxima revisión de la piel?",
                familyName: "Dr. Brandt", familySpecialty: "Medicina general", familyPractice: "Consultorio Calle de los Tilos",
                familyReason: "Revisión anual, mediciones de tensión de las últimas semanas.",
                familyOutcome: "Tensión algo por encima del objetivo.\n"
                    + "Seguir midiendo dos veces al día durante dos semanas.\n"
                    + "Cita de control con las mediciones.",
                eyesName: "Dr. Ohlsen", eyesSpecialty: "Oftalmología", eyesReason: "Control de la presión ocular."
            )
        case "ko":
            Words(
                dermaName: "Dr. Weber", dermaSpecialty: "피부과", dermaPractice: "마켓 피부과의원",
                dermaReason: "물어볼 것:\n- 왼쪽 어깨의 점을 자세히 봐야 할까요?\n- 크림을 매일 발라도 되나요?\n- 다음 피부 검진은 언제인가요?",
                familyName: "Dr. Brandt", familySpecialty: "가정의학과", familyPractice: "린덴 가정의원",
                familyReason: "연간 검진, 최근 몇 주간의 혈압 측정값.",
                familyOutcome: "혈압이 목표보다 약간 높음.\n2주 동안 하루 두 번 계속 측정.\n측정값을 가지고 재진.",
                eyesName: "Dr. Ohlsen", eyesSpecialty: "안과", eyesReason: "안압 검사."
            )
        case "ru":
            Words(
                dermaName: "Dr. Weber", dermaSpecialty: "Дерматология", dermaPractice: "Кожная клиника на Рыночной",
                dermaReason: "Вопросы к врачу:\n"
                    + "- Нужно ли внимательнее осмотреть родинку на левом плече?\n"
                    + "- Можно ли наносить крем каждый день?\n"
                    + "- Когда следующий осмотр кожи?",
                familyName: "Dr. Brandt", familySpecialty: "Общая практика", familyPractice: "Семейная практика на Липовой",
                familyReason: "Ежегодный осмотр, показатели давления за последние недели.",
                familyOutcome: "Давление немного выше целевого.\nДве недели продолжать измерять дважды в день.\nКонтрольный визит с показателями.",
                eyesName: "Dr. Ohlsen", eyesSpecialty: "Офтальмология", eyesReason: "Проверка внутриглазного давления."
            )
        case "zh-Hans":
            Words(
                dermaName: "Dr. Weber", dermaSpecialty: "皮肤科", dermaPractice: "市集皮肤科诊所",
                dermaReason: "要问的问题：\n- 左肩上的痣需要仔细检查吗？\n- 药膏可以每天用吗？\n- 下次皮肤检查是什么时候？",
                familyName: "Dr. Brandt", familySpecialty: "全科", familyPractice: "林登街家庭诊所",
                familyReason: "年度体检，近几周的血压读数。",
                familyOutcome: "血压略高于目标。\n接下来两周每天测量两次。\n带着读数复诊。",
                eyesName: "Dr. Ohlsen", eyesSpecialty: "眼科", eyesReason: "眼压检查。"
            )
        default:
            Words(
                dermaName: "Dr. Weber", dermaSpecialty: "Dermatologie", dermaPractice: "Hautpraxis am Markt",
                dermaReason: "Fragen für den Termin:\n"
                    + "- Muss das Muttermal an der linken Schulter genauer angesehen werden?\n"
                    + "- Darf ich die Creme täglich nehmen?\n"
                    + "- Wann ist die nächste Hautkontrolle?",
                familyName: "Dr. Brandt", familySpecialty: "Allgemeinmedizin", familyPractice: "Hausarztpraxis Lindenstraße",
                familyReason: "Jährlicher Check-up, Blutdruckwerte der letzten Wochen.",
                familyOutcome: "Blutdruck leicht über dem Zielbereich.\n"
                    + "Zwei Wochen lang zweimal täglich weiter messen.\n"
                    + "Kontrolltermin mit den Werten.",
                eyesName: "Dr. Ohlsen", eyesSpecialty: "Augenheilkunde", eyesReason: "Kontrolle des Augeninnendrucks."
            )
        }
    }
}
