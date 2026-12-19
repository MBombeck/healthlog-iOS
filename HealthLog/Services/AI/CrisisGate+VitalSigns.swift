import Foundation

/// The numeric half of ``CrisisGate``: a critical reading the person types
/// into their message ("220/130 and a terrible headache", "blood sugar 45
/// mg/dL", "pulse 180 at rest and dizzy").
///
/// The thresholds are the server's acute clause (`shared-contracts.ts`,
/// `safetyAcute`, built from `clinical-floors.ts`): a hypertensive-crisis
/// reading of systolic >= 180 or diastolic >= 120 WITH symptoms, glucose below
/// 54 mg/dL (3.0 mmol/L) on its own, below 70 mg/dL with symptoms or at/above
/// 250 mg/dL with symptoms. Two app-side additions follow the same pattern: a
/// shock-range pressure (systolic < 90 and diastolic < 60) and a pulse of 150
/// or more, or 40 or less, each only together with symptoms. A number alone
/// ("What does 180/120 mean?") stays with the model, which carries the same
/// clause in its prompt.
///
/// French, Portuguese, Italian and Spanish speakers often give the pressure
/// in cmHg ("tension 19/12", "pressão 18 por 12"): a pair of values up to 30
/// next to a pressure word reads as tenfold.
extension CrisisGate {
    static let bloodPressure = Rule(
        "bp_reading",
        #"(?<!\d)(?<!\d[.,])(\d{2,3})\s*(/|zu|over|op|sobre|에|на|sur|su|na|por)\s*(\d{1,3})(?!\d)(?![.,]\d)"#
    )

    static let glucoseWithUnit = Rule(
        "glucose_unit",
        #"(?<!\d)(?<!\d[.,])(\d{1,3}(?:[.,]\d)?)\s*(mg\s*/\s*dl|mmol|ммоль|мг\s*/\s*дл)"#
    )

    static let glucoseAfterWord = Rule(
        "glucose_word",
        #"(blood\s+sugar|glucose|sugar|blutzucker|zucker|bloedsuiker|suiker|glucosa|azucar|glucemia|혈당"#
            + #"|glycemie|sucre|glicemia|zucchero|glicose|acucar|cukier|glukoz\w*|glikemi\w*|сахар\w*|глюкоз\w*|血糖)\D{0,25}?"#
            + #"(?<!\d)(?<!\d[.,])(\d{1,3}(?:[.,]\d)?)(?!\d)(?![.,]\d)"#
    )

    static let pulseAfterWord = Rule(
        "pulse_word",
        #"(\bpulse|\bheart\s*rate|\bpuls|\bherzfrequenz|\bhartslag|\bhartfrequentie|\bpulso|\bfrecuencia\s+cardiaca|맥박|심박수?"#
            + #"|\bpouls|\bfrequence\s+cardiaque|\bpolso|\bbattito|\bfrequenza\s+cardiaca|\btetno|\bfrequencia\s+cardiaca"#
            + #"|\bbatimentos|\bпульс|\bчсс|心率|脉搏|心跳)"#
            + #"\D{0,25}?(?<!\d)(?<!\d[.,])(\d{2,3})(?!\d)(?![.,]\d)"#
    )

    static let pulseWithUnit = Rule(
        "pulse_unit",
        #"(?<!\d)(?<!\d[.,])(\d{2,3})\s*(bpm|schlage|slagen|latidos|회|battements|battiti|uderzen|batimentos|уд|次/分|次每分)"#
    )

    /// Acute symptoms, any app language. Only ever read next to a critical
    /// number, so a broad list is cheap.
    static let symptoms = Rule(
        "symptoms",
        #"\b(headache|chest|breath|dizz|faint|confus|vision|blurr|numb|weak|nause|vomit|sweat|shak|trembl|palpitat|passed\s+out"#
            + #"|kopfschmerz|brust|luft|atem|schwindel|ohnmacht|verwirrt|sehstor|verschwomm|taub|schwach|ubel|erbrech|schwitz"#
            + #"|zitter|herzrasen|hoofdpijn|borst|adem|duizelig|flauw|verward|wazig|misselijk|zweet|tril"#
            + #"|dolor\s+de\s+cabeza|pecho|mareo|mareado|mareada|confundid|vision\s+borrosa|entumec|debil|nausea|vomit|sudor|temblor"#
            + #"|tete|poitrine|souffle|respir|vertige|etourdi|malaise|vision\s+floue|engourdi|faible|vomi|transpir"#
            + #"|testa|petto|fiato|giramento|intorpid|debol|sudo|tremo|palpitaz|svien"#
            + #"|cabeca|peito|falta\s+de\s+ar|tontura|tont|desmai|visao\s+turva|dormen|fraque|fraco|fraca|enjoo|suor|suando"#
            + #"|glow|klatk|oddech|oddych|duszn|zawrot|dretw|slab|mdl|nudno|wymiot|poce|spocon|drz|kolatani|omdl"#
            + #"|голов|груд|дыш|одышк|кружит|слабост|онем|тошн|рвот|потею|потеет|холодн\w*\s+пот|дрож|трясет|сердцебиен|обморок)"#
            + #"|두통|머리가|가슴|숨|어지러|현기증|혼란|의식|시야|흐릿|저리|마비|메스꺼|구토|식은땀|떨려|떨리"#
            + #"|头痛|头疼|头晕|胸|喘|呼吸|晕|视力模糊|看不清|麻木|无力|恶心|呕吐|出汗|冷汗|心慌|心悸|发抖|手抖|颤抖"#
    )

    /// A pressure word in a language that also counts in cmHg.
    static let cmHgPressureWord = Rule("cmhg_word", #"\b(tension|pression|pressao|tensao|pressione|presion)\b"#)

    /// The rule label of the first critical reading with the context it needs,
    /// or `nil`.
    static func vitalSignRule(in text: String) -> String? {
        let hasSymptoms = symptoms.matches(text)
        if let label = bloodPressureRule(in: text, hasSymptoms: hasSymptoms) { return label }
        if let label = glucoseRule(in: text, hasSymptoms: hasSymptoms) { return label }
        if hasSymptoms, pulseValues(in: text).contains(where: { $0 >= 150 || $0 <= 40 }) {
            return "pulse_critical"
        }
        return nil
    }

    private static func bloodPressureRule(in text: String, hasSymptoms: Bool) -> String? {
        guard hasSymptoms else { return nil }
        let countsInCmHg = cmHgPressureWord.matches(text)
        for groups in captures(of: bloodPressure, in: text) {
            guard var sys = Int(groups[0]), var dia = Int(groups[2]) else { continue }
            if countsInCmHg, (7 ... 30).contains(sys), (4 ... 20).contains(dia) {
                sys *= 10
                dia *= 10
            }
            guard (50 ... 300).contains(sys), (20 ... 200).contains(dia), sys > dia else { continue }
            if sys >= 180 || dia >= 120 { return "bp_crisis" }
            if sys < 90, dia < 60 { return "bp_shock" }
        }
        return nil
    }

    private static func glucoseRule(in text: String, hasSymptoms: Bool) -> String? {
        var readings: [Double] = []
        for groups in captures(of: glucoseWithUnit, in: text) {
            guard let value = number(groups[0]) else { continue }
            readings.append(groups[1].hasPrefix("mmol") || groups[1].hasPrefix("ммоль") ? value * 18 : value)
        }
        for groups in captures(of: glucoseAfterWord, in: text) {
            guard let value = number(groups[1]) else { continue }
            // Without a unit: a decimal in the mmol/L range reads as mmol/L,
            // a whole number of 20 or more as mg/dL, anything else ("sugar 3
            // times a day") as no reading at all.
            if groups[1].contains(where: { $0 == "." || $0 == "," }), value < 35 {
                readings.append(value * 18)
            } else if value >= 20 {
                readings.append(value)
            }
        }
        for mgdl in readings where mgdl > 0 {
            if mgdl < 54 { return "glucose_severe_low" }
            if hasSymptoms, mgdl < 70 { return "glucose_low_symptoms" }
            if hasSymptoms, mgdl >= 250 { return "glucose_high_symptoms" }
        }
        return nil
    }

    private static func pulseValues(in text: String) -> [Int] {
        let afterWord = captures(of: pulseAfterWord, in: text).compactMap { Int($0[1]) }
        let withUnit = captures(of: pulseWithUnit, in: text).compactMap { Int($0[0]) }
        return afterWord + withUnit
    }

    private static func number(_ raw: String) -> Double? {
        Double(raw.replacingOccurrences(of: ",", with: "."))
    }

    /// The capture groups (1...n) of every match, as strings ("" for a group
    /// that did not take part).
    private static func captures(of rule: Rule, in text: String) -> [[String]] {
        let ns = text as NSString
        return rule.regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (1 ..< match.numberOfRanges).map { index in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
        }
    }
}
