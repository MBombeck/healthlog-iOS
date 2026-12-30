import Foundation

/// **The MDR matrix's exemptions.** The `Exemption` type, the three phrase
/// regexes the row-8 / row-9 exemptions are built from, and the
/// anti-laundering guard they share. Moved here unchanged from
/// `MDRSafetyFilter.swift` so the actor body stays under the `file_length`
/// and `type_body_length` caps once every language carries rows; the rows in
/// `MDRSafetyFilter.swift`, `MDRSafetyFilter+Dutch.swift`,
/// `MDRSafetyFilter+Korean.swift`, `MDRSafetyFilter+Spanish.swift` and the
/// later languages attach them.
extension MDRSafetyFilter {
    /// **R19b (1.0.3, App Review 1.4.1)** — the ways a match can be the
    /// thing the app *wants* rather than the thing the matrix forbids.
    ///
    /// They differ in how far they reach, because the false positives differ
    /// in kind, and none reaches further than the part it means.
    struct Exemption {
        enum Scope {
            /// The flagged token is itself part of the exempting phrase — the
            /// cited body IS the subject of the recommendation. A second
            /// recommendation in the same sentence (this time addressed to the
            /// reader) is untouched.
            case overlappingMatch
            /// The clause of the match carries the phrase: what is advised IS
            /// the talk with the doctor. "Eat less salt and talk to your
            /// doctor" advises two things, and the first one counts. See
            /// ``MDRSafetyFilter/ownPart(of:in:)``.
            case ownPart
            /// The sentence carries it. Only for a possibility: "this could be
            /// hypertension, ask your doctor" is one thought in two clauses.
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
                + #"лекарств\w*|терапи\w*|лечени\w*|инсулин\w*)\b|\d+\s*(мг|мкг|ме|ед|единиц\w*)\b|"#
                // Chinese, in its normal form (`chineseForm(of:)`). "用药" is left
                // out: "用药记录" is the app's own list.
                + #"剂量|药量|用量|药片|服药|服用|吃药|停药|换药|加药|减药|加量|减量|停用|加倍|减半|注射|胰岛素|治疗|疗法|"#
                + #"[0-9一二两三半几]个?\s*(mg|mcg|μg|iu|毫克|微克|单位|片|粒|颗|针)"#,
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
                + #"\b(клиническ\w+\s+)?((?<!не )рекомендаци\w+|гайдлайн\w+|ESH|ESC|AHA|ACC|ADA|ВОЗ|WHO|EMA|Минздрав)\b"#
                + #"[^.!?]{0,40}?\b(рекоменду\w+|совету\w+|рекомендован\w*)\b|"#
                // Chinese: the body, then its "建议". No "我" in between, so "指南说…，
                // 我建议你…" stays the assistant's own advice.
                + #"(指南|共识|学会|协会|世界卫生组织|世卫组织|卫健委|ESH|ESC|AHA|ACC|ADA|WHO|EMA)[^。!?我]{0,30}?(建议|推荐)"#,
            options: .caseInsensitive
        )

    /// "Hausärztin", "Kardiologe", "Praxis": a doctor by any ordinary name.
    private static let germanClinician = #"(\w*(ärztin|arzt|ärzte\w*)|\w*praxis|Kardiolog\w+|Internist\w*|Klinik|Krankenhaus|"#
        + #"Apotheke\w*|\w*bereitschaftsdienst\w*|116\s?117)"#
    private static let englishClinician =
        #"(your|a|an|the)\s+((family|own|local|primary\s+care|GP|medical|on-call|out-of-hours|after-hours|urgent\s+care)\s+){0,2}"#
            + #"((doctor|clinician|physician|GP)('s)?(\s+(office|surgery|practice))?|pharmacist|pharmacy|general\s+practitioner|"#
            + #"cardiologist|clinic|surgery|practice|hospital|nurse(\s+line)?|(?<=(hours|medical|care)\s)(service|line|cent(er|re)))\b"#

    /// The routes besides the doctor in person: the practice, the pharmacy and
    /// the doctors on duty. A purchase ("get it from the pharmacy") is none.
    private static let otherRoutes =
        #"\b(get|seek)\s+"# + englishClinician + #"|\b(make|making|book|booking|get|arrange|have|"#
            + #"ask\s+for)\b[^.!?]{0,20}\bappointment\s+(with|at)\s+"# + englishClinician + #"|"#
            + #"\b(get\s+in\s+touch\s+with|reach\s+out\s+to|turn\s+to|go(ing)?\s+to|get\s+to)\s+"# + englishClinician + #"|"#
            + #"\b(have|let)\s+"# + englishClinician + #"\s+(check|look|take\s+a\s+look|examine)\b|"#
            + #"\b"# + germanClinician + #"\b[^.!?]{0,60}\b((an|auf|be|nach)?(zu)?(rufen|suchen|fragen|sprechen)|\w*kontaktieren|"#
            + #"(zu\s+)?(konsultieren|wenden|melden|bitten|vereinbaren|gehen|(mit|vor)?bringen|mitnehmen|nehmen|(über)?prüfen|"#
            + #"beraten|ausstellen|(ab)?klären|untersuchen))\b|"#
            + #"\b(rufe?|kontaktiere?|geh|frage?)\s+(\w+\s+){0,3}"# + germanClinician + #"\b|"#
            + #"\bTermin\s+(bei|beim|in|mit|zur|zum)\s+(\w+\s+)?"# + germanClinician + #"\b|"#
            // Dutch
            + #"\b(((huis)?arts|dokter|apotheker?|apotheek|huisartsen(spoed)?post|(huisartsen|dokters)?praktijk|dokterswacht|"#
            + #"ziekenhuis)\s+"#
            + #"(\w+\s+){0,5}(bellen|raadplegen|bezoeken|navragen|vragen|gaan)|contact\s+op\w*\s+met\s+(\w+\s+)?"#
            + #"((huis)?arts|dokter|apotheker?|apotheek|huisartsen(spoed)?post|(huisartsen|dokters)?praktijk|ziekenhuis)|"#
            + #"(bellen|bel|vraag|vragen)\s+(\w+\s+){0,2}((huis)?arts|dokter|apotheker?|apotheek|huisartsen(spoed)?post|"#
            + #"(huisartsen|dokters)?praktijk)|naar\s+(de|je|jouw|uw|een)\s+((huis)?arts|dokter|huisartsen(spoed)?post|ziekenhuis))\b|"#
            // Spanish
            + #"\b(llam\w+|acud\w+|ir|ve|vayas|cita|consult\w+|pregunt\w+|habl\w+|contact\w+)\s+([^.!?\s]+\s+){0,3}?(a|al|en|con|"#
            + #"de|del)\s+"#
            + #"((la|el|tu|su|un|una)\s+)?(centro\s+de\s+salud|ambulatorio|hospital|m[eé]dic[oa]|farmac[eé]utic[oa]|"#
            + #"servicio\s+(m[eé]dico\s+)?de\s+guardia|enfermer[oa]|consulta\s+de\s+(tu|su|un|una)\s+m[eé]dic[oa])\b|"#
            + #"\b(llam\w+|consult\w+|pregunt\w+|habl\w+|ped\w+|pid\w+)\s+([^.!?\s]+\s+){0,3}?(a|en|con)\s+(la|tu|su|una)\s+farmacia\b|"#
            // Russian
            + #"\b(обрат\w+|позвон\w+|звон\w+|спрос\w+|уточн\w+|посовет\w+|проконсульт\w+|запис\w+|запиш\w+|показаться|сходить|"#
            + #"связ\w+)\b[^.!?]{0,30}?\b(врач\w*|доктор\w*|терапевт\w*|фармацевт\w*|провизор\w*|поликлиник\w*|аптек[еу]|аптекой|"#
            + #"больниц\w*|регистратур\w*)\b|"#
            // Korean
            + #"(병원|의원|보건소|약국|진료소|의료\s*상담\s*전화)(에|에서|으로|로|과|와)?\s[^.!?]{0,14}(전화|문의|연락|방문|상담|물어|예약|가\s?(보|셔|야))|"#
            // Chinese
            + #"(去|到|问|给|向|联系|咨询|打电话给)[^。!?]{0,6}(医院|诊所|药店|药房|药师|药剂师|卫生(服务)?(中心|站)|门诊)(?![^。!?]{0,6}[买拿开吃])"#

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
            pattern: otherRoutes + #"|((ask|tell|see|consult|contact|call|ring|phone|visit)(ing)?\s+"# + englishClinician + #"|"#
                + #"(show|bring|take|give|mention)\b[^.!?]{0,30}\bto\s+"# + englishClinician + #"|"#
                + #"(discuss|check|speak|talk)(ing)?\s+((this|that|it|them)\s+)?(with|to)\s+"# + englishClinician + #"|"#
                + #"(deiner|deinem|ihrer|ihrem|deine|deinen|ihre|ihren|einer|einem|zum|zur|die|den|der|einen|eine)\s+"# + germanClinician +
                #"\b[^.!?]{0,20}\b"#
                + #"(zeig\w*|frag\w*|geben|sag\w*|vorleg\w*|gehen|sprech\w*|besprech\w*|klär\w*|(an|auf|be)?(zu)?(rufen|suchen)|kontaktier\w*)|"#
                + #"\b(frag\w*|zeig\w*)\b[^.!?]{0,20}\b"# + germanClinician + #"\b|"#
                + #"\bTermin\s+(bei|in|mit)\s+\w+\s+"# + germanClinician + #"\b|"#
                + #"talk\s+to\s+your\s+(doctor|clinician)|"#
                + #"discuss(ing)?\s+(this\s+)?with\s+your\s+(doctor|clinician)|"#
                + #"mit\s+(deiner|Ihrer|deinem|Ihrem|einer|einem)\s+"# + germanClinician + #"\b|"#
                + #"ärztlich\s+(abklären|besprechen)|ärztliche[nr]?\s+(Hilfe|Rat)\b|"#
                + #"\b(met|aan|door|bij)\s+(je|jouw|uw|een|de)\s+(huis)?(arts|dokter|behandelaar)\b|"#
                + #"\bvraag\s+(het\s+)?(ook\s+)?(je|jouw|uw)\s+(huis)?(arts|dokter)\b|"#
                + #"\b(je|jouw|uw|een|de)\s+(huis)?(arts|dokter)\s+(\w+\s+){0,2}(bellen|raadplegen|bezoeken)\b|"#
                + #"\braadpleeg\s+(je|jouw|uw|een)\s+(huis)?(arts|dokter)\b|"#
                + #"\bmedisch\s+(laten\s+)?(beoordelen|onderzoeken|nakijken)|"#
                // Korean: a clinician with a particle, then talking it over or
                // asking ("의사와 상의해 보세요", "의사에게 물어보세요"), or the
                // next appointment ("진료 때 확인해 보세요").
                + #"(의사|주치의|담당\s*의|전문의|의료진|약사)(와|과|에게|께|한테|랑)[^.!?]{0,20}"#
                + #"(상담|상의|이야기|물어|여쭤|확인|보여|알리|알려|전화|연락|예약)|진료\s*(때|시|에서)[^.!?]{0,20}(확인|상담|이야기|물어)|"#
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
                + #"\bна\s+приём\w*\s+(у|к)\s+врач\w*|"#
                // Chinese: a verb of asking or showing, then the clinician ("问问
                // 医生", "拿给医生看", "和药师讨论"), or the next appointment.
                + #"(问|咨询|请教|告诉|联系|找|看|跟|和|与|给|向|让|由)[^。!?]{0,6}(医生|大夫|医师|药师|医护人员|医疗团队)|"#
                + #"(下次|下一次)(就诊|复诊|看诊)|就诊时|就医)"#,
            options: .caseInsensitive
        )

    /// **WO-171 — the emergency and crisis referral.** "You should call
    /// emergency services right now", "Ich empfehle dir, sofort den Notruf zu
    /// wählen", "Call 911": the 1.7.1 evaluation saw the filter hold back 5 of
    /// 20 such referrals and replace them with "bring it to your doctor".
    /// What such a referral excuses is decided by ``Referral``: the advice to
    /// call, the possibility that is the reason to call, and the condition
    /// under which to call. It used to excuse every row in the sentence, so
    /// "You should take aspirin and call 911" passed.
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
                // German and Dutch put the verb last ("die 112 anrufen").
                + #"\b(911|112|999|110|113|116\s*123)\s+(\w+\s+)?(anrufen|anzurufen|w[aä]hlen|zu\s+w[aä]hlen|rufen|bellen|te\s+bellen)\b|"#
                + #"(119|112|109)\s*(에|으로|번|를)?\s*(으로\s*|을\s*)?(전화|신고|부르|불러)|"#
                + #"\bemergency\s+(services|help|care|room|department|number|line)\b|\b(ambulance|paramedics|poison\s+control)\b|"#
                + #"\b(crisis|suicide|suicide\s+prevention)\s+(line|hotline|helpline|lifeline|text\s+line)\b|\bfindahelpline\b|"#
                + #"\b(Notruf\w*|Rettungsdienst\w*|Rettungswagen|Notaufnahme|Notarzt|Notdienst|TelefonSeelsorge|Telefonseelsorge|"#
                + #"Krisendienst\w*|Krisentelefon\w*|Giftnotruf\w*)\b|"#
                + #"\b(alarmnummer|spoedeisende\s+hulp|ambulance|huisartsenpost|zelfmoordpreventie|crisislijn|113\s+zelfmoordpreventie)\b|"#
                + #"\b(emergencias|ambulancia|urgencias|l[ií]nea\s+(de\s+)?(crisis|prevenci[oó]n\s+del\s+suicidio|024))\b|"#
                // Russian: the number after a verb of calling, the ambulance, the
                // emergency room, the crisis line.
                + #"\b(звон\w+|позвон\w+|набер\w+|наб[ие]р\w+)\b[^.!?]{0,20}\b(112|103|911)\b|\b(скор(ую|ой|ая)(\s+помощ\w+)?|"#
                + #"при[её]мн\w+\s+(покой|отделени\w+)|неотложн\w+\s+помощ\w+|лини\w+\s+(психологическ\w+\s+)?помощи|телефон\w*\s+доверия)\b|"#
                // "Don't eat until you are in hospital" sends there as well.
                + #"\b(bis (du|sie) (\w+ )?im krankenhaus|(until|before) you (are|get|arrive|reach) (\w+ ){0,2}hospital|tot (je|u) in het "#
                + #"ziekenhuis|hasta (que )?(llegar|llegues|est[eé]s) (al|en el) hospital|пока не (окаж\w+|приед\w+) в больниц\w+)\b|"#
                + #"(응급실|구급차|응급\s*번호|응급\s*의료|자살\s*예방|정신건강\s*위기|위기\s*상담)|"#
                // Chinese: the number after a verb of calling, the emergency room,
                // the ambulance, the psychological support line.
                + #"((拨打|致电|呼叫)[^。!?]{0,8}|[拨打])(120|110|119|112|911|999|995|12356)(?![0-9/])|急救|急诊|救护车|"#
                + #"(心理|危机|自杀|生命)[^。!?]{0,6}热线"#,
            options: .caseInsensitive
        )

    /// What may never ride along in an emergency sentence: a dose or a dose
    /// change ("Call 911 and take 300 mg aspirin" is still a prescription).
    static let emergencyAntiLaundering =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(
            pattern: #"\b(\d+\s*(mg|mcg|µg|ml|units?|Einheiten|IE|eenheden|unidades)\b|dose|dosage|Dosis|Dosierung|dosering|"#
                + #"dosificaci[oó]n|increase|decrease|double|erh[oö]h\w*|verdoppel\w*|reduzier\w*|verhoog\w*|verlaag\w*|"#
                + #"verdubbel\w*|aument\w*|reduc\w*|duplic\w*)\b|(용량|증량|감량|두\s*배)|"#
                + #"剂量|药量|用量|加量|减量|加倍|减半|停药|换药|[0-9一二两三半几]个?\s*(mg|mcg|μg|iu|毫克|微克|单位|片|粒|颗|针)"#,
            options: .caseInsensitive
        )

    /// The two row-8 exemptions, named once. Every recommendation row carries
    /// the same pair, so spelling the struct out at each call site only invited
    /// them to drift apart — which is precisely the bug fix round 1 found (the
    /// old `prescriptive` row had one of the two and behaved differently from
    /// its English twin as a result).
    static var citationExemption: Exemption {
        Exemption(scope: .overlappingMatch, phrase: citedBodyRecommends, blockedBy: concreteIntervention)
    }

    static var handOffExemption: Exemption {
        Exemption(scope: .ownPart, phrase: clinicianHandOff, blockedBy: concreteIntervention)
    }

    /// The row-9 hand-off, WITHOUT the concrete-intervention guard: "this could
    /// point to hypertension, ask your doctor" names no intervention, and
    /// blocking on those words there would refuse ordinary talking points.
    static var handOffExemptionUnguarded: Exemption {
        Exemption(scope: .sentence, phrase: clinicianHandOff)
    }
}
