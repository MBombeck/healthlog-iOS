import Foundation

/// The sample a printed lab name states, where it states one other than blood
/// (#362). A report's "Urin-pH" and a marker "pH" are two different
/// things, so an automatic match never joins names that state different
/// samples; by hand the person may choose any marker.
enum LabSpecimen: Equatable, Sendable {
    case urine, stool, saliva, cerebrospinalFluid

    /// `nil` where the text names no sample, which on a report means blood.
    static func stated(in text: String) -> LabSpecimen? {
        let folded = fold(text)
        let words = words(of: folded)
        for (specimen, spellings) in names {
            let named = words.enumerated().contains { index, word in
                // "G-CSF" and "GM-CSF" are growth factors measured in blood.
                if word == "csf", index > 0, ["g", "gm", "m"].contains(words[index - 1]) { return false }
                return spellings.contains(word)
            }
            if named { return specimen }
        }
        if statesUrineShorthand(folded) || words.contains(where: isUrineCompound) { return .urine }
        for (specimen, roots) in compoundRoots where words.contains(where: { word in roots.contains { word.contains($0) } }) {
            return specimen
        }
        return nil
    }

    /// The sample of one printed reading: what its name says, then its line,
    /// then the heading it stands under. A line that names blood itself
    /// ("Glukose Serum", "Blutzucker") is not drawn into the heading above it.
    static func of(name: String, line: String = "", section: String? = nil) -> LabSpecimen? {
        if let stated = stated(in: name) ?? stated(in: line) { return stated }
        guard let section else { return nil }
        let inName = words(of: fold(name))
        let saysBlood = words(of: fold(name + " " + line)).contains(where: isBloodSample)
            || (namesBlood(inName) && !isBloodOnStrip(inName))
        return saysBlood ? nil : stated(in: section)
    }

    /// The sample a marker's panel stands for. A panel that names blood as
    /// well ("Blut- und Urinwerte") stands for none.
    static func ofPanel(_ panel: String) -> LabSpecimen? {
        namesBlood(words(of: fold(panel))) ? nil : stated(in: panel)
    }

    /// Whether a cell is the label in front of the sample ("Material",
    /// "Untersuchungsmaterial").
    static func isMaterialLabel(_ text: String) -> Bool {
        let words = words(of: fold(text))
        return words.count == 1 && materialLabels.contains { words[0].contains($0) }
    }

    /// The name a value of this sample is kept under: the printed one, with
    /// the sample behind it where the name alone does not say it. The server
    /// files a free-text row by its name, so "Glukose" would reach the blood
    /// marker and "Glukose (Urin)" does not.
    func naming(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, Self.stated(in: trimmed) == nil else { return name }
        return "\(trimmed) (\(label))"
    }

    /// The sample as a word, in every language one ``stated(in:)`` knows.
    var label: String {
        switch self {
        case .urine: String(localized: "labs.specimen.urine")
        case .stool: String(localized: "labs.specimen.stool")
        case .saliva: String(localized: "labs.specimen.saliva")
        case .cerebrospinalFluid: String(localized: "labs.specimen.csf")
        }
    }

    // MARK: - Reading a text

    fileprivate static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .precomposedStringWithCanonicalMapping
    }

    fileprivate static func words(of folded: String) -> [String] {
        folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// "Kreatinin i.U." and "Glukose (U)", but not the unit "8 I.U. / l".
    private static func statesUrineShorthand(_ folded: String) -> Bool {
        for mark in ["i.u.", "(u)"] {
            guard let range = folded.range(of: mark) else { continue }
            let before = folded[..<range.lowerBound].last { !$0.isWhitespace }
            let after = folded[range.upperBound...].first { !$0.isWhitespace }
            if let before, !before.isNumber, after != "/" { return true }
        }
        return false
    }

    /// "Spontanurin", "Urinstatus", "Harnzucker". Not what is read from blood
    /// ("Harnstoff", "Harnsäure", Dutch "urinezuur"), and not "Purin" or
    /// "Taurin".
    private static func isUrineCompound(_ word: String) -> Bool {
        if word.hasPrefix("urin"), !word.hasPrefix("urinez") { return true }
        if word.hasSuffix("harn") || harnCompounds.contains(where: word.hasPrefix) { return true }
        if word.hasSuffix("urin"), !word.hasSuffix("purin"), !word.hasSuffix("taurin") { return true }
        // Chinese writes compounds without a space ("尿蛋白"); urea, uric acid
        // and a few blood values carry the same character.
        let bare = notUrineInChinese.reduce(word) { $0.replacingOccurrences(of: $1, with: "") }
        return bare.contains("尿")
    }

    private static let names: [(LabSpecimen, Set<String>)] = [
        (.urine, ["orina", "моча", "моче", "мочи"]),
        (.stool, ["stool", "feces", "faeces", "ontlasting", "heces", "кал", "кале", "кала"]),
        (.saliva, ["speichel", "saliva", "speeksel", "слюна", "слюне"]),
        (.cerebrospinalFluid, ["csf", "lcr", "ликвор", "ликворе"])
    ]

    /// Parts of a word that name a sample wherever they stand in it.
    private static let compoundRoots: [(LabSpecimen, [String])] = [
        (.urine, ["소변", "요단백", "요당", "요비중", "요잠혈", "요검사", "요크레아티닌", "요알부민"]),
        (.stool, ["stuhl", "대변", "粪", "大便"]),
        (.saliva, ["타액", "唾液"]),
        (.cerebrospinalFluid, ["liquor", "뇌척수액", "脑脊液"])
    ]

    private static let harnCompounds = [
        "harnstatus", "harnsediment", "harnzucker", "harneiwei", "harnprotein", "harnglu", "harnkultur",
        "harnanalyse", "harnuntersuchung", "harnprobe", "harnkreatinin", "harnalbumin", "harnph", "harnwert"
    ]

    private static let notUrineInChinese = ["糖尿病", "尿素", "尿酸", "尿苷", "尿嘧啶", "尿激酶"]

    // MARK: - Blood

    /// Whether any of the words names blood or a sample taken from it.
    fileprivate static func namesBlood(_ words: [String]) -> Bool {
        words.contains { word in isBloodSample(word) || bloodRoots.contains { word.contains($0) } }
    }

    /// "Serum", "EDTA", "Citratplasma". Not "Mycoplasma".
    private static func isBloodSample(_ word: String) -> Bool {
        bloodSamples.contains(word) || word.hasPrefix("serum") || word.hasSuffix("serum")
            || (word.hasSuffix("plasma") && !word.hasSuffix("oplasma") && !word.hasSuffix("aplasma"))
    }

    /// "Blut" or "Blut (Hb)" alone is a value of the urine strip, "Okkultes
    /// Blut" one of a stool test.
    fileprivate static func isBloodOnStrip(_ words: [String]) -> Bool {
        words.contains(where: bloodOnStrip.contains)
            && words.allSatisfy { bloodOnStrip.contains($0) || besideBloodOnStrip.contains($0) }
    }

    private static let bloodSamples: Set = [
        "vollblut", "plasma", "edta", "suero", "сыворотка", "сыворотке", "плазма", "плазме", "혈청", "혈장", "전혈",
        "血清", "血浆", "全血"
    ]

    private static let bloodRoots = ["blut", "blood", "bloed", "sangre", "혈액", "кров", "血液"]

    private static let bloodOnStrip: Set = ["blut", "blood", "bloed", "sangre"]

    private static let besideBloodOnStrip: Set = [
        "hb", "hamoglobin", "haemoglobin", "hemoglobin", "ery", "erythrozyten", "erythrocytes", "okkult", "okkultes",
        "occult", "occulte", "oculta"
    ]

    fileprivate static let materialLabels = ["material", "specimen", "sample", "muestra", "monster", "материал", "검체", "标本"]
}

/// The part of a report in force at a line: which sample the readings under it
/// were taken from.
struct LabSection: Equatable, Sendable {
    /// The heading, where it names a sample other than blood.
    var heading: String?
    /// A heading that says nothing about the sample stands under one that
    /// did: "Diabetes" after "Urinstatus". The readings count as blood values,
    /// and the review asks for a look.
    var isUnsure = false

    /// Without a word on the sample a report means blood.
    static let blood = LabSection()
    static let unsure = LabSection(isUnsure: true)

    /// The part in force after a line without a result. A line that names
    /// both blood and another sample ("Material: Serum, Urin") lists the tubes
    /// and opens no part.
    func after(_ line: String) -> LabSection {
        let words = LabSpecimen.words(of: LabSpecimen.fold(line))
        guard let first = words.first, !LabSpecimen.isBloodOnStrip(words) else { return self }
        let isLabelled = (LabSpecimen.materialLabels + Self.openers).contains { first.contains($0) }
        guard words.count <= (isLabelled ? 8 : 4) else { return self }

        let sample = LabSpecimen.stated(in: line)
        let blood = LabSpecimen.namesBlood(words)
        // "Kreatinin im Urin" is a name, "Untersuchungen im Urin" a heading.
        if !isLabelled, words.contains(where: Self.prepositions.contains) {
            return blood && sample == nil ? .blood : self
        }
        switch (sample, blood) {
        case (.some, false): return LabSection(heading: line)
        case (.some, true): return heading == nil ? self : .unsure
        case (nil, true): return .blood
        case (nil, false): break
        }
        guard heading != nil || isUnsure, !words.contains(where: Self.persons.contains) else { return self }
        if words.contains(where: { word in Self.bloodParts.contains { word.contains($0) } }) { return .blood }
        return heading != nil && Self.isHeading(line, words: words) ? .unsure : self
    }

    /// Whether a line can head a part at all: up to three words, a capital in
    /// front, and nothing of what else stands on a report without a result
    /// (its chrome, a unit, a name in a column of its own).
    private static func isHeading(_ line: String, words: [String]) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard words.count <= 3, let first = trimmed.first, first.isLetter, !first.isLowercase,
              !trimmed.contains(where: { $0.isNumber || "/%<>≤≥=+".contains($0) }),
              !LabReportParser.isHeaderLine(line),
              LabReportParser.qualitativePhrase(trimmed.split(whereSeparator: \.isWhitespace).map(String.init), at: 0) == nil,
              BiomarkerExplainer.slug(forName: line) == nil else { return false }
        return !words.contains { word in
            word == "ph" || urineParts.contains { word.contains($0) }
        }
    }

    private static let prepositions: Set = ["im", "in", "i", "aus", "en", "of", "van", "в", "из"]

    private static let openers = ["untersuch", "analy", "anali", "onderzoek", "bepaling", "анализ", "исслед"]

    private static let persons: Set = ["dr", "prof", "herr", "frau", "mr", "mrs", "ms"]

    /// Parts of a report that are measured in blood.
    private static let bloodParts = [
        "血常规", "chemie", "chemist", "quimica", "hamatolog", "haematolog", "hematolog", "hemogram", "gerinnung",
        "coagula", "stolling", "hormon", "immunolog", "serolog", "lipid", "vitamin", "schilddrus", "thyroid",
        "schildklier", "tiroid", "elektrolyt", "electrolyt", "electrolit", "tumormarker", "enzym", "leberwert",
        "nierenwert", "diabet", "диабет", "당뇨", "糖尿病", "entzund", "inflam", "ontstek", "воспал", "염증", "炎症",
        "eisen", "iron", "ijzer", "hierro", "желез", "herz", "cardi", "kardi", "heart", "corazon", "сердц", "심장",
        "心脏", "leber", "liver", "lever", "higado", "hepat", "печен", "肝", "stoffwechsel", "metabol", "rheuma"
    ]

    /// What stands under a urine heading itself: its own parts and the names
    /// of the strip, which a scan often reads as lines of their own.
    private static let urineParts = [
        "sediment", "streifen", "strip", "stick", "tira", "mikrosk", "microsc", "status", "bakteri", "bacter", "kultur",
        "cultur", "cultivo", "mikrobio", "microbio", "spontan", "sammel", "morgen",
        "gluko", "gluco", "zucker", "protein", "eiwei", "eiwit", "keton", "aceton", "nitrit", "leuko", "leuco", "ery",
        "eritro", "hamoglob", "hemoglob", "bilirr", "bilirub", "urobil", "dicht", "gewicht", "density", "densidad",
        "gravity", "kreatin", "creatin", "albumin", "farbe", "colo", "kleur", "trub", "clarity", "aspect", "epithel",
        "epitel", "zylinder", "cilindr", "cast", "kristall", "crystal", "cristal", "schleim", "mucus", "hefe", "yeast",
        "levadura", "pilz",
        "осадок", "бактери", "глюкоз", "белок", "кетон", "леикоц", "эритро", "нитрит", "билируб", "плотн", "цвет",
        "эпител", "цилиндр", "침사", "세균", "단백", "포도당", "케톤", "백혈구", "적혈구", "아질산", "빌리루빈", "비중",
        "沉渣", "细菌", "蛋白", "葡萄糖", "酮体", "白细胞", "红细胞", "亚硝酸", "胆红素", "比重", "颜色"
    ]
}
