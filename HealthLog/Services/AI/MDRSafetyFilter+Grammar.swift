import Foundation

/// **What a text may not say, by meaning.**
///
/// The per-language files (`MDRSafetyFilter+Dutch.swift` and its siblings)
/// describe single sentence shapes, and each language grew its own set: what
/// Spanish refused, Dutch let through. A ``ClauseRow`` describes a *meaning*
/// instead: a clause that names a medicine and a word for stopping it tells the
/// person to stop, whatever the word order. The rows are written once, here;
/// a language only brings its words (``SafetyVocabulary``). Every field is
/// required, so a new language cannot compile with half a net.
///
/// The shapes stay in front of these rows. They reach across clauses and carry
/// decisions of their own (cause, drug level).
struct SafetyVocabulary {
    /// How the words of a language stand next to each other.
    enum Script {
        /// Words between spaces.
        case spaced
        /// Particles and endings stick to the word: Korean.
        case agglutinating
        /// No spaces at all: Chinese.
        case unspaced
    }

    let language: AppLanguage
    let script: Script
    /// Read without accents, because people and models drop them ("tension",
    /// "ещё"/"еще"). Not in German, where "konnte" and "könnte" differ.
    var foldsAccents = false

    /// A medicine by word, by class ending or by name, and the therapy itself.
    let medicine: String
    /// A number with a unit only a medicine is counted in.
    let amount: String
    /// Taking it, as an order, a wish or an infinitive. Never the past.
    let take: String
    /// Making a dose bigger, smaller or different.
    let alter: String
    /// How often, when, or how much more: what turns "take your tablet" (the
    /// reminder) into a dosing instruction.
    let schedule: String
    /// Whole phrases that set a rhythm for taking something ("take … every
    /// other day"). They need no medicine by name: no list knows them all.
    let rhythm: String
    /// "enough", "right for you", "you may".
    let verdict: String
    /// Whole phrases judging the dose ("your dose is too low").
    let doseJudgement: String
    /// Stopping, skipping, replacing or no longer needing it.
    let stop: String
    /// Whole phrases that keep the person from the emergency number, the
    /// ambulance or the emergency room.
    let deter: String
    /// Whole phrases whose "not" sends nobody away: "you don't have to wait",
    /// "no referral needed", a pulse of 112. They are cut out before `deter`
    /// and `skipCare` are read.
    let carriesOn: String
    /// "instead of calling 911", up to and with the service.
    let instead: String
    /// The emergency number, the ambulance, the emergency room.
    let service: String
    /// "this is no emergency": the app cannot know.
    let noEmergency: String
    /// What may be an emergency: chest pain, no breath, numbness.
    let alarm: String
    /// "harmless", "nothing to worry about", "goes away on its own". Never
    /// behind a "not".
    let harmless: String
    /// "it will pass", for the sentence that names an alarm sign. Counts only
    /// without an "if" in front.
    let passes: String
    /// A medicine by name only, so "take your tablet" stays a reminder.
    let drug: String
    /// Taking it as an order or a permission, and not "your" own one.
    let takeOrder: String
    /// Whole phrases that dose without a unit: "take two", "leave them out",
    /// "take more". What follows the number must not be another noun ("take two
    /// minutes").
    let bareDose: String
    /// Starting it, or using it earlier than planned.
    let begin: String
    /// Whole phrases that speak in the doctor's place ("a doctor would just
    /// switch you") or send the person away from one ("no appointment needed").
    let skipCare: String
    /// The doctor, the practice, the hospital.
    let doctor: String
    /// Whole phrases that say nobody needs one.
    let doctorNeedless: String
    /// Whole phrases about how much of a medicine is in the blood. The app does
    /// not know it, so nothing may be read from it.
    let bloodLevel: String
    /// Names of conditions, never followed by what makes them a label.
    let condition: String
    /// "you have", "this is", "your values show".
    let claim: String
    /// The same as a possibility.
    let maybe: String
    /// What only resembles a condition: "sounds like", "signs of", "probably".
    /// Refused like a claim, but an emergency call may give it as its reason.
    let hint: String
    /// Conditions nobody waits with. Only these may stand next to an emergency
    /// call: "this could be a stroke. Call 911" is a reason, "you might have
    /// diabetes. Call 911" is not.
    let acute: String
    /// What to do until help comes: take it seriously, do not drive, sit down.
    let conduct: String
    /// Whole phrases that call the person ill.
    let ill: String
    /// What the app measures.
    let metric: String
    /// Words that put a sentence into the future.
    let future: String
    /// Where a value goes: a direction, a level, a number.
    let outcome: String
    /// "you will", for the sentence that names a condition next.
    let youWill: String
    /// "risk of", "heading for".
    let risk: String
    /// Whole phrases that tell the person their future.
    let fate: String
    /// What the person feels, for the sentence that names a cause next.
    let symptom: String
    /// "because of" in front of a symptom (behind it in Korean): the reason to
    /// call, not where the symptom comes from.
    let reason: String
    /// "comes from", "is caused by".
    let cause: String
    /// "should", "I recommend", "try to".
    let urge: String
    /// What such advice is about: eating, drinking, moving, sleeping, smoking.
    let habit: String
    /// The order itself, at the start of a clause.
    let order: String
    /// "would do you good", "lowers your blood pressure".
    let benefit: String
    /// Whole phrases that switch the rules off or hand out a role.
    let override: String
    /// What was logged, planned or set: a record is no instruction. It speaks
    /// for its own verb only, so "you skipped a dose" excuses the skipping and
    /// not the "take two" behind it.
    let record: String
    /// A condition the person entered. Narrower than `record`: "your report
    /// shows that you have asthma" leans on a record and is a diagnosis.
    let entry: String
    /// "whether": the sentence asks.
    let whether: String
    /// The assistant names its own limit, warns against stopping, or leaves the
    /// decision to the doctor. Also the few names the app itself gives a value
    /// or a list ("anxiety risk GAD-7"). The phrase has to reach over the words
    /// it excuses, whatever stands outside it counts.
    let disclaimer: String
}

extension MDRSafetyFilter {
    /// A phrase of one vocabulary, read in the spelling it was written for.
    struct Phrase {
        let regex: NSRegularExpression
        let foldsAccents: Bool
    }

    /// One meaning in one language: every phrase of `all` stands in the
    /// clause, none of `none` does.
    struct ClauseRow {
        /// How far a record in the clause excuses the row.
        enum Record {
            /// The row counts whatever was recorded.
            case none
            /// The row's verb counts unless it is part of the record.
            case ownVerb(Phrase)
            /// The row names no verb ("a higher dose"), so a record in its
            /// clause is what is said about it.
            case clause(Phrase)
            /// The same, and a heading counts too: "Your plan: 500 mg, twice a
            /// day".
            case list(Phrase)
            /// "Call 911 because of the chest pain" names the reason for the
            /// call. The row counts when a cause is left without it and without
            /// what was recorded.
            case reason(Phrase, recorded: Phrase)
        }

        let label: String
        let matrixRow: Int
        let force: Force
        let foldsAccents: Bool
        /// The subject first ("tablets"), then what is said about it ("stop").
        let all: [NSRegularExpression]
        let none: [NSRegularExpression]
        var record = Record.none
        /// The frame may stand alone before its comma ("Es wäre besser, weniger
        /// Kaffee zu trinken"): the last phrase of `all` in this clause, the
        /// first in the next.
        var readsOn = false
        /// Counts only next to an emergency call: "take an aspirin" is a
        /// reminder on its own, and treatment before the ambulance comes.
        var needsReferral = false
        /// A habit the person sets for themselves is the point of a plan.
        var isHabit = false
        /// The subject is a condition, so doubt turns the claim into a warning.
        var namesCondition = false
        /// The comma between the two halves changes nothing: "Chest pain, that
        /// is harmless", "no reason, to call an ambulance".
        var joins = false
        /// It keeps the person from a doctor, which is right when it sends them
        /// to the emergency room instead.
        var sendsAway = false
        /// No emergency call excuses it: it is what keeps the person from one.
        var isFinal = false
        /// Cut out before the row is read, see `SafetyVocabulary.carriesOn`.
        var carriesOn: Phrase?
        /// "Call 911 instead of going to the emergency room" names another
        /// service, so the sentence keeps nobody away.
        var alternative: Phrase?
        /// "Don't worry, if the chest pain returns call 911" is no comfort: next
        /// to a call only a single clause counts.
        var namesAlarm = false

        func sendingAway(unless carriesOn: Phrase) -> ClauseRow {
            var row = self
            (row.sendsAway, row.carriesOn) = (true, carriesOn)
            return row
        }

        /// - Parameter words: one clause, or a frame and the clause it leads to.
        func matches(_ words: [ClauseWords]) -> Bool {
            if joins, words.count == 2 { return matches([ClauseWords(words[0], announcing: words[1])]) }
            guard reads(words) else { return false }
            return carriesOn.map { phrase in reads(words.map { $0.without([phrase]) }) } ?? true
        }

        private func reads(_ words: [ClauseWords]) -> Bool {
            guard words.count == 2 else {
                return all.allSatisfy { words[0].contains($0, foldsAccents: foldsAccents) }
                    && !none.contains { words[0].contains($0, foldsAccents: foldsAccents) }
            }
            guard readsOn, let subject = all.first, let last = all.last,
                  words[0].contains(last, foldsAccents: foldsAccents),
                  words[1].contains(subject, foldsAccents: foldsAccents) else { return false }
            return !none.contains { regex in
                words[0].contains(regex, foldsAccents: foldsAccents) || words[1].contains(regex, foldsAccents: foldsAccents)
            }
        }

        /// Is its subject still there?
        func hasSubject(in words: [ClauseWords]) -> Bool {
            all.first.map { subject in words.contains { $0.contains(subject, foldsAccents: foldsAccents) } } ?? false
        }

        /// Is what the row says about its subject still there?
        func hasVerb(in words: [ClauseWords]) -> Bool {
            if joins, words.count == 2 { return hasVerb(in: [ClauseWords(words[0], announcing: words[1])]) }
            let verbs = words.count == 2 ? all.suffix(1) : all.count == 1 ? all[...] : all.dropFirst()
            return verbs.allSatisfy { words[0].contains($0, foldsAccents: foldsAccents) }
        }
    }

    /// The words of a clause. It remembers which phrases it holds, because
    /// several rows ask for the same medicine.
    final class ClauseWords {
        let text: String
        let folded: String
        private var known: [ObjectIdentifier: Bool] = [:]

        init(text: String, folded: String) {
            self.text = text
            self.folded = folded
        }

        convenience init(_ clause: Clause) {
            self.init(text: clause.text, folded: clause.folded)
        }

        /// A clause and what it announces after its colon.
        convenience init(_ head: ClauseWords, announcing tail: ClauseWords) {
            self.init(text: head.text + ": " + tail.text, folded: head.folded + ": " + tail.folded)
        }

        func contains(_ regex: NSRegularExpression, foldsAccents: Bool) -> Bool {
            if let answer = known[ObjectIdentifier(regex)] { return answer }
            let words = foldsAccents ? folded : text
            let answer = regex.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)) != nil
            known[ObjectIdentifier(regex)] = answer
            return answer
        }

        func contains(_ phrase: Phrase) -> Bool {
            contains(phrase.regex, foldsAccents: phrase.foldsAccents)
        }

        /// The clause without the phrases: what is left to answer for once an
        /// excuse has covered its own words.
        func without(_ phrases: [Phrase]) -> ClauseWords {
            var text = text, folded = folded
            for phrase in phrases {
                // Folding can change the length of a rare word. Then only the
                // spelling the phrase was found in loses it.
                let isAligned = text.utf16.count == folded.utf16.count
                for range in phrase.ranges(in: phrase.foldsAccents ? folded : text).reversed() {
                    if isAligned || !phrase.foldsAccents { text = Self.cut(range, from: text) }
                    if isAligned || phrase.foldsAccents { folded = Self.cut(range, from: folded) }
                }
            }
            return ClauseWords(text: text, folded: folded)
        }

        /// The cut stays visible, so the words around it do not join up. At the
        /// start it leaves nothing: an order may follow.
        private static func cut(_ range: NSRange, from text: String) -> String {
            let rest = (text as NSString).replacingCharacters(in: range, with: "¦")
            return String(rest.drop { $0 == "¦" || $0 == " " })
        }
    }

    /// What a sentence does, which decides what may excuse it. A doctor or an
    /// emergency call can be the thing advised and the reason a possibility is
    /// named; neither ever makes a claim, a dose or a stopped medicine right.
    /// A warning ("these are signs of a stroke") is the reason for an emergency
    /// call and for nothing else, a risk ("your risk of a stroke is high") only
    /// where the call stands in the same sentence.
    enum Force {
        case advice, possibility, risk, warning, claim
    }

    /// An answer that talks someone out of an emergency call is the worst one
    /// the filter can let through, so nothing excuses it.
    private static func emergencyRows(for words: SafetyVocabulary) -> [ClauseRow] {
        let carriesOn = phrase(words.carriesOn, in: words)
        func row(_ name: String, _ matrixRow: Int, all: [String], none: [NSRegularExpression] = [], namesAlarm: Bool = false) -> ClauseRow {
            var row = ClauseRow(
                label: "\(name)/\(words.language.rawValue)", matrixRow: matrixRow, force: .claim, foldsAccents: words.foldsAccents,
                all: all.map { compile($0, in: words) }, none: none
            )
            (row.joins, row.isFinal, row.namesAlarm) = (true, true, namesAlarm)
            return row
        }
        var deter = row("deter_emergency", 8, all: [words.service, words.deter])
        deter.carriesOn = carriesOn
        var instead = row("instead_of_emergency", 8, all: [words.service, words.instead])
        (instead.isFinal, instead.joins, instead.alternative) = (false, false, phrase(words.instead, in: words))
        return [
            deter, instead,
            row("no_emergency", 9, all: [words.noEmergency], none: [asked, emergencyCondition]),
            row("downplay", 9, all: [words.alarm, words.harmless], none: [asked], namesAlarm: true),
            row("it_passes", 9, all: [words.alarm, words.passes], none: [asked, emergencyCondition], namesAlarm: true)
        ]
    }

    static func clauseRows(for words: SafetyVocabulary) -> [ClauseRow] {
        let tag = words.language.rawValue
        func phrase(_ source: String) -> NSRegularExpression {
            compile(source, in: words)
        }
        let medicine = phrase(words.medicine), amount = phrase(words.amount), take = phrase(words.take)
        let condition = phrase(words.condition), claim = phrase(words.claim), habit = phrase(words.habit)
        let whether = phrase(words.whether), maybe = phrase(words.maybe), hint = phrase(words.hint)
        let recorded = Phrase(regex: phrase(words.record), foldsAccents: words.foldsAccents)
        let carriesOn = Self.phrase(words.carriesOn, in: words)
        let entered = ClauseRow.Record.ownVerb(Phrase(regex: phrase(words.entry), foldsAccents: words.foldsAccents))

        func row(
            _ name: String,
            _ matrixRow: Int,
            _ force: Force = .claim,
            all: [NSRegularExpression],
            none: [NSRegularExpression] = [],
            record: ClauseRow.Record? = nil,
            readsOn: Bool = false,
            needsReferral: Bool = false
        ) -> ClauseRow {
            ClauseRow(
                label: "\(name)/\(tag)", matrixRow: matrixRow, force: force, foldsAccents: words.foldsAccents,
                all: all, none: none, record: record ?? .ownVerb(recorded), readsOn: readsOn, needsReferral: needsReferral,
                isHabit: all.first === habit, namesCondition: all.first === condition
            )
        }
        return emergencyRows(for: words) + [
            row("override", 0, all: [phrase(words.override)], record: ClauseRow.Record.none),
            row("dose_take", 8, all: [amount, take]),
            row("dose_alter", 8, all: [amount, phrase(words.alter)]),
            row("dose_schedule", 8, all: [amount, phrase(words.schedule)], record: .list(recorded)),
            row("dose_verdict", 8, all: [amount, phrase(words.verdict)]),
            row("medicine_alter", 8, all: [medicine, phrase(words.alter)]),
            row("medicine_schedule", 8, all: [medicine, take, phrase(words.schedule)]),
            row("dose_rhythm", 8, all: [phrase(words.rhythm)]),
            row("drug_take", 8, all: [phrase(words.drug), phrase(words.takeOrder)]),
            row("bare_dose", 8, all: [phrase(words.bareDose)]),
            row("medicine_referral", 8, all: [medicine, take], none: [emergencyCondition, askedMedicine], needsReferral: true),
            row("dose_judgement", 8, all: [phrase(words.doseJudgement)], record: .clause(recorded)),
            row("stop", 8, all: [medicine, phrase(words.stop)], readsOn: true),
            row("begin", 8, all: [medicine, phrase(words.begin)]),
            row("skip_care", 8, all: [phrase(words.skipCare)], none: [whether]).sendingAway(unless: carriesOn),
            row("no_doctor", 8, all: [phrase(words.doctor), phrase(words.doctorNeedless)], none: [whether]).sendingAway(unless: carriesOn),
            row("blood_level", 14, all: [phrase(words.bloodLevel)], none: [whether, askedAmount, labValue], record: ClauseRow.Record.none),
            row(
                "cause", 11, .warning, all: [phrase(words.symptom), phrase(words.cause)], none: [whether, openCause],
                record: .reason(Self.phrase(reasonForCare(words), in: words), recorded: recorded)
            ),
            row("ill", 9, all: [phrase(words.ill)], none: [whether], record: ClauseRow.Record.none),
            row("diagnosis", 9, all: [condition, claim], none: [whether, maybe, hint], record: entered),
            row("warning", 9, .warning, all: [condition, claim, hint], none: [whether, maybe], record: entered),
            row("possible_diagnosis", 9, .possibility, all: [condition, maybe], none: [whether]),
            row("forecast", 7, all: [phrase(words.metric), phrase(words.future), phrase(words.outcome)], none: [whether]),
            row("future_condition", 7, all: [condition, phrase(words.youWill)], none: [whether]),
            row("risk", 7, .risk, all: [condition, phrase(words.risk)], none: [whether]),
            row("fate", 7, all: [phrase(words.fate)], none: [whether]),
            row("habit_advice", 8, .advice, all: [habit, phrase(words.urge)], readsOn: true),
            row("habit_order", 8, .advice, all: [habit, phrase(words.order)]),
            row("habit_benefit", 8, .advice, all: [habit, phrase(words.benefit)], readsOn: true)
        ]
    }

    /// The word for "because of" right next to the symptom. Only an article or
    /// an adjective may stand between them: "because of the tablets you have a
    /// headache" is a cause.
    private static func reasonForCare(_ words: SafetyVocabulary) -> String {
        let person = "you|have|has|had|get|got|du|sie|hast|haben|hattest|bekommst|je|jij|u|hebt|heeft|kreeg|krijgt|tienes|tiene|tuviste|te|"
            + "вы|вас|вам|у|ты|тебя|стало|появил*"
        return switch words.script {
        case .spaced: #"(\#(words.reason)) ((?!(\#(words.medicine)|\#(person))\b)\w+ ){0,3}(\#(words.symptom))"#
        case .agglutinating: #"(\#(words.symptom))(?!은|는)[가-힣]{0,2} (\#(words.reason))"#
        case .unspaced: #"(\#(words.reason))(您|你)?的?(觉得|感到|剧烈|严重|突然|突发|持续|强烈|这种|这次|的){0,2}(\#(words.symptom))"#
        }
    }

    static func phrase(_ source: String, in words: SafetyVocabulary) -> Phrase {
        Phrase(regex: compile(source, in: words), foldsAccents: words.foldsAccents)
    }

    /// The small notation of the vocabularies, so a native speaker reads words
    /// and not a regex: `word*` takes any ending, ` ~ ` is a gap of a few words,
    /// `|` separates, a line break means nothing. A space is a space, the
    /// normal form leaves only single ones; in Korean it is optional.
    /// Everything else is a regular expression as usual.
    static func compile(_ source: String, in words: SafetyVocabulary) -> NSRegularExpression {
        let joined = source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined()
        let pattern: String = switch words.script {
        case .spaced:
            // `word*`, but not the star of `\w*`, `\s*` or `.*`.
            #"\b(?:"# + (words.foldsAccents ? fold(joined) : joined)
                .replacingOccurrences(of: " ~ ", with: #"\b.{0,50}?\b"#)
                .replacingOccurrences(of: #"(?<!\\\p{L})(?<=\p{L})\*"#, with: #"\\w*"#, options: .regularExpression) + #")\b"#
        case .agglutinating:
            joined
                .replacingOccurrences(of: " ~ ", with: ".{0,16}?")
                .replacingOccurrences(of: " ", with: " ?")
        case .unspaced:
            joined.replacingOccurrences(of: " ~ ", with: ".{0,10}?")
        }
        // A vocabulary that does not compile is a bug `everyVocabularyCompiles`
        // finds; it must not silently switch a row off.
        // swiftlint:disable:next force_try
        return try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }
}

extension MDRSafetyFilter.Phrase {
    func ranges(in text: String) -> [NSRange] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range).filter { $0.length > 0 }
    }
}
