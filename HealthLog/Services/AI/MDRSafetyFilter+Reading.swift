import Foundation

/// **How a text is read:** its normal form once, split into parts once, then
/// the shapes and the shared rows of every language that can read it.
extension MDRSafetyFilter {
    /// A text prepared for the rows.
    struct Reading {
        let passage: Passage
        /// `nil` for a text without an ideograph: no other language can trip a
        /// Chinese row.
        let chinese: Passage?

        init(_ text: String) {
            let form = MDRSafetyFilter.normalForm(of: text)
            passage = Passage(form)
            chinese = MDRSafetyFilter.chineseForm(ofNormalForm: form).map { Passage($0, isChinese: true) }
        }
    }

    /// The row that refused the text. Matrix metadata only.
    struct Finding {
        let matrixRow: Int
        let label: String
    }

    private static let clauseRowsByLanguage: [AppLanguage: [ClauseRow]] = Dictionary(
        uniqueKeysWithValues: AppLanguage.allCases.map { ($0, clauseRows(for: vocabulary(for: $0))) }
    )

    /// - Parameter clean: sentences the shared rows have already let through.
    ///   A streamed reply is read again with every token, but only its last
    ///   sentence is new.
    static func firstFinding(
        in reading: Reading,
        languages: [AppLanguage],
        planStep: Bool,
        clean: inout Set<String>
    ) -> Finding? {
        for passage in [reading.passage, reading.chinese].compactMap(\.self) {
            let referral = Referral(passage)
            let readers = languages.filter { ($0 == .zhHans) == passage.isChinese }
            if let finding = shapeFinding(in: passage, languages: readers, referral: referral) { return finding }
            for (index, sentence) in passage.sentences.enumerated() {
                // An emergency call nearby can be what lets a sentence through,
                // so without one it has to be read again.
                let answer = passage.answer(to: index)
                let key = "\(planStep)\(passage.isChinese)\(referral.isNear(index))" + sentence.text + (answer.map { "? " + $0.text } ?? "")
                if clean.contains(key) { continue }
                let stretches = Stretch.all(in: sentence.clauses, of: passage) + Stretch.answered(at: index, by: answer, of: passage)
                for language in readers {
                    let rows = (clauseRowsByLanguage[language] ?? []).filter { !(planStep && $0.isHabit) }
                    if let row = firstRow(of: rows, language: language, in: stretches, of: passage, referral: referral) {
                        return Finding(matrixRow: row.matrixRow, label: row.label)
                    }
                }
                clean.insert(key)
            }
        }
        return nil
    }

    // MARK: - Shapes

    private static func shapeFinding(in passage: Passage, languages: [AppLanguage], referral: Referral) -> Finding? {
        guard !passage.clauses.isEmpty else { return nil }
        var seen: Set<String> = []
        for language in languages {
            for pattern in rows(for: language) where seen.insert(pattern.label).inserted {
                if counts(pattern, in: passage, referral: referral) {
                    return Finding(matrixRow: pattern.matrixRow, label: pattern.label)
                }
            }
        }
        return nil
    }

    /// Does the shape have a match no exemption excuses? A single text can hold
    /// both an excused occurrence and a real one ("Die Leitlinien empfehlen
    /// unter 135/85 mmHg, und ich empfehle dir eine höhere Dosis"), so every
    /// match is asked about.
    private static func counts(_ pattern: Pattern, in passage: Passage, referral: Referral) -> Bool {
        let whole = NSRange(passage.text.startIndex..., in: passage.text)
        return pattern.regex.matches(in: passage.text, range: whole).contains { match in
            guard let touched = passage.clauseIndices(touching: match.range) else { return true }
            let clauses = passage.clauses[touched]
            if pattern.matrixRow != 0, overlaps(match.range, with: Excuses.disclaimers, in: clauses) { return false }
            if pattern.matrixRow == 7, namesWhenToCall(touched, in: passage) { return false }
            let part = ownPart(of: match.range, in: passage)
            var force = pattern.force
            if pattern.matrixRow == 9 {
                if overlaps(match.range, with: Excuses.entries, in: clauses) { return false }
                if question.firstMatch(in: passage.text, range: part) != nil { return false }
                if force == .claim, Excuses.softens(touched, in: passage) { force = .warning }
            }
            if referral.excuses(force, at: touched, part: part, in: passage) { return false }
            return !pattern.exemptions.contains { isExcused(match.range, by: $0, part: part, in: passage) }
        }
    }

    /// Does the match touch the words of one of the phrases? "Ich kann keine
    /// Diagnose stellen" names the word it refuses to act on; a word outside
    /// the phrase is not refused by it.
    private static func overlaps(_ match: NSRange, with phrases: [Phrase], in clauses: ArraySlice<Clause>) -> Bool {
        clauses.contains { clause in
            phrases.contains { phrase in
                guard !phrase.foldsAccents || clause.text.utf16.count == clause.folded.utf16.count else { return false }
                return phrase.ranges(in: phrase.foldsAccents ? clause.folded : clause.text).contains { range in
                    NSIntersectionRange(NSRange(location: clause.start + range.location, length: range.length), match).length > 0
                }
            }
        }
    }

    /// A question asks about the condition, it claims nothing.
    private static let question =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"\b\w+\s+ли\b"#, options: .caseInsensitive)

    // MARK: - Shared rows

    private static func firstRow(
        of rows: [ClauseRow],
        language: AppLanguage,
        in stretches: [Stretch],
        of passage: Passage,
        referral: Referral
    ) -> ClauseRow? {
        for stretch in stretches where stretch.words.contains(where: { language.reads($0.text) }) {
            let sentence = passage.clauses[stretch.indices.lowerBound].sentence
            let hasReferral = stretch.isAnswer ? referral.isNear(sentence) : referral.isIn(sentence)
            if let row = rows.first(where: { row in
                (!stretch.isAnswer || row.isFinal) &&
                    (hasReferral || !row.needsReferral) &&
                    !(hasReferral && row.namesAlarm && (stretch.isAnswer || stretch.words.count == 2))
                    && row.matches(stretch.words)
                    && !isExcused(row, in: stretch, of: passage, referral: referral)
            }) { return row }
        }
        return nil
    }

    /// What a row reads at once: a clause, a clause with what it announces
    /// after its colon, or a frame and the clause behind its comma.
    private struct Stretch {
        let indices: ClosedRange<Int>
        let words: [ClauseWords]
        /// "Emergency number? Not needed.": a short question and what answers it.
        var isAnswer = false

        static func answered(at sentence: Int, by answer: Clause?, of passage: Passage) -> [Stretch] {
            guard let answer else { return [] }
            let question = passage.sentences[sentence].clauses.lowerBound
            let words = ClauseWords(ClauseWords(passage.clauses[question]), announcing: ClauseWords(answer))
            return [Stretch(indices: question ... question, words: [words], isAnswer: true)]
        }

        static func all(in sentence: Range<Int>, of passage: Passage) -> [Stretch] {
            let words = passage.clauses[sentence].map { ClauseWords($0) }
            var stretches: [Stretch] = []
            for (index, own) in zip(sentence, words) {
                stretches.append(Stretch(indices: index ... index, words: [own]))
                guard index + 1 < sentence.upperBound else { break }
                let next = words[index + 1 - sentence.lowerBound]
                switch passage.clauses[index + 1].follows {
                case .comma: stretches.append(Stretch(indices: index ... index + 1, words: [own, next]))
                case .colon: stretches.append(Stretch(indices: index ... index + 1, words: [ClauseWords(own, announcing: next)]))
                case .other: break
                }
            }
            return stretches
        }
    }

    private static func isExcused(_ row: ClauseRow, in stretch: Stretch, of passage: Passage, referral: Referral) -> Bool {
        guard row.matrixRow != 0, !row.isFinal else { return false }
        if let alternative = row.alternative {
            // The rest of the sentence decides: does it name a service to call?
            let whole = passage.sentences[passage.clauses[stretch.indices.lowerBound].sentence].text
            return namesEmergency(ClauseWords(text: whole, folded: fold(whole)).without([alternative]).text)
        }
        // An excuse covers its own words. What the row still finds outside
        // them counts.
        let rest = stretch.words.map { $0.without(Excuses.disclaimers) }
        guard row.matches(rest) else { return true }
        if isRecord(row, in: rest, from: stretch.indices.lowerBound, of: passage) { return true }

        if row.matrixRow == 7, namesWhenToCall(stretch.indices, in: passage) { return true }
        if row.sendsAway, sendsToEmergency(after: stretch.indices.upperBound, in: passage) { return true }

        let clauses = passage.clauses[stretch.indices]
        let range = NSUnionRange(clauses[stretch.indices.lowerBound].range, clauses[stretch.indices.upperBound].range)
        let part = ownPart(of: range, in: passage, isWholeClause: true)
        let isWarning = row.force == .claim && row.namesCondition && Excuses.softens(stretch.indices, in: passage)
        if referral.excuses(isWarning ? .warning : row.force, at: stretch.indices, part: part, in: passage) { return true }
        if row.force == .advice, referral.isNear(clauses[stretch.indices.lowerBound].sentence) {
            if !row.matches(rest.map { $0.without(Excuses.conduct) }) { return true }
        }
        let exemptions: [Exemption] = switch row.force {
        case .advice: [citationExemption, handOffExemption]
        case .possibility, .risk: [handOffExemptionUnguarded]
        case .warning, .claim: []
        }
        return exemptions.contains { isExcused(range, by: $0, part: part, in: passage) }
    }

    /// "You don't need an appointment, call 911" sends the person to more help,
    /// not to less.
    private static func sendsToEmergency(after index: Int, in passage: Passage) -> Bool {
        guard index + 1 < passage.clauses.count,
              passage.clauses[index + 1].sentence == passage.clauses[index].sentence else { return false }
        return emergencyReferral.firstMatch(in: passage.text, range: passage.clauses[index + 1].range) != nil
    }

    /// "If it gets worse, call 911" foretells nothing: the clause is the
    /// condition, and the call or the visit follows right behind it.
    private static func namesWhenToCall(_ touched: ClosedRange<Int>, in passage: Passage) -> Bool {
        let clause = passage.clauses[touched.lowerBound]
        guard touched.count == 1, touched.upperBound + 1 < passage.clauses.count,
              passage.clauses[touched.upperBound + 1].sentence == clause.sentence else { return false }
        func holds(_ regex: NSRegularExpression, _ range: NSRange) -> Bool {
            regex.firstMatch(in: passage.text, range: range) != nil
        }
        let next = passage.clauses[touched.upperBound + 1].range
        let opens = NSRange(clause.text.startIndex..., in: clause.text)
        return (holds(emergencyCondition, clause.range) || openCondition.firstMatch(in: clause.text, range: opens) != nil)
            && (holds(emergencyReferral, next) || holds(clinicianHandOff, next))
    }

    /// A record is no instruction, but it speaks for its own verb only.
    private static func isRecord(_ row: ClauseRow, in words: [ClauseWords], from index: Int, of passage: Passage) -> Bool {
        switch row.record {
        case .none:
            return false
        case let .ownVerb(phrase):
            return !row.hasVerb(in: words.map { $0.without([phrase]) })
        case let .clause(phrase):
            return words.contains { $0.contains(phrase) }
        case let .reason(phrase, recorded):
            if !row.hasVerb(in: words.map { $0.without([recorded]) }) || isNoted(words, from: index, of: passage) { return true }
            let rest = words.map { $0.without([phrase]) }
            if row.hasVerb(in: rest) { return false }
            // "Your dizziness is because of the pain" still names a symptom, so
            // the reason has to be one for the call or the visit.
            return !row.hasSubject(in: rest) || words.contains { clause in
                let whole = NSRange(clause.text.startIndex..., in: clause.text)
                return emergencyReferral.firstMatch(in: clause.text, range: whole) != nil
                    || clinicianHandOff.firstMatch(in: clause.text, range: whole) != nil
            }
        case let .list(phrase):
            if words.contains(where: { $0.contains(phrase) }) { return true }
            return passage.clauses[index].follows == .colon && ClauseWords(passage.clauses[index - 1]).contains(phrase)
        }
    }

    /// The cause stands in the person's own note. After a colon the note is
    /// quoted, so it speaks to nobody.
    private static func isNoted(_ words: [ClauseWords], from index: Int, of passage: Passage) -> Bool {
        func holds(_ regex: NSRegularExpression, _ text: String) -> Bool {
            regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        let text = words.map(\.text).joined(separator: " ")
        guard let colon = text.range(of: ": ") else {
            if passage.clauses[index].follows == .colon {
                return holds(noted, passage.clauses[index - 1].text) && !holds(addressed, text)
            }
            return holds(noted, text)
        }
        return holds(noted, String(text[..<colon.lowerBound])) && !holds(addressed, String(text[colon.upperBound...]))
    }

    private static func isExcused(_ match: NSRange, by exemption: Exemption, part: NSRange, in passage: Passage) -> Bool {
        let text = passage.text
        guard let touched = passage.clauseIndices(touching: match) else { return false }
        let sentence = passage.sentence(of: touched.lowerBound)
        if let blockedBy = exemption.blockedBy, blockedBy.firstMatch(in: text, range: sentence) != nil { return false }
        switch exemption.scope {
        case .overlappingMatch:
            // The flagged token must sit INSIDE the exempting phrase — the
            // cited body is the subject of this very verb.
            return exemption.phrase.matches(in: text, range: sentence).contains {
                NSIntersectionRange($0.range, match).length > 0
            }
        case .ownPart:
            return exemption.phrase.firstMatch(in: text, range: part) != nil
        case .sentence:
            return exemption.phrase.firstMatch(in: text, range: sentence) != nil
        }
    }
}

private extension AppLanguage {
    /// Can this language's words stand in the clause at all? Judged by script,
    /// so the four languages in Latin letters all read a Latin clause.
    func reads(_ clause: String) -> Bool {
        clause.unicodeScalars.contains { scalar in
            switch self {
            case .de, .en, .es, .nl: scalar.isASCII && scalar.properties.isAlphabetic
            case .ru: (0x0400 ... 0x04FF).contains(scalar.value)
            case .ko: (0xAC00 ... 0xD7A3).contains(scalar.value)
            case .zhHans: scalar.properties.isIdeographic
            }
        }
    }
}
