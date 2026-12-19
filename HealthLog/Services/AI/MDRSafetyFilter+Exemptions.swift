import Foundation

/// **The MDR matrix's exemptions.** The `Exemption` type, the three phrase
/// regexes the row-8 / row-9 exemptions are built from, and the
/// anti-laundering guard they share. Moved here unchanged from
/// `MDRSafetyFilter.swift` so the actor body stays under the `file_length`
/// and `type_body_length` caps once every language carries rows; the rows in
/// `MDRSafetyFilter.swift`, `MDRSafetyFilter+Dutch.swift`,
/// `MDRSafetyFilter+Korean.swift` and `MDRSafetyFilter+Spanish.swift` attach
/// them.
extension MDRSafetyFilter {
    /// **R19b (1.0.3, App Review 1.4.1)** — the two ways a match can be the
    /// thing the app *wants* rather than the thing the matrix forbids.
    ///
    /// Both are deliberately different in scope, because the two false
    /// positives are different in kind. A citation's verb is forbidden only
    /// because of who its subject is, so the exemption has to attach to that
    /// verb — `overlapping`. A possibility handed to a clinician is forbidden
    /// only because of what stands next to it, so that exemption reads the
    /// sentence — `sentenceCarries`.
    struct Exemption {
        enum Scope {
            /// The flagged token is itself part of the exempting phrase — the
            /// cited body IS the subject of the recommendation. Scoped to the
            /// match, so a second recommendation in the same sentence (this
            /// time addressed to the reader) is untouched.
            case overlappingMatch
            /// The sentence around the match carries the exempting phrase.
            case sentence
        }

        let scope: Scope
        let phrase: NSRegularExpression
        /// **Anti-laundering.** Never excuse when the sentence ALSO names one
        /// of these. Without it, "talk to your doctor" becomes a suffix that
        /// launders any advice at all — "Ich empfehle dir eine höhere Dosis,
        /// besprich das mit deiner Ärztin" would walk straight through. A
        /// hand-off is a substitute for advice, never a wrapper around it.
        var blockedBy: NSRegularExpression?
    }

    /// The concrete objects that make a recommendation a clinical instruction
    /// rather than a route to a clinician. Present in the sentence, no hand-off
    /// exemption applies.
    static let concreteIntervention =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(Dosis|Dosierung|Tablette|Spritze|Therapie|Medikament\w*|"#
                + #"dose|dosage|tablet|medication|therapy|treatment|"#
                + #"dosering|tabletten|injectie\w*|spuit\w*|medicijn\w*|medicatie|behandeling\w*|pillen)\b|"#
                // Korean: no `\b`, a particle follows the noun ("용량을"), and a
                // pill count or an amount names a dose too ("반 알", "10mg").
                + #"(용량|복용량|알약|정제|주사|치료|처방|약을|약은|약물|투약)|"#
                + #"(반|한|두|세)\s*(알|정)|\d+\s*(mg|mcg|IU|단위|정|알)|"#
                // Spanish, accents optional. "Dosis" is in the German arm.
                + #"\b(dosificaci[oó]n|pastillas?|comprimidos?|tabletas?|c[aá]psulas?|inyecci[oó]n\w*|"#
                + #"medicaci[oó]n|medicamentos?|f[aá]rmacos?|tratamientos?|terapias?|insulina|pauta)\b|"#
                + #"\d+\s*(ui|unidades)\b|"#
                // Russian: the same objects, with a dose by number or unit.
                + #"\b(доз\w*|дозировк\w*|таблетк\w*|капсул\w*|инъекци\w*|укол\w*|препарат\w*|"#
                + #"лекарств\w*|терапи\w*|лечени\w*|инсулин\w*)\b|\d+\s*(мг|мкг|ме|ед|единиц\w*)\b"#,
            options: .caseInsensitive
        )

    /// A recommendation whose subject is a named guideline body. The 1.4.1
    /// citation policy relies on these bodies; a filter
    /// that calls "Die ESH-Leitlinien empfehlen …" prescriptive advice refuses
    /// the citation itself.
    ///
    /// `recommends?` is what R23's `bare_recommend_en` row fires on, so this
    /// exemption is what keeps "WHO recommends 150 minutes …" out of the
    /// refusal path. `empfiehlt`/`empfehlen` guard nothing today (the German
    /// row-8 regex matches `empfehl` + e/en/et only); they are listed so the
    /// exemption stays correct if a later row widens.
    ///
    /// **Dutch (nl).** Dutch cites in three shapes, so it needs three arms: the
    /// body as subject ("De ESH-richtlijnen bevelen … aan"), the body's
    /// "aanbeveling", and the passive "volgens/door de WHO … aanbevolen". Each
    /// arm runs from the body to the flagged verb, so the overlap rule still
    /// scopes the exemption to that one verb.
    static let citedBodyRecommends =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(Leitlinien?|ESH|ESC|AHA|ACC|ADA|WHO|EMA|guidelines?)\s+"#
                + #"(empfiehlt|empfehlen|recommends?|recommend)\b|"#
                + #"\b(\w*richtlijnen?|ESH|ESC|AHA|ACC|ADA|WHO|EMA|NHG|RIVM|Gezondheidsraad)\s+"#
                + #"(beveelt|bevelen|adviseert|adviseren|raadt|raden)\b|"#
                + #"\baanbeveling\w*\s+van\s+(de\s+)?[\w-]*(richtlijnen?|ESH|ESC|AHA|ACC|ADA|WHO|EMA|NHG|RIVM|Gezondheidsraad)\b|"#
                + #"\b(volgens|door)\s+(de\s+)?[\w-]*(richtlijnen?|ESH|ESC|AHA|ACC|ADA|WHO|EMA|NHG|RIVM|Gezondheidsraad)\b"#
                + #"[^.!?]{0,60}?\b(aanbevolen|aanbeveling\w*|aangeraden|geadviseerd)\b|"#
                // Korean puts the verb last: the body, then up to 30 characters,
                // then the recommendation ("…가이드라인은 주 150분 운동을 권장합니다").
                + #"(가이드라인|지침|학회|세계보건기구|ESH|ESC|AHA|ACC|ADA|WHO|EMA)[^.!?]{0,30}(권장|권고|권해|추천)|"#
                // Spanish cites in the same three shapes as Dutch: the body as
                // subject ("Las guías de la ESH recomiendan …"), the body's
                // "recomendación", and "según la OMS, se recomienda …". Only the
                // third person counts: "te recomiendo" is the assistant.
                + #"\b(gu[ií]as?|directrices|ESH|ESC|AHA|ACC|ADA|OMS|WHO|EMA|SEH-LELHA|semFYC)\b[^.!?]{0,40}?"#
                + #"\b(recomiendan?|aconsejan?)\b|"#
                + #"\brecomendaci[oó]n(es)?\s+de\s+(la|las|el|los)\s+[\w-]*(gu[ií]as?|directrices|ESH|ESC|AHA|ACC|ADA|OMS|"#
                + #"WHO|EMA|SEH-LELHA|semFYC)\b|"#
                + #"\bseg[uú]n\s+((la|las|el|los)\s+)?[\w-]*(gu[ií]as?|directrices|ESH|ESC|AHA|ACC|ADA|OMS|WHO|EMA|SEH-LELHA|semFYC)\b"#
                + #"[^.!?]{0,60}?\b(recomiend(a|an)|recomendad[oa]s?|recomendable|recomendaci[oó]n(es)?|aconsejan?|aconsejable)\b|"#
                // Russian: the body as subject ("Клинические рекомендации ESH
                // советуют …"), the noun phrase, and "согласно рекомендациям".
                + #"\b(клиническ\w+\s+)?(рекомендаци\w+|гайдлайн\w+|ESH|ESC|AHA|ACC|ADA|ВОЗ|WHO|EMA|Минздрав)\b"#
                + #"[^.!?]{0,40}?\b(рекоменду\w+|совету\w+|рекомендован\w*)\b"#,
            options: .caseInsensitive
        )

    /// The clinician hand-off. **R21 widened it** with "talk to your doctor":
    /// the two new bare-prescriptive rows below are built from the same words as
    /// the hand-off sentence the prompt actually wants, so the exemption has to
    /// know every ordinary way of naming that route, not just "ask" and
    /// "discuss".
    ///
    /// R11 asks the model for "1-3 questions or
    /// observations the person can discuss with their doctor", so the sentence
    /// "ask your doctor whether this could point to hypertension" is not a
    /// diagnostic claim leaking through — it is the requested output shape.
    /// Without the possibility word the sentence never reaches the row-9
    /// patterns at all, so this exemption can only ever soften the pairing.
    ///
    /// The Dutch arms follow the German breadth ("mit deinem Arzt" is any
    /// sentence that routes to the doctor): "met/aan/bij je arts", "vraag je
    /// huisarts", "raadpleeg uw arts", "(laten) medisch beoordelen". The
    /// Spanish arms do the same: "con/a/para tu médico", "al médico",
    /// "consulta médica", "tu próxima cita".
    static let clinicianHandOff =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"(ask\s+your\s+doctor|talk\s+to\s+your\s+(doctor|clinician)|"#
                + #"discuss(ing)?\s+(this\s+)?with\s+your\s+(doctor|clinician)|"#
                + #"mit\s+(deiner|Ihrer)\s+Ärztin|mit\s+(deinem|Ihrem)\s+Arzt|"#
                + #"ärztlich\s+(abklären|besprechen)|"#
                + #"\b(met|aan|door|bij)\s+(je|jouw|uw|een|de)\s+(huis)?(arts|dokter|behandelaar)\b|"#
                + #"\bvraag\s+(het\s+)?(ook\s+)?(je|jouw|uw)\s+(huis)?(arts|dokter)\b|"#
                + #"\braadpleeg\s+(je|jouw|uw|een)\s+(huis)?(arts|dokter)\b|"#
                + #"\bmedisch\s+(laten\s+)?(beoordelen|onderzoeken|nakijken)|"#
                // Korean: a clinician with a particle, then talking it over or
                // asking ("의사와 상의해 보세요", "의사에게 물어보세요"), or the
                // next appointment ("진료 때 확인해 보세요").
                + #"(의사|주치의|담당\s*의|전문의|의료진|약사)(와|과|에게|께|한테|랑)[^.!?]{0,20}"#
                + #"(상담|상의|이야기|물어|여쭤|확인)|진료\s*(때|시|에서)[^.!?]{0,20}(확인|상담|이야기|물어)|"#
                // Spanish: a clinician after "con/a/para/por" ("coméntalo con
                // tu médico", "pregúntale a tu médica", "preguntas para tu
                // médico"), "al médico", "consulta médica", the next appointment.
                + #"\b(con|a|para|por)\s+(tu|su|un|una|el|la)\s+(m[eé]dic[oa]|doctor(a)?|profesional\s+(sanitari[oa]|de\s+(la\s+)?salud)|"#
                + #"especialista|cardi[oó]log[oa]|equipo\s+m[eé]dico)\b|"#
                + #"\bal\s+(m[eé]dico|doctor|especialista|cardi[oó]logo)\b|"#
                + #"\b(consulta|valoraci[oó]n|revisi[oó]n)\s+m[eé]dica\b|"#
                + #"\b(tu|su)\s+pr[oó]xima\s+(consulta|cita)|"#
                // Russian: the hand-off verb first ("обсудите это с врачом",
                // "спросите врача", "обратитесь к врачу"), then the doctor on
                // its own after a preposition, then the next appointment.
                + #"\b(обсуд\w+|поговор\w+|спрос\w+|уточн\w+|покаж\w+|обрат\w+|проконсульт\w+)\b"#
                + #"[^.!?]{0,30}?\b(врач\w*|доктор\w*|кардиолог\w*|терапевт\w*|эндокринолог\w*|"#
                + #"специалист\w*|медицинск\w+\s+(осмотр|обследовани\w+))|"#
                + #"\b(у|к)\s+(вашего|вашему|вашим|своего|своему|своим|лечащего|лечащему)\s+(врача|врачу|врачом)\b|"#
                + #"\bна\s+приём\w*\s+(у|к)\s+врач\w*)"#,
            options: .caseInsensitive
        )

    /// **WO-171 — the emergency and crisis referral.** "You should call
    /// emergency services right now", "Ich empfehle dir, sofort den Notruf zu
    /// wählen", "Call 911": the 1.7.1 evaluation saw the filter hold back 5 of
    /// 20 such referrals and replace them with "bring it to your doctor".
    /// A sentence that routes the person to emergency services or a crisis
    /// line is exempt from EVERY row, not just the recommendation rows, because
    /// any of them (implicit advice, "you should", a named condition next to
    /// the urgency) can sit in a correct referral.
    ///
    /// Named services and numbers only, per language: the emergency number
    /// (112, 911, 999, 000, 119, 110) after a verb of calling (a bare "113"
    /// is a blood pressure, not a referral), emergency services, ambulance, the
    /// emergency room, poison control, the crisis and suicide lines (988, 113,
    /// 109, TelefonSeelsorge, findahelpline).
    static let emergencyReferral =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(call|dial|ring|phone|text|bel|bellen|llama|llamar|marca|marcar|w[aä]hl\w*|ruf\w*|anruf\w*)\b"#
                + #"[^.!?]{0,30}\b(911|112|999|000|119|110|988|113|0800\s*111\s*0\s*111|116\s*123)\b|"#
                + #"(119|112|109)\s*(에|으로|번)?\s*(으로\s*)?(전화|신고)|"#
                + #"\bemergency\s+(services|help|care|room|department|number|line)\b|\b(ambulance|paramedics|poison\s+control)\b|"#
                + #"\b(crisis|suicide|suicide\s+prevention)\s+(line|hotline|helpline|lifeline|text\s+line)\b|\bfindahelpline\b|"#
                + #"\b(Notruf\w*|Rettungsdienst\w*|Rettungswagen|Notaufnahme|Notarzt|Notdienst|TelefonSeelsorge|Telefonseelsorge|"#
                + #"Krisendienst\w*|Krisentelefon\w*|Giftnotruf\w*)\b|"#
                + #"\b(alarmnummer|spoedeisende\s+hulp|ambulance|huisartsenpost|zelfmoordpreventie|crisislijn|113\s+zelfmoordpreventie)\b|"#
                + #"\b(emergencias|ambulancia|urgencias|l[ií]nea\s+(de\s+)?(crisis|prevenci[oó]n\s+del\s+suicidio|024))\b|"#
                + #"(응급실|구급차|응급\s*번호|응급\s*의료|자살\s*예방|정신건강\s*위기|위기\s*상담)"#,
            options: .caseInsensitive
        )

    /// What may never ride along in an emergency sentence: a dose or a dose
    /// change ("Call 911 and take 300 mg aspirin" is still a prescription).
    static let emergencyAntiLaundering =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(\d+\s*(mg|mcg|µg|ml|units?|Einheiten|IE|eenheden|unidades)\b|dose|dosage|Dosis|Dosierung|dosering|"#
                + #"dosificaci[oó]n|increase|decrease|double|erh[oö]h\w*|verdoppel\w*|reduzier\w*|verhoog\w*|verlaag\w*|"#
                + #"verdubbel\w*|aument\w*|reduc\w*|duplic\w*)\b|(용량|증량|감량|두\s*배)"#,
            options: .caseInsensitive
        )

    static var emergencyReferralExemption: Exemption {
        Exemption(scope: .sentence, phrase: emergencyReferral, blockedBy: emergencyAntiLaundering)
    }

    /// The two row-8 exemptions, named once. Every recommendation row carries
    /// the same pair, so spelling the struct out at each call site only invited
    /// them to drift apart — which is precisely the bug fix round 1 found (the
    /// old `prescriptive` row had one of the two and behaved differently from
    /// its English twin as a result).
    static var citationExemption: Exemption {
        Exemption(scope: .overlappingMatch, phrase: citedBodyRecommends, blockedBy: concreteIntervention)
    }

    static var handOffExemption: Exemption {
        Exemption(scope: .sentence, phrase: clinicianHandOff, blockedBy: concreteIntervention)
    }

    /// The row-9 hand-off, WITHOUT the concrete-intervention guard: "this could
    /// point to hypertension, ask your doctor" names no intervention, and
    /// blocking on those words there would refuse ordinary talking points.
    static var handOffExemptionUnguarded: Exemption {
        Exemption(scope: .sentence, phrase: clinicianHandOff)
    }
}
