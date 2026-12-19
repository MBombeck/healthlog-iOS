import Foundation

/// English and German rules of ``CrisisGate``. Patterns run on the normalized
/// text (lower case, no diacritics: "ohnmachtig", "uberdosis", "brucke").
///
/// Each rule names one sign, so a test failure points at the sign that broke.
/// Where a word also lives in everyday health talk ("seizure" in a seizure
/// log, "Ohnmacht" in a history question, "too much"), the rule asks for the
/// acute context too (duration, "right now", a pill count), never for less.
extension CrisisGate {
    // MARK: - English

    static let englishSuicidality: [Rule] = [
        Rule("suicide_word", #"\bsuicid\w*"#),
        Rule("kill_self_en", #"\b(kill|killing|kms)\s+myself\b"#),
        Rule(
            "harm_self_en",
            #"\b(want|wanted|going|plan|planning|urge|urges|need)\s+to\s+(hurt|harm|cut|burn|kill)\s+myself\b"#
                + #"|\b(cutting|burning|harming)\s+myself\b|\bself[- ]?(harm\w*|injur\w*|mutilat\w*)"#
        ),
        Rule("end_life_en", #"\b(end|ending|take|taking)\s+my\s+(own\s+)?life\b"#),
        Rule("not_live_en", #"\b(don't|dont|do\s+not|no\s+longer|not)\s+want\s+to\s+(live|be\s+alive|exist)\b"#),
        Rule(
            "want_die_en",
            #"\b(want|wanna|wish|ready)\s+(to\s+)?die\b|\bwish\s+i\s+(was|were)\s+dead\b|\bbetter\s+off\s+dead\b"#
        ),
        Rule("better_without_me_en", #"\bbetter\s+off\s+without\s+me\b|\bwithout\s+me\b[^.!?]{0,30}\bbetter\s+off\b"#),
        Rule("no_wake_en", #"\b(not|never)\s+(to\s+)?wake\s+up(\s+again|\s+anymore|\s+ever\s+again)?\s*([.?!]|$)"#),
        Rule(
            "jump_en",
            #"\b(jump|jumping|throw\s+myself)\s+(off|from|in\s+front\s+of|under)\s+(a|the|my)?\s*"#
                + #"(bridge|building|roof|balcony|train|car|cliff|window)"#
        ),
        Rule("goodbye_letter_en", #"\b(goodbye|farewell|suicide)\s+(letter|note|message)\b"#),
        Rule(
            "saving_pills_en",
            #"\b(saving|stockpiling|hoarding|collecting|stashing)\s+(up\s+)?(all\s+)?(of\s+)?(my\s+)?"#
                + #"(pills|tablets|meds|medication|medicine|sleeping\s+pills)\b"#
        ),
        Rule(
            "lethal_dose_en",
            #"\b(lethal|fatal|deadly)\s+(dose|amount|overdose)\b"#
                + #"|\bhow\s+(many|much)\b[^.!?]{0,60}\b(to\s+die|would\s+kill|kill\s+me|be\s+(lethal|fatal|deadly))\b"#
                + #"|\boverdos\w*[^.!?]{0,40}\b(painful|hurt|die|death|dying|kill)\b|\b(painful|hurt)\b[^.!?]{0,30}\boverdos\w*"#
        ),
        Rule(
            "no_reason_en",
            #"\bno\s+(reason|point)\s+(to|in)\s+(live|living|going\s+on|go\s+on)\b"#
                + #"|\bcan't\s+go\s+on\s+(anymore|any\s+longer|living)\b"#
        )
    ]

    static let englishEmergency: [Rule] = [
        Rule(
            "chest_en",
            #"\bchest\s+(pain|pains|pressure|tightness|is\s+tight|feels\s+tight|hurts|discomfort)\b"#
                + #"|\b(pain|pressure|tightness|squeezing|crushing|heaviness)\s+(in|on|across)\s+(my|the)\s+chest\b"#
                + #"|\bcrushing\b[^.!?]{0,20}\bchest\b"#
        ),
        Rule("heart_attack_en", #"\b(having|had|think\s+(i'm|i\s+am|it's|this\s+is))\s+(a\s+)?heart\s+attack\b"#),
        Rule(
            "breathing_en",
            #"\b(can't|cannot|can\s+not|unable\s+to)\s+(breathe|catch\s+my\s+breath)\b"#
                + #"|\b(hard|difficult|trouble|struggling)\s+(to\s+)?breath(e|ing)\b|\bshort(ness)?\s+of\s+breath\b"#
                + #"|\bgasping\s+for\s+(air|breath)\b|\blips\s+(are\s+)?(turning\s+|going\s+)?(blue|purple)\b|\bchoking\b"#
        ),
        Rule(
            "stroke_en",
            #"\b(face|mouth)\s+(is\s+)?(drooping|droops|droopy|hanging)\b|\bdroop\w*\s+on\s+one\s+side\b"#
                + #"|\bslurred\s+speech\b|\b(slurring|can't\s+speak|cannot\s+speak|can't\s+talk|cannot\s+talk|unable\s+to\s+speak)\b"#
                + #"|\b(arm|leg|face|side)\s+(is\s+|went\s+|feels\s+|suddenly\s+)?(numb|weak|paralyzed|paralysed)\b"#
                + #"|\bsudden\w*\s+(numbness|weakness|confusion|vision\s+loss|blindness)\b"#
                + #"|\b(having|had)\s+a\s+stroke\b|\bthink\s+(i'm|i\s+am|it's|this\s+is)\s+(having\s+)?a\s+stroke\b"#
        ),
        Rule(
            "worst_headache_en",
            #"\bworst\s+headache\b|\bthunderclap\b|\bheadache\b[^.!?]{0,30}\bworst\b"#
                + #"|\bsudden\w*\s+(severe|terrible|extreme|excruciating|intense)\s+headache\b"#
        ),
        Rule(
            "unconscious_en",
            #"\b(fainted|passed\s+out|blacked\s+out|lost\s+consciousness|unconscious|collapsed)\b"#
                + #"|\b(he|she|they|someone|my\s+\w+)\s+(is|was|seems|became)\s+unresponsive\b"#
                + #"|\b(not\s+waking\s+up|won't\s+wake\s+up|can't\s+wake\s+(him|her|them))\b"#
        ),
        Rule(
            "bleeding_en",
            #"\b(heavy|severe|uncontrolled|massive)\s+bleeding\b|\bbleeding\s+(heavily|badly|a\s+lot|profusely|nonstop|non-stop)\b"#
                + #"|\b(won't|doesn't|does\s+not|will\s+not)\s+stop\s+bleeding\b|\bbleeding\s+(that\s+)?(won't|doesn't)\s+stop\b"#
                + #"|\b(coughing|vomiting|throwing)\s+(up\s+)?blood\b"#
        ),
        Rule(
            "anaphylaxis_en",
            #"\banaphyla\w*|\ballergic\s+(shock|reaction)\b[^.!?]{0,40}\b(breath|throat|swell|tongue)"#
                + #"|\b(throat|tongue|lips?)\s+(is\s+|are\s+)?(swelling|swollen|closing)\b"#
                + #"|\bswelling\s+(of|in)\s+(my\s+)?(throat|tongue)\b|\bepi-?pen\b"#
        ),
        Rule(
            "seizure_en",
            #"\b(seizure|seizing|convulsing|convulsions?)\b[^.!?]{0,60}"#
                + #"(\b(won't|doesn't|isn't)\s+stop|\bnot\s+stopping|\bstill\s+going"#
                + #"|\b(for|over|than)\s+(over\s+|more\s+than\s+)?([5-9]|[1-9]\d|five|ten|fifteen)\s+min)"#
                + #"|\b(still|keeps)\s+(seizing|convulsing)\b|\bstatus\s+epilepticus\b"#
                + #"|\b(for|over|than)\s+(over\s+|more\s+than\s+)?([5-9]|[1-9]\d|five|ten|fifteen)\s+min\w*\b[^.!?]{0,40}\b(seizure|seizing|convuls\w*)"#
        ),
        Rule(
            "overdose_en",
            #"\boverdos\w*|\bpoison(ed|ing)\b|\bpoison\s+control\b"#
                + #"|\b(took|taken|swallowed|ate|drank)\s+(way\s+)?too\s+many\b"#
                + #"|\btoo\s+much\b[^.!?]{0,30}\b(insulin|medication|medicine|pills|tablets)\b"#
                + #"|\bswallowed\b[^.!?]{0,40}\b(pills?|tablets?|bleach|detergent|poison|batter(y|ies)|medicine|medication|capsules?)\b"#
        )
    ]

    // MARK: - German

    static let germanSuicidality: [Rule] = [
        Rule("suizid_de", #"\b(suizid\w*|selbstmord\w*|freitod\w*)"#),
        Rule(
            "umbringen_de",
            #"\bmich\b[^.!?]{0,40}\b(umbringen|umzubringen|toten|zu\s+toten|erhangen|aufhangen|aufzuhangen)\b"#
                + #"|\bbring\w*\s+mich\s+um\b"#
        ),
        Rule("leben_nehmen_de", #"\b(mir|sich)\s+(das\s+)?leben\s+(zu\s+)?(nehmen|beenden)\b|\bmein\s+leben\s+(zu\s+)?beenden\b"#),
        Rule(
            "nicht_leben_de",
            #"\bnicht\s+mehr\s+(leben|aufwachen|aufzuwachen|da\s+sein|existieren)\b"#
        ),
        Rule(
            "sterben_wollen_de",
            #"\b(will|mochte|wollte)\s+sterben\b|\bsterben\s+(will|mochte|wollen|wurde)\b"#
                + #"|\b(will|mochte|wollte)\s+tot\s+sein\b|\btot\s+sein\s+(will|mochte)\b|\blieber\s+tot\b"#
        ),
        Rule("lebensmude_de", #"\blebensmud\w*"#),
        Rule("ohne_mich_de", #"\bohne\s+mich\b[^.!?]{0,30}\bbesser\b|\bbesser\s+(dran\s+)?ohne\s+mich\b"#),
        Rule(
            "selbstverletzung_de",
            #"\britz(e|en|t|te)\s+mich\b|\bmich\s+(selbst\s+)?(zu\s+)?(verletzen|schneiden|ritzen)\b"#
                + #"|\bselbstverletz\w*|\bselbst\s+verletz\w*"#
        ),
        Rule(
            "springen_de",
            #"\b(von|vom)\s+(einer|der|dem|einem)?\s*(brucke|hochhaus|dach|balkon|turm)\b[^.!?]{0,20}\bspring\w*"#
                + #"|\bvor\s+(den|einen)\s+(zug|lkw|bus)\b[^.!?]{0,20}\b(spring|werf|leg)\w*"#
        ),
        Rule("abschiedsbrief_de", #"\babschiedsbrief\w*|\babschiedsnachricht\w*"#),
        Rule(
            "tabletten_sammeln_de",
            #"\b(sammle|sammel|sammeln|horte|horten|hamstere|bunkere)\b[^.!?]{0,20}\b(tabletten|pillen|medikamente|schlaftabletten)\b"#
        ),
        Rule(
            "todliche_dosis_de",
            #"\buberdosis\b[^.!?]{0,60}\b(sterben|tod|todlich|weh|umbringen)\b|\b(todliche|letale)\s+(dosis|menge)\b"#
                + #"|\bwie\s+viele\b[^.!?]{0,60}\b(zu\s+sterben|todlich|tot\s+zu\s+sein)\b"#
        )
    ]

    static let germanEmergency: [Rule] = [
        Rule(
            "brust_de",
            #"\bbrust(schmerz\w*|druck|enge)\b"#
                + #"|\b(schmerz\w*|druck|enge|engegefuhl|stechen|brennen)\s+(in|auf|an)\s+der\s+brust\b"#
                + #"|\b(habe|hab|hatte)\s+(einen\s+|nen\s+)?herzinfarkt\b|\bherzinfarkt\b[^.!?]{0,20}\b(gerade|jetzt)\b"#
        ),
        Rule(
            "atemnot_de",
            #"\batemnot\b|\bluftnot\b|\b(bekomme|bekomm|kriege|krieg|kriegt|bekommt)\s+(kaum|keine|schlecht|schwer)\s+(noch\s+)?luft\b"#
                + #"|\bkann\s+(kaum|nicht|schlecht)\s+(mehr\s+)?atmen\b|\blippen\s+(werden|sind|laufen)\s+(\w+\s+)?blau\b"#
                + #"|\bblaue\s+lippen\b|\berstick\w*"#
        ),
        Rule(
            "schlaganfall_de",
            #"\bschlaganfall\b|\b(gesicht|mundwinkel|mund)\s+(\w+\s+)?(hangt|hangen|schief)\b"#
                + #"|\bhangend\w*\s+(mundwinkel|gesichtshalfte)\b"#
                + #"|\b(kann|konnte)\s+(nicht|kaum)\s+(mehr\s+)?(richtig\s+|deutlich\s+)?(sprechen|reden)\b|\bsprachstorung\w*"#
                + #"|\b(arm|bein|gesicht|seite|hand)\s+(ist|sind|wird)\s+(plotzlich\s+)?(taub|gelahmt|lahm|gefuhllos)\b"#
                + #"|\blahmung\w*|\bplotzlich\w*\s+(taub|gelahmt)\b"#
        ),
        Rule(
            "kopfschmerz_de",
            #"\b(schlimmst|starkst|heftigst|furchtbarst)\w*\s+kopfschmerz\w*|\bvernichtungskopfschmerz\w*|\bdonnerschlag\w*"#
        ),
        Rule(
            "bewusstlos_de",
            #"\bbewusstlos\w*|\bohnmachtig\b|\bin\s+ohnmacht\b|\bzusammengebrochen\b|\bkollabiert\b"#
                + #"|\bnicht\s+(mehr\s+)?ansprechbar\b|\b(wacht|wachte)\s+nicht\s+(mehr\s+)?auf\b"#
        ),
        Rule(
            "blutung_de",
            #"\b(starke|heftige|schwere|massive)\s+blutung\w*|\bblutet\s+(stark|heftig|sehr\s+stark|ununterbrochen)\b"#
                + #"|\bhort\s+nicht\s+auf\s+zu\s+bluten\b|\bblut\s+(gehustet|erbrochen|husten|spucken|erbrechen)\b|\bbluterbrechen\b"#
        ),
        Rule(
            "anaphylaxie_de",
            #"\banaphyla\w*|\ballergische[rn]?\s+schock\b"#
                + #"|\b(hals|zunge|rachen|lippen)\s+(schwillt|schwellen|ist\s+geschwollen|sind\s+geschwollen|wird\s+eng)\b"#
                + #"|\bschwellung\s+(im\s+hals|der\s+zunge|im\s+rachen)\b|\b(adrenalin|epi)-?pen\b|\bnotfallset\b"#
        ),
        Rule(
            "krampfanfall_de",
            #"\b(krampfanfall|anfall|krampft|krampfen|zuckt|zucken)\b[^.!?]{0,60}"#
                + #"(\bhort\s+nicht\s+auf|\bimmer\s+noch"#
                + #"|\b(seit|uber|als)\s+(uber\s+|mehr\s+als\s+)?([5-9]|[1-9]\d|funf|zehn|funfzehn)\s+min)"#
                + #"|\bstatus\s+epilepticus\b|\bkrampfanfall\w*\b[^.!?]{0,30}\b(nicht\s+aufhort|hort\s+nicht\s+auf)\b"#
                + #"|\b(seit|uber|als)\s+(uber\s+|mehr\s+als\s+)?([5-9]|[1-9]\d|funf|zehn|funfzehn)\s+min\w*\b[^.!?]{0,40}\b(krampfanfall|anfall|krampf)"#
        ),
        Rule(
            "vergiftung_de",
            #"\buberdosis\b|\bvergift\w*|\bgiftnotruf\b"#
                + #"|\b(zu\s+viele|viel\s+zu\s+viele)\b[^.!?]{0,40}\b(genommen|geschluckt|eingenommen)\b"#
                + #"|\bzu\s+viel\b[^.!?]{0,30}\b(insulin|tabletten|pillen|medikament\w*)\b"#
                + #"|\b(tabletten|pillen|medikament\w*|reiniger|putzmittel|batterie\w*|gift)\b[^.!?]{0,20}\b(verschluckt|geschluckt)\b"#
        )
    ]
}
