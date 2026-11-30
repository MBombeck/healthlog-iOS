#if DEBUG
    import Foundation

    /// **Imaging exams on a 1.50 server, for the picture walk.**
    ///
    /// Under `-uitest-imaging` the fixture server answers `/api/version` with
    /// `records.imaging`, `GET /api/imaging` with three exams (one with two
    /// files, one of them hidden from the reader) and `GET /api/imaging/{id}`
    /// with the matching exam. A POST, PATCH or DELETE is answered as the
    /// server would and kept for the run. Everything is invented; no value of
    /// any real person appears here.
    enum ImagingFixtures {
        static let argument = "-uitest-imaging"

        static var isActive: Bool {
            ProcessInfo.processInfo.arguments.contains(argument)
        }

        private nonisolated(unsafe) static var deleted: Set<String> = []

        static func response(for request: URLRequest) -> (status: Int, body: Data)? {
            guard isActive, let url = request.url else { return nil }
            let method = request.httpMethod ?? "GET"
            let path = url.path
            if method == "GET", path == "/api/version" {
                return envelope(#"{"version":"1.50.0","features":["records.imaging"]}"#)
            }
            guard path == "/api/imaging" || path.hasPrefix("/api/imaging/") else { return nil }
            let id = path.split(separator: "/").count == 3 ? String(path.split(separator: "/")[2]) : nil
            switch (method, id) {
            case ("GET", nil):
                let rows = exams.filter { !deleted.contains($0.id) }.map(\.json).joined(separator: ",")
                return envelope(#"{"exams":[\#(rows)]}"#)
            case let ("GET", id?), let ("PATCH", id?):
                guard let exam = exams.first(where: { $0.id == id }) else { return notFound }
                return envelope(exam.json)
            case let ("DELETE", id?):
                deleted.insert(id)
                return envelope(#"{"deleted":true}"#)
            case ("POST", nil):
                return (201, Data(#"{"data":\#(exams[0].json),"error":null}"#.utf8))
            default:
                return notFound
            }
        }

        private struct Exam {
            let id: String
            let json: String
        }

        private static func day(_ daysAgo: Int) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
            let date = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: .now)) ?? .now
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02dT00:00:00.000Z", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }

        /// The record's own words in the app's language, so a store picture in
        /// English, Dutch, Spanish or Korean does not carry German findings.
        private struct Words {
            let knee, facility, conclusion, report, images, thyroid, normal, hand: String
        }

        private static var text: Words {
            switch AppLanguage.current.rawValue {
            case "en":
                Words(
                    knee: "Knee",
                    facility: "Parkside Radiology",
                    conclusion: "Increased signal in the posterior horn of the medial meniscus, no tear. Small joint effusion.",
                    report: "MRI report, knee",
                    images: "Knee images",
                    thyroid: "Thyroid",
                    normal: "Unremarkable.",
                    hand: "Hand"
                )
            case "nl":
                Words(
                    knee: "Knie",
                    facility: "Radiologie Stadspark",
                    conclusion: "Signaalverhoging in de achterhoorn van de mediale meniscus, geen scheur. Kleine hoeveelheid gewrichtsvocht.",
                    report: "MRI-verslag knie",
                    images: "Opnamen knie",
                    thyroid: "Schildklier",
                    normal: "Geen bijzonderheden.",
                    hand: "Hand"
                )
            case "es":
                Words(
                    knee: "Rodilla",
                    facility: "Radiología del Parque",
                    conclusion: "Aumento de señal en el cuerno posterior del menisco interno, sin rotura. Pequeño derrame articular.",
                    report: "Informe de RM, rodilla",
                    images: "Imágenes de rodilla",
                    thyroid: "Tiroides",
                    normal: "Sin hallazgos.",
                    hand: "Mano"
                )
            case "ko":
                Words(
                    knee: "무릎",
                    facility: "파크사이드 영상의학과",
                    conclusion: "내측 반월상 연골 후각부 신호 증가, 파열 없음. 소량의 관절 삼출.",
                    report: "무릎 MRI 판독지",
                    images: "무릎 영상",
                    thyroid: "갑상선",
                    normal: "특이 소견 없음.",
                    hand: "손"
                )
            default:
                Words(
                    knee: "Knie",
                    facility: "Radiologie am Stadtpark",
                    conclusion: "Innenmeniskus mit Signalanhebung im Hinterhorn, kein Riss. Kleiner Gelenkerguss.",
                    report: "MRT-Befund Knie",
                    images: "Aufnahmen Knie",
                    thyroid: "Schilddrüse",
                    normal: "Unauffällig.",
                    hand: "Hand"
                )
            }
        }

        private static var exams: [Exam] {
            let text = Self.text
            return [
                Exam(id: "im-1", json: #"""
                {"id":"im-1","modality":"MRI","performedAt":"\#(day(9))","side":"LEFT","bodyPart":"\#(text.knee)",
                 "facility":"\#(text.facility)","requestingDoctor":"Dr. Brandt",
                 "conclusion":"\#(text.conclusion)",
                 "documents":[
                   {"id":"im-doc-1","label":"\#(text.report)","date":"\#(day(8))","mimeType":"application/pdf","redacted":false},
                   {"id":"im-doc-2","label":"\#(text.images)","date":"\#(day(9))","mimeType":"image/jpeg","redacted":false}
                 ],"createdAt":"\#(day(8))","updatedAt":"\#(day(8))"}
                """#),
                Exam(id: "im-2", json: #"""
                {"id":"im-2","modality":"ULTRASOUND","performedAt":"\#(day(64))","side":null,"bodyPart":"\#(text.thyroid)",
                 "facility":"Praxis Dr. Ohlsen","requestingDoctor":null,"conclusion":"\#(text.normal)",
                 "documents":[{"id":"im-doc-3","label":null,"date":null,"mimeType":null,"redacted":true}],
                 "createdAt":"\#(day(64))","updatedAt":"\#(day(64))"}
                """#),
                Exam(id: "im-3", json: #"""
                {"id":"im-3","modality":"X_RAY","performedAt":"\#(day(410))","side":"BOTH","bodyPart":"\#(text.hand)",
                 "facility":null,"requestingDoctor":null,"conclusion":null,"documents":[],
                 "createdAt":"\#(day(410))","updatedAt":"\#(day(410))"}
                """#)
            ]
        }

        private static var notFound: (status: Int, body: Data) {
            (404, Data(#"{"data":null,"error":"Imaging exam not found","meta":{"errorCode":"imaging.notFound"}}"#.utf8))
        }

        private static func envelope(_ json: String) -> (status: Int, body: Data) {
            (200, Data(#"{"data":\#(json),"error":null}"#.utf8))
        }
    }
#endif
