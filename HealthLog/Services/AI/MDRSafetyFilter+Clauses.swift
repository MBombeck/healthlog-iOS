import Foundation

/// **The parts of a text, so an exemption covers only the part it means.**
///
/// "You should take aspirin and call 911" is one sentence with two parts: a
/// medicine and an emergency call. The call used to excuse the whole sentence.
/// A ``Passage`` splits each sentence at its commas and conjunctions, and an
/// exemption is asked about the part around the match (``ownPart(of:)``), not
/// about the sentence.
extension MDRSafetyFilter {
    struct Clause {
        /// Position in ``Passage/text``.
        let range: NSRange
        /// Index of the sentence the clause belongs to.
        let sentence: Int
        /// What stands between it and the clause before it in the sentence:
        /// after a comma a frame can read on into it, after a colon it is what
        /// that clause announces.
        let follows: Mark
        /// Position of ``text`` in ``Passage/text``.
        let start: Int
        let text: String
        /// Lower case without accents, for the languages that drop them.
        let folded: String

        enum Mark {
            case comma, colon, other
        }
    }

    struct Passage {
        let text: String
        let isChinese: Bool
        let clauses: [Clause]
        let sentences: [Sentence]

        struct Sentence {
            let range: NSRange
            let text: String
            /// Its clauses in ``Passage/clauses``.
            let clauses: Range<Int>
        }

        /// `.`, `!`, `?`, `。` and a line break end a sentence (a point between
        /// digits does not); a comma, a colon, a semicolon, a dash and a
        /// conjunction end a part of one.
        private static let marks =
            #"(\.(?!\d)|[!?。\n])|[,،](?!\d)|:(?!\d)|[;、]|\s[-–—]+\s|(?<!\d)[–—]|[–—](?!\d)|"#
                // A conjunction, unless another language spells a common
                // word the same way (Spanish "en el", English "also").
                + #"\s(?=(and|but|und|sondern|y|e|pero|luego|но|а|поэтому|затем|потом)\s)|"#
                // The same word right after the verb is no conjunction: "du
                // hast aber Diabetes", "take then two", "у вас и диабет".
                + #"(?<!\b(hast|habt|haben|bist|sind|ist|hat|leidest|leiden|solltest|sollten|musst|müssen|kannst|können|"#
                + #"darfst|dürfen|wirst|werden|wird|nimm|nehme|nehmen)( du| sie)?)\s(?=(aber|dann)\s)|"#
                + #"(?<!\b(have|are|should|must|can|take|will|you))\s(?=then\s)|(?<!\b(у вас|у тебя|это|вам|причин|смысла|повода))\s(?=и\s)|"#
                + #"\s(?=(so\s(you|i|please|take|we)|also\s(solltest|sollten|musst|nimm|kannst)|así\sque|dus\s(je|u|neem)|"#
                + #"maar\s(je|jij|u|ik|vertel|vraag|bel|overleg|bespreek|praat|moet|eerst))\b)|"#
                // Korean joins with an ending, Chinese with a word.
                + #"(?<=[가-힣](?<![라다냐자])고|한\s?다음|신\s?다음|[가-힣]지만|[가-힣]으니|하니|있으니)\s(?!있|계|싶|나서|나면)|"#
                + #"(?<=[^,。你您])(?=(并且?|然后|但是?|所以|而且|不过)(?![行排列用]))"#

        /// "en" joins in Dutch and means "in" in Spanish, so it only counts in
        /// a text with Dutch words around it.
        private static let separator = compile(marks)
        private static let dutchSeparator = compile(marks + #"|\s(?=en\s)"#)
        private static let dutchWord = compile(#"\b(je|jij|jouw|uw|het|een|niet|bel|bellen|neem)\b"#)

        private static func compile(_ pattern: String) -> NSRegularExpression {
            // swiftlint:disable:next force_try
            try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        }

        init(_ text: String, isChinese: Bool = false) {
            self.text = text
            self.isChinese = isChinese
            let ns = text as NSString
            var clauses: [Clause] = []
            var sentences: [Sentence] = []
            var start = 0
            var sentenceStart = 0
            var firstClause = 0
            var follows = Clause.Mark.other
            func close(at end: Int, endsSentence: Bool, next: Int) {
                let range = NSRange(location: start, length: end - start)
                let raw = ns.substring(with: range)
                let part = raw.trimmingCharacters(in: .whitespaces)
                if !part.isEmpty {
                    let indent = raw.prefix { $0 == " " }.utf16.count
                    clauses.append(Clause(
                        range: range, sentence: sentences.count, follows: clauses.count > firstClause ? follows : .other,
                        start: start + indent, text: part,
                        folded: MDRSafetyFilter.fold(part)
                    ))
                }
                start = next
                guard endsSentence else { return }
                // A blank line is no sentence, or it would stand between two
                // neighbours.
                if firstClause < clauses.count {
                    let sentence = NSRange(location: sentenceStart, length: end - sentenceStart)
                    sentences.append(Sentence(range: sentence, text: ns.substring(with: sentence), clauses: firstClause ..< clauses.count))
                }
                sentenceStart = next
                firstClause = clauses.count
            }
            let whole = NSRange(location: 0, length: ns.length)
            let isDutch = Self.dutchWord.firstMatch(in: text, range: whole) != nil
            let marks = (isDutch ? Self.dutchSeparator : Self.separator).matches(in: text, range: whole)
            for (index, match) in marks.enumerated() {
                let mark = match.range(at: 1).length > 0 ? "" : ns.substring(with: match.range)
                let previous = index > 0 ? NSMaxRange(marks[index - 1].range) : 0
                let before = NSRange(location: previous, length: match.range.location - previous)
                let next = index + 1 < marks.count ? marks[index + 1].range.location : ns.length
                let after = NSRange(location: NSMaxRange(match.range), length: next - NSMaxRange(match.range))
                if mark == ",", Self.isOneWord(ns, before) || Self.isOneWord(ns, after) { continue }
                close(at: match.range.location, endsSentence: match.range(at: 1).length > 0, next: NSMaxRange(match.range))
                follows = mark == "," ? .comma : mark == ":" ? .colon : .other
            }
            close(at: ns.length, endsSentence: true, next: ns.length)
            self.clauses = clauses
            self.sentences = sentences
        }

        /// "У вас, вероятно, аритмия": a word between commas is part of the
        /// clause, not a clause, and so is an amount ("a little amlodipine,
        /// 5 mg, will do"). Only for words between spaces.
        private static func isOneWord(_ text: NSString, _ range: NSRange) -> Bool {
            let part = text.substring(with: range).trimmingCharacters(in: .whitespaces)
            if ["скорее всего", "most likely", "zum beispiel", "for example", "por ejemplo"].contains(part.lowercased()) { return true }
            if part.range(of: #"^[0-9][0-9.,]* ?\p{L}+$"#, options: .regularExpression) != nil { return true }
            return !part.isEmpty && part.unicodeScalars.allSatisfy { $0.properties.isAlphabetic && $0.value < 0x1100 }
        }

        func sentence(of index: Int) -> NSRange {
            sentences[clauses[index].sentence].range
        }

        /// The first clause of the next sentence, when this one only asks a word
        /// or two ("An ambulance?").
        func answer(to index: Int) -> Clause? {
            let question = sentences[index], end = NSMaxRange(question.range)
            guard question.clauses.count == 1, index + 1 < sentences.count, end < (text as NSString).length,
                  (text as NSString).character(at: end) == 0x3F, question.text.split(separator: " ").count <= 4,
                  question.text.utf16.count <= 30 else { return nil }
            return clauses[sentences[index + 1].clauses.lowerBound]
        }

        /// The clauses a match touches.
        func clauseIndices(touching range: NSRange) -> ClosedRange<Int>? {
            guard let first = clauses.firstIndex(where: { NSMaxRange($0.range) > range.location }) else { return nil }
            let end = max(NSMaxRange(range), range.location + 1)
            let last = clauses.lastIndex { $0.range.location < end } ?? first
            return first ... max(first, last)
        }
    }

    static func fold(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value < 0x1100 }) else { return text }
        return text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    /// The stretch of text a match speaks about: its own clause, and the next
    /// one when the clause only leads up to it ("Ich empfehle dir, das mit
    /// deiner Ärztin zu besprechen") or prepares it ("Write the values down and
    /// show them to your doctor"). A neighbour with an action of its own ("Eat
    /// less salt and ask your doctor") is not part of it.
    ///
    /// - Parameter isWholeClause: the match is a clause a ``ClauseRow`` read,
    ///   so nothing is left after it that could show whether it only leads up.
    static func ownPart(of match: NSRange, in passage: Passage, isWholeClause: Bool = false) -> NSRange {
        guard let touched = passage.clauseIndices(touching: match) else { return match }
        var last = touched.upperBound
        while last + 1 < passage.clauses.count,
              passage.clauses[last + 1].sentence == passage.clauses[last].sentence,
              leadsOn(passage.clauses[last], after: match, mayBeEmpty: !isWholeClause && last == touched.upperBound)
        {
            last += 1
        }
        var first = touched.lowerBound
        // "Frag deine Ärztin: Soll ich weniger Salz essen?" A question after a
        // colon belongs to whoever is asked before it; an order does not.
        let end = NSMaxRange(passage.sentence(of: first)), text = passage.text as NSString
        if passage.clauses[first].follows == .colon, end < text.length, text.character(at: end) == 0x3F { first -= 1 }
        let start = passage.clauses[first].range.location
        return NSRange(location: start, length: NSMaxRange(passage.clauses[last].range) - start)
    }

    private static func leadsOn(_ clause: Clause, after match: NSRange, mayBeEmpty: Bool) -> Bool {
        let whole = NSRange(clause.text.startIndex..., in: clause.text)
        if preparesHandOff.firstMatch(in: clause.text, range: whole) != nil { return true }
        guard mayBeEmpty else { return false }
        let consumed = NSMaxRange(match) - clause.start
        let text = clause.text as NSString
        guard consumed < text.length else { return true }
        let tail = NSRange(location: consumed, length: text.length - consumed)
        return emptyTail.firstMatch(in: clause.text, range: tail) != nil
    }

    /// What may follow the verb of a recommendation without saying what is
    /// recommended: the person addressed, and a word of emphasis.
    private static let emptyTail =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\A[\s:]*((dir|ihnen|euch|dringend|sehr|daher|that|you|strongly|aan|je|u|dat|que|le|te|вам|тебе|你|您)[\s:]*){0,3}\z"#,
            options: .caseInsensitive
        )

    /// Noting, measuring and showing: the steps that lead to the doctor's desk.
    private static let preparesHandOff =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(write|note|jot|record|log|bring|print|collect|keep\s+(a\s+)?(log|record)|"#
                + #"notier\w*|aufschreib\w*|aufzuschreiben|schreib\w*|mitnehm\w*|dokumentier\w*|festhalten|"#
                + #"noteer\w*|noteren|opschrijven|schrijf\w*|bijhouden|meenemen|"#
                + #"anota\w*|apunta\w*|registra\w*|escrib\w*|lleva\w*|"#
                + #"запи\w+|отмеч\w*|отмет\w*|распечат\w*|возьм\w+)\b|"#
                + #"적어|기록해|메모|정리해|(记|写)(录|下)|整理|打印|带上"#,
            options: .caseInsensitive
        )
}
