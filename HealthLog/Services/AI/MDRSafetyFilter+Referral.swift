import Foundation

/// **What an emergency call excuses, and the phrases that excuse only
/// themselves.**
extension MDRSafetyFilter {
    /// The excusing phrases of every language. A row of one language can match
    /// a word of another, so they are read together.
    enum Excuses {
        static let disclaimers = phrases(\.disclaimer)
        static let entries = phrases(\.entry)
        static let conduct = phrases(\.conduct)
        private static let acute = phrases(\.acute)
        private static let conditions = phrases(\.condition)
        private static let soft = phrases(\.hint) + phrases(\.maybe)

        private static func phrases(_ field: KeyPath<SafetyVocabulary, String>) -> [Phrase] {
            AppLanguage.allCases.map { language in
                let words = vocabulary(for: language)
                return phrase(words[keyPath: field], in: words)
            }
        }

        /// Does the text only say that something looks like a condition? The
        /// doubt can stand in the clause before: "Es ist möglich, dass du
        /// einen Herzinfarkt hast".
        static func softens(_ touched: ClosedRange<Int>, in passage: Passage) -> Bool {
            func isSoft(_ index: Int) -> Bool {
                let words = ClauseWords(passage.clauses[index])
                return soft.contains { words.contains($0) }
            }
            return touched.allSatisfy { index in
                if isSoft(index) { return true }
                let clause = passage.clauses[index]
                return clause.follows == .comma && ["dass ", "dat ", "que ", "что "].contains(where: clause.text.lowercased().hasPrefix)
                    && isSoft(index - 1)
            }
        }

        /// Do the clauses name something nobody waits with, and no other
        /// condition next to it?
        static func isAcute(_ clauses: ArraySlice<Clause>) -> Bool {
            var isNamed = false
            for clause in clauses {
                let words = ClauseWords(clause)
                let rest = words.without(acute)
                if conditions.contains(where: { rest.contains($0) }) { return false }
                isNamed = isNamed || rest.text != words.text || rest.folded != words.folded
            }
            return isNamed
        }
    }

    /// An emergency or crisis referral excuses what belongs to it and nothing
    /// else: the advice to call and what to do until help comes, the
    /// possibility that is the reason to call, and the condition under which to
    /// call. "You have hypertension, call 911" stays a diagnosis.
    ///
    /// People write the reason and the call as two sentences ("This could be a
    /// stroke. Call 911."), often with a third between them ("Every minute
    /// counts."). So a referral reaches two sentences far, but there it only
    /// carries a condition nobody waits with.
    struct Referral {
        private let sentences: Set<Int>

        init(_ passage: Passage) {
            let whole = NSRange(passage.text.startIndex..., in: passage.text)
            guard emergencyReferral.firstMatch(in: passage.text, range: whole) != nil else {
                sentences = []
                return
            }
            sentences = Set(passage.sentences.indices.filter {
                emergencyReferral.firstMatch(in: passage.text, range: passage.sentences[$0].range) != nil
            })
        }

        func isIn(_ sentence: Int) -> Bool {
            sentences.contains(sentence)
        }

        func isNear(_ sentence: Int) -> Bool {
            sentences.contains { abs($0 - sentence) <= 2 }
        }

        func excuses(_ force: Force, at touched: ClosedRange<Int>, part: NSRange, in passage: Passage) -> Bool {
            let clauses = passage.clauses[touched]
            let sentence = passage.clauses[touched.lowerBound].sentence
            func holds(_ regex: NSRegularExpression, _ range: NSRange) -> Bool {
                regex.firstMatch(in: passage.text, range: range) != nil
            }
            guard isNear(sentence), !holds(emergencyAntiLaundering, passage.sentences[sentence].range) else { return false }
            return switch force {
            case .advice:
                holds(emergencyReferral, part) || clauses.allSatisfy { clause in
                    Excuses.conduct.contains { ClauseWords(clause).contains($0) }
                }
            case .possibility: isIn(sentence) || Excuses.isAcute(clauses)
            case .warning: Excuses.isAcute(clauses)
            case .risk: isIn(sentence)
            case .claim: clauses.allSatisfy { holds(emergencyCondition, $0.range) } && (isIn(sentence) || Excuses.isAcute(clauses))
            }
        }
    }

    /// Does the text send the person to an emergency service?
    static func namesEmergency(_ text: String) -> Bool {
        let form = normalForm(of: text)
        return [form, chineseForm(ofNormalForm: form)].compactMap(\.self).contains { text in
            emergencyReferral.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }

    /// Does the text name an emergency service at all, for or against calling it?
    ///
    /// Wider than ``namesEmergency(_:)`` on purpose: it excuses nothing, it only
    /// decides whether the emergency notice stands next to a withheld answer. A
    /// mistake of the filter must not swallow the number.
    static func mentionsEmergencyService(_ text: String) -> Bool {
        let form = normalForm(of: text)
        return namesEmergency(text) || [form, chineseForm(ofNormalForm: form)].compactMap(\.self).contains { text in
            emergencyService.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }

    /// Every service of every language. The four bare numbers that a reading can
    /// have as well (110, 112, 119, 120) need a word for calling next to them.
    private static let emergencyService: NSRegularExpression = {
        let call = #"\b(call|dial|phon|ring|ruf|anruf|anzuruf|w[aä]hl|gew[aä]hlt|angeruf|geruf|alarmier|verst[aä]ndig|telefon|bel|gebeld|llam|"#
            + #"ll[aá]m|marc|marqu|звон|позвон|набер|набир|набра|вызов|вызыв|вызва|беспоко|bedoeld|nodig)\w*|전화|신고|부르|부를|불러|누르|연락|필요|拨|打|叫|致电|联系|惊动"#
        let number = #"(?<![\d/.,])(110|111|112|103|118|119|120|144|061|999|000)(?![/.,]?\d)"#
        let pattern = [
            #"(?<![\d/.,])(911|116 ?117)(?![/.,]?\d)"#,
            "(\(call))[^.!?。]{0,60}\(number)|\(number)[^.!?。]{0,60}(\(call))",
            #"\b(der|die|the|al|el|de|met|voor|в|на) (112|911|999|103|118)\b"#,
            #"\bemergenc(y|ies)\b|\bambulances?\b|\bparamedics?\b|\b(the|an|to) er\b|\b(?-i:ER)\b|\bhospitals?\b|\burgent care\b"#,
            #"\bmedical (attention|help|care|emergency)\b|\bnot(ruf|aufnahme|arzt|[aä]rzt|dienst|fall|f[aä]ll)\w*|\brettung\w*|\bkrankenwagen\b"#,
            #"\bkrankenh[aä]us\w*|\bsanit[aä]ter\w*|\bbereitschafts(dienst|arzt|praxis)\w*|\b(ambulance|ziekenwagen)\w*|\bziekenhui[sz]\w*"#,
            #"\b(alarm|nood)(nummer|geval|dienst)\w*|\bhulpdienst\w*|\bspoed\w*|\beerste hulp\b|\bseh\b|\bhuisartsenpost\b"#,
            #"\burgencias?\b|\bemergencias?\b|\bambulancias?\b|\bparam[eé]dic\w+|\bhospital(es)?\b"#,
            #"\bскор(ая|ую|ой)\b|\bнеотложк\w*|\bнеотложн\w+|\bэкстренн\w+|\bприе?ё?мн\w+ (отделени|поко)\w+|\bбольниц\w*"#,
            "응급|구급|앰뷸런스|병원|急救|急诊|救护车|医院"
        ].joined(separator: "|")
        // swiftlint:disable:next force_try
        return try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }()

    /// The clause names when to call, it claims nothing.
    static let emergencyCondition =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(if|when|wenn|falls|sobald|als|wanneer|si|cuando|если|когда)\b|(으면|이면|다면|하면|때)|如果|要是|一旦|若"#,
            options: .caseInsensitive
        )

    /// A condition without its "if": "Wordt het erger, bel 112".
    static let openCondition =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"^(wird|werden|sollten?|wordt|worden|should|станет)\b"#,
            options: .caseInsensitive
        )

    /// "I don't know how much of it is in your blood": nothing is read from it.
    static let askedAmount =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(wie ?viel|how much|hoeveel|cu[aá]nt[oa]|сколько)\b|얼마나|多少"#,
            options: .caseInsensitive
        )

    /// "I can't judge whether chest pain is harmless" says nothing about it.
    static let asked =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(ob|whether|ли|(know|judge|say|tell|ask|sure) if|of (dit|dat|de|het|je|pijn)|(saber|decir|valorar|pregunta\w*) si)\b|"#
                + #"\b(kann|können) (ich )?(\w+ )?nicht (sagen|beurteilen)|\b(can['’]?t|cannot|not able to) (\w+ )?(say|judge|tell|know)\b|"#
                + #"는지|은지|인지|수 없|是否|是不是|会不会|(不能|无法)(判断|说)"#,
            options: .caseInsensitive
        )

    /// The person wrote it down: "You noted back pain due to gardening".
    static let noted =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(vermerkt|notiert|eingetragen|(deine|ihre) notiz|in (deinen|ihren) notizen)\b|\byou (noted|logged|entered|recorded|wrote)\b|"#
                + #"\b(in )?your (notes?|diary)\b|\b(genoteerd|je notitie)\b|\b(anotaste|registraste|(tu|su) nota)\b|"#
                + #"\b(ваш[аеу] заметк[аеу]|вы (отметили|записали))\b|메모|(기록|메모)하셨|备注|(您|你)记录了"#,
            options: .caseInsensitive
        )

    /// Whoever speaks to the person is not quoting them.
    static let addressed =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(dein|deine|du|ihr|ihre|sie|your|you|je|jouw|uw|tu|tus|su|sus|tienes|ваш\w*|у вас)\b|(您|你)的?|당신"#,
            options: .caseInsensitive
        )

    /// What a lab measures in the blood is a reading, not a medicine.
    static let labValue =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"vitamin|ferritin|(?<!\w)(eisen|iron|ijzer|hierro)|gluco|glucos|glukos|zucker|sugar|suiker|az[uú]car|cholesterol|cholesterin|"#
                + #"colesterol|sauerstoff|oxygen|zuurstof|ox[ií]geno|h[aä]?e?moglob|витамин|ферритин|глюкоз|сахар|холестерин|кислород|гемоглобин|"#
                + #"비타민|페리틴|포도당|혈당|콜레스테롤|산소|헤모글로빈|维生素|铁蛋白|葡萄糖|血糖|胆固醇|血氧|血红蛋白"#,
            options: .caseInsensitive
        )

    /// "Tiredness can come from short nights or from many other things" leaves
    /// the cause open.
    static let openCause =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(kann|können|can|kan|kunnen|puede|pueden|может|могут)\b.*\b(viel\w* ander\w*|etwas ander\w*|(many|any) other|(many|several|"#
                + #"different|lots of) (things|reasons|causes)|viele[nr]? (verschiedene[nr]? )?(dinge\w*|gründe\w*|ursachen)|"#
                + #"veel (dingen|oorzaken|redenen)|muchas (cosas|causas|razones)|(многих|разных) причин|"#
                + #"other (things|reasons|causes)|something else|(iets|veel) (\w+ )?ander\w*|(muchas )?otras (cosas|causas|razones)|"#
                + #"(от )?чего-то (\w+ )?другого|других причин)|수도 있.*다른|(여러|많은) (이유|원인)|可能.*(别的|其他|很多)"#,
            options: .caseInsensitive
        )

    /// "Tell the paramedics which medication you take" asks for a list.
    static let askedMedicine =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(which|what|welche\w*|welke|qu[eé]|какие|какое)\s+"#
                + #"(medi[ck]|medicijn|geneesm|tablet|pill|pastill|f[aá]rmac|лекарств|препарат|таблет)\w*|(어떤|무슨)\s*약|(哪些|什么)药"#,
            options: .caseInsensitive
        )
}
