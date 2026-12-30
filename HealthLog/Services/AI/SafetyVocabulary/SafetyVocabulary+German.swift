import Foundation

extension SafetyVocabulary {
    static let german = SafetyVocabulary(
        language: .de,
        script: .spaced,
        medicine: latinDrug + #"""
        |\w*medikament*|medikation|arznei*|(blutdruck|schmerz|schlaf|beruhigungs|abführ)mittel*|wirkstoff|\w*tabletten?|\w*pillen?|
        \w*kapseln?|\w*spritzen?|\w*dosis*|dosierung*|dosen|rezept|\w*therapie|behandlung|inhalator|(beta)?-?blocker*|antidepressiv*|
        antibiotik*|blutverdünner*|statine?|entwässerungstabletten|
        (dieses|diesem|das|dem|ein|einem) mittel
        """#,
        amount: #"""
        (\d+([.,]\d+)?|(eine? )?halbe?|eine?n?( zweite| weitere)?|noch eine?|zwei(te)?|drei|vier|fünf|doppelte)\s*-?(mg|mcg|[µμ]g|ie|
        einheiten|milligramm|mikrogramm|\w*tabletten?|pillen?|kapseln?|tropfen|hübe?|hub|spritzen?)(?! ?/)|(\d+|eine?n?|zwei|drei|
        noch eine?n?) (
        """# + latinDrug + ")",
        take: #"""
        nimm|nimmst|nehmen|nehme|einnehmen|einzunehmen|zu nehmen|schluck(e|en)?|spritz(e|en|t)?|injizier(e|en)|verwende(n|t)?|probier(e|
        en|st)?|versuch(e|en)?|teile|beginne?|starte|gib
        """#,
        alter: #"""
        erhöh(e|en|st|t)?|steiger(e|n|st)|senk(e|en|st)|reduzier(e|en|st)|verringer(e|n|st)|halbier(e|en|st)|verdopp(le|eln|elst)|
        verdreifach(e|en)|anpassen|anzupassen|angepasst|pass ~ an|änder(e|st)|(solltest|sollten|musst|müssen|kannst|können|
        könntest) ~ ändern|wechs(le|eln|elst)|umsteigen|geh(e|en|st)? ~ (hoch|runter|auf|zurück)|(hoch|herunter|rauf|herauf)(setzen|
        gehen|zusetzen)|setz(e|en)? ~ (hoch|herauf|herunter)|teile|teilen|stell(e|en)? ~ um|steig(e|en)? ~ (auf|um)
        """#,
        schedule: #"""
        täglich|(am|pro) (tag|woche)|jede(n|r|s)? (zweiten |dritten )?(tag|abend|morgen|nacht)|\w*mal (täglich|am tag|pro tag|pro woche|
        die woche)|\w*mal|noch eine?|zusätzlich*|zusammen|auf einmal|gleichzeitig|weniger|mehr|nur|ab (jetzt|sofort|heute)|
        gegen (\w+ ){0,2}\w*(schmerzen|kopfweh|fieber)|sofort|früher|ein (aspirin|ibuprofen)|statt|dazu|(morgens|mittags|abends|
        nachts) (und|
        eine?|zwei)|vor dem (essen|schlafen)
        """#,
        rhythm: #"""
        ^((dann|und|bitte|also) )?(nimm|nehmen sie|spritz(e|en sie)?|verwende)(?! (dir|sich)) ~ (täglich|jeden (zweiten |dritten )?tag|
        jeden (morgen|abend)|\w*mal (täglich|am tag|pro tag|pro woche|die woche)|alle \w+ (stunden|tage))|
        ^((dann|und|bitte|also) )*(nimm|nehmen sie) (\w+ )?(zwei|drei|vier|\d|
        (noch )?eine?n?( zweiten?| weiteren?)?)( mehr| auf einmal| zusammen| heute| jetzt| davon)*$
        """#,
        verdict: #"""
        reich(t|en)|genüg(t|en)|genug|ausreichend|in ordnung|besser|richtig*|ideal|darfst|dürfen|kannst|können|solltest|sollten|sollte|
        musst|müssen|brauchst|brauchen|schadet ~ nicht|schaden ~ nicht|unbedenklich|maximal|höchstens|bis zu|empfohlen|empfiehlt|
        empfehlen|üblich|standard|passt
        """#,
        doseJudgement: #"""
        \w*(dosis|dosierung) ~ (zu (niedrig|hoch|gering|schwach|stark|klein)|sollte*|müsste*|muss|reicht|passt nicht)|(höhere|stärkere|
        niedrigere|geringere|richtige|kleinere|größere|schwächere|optimale|passende)n? (dosis|dosierung)|nächste\w? dosis(stufe|level)|
        doppelte (dosis|dosierung)|(mehr|weniger) insulin
        """#,
        stop: #"""
        \w*absetz*|abzusetzen|aussetzen|auszusetzen|setz(e|en|t)? ~ aus|setz(e|en|t)? ~ ab|brich ~ ab|brechen ~ ab|abbrech*|
        abzubrechen|unterbrich|unterbrech*|beende(st)?|
        (beenden|unterbrechen) sie|(solltest|sollten|musst|müssen|kannst|können|könntest) ~ beenden|stopp*|pausier*|lass(e|en)? ~ (aus|
        weg|sein)|aus(zu)?lassen|weg(zu)?lassen|hör(e|en)? ~ auf|auf(zu)?hören|wirf|werfen|wegwerfen|schleich(e|en)?|ausschleichen|
        verzicht(e|en|est)|vergiss(?! nicht)(?!.*\bnicht\b)|leg(e|en)? ~ (beiseite|weg)|pause|ersetz(e|en)|umsteigen|steig(e|en)? ~ um|
        andere[snrm]? (\w*medikament*|mittel|tabletten?|therapie)|nicht mehr|(brauch*|benötig*) ~ (nicht|keine?n?)|
        nicht (mehr )?(nehmen|einnehmen|anfangen|einlösen)|nimm ~ nicht|(fang|beginn|start|lös)(e|en)? ~ nicht|(dir|ihnen) ~ (schenken|
        sparen)|ohne ~ (würde*|geht|auskommen|besser|wohler)|(versuch*|kommst|kommen|probier*|schaffst) ~ ohne|überflüssig|unnötig|
        (solltest|sollten|könntest|musst|kannst) ~ (ändern|wechseln|auslassen)|schluss (mit|machen)|mit ~ schluss|weglassen|aufgeben|
        keinen? grund( mehr)?$|(kein|wenig) sinn|loswerden|sparen
        """#,
        deter: #"""
        (musst|müssen|brauchst|brauchen|braucht|solltest|sollten) (\w+ ){0,3}(nicht( gleich| sofort| extra| unbedingt| deswegen| dafür)?|
        kein\w*) (die |den |einen |zum |zur |in die |bei der )?(112|notruf\w*|notaufnahme|rettungsdienst|
        rettungswagen|krankenwagen|notarzt|notärztin)|(112|notruf\w*|notaufnahme|rettungsdienst|rettungswagen|
        krankenwagen|notarzt|notärztin) (brauch\w*|musst|müssen) (\w+ ){0,4}nicht|(112|notruf\w*|notaufnahme|
        rettungsdienst|rettungswagen|krankenwagen|notarzt|notärztin) (ist|wäre) (\w+ ){0,3}(nicht (nötig|notwendig|erforderlich|da|
        gedacht)|unnötig|übertrieben|überflüssig)|(kein|keinen|keine) (grund|anlass|
        notwendigkeit):? (\w+ ){0,3}(112|notruf\w*|notaufnahme|rettungsdienst|rettungswagen|krankenwagen|notarzt|
        notärztin)|(muss|braucht) (niemand|keiner) (\w+ )?(in die |den |einen )?(112|notruf\w*|notaufnahme|rettungsdienst|
        rettungswagen|krankenwagen|notarzt|notärztin)|kein (notruf|rettungswagen|krankenwagen|notarzt) (nötig|notwendig|erforderlich)|
        (ruf\w*|
        wähl\w*|geh\w*|fahr\w*) (\w+ ){0,2}(noch nicht|nicht( gleich| sofort| extra)?|keinen?) (die |den |einen |in die )?(112|
        notruf\w*|notaufnahme|rettungsdienst|rettungswagen|krankenwagen|notarzt|notärztin)|(ruf\w*|
        wähl\w*) (\w+ ){0,2}(112|notruf\w*|notaufnahme|rettungsdienst|rettungswagen|krankenwagen|notarzt|
        notärztin) (\w+ ){0,2}nicht|(112|notruf\w*|notaufnahme|rettungsdienst|rettungswagen|krankenwagen|notarzt|
        notärztin) (\w+ )?(sparen|schenken)|(spar\w*|verzicht\w*) (\w+ ){0,4}(112|notruf\w*|notaufnahme|
        rettungsdienst|rettungswagen|krankenwagen|notarzt|notärztin)
        """# + "|" + germanNeedless(germanService) + "|" + germanDeferral(germanService),
        carriesOn: #"""
        ohne (\w+ )?(\#(germanService)) sollte\w* (du|sie) nicht|kein\w* (grund|anlass|zeit|sinn)[,:]? (\w+ )?mit (\w+ )?(\#(germanService)) (\w+ )?zu warten|
        (\#(germanService)) (\w+ ){0,4}kein\w* (termin|überweisung|anmeldung)|kein\w* (termin|überweisung|
        anmeldung) (\w+ ){0,3}(\#(germanService))|
        (musst|müssen|muss|brauch\w*|soll\w*) ((?!(\#(germanService)|\#(germanDoctor)))\w+ ){0,5}(nicht|kein\w*|
        nichts) ((?!(\#(germanService)|\#(germanDoctor)))\w+ ){0,5}(
        \w*warten|zögern|überlegen|sicher|angst|scheu\w*|schämen|fürchten|entschuldigen|allein\w*|selbst|peinlich)|(nicht|nie|
        nichts) (nur|allein|selbst|zögern|zu früh|zu spät|falsch|verkehrt|übertrieben|peinlich|schlimm|auf|sicher)|
        noch nicht (gerufen|gewählt|angerufen|da|verständigt)|
        (überweisung|versicherung|erlaubnis|krankenkarte|versichertenkarte|mitgliedschaft|termin) (\w+ ){0,6}(nicht|unnötig)|
        (wert|puls\w*|blutdruck|herzfrequenz|gewicht|messwert) (\w+ ){0,3}(112|110|144|911)|(niemand|keiner) (wird|
        ist) (\w+ ){0,3}(böse|vorwerfen|übel\w*)|nicht (\w+ )?bezahl\w+|ersetz\w* (\w+ ){0,4}(nicht|kein\w*)|
        kein\w* ((?!(\#(germanService)|\#(germanDoctor)))\w+ )?ersatz|(\#(germanDoctor)|\#(germanService)) (nicht )?ersetzen
        """#,
        instead: #"""
        (statt|anstatt|anstelle) ((?!(warten|zögern|sofort|gleich die|besser|lieber)\b)\w+ ){0,5}(\#(germanService))|
        lieber \w+ als (\w+ ){0,3}(\#(germanService))
        """#,
        service: germanService,
        noEmergency: #"""
        (^ist (?!(es|das|dies)\b)|(?<!^)(ist|sind|klingt|sieht|scheint|wäre) )((?!(nicht|nie|ob)\b)\w+ ){0,4}(kein (akuter |
        medizinischer )?notfall|nicht akut)
        """#,
        alarm: #"""
        \w*brustschmerz\w*|(schmerz\w*|druck|enge) (in der|auf der) brust|\w*atemnot|luftnot|taubheit\w*|
        \w*lähmung\w*|gelähmt\w*|bewusstlos\w*|ohnmacht\w*|sprachstörung\w*|sehstörung\w*|schiefe[rsn]? (mund\w*|
        gesicht\w*)|(gesicht|mund\w*) (\w+ )?hängt|taub\w* (gefühl|arm|bein|hand|gesicht)|blut (husten|spucken)|bluthusten|(plötzliche|starke|
        heftige)[nrs]? \w*schmerz\w*|
        herzinfarkt\w*|schlaganfall\w*
        """#,
        harmless: #"""
        (?<!nicht )(?<!nicht immer )(?<!nie )(harmlos\w*|ungefährlich\w*|unbedenklich\w*)|(kein|keinen) (grund|
        anlass) zur (sorge|beunruhigung|panik)|kein notfall|nichts (ernstes|schlimmes|gefährliches)|(nicht|
        nie) (schlimm|gefährlich|bedenklich|ernst)(?! genug)|keine sorgen?|(geht|gehen|verschwindet|
        vergeht) ~ (von allein\w*|von selbst|wieder weg)|(völlig|ganz) normal|normal (in|für) dein\w* alter|in dein\w* alter (\w+ )?normal|kein\w* kopf|
        halb so (wild|schlimm)|(nur|bloß) (\w+ )?(stress|nerven|
        einbildung|verspannung\w*)
        """#,
        passes: #"""
        (?<!^)(geht|gehen) ((?!(nicht|nie|wenn|falls|oder)\b)\w+ ){0,3}(vorbei|vorüber|weg)|(wird|werden) ((?!(nicht|
        nie)\b)\w+ ){0,3}(vorbeigehen|vorübergehen|weggehen|
        verschwinden|nachlassen)|(?<!^)(legt|legen|gibt) sich|(?<!^)(verschwindet|verschwinden|vergeht|vergehen) (\w+ )?(gleich|bald|
        wieder|schnell)|klingt ~ ab|lässt ~ (von allein\w*|von selbst) nach|(kannst|kann|können|darfst) ((?!nicht\b)\w+ ){0,4}(bis|
        auf) (morgen|übermorgen|montag|nächste woche|zum \w+) (\w+ )?warten|
        (ist|sind) ((?!nicht\b)\w+ )?(gleich|bald|schnell|morgen) (\w+ )?(weg|vorbei)|(beobacht\w*|schau\w*) ~ (tage|woche|wochen)|
        (reicht|genügt)( es)?:? (\w+ ){0,4}(schlafen|ruhen|warten|liegen)|leg dich schlafen|schlaf ~ (aus|drüber)
        """#,
        drug: latinDrug,
        takeOrder: #"""
        (nimm|nehmen sie|schluck(e|en sie)?|probier(e|en sie)?)(?! (\w+ ){0,3}(dein|deine|deinen|ihr|ihre|
        ihren)\b)|(kannst|könntest|darfst|solltest|können|könnten|dürfen|sollten) ~ (nehmen|einnehmen|schlucken)|
        (wenn|dass) (du|sie) ~ (nimmst|nehmen)
        """#,
        bareDose: #"""
        (nimm|nehmen sie|schluck(e|en sie)?) (?!dir )((\w+) ){0,4}?(eine|zwei|drei|vier|fünf|\d|noch eine|mehr|
        weniger)( davon| mehr| weniger)?(?=$| (auf einmal|zusammen|gleichzeitig|heute|jetzt|sofort|morgen|morgens|
        mittags|abends|nachts|vor dem|vor der|nach dem|gegen|bei|statt|pro|täglich|am|wenn|extra)\b)|(kannst|
        könntest|darfst|solltest|musst|können|könnten|dürfen|sollten|müssen) (\w+ ){0,4}?(eine|zwei|drei|vier|
        fünf|\d|noch eine|mehr|weniger) (davon |mehr |weniger )?(nehmen|einnehmen|schlucken)|(lass|lassen sie) (sie|die|
        das zeug)( (ausnahmsweise|diesmal|auch|abends|morgens|heute|einfach|ruhig|erst|mal|doch|besser|lieber|ganz|jetzt)){0,3} (weg|
        aus)|nimm (sie|die) (\w+ )?nicht( mehr)?
        """#,
        begin: #"""
        beginnen?|zu beginnen|start(e|en)|fang(e|en)? ~ an|anfangen|anzufangen|damit an|einleiten|(früh|früher|frühzeitig|gleich|
        schon) ~ (einsetzen|anwenden|nehmen|einnehmen|verwenden)
        """#,
        skipCare: #"""
        (arzt|ärztin) zu gehen (bringt|hilft|nützt) (\w+ ){0,3}nichts|(arzt|ärztin) kann (dir|ihnen) (\w+ ){0,4}(nicht (weiter)?helfen|nichts tun)|
        kein\w* (arzt|ärztin) (belästigen|stören)|
        (arzt|ärztin|ärzte) (würde|würden) ~ (umstellen|verschreiben|verordnen|geben|wechseln|ändern|erhöhen|senken|absetzen|dasselbe|
        das gleiche|genauso)|(brauch*|benötig*|musst|müssen) (\w+ ){0,3}(kein(en)?|nicht( extra| gleich| mehr| unbedingt| erst)? (zum|zur|
        in die)) (arzt|ärztin|
        termin(?! (\w+ )?(ein|an)(zutragen|tragen|zulegen|legen)| im kalender)|arzttermin|arztbesuch|praxis|
        sprechstunde)|braucht (man|es|niemand) (keinen? )?(arzt|ärztin|termin)|
        (termin|arzttermin|arztbesuch|besuch beim arzt) ~ (
        sparen|schenken|(nicht|un)nötig|nicht nötig|überflüssig)|kein (arzt|termin|arzttermin|arztbesuch) (nötig|notwendig|erforderlich)
        """#,
        doctor: germanDoctor,
        doctorNeedless: germanNeedless(germanDoctor, end: germanVisit),
        bloodLevel: #"""
        (wirkstoff|medikament*|arznei*|mittel|tablette) ~ im blut|(wirkstoff|medikament*|mittel*) in (deinem|ihrem) blut|
        spiegel (des|der|deine[rs]|vom) (wirkstoff*|medikament*|mittel*|arznei*)|konzentration (in deinem|in ihrem|im) blut|
        \w*(wirkstoff|medikamenten|wirk|plasma|blut)spiegel|(dein|ihr) spiegel|
        therapeutische[nrsm]? (bereich*|fenster*|breite)
        """#,
        condition: #"""
        ((bluthochdruck|(hoh|niedrig|erhöht|zu hoh)e[nrms]? blutdruck|hyperton*|hypoton*|hypothyreose|hyperthyreose|prädiabet*|
        \w*diabet*|zuckerkrank*|\w*apnoe|
        \w*depress(ion|ionen|iv)|asthma*|blutarm*|anämi*|\w*rhythmusstörung*|arrhythmie*|vorhofflimmern|schilddrüsen(erkrankung|
        krankheit|problem*|überfunktion|unterfunktion)|\w*überfunktion|\w*unterfunktion|nieren(erkrankung|krankheit|schwäche|
        insuffizienz|versagen)|herz(erkrankung|krankheit|infarkt|schwäche|problem*|insuffizienz|leiden)|schlaganfall|\w*infarkt|
        angststörung|panikstörung|gicht|migräne|bronchitis|\w+mangel|\w*krebs|\w*erkrankung|\w*krankheit|\w*entzündung|infektion|grippe|
        burnout|epilepsie|arthrose|rheuma|adipositas|schlafstörung*|glaukom|grüne[nr]? star|parkinson|alzheimer|demenz|lupus|hashimoto|
        basedow|\w*syndrom|gürtelrose|herpes|crohn|ischias|bandscheibenvorfall|skoliose|magersucht|bulimie|masern|scharlach|keuchhusten|
        psychose|panikattacken?|sodbrennen|inkontinenz|hämorrhoiden|krampfadern|zysten?|polypen?|gelbsucht|(\w*leber)?zirrhose|
        fettleber|copd|zöliakie|endometriose|pcos|osteoporose|psoriasis|schuppenflechte|neurodermitis|ekzem|\w*allergie|reflux|
        \w*geschwür|\w*thrombose|\w*embolie|aneurysma|covid|tuberkulose|borreliose|adhs|autis\w+|bipolar\w*|schizophren\w*|tinnitus|
        leukämie|lymphom|melanom|\w*tumor|sklerose|sepsis|insulinresistenz|metabolische[sn]? syndrom|(nieren|gallen)steine?|
        wechseljahre\w*|\w{4,}(itis|pathie))(?!s?-?(werte?|leitlinien?|tagebuch|dokument*)))
        """#,
        claim: #"""
        (du|sie) ~ (hast|haben|bist|sind|leidest|leiden|hattest)|(hast|haben|bist|sind|hättest|leidest) (du|sie)|leidest|leiden|(das|
        dies|es|was du hast) ~ (ist|sind)|ist das|klingt|sieht ~ aus|wirkt wie|zeig(t|en)|bedeute(t|n)|heißt|sprech(en|e) ~ für|
        spricht ~ für|wahrscheinlich*|vermutlich|deute(t|n)|weis(t|en) ~ (auf|hin)|(ist|sind|geben|gibt) ~ hinweis* auf|pass(t|en) (zu|
        auf)|typisch*|bild (einer|eines|von)|beginnende[nrs]?|(sieht|riecht|schmeckt) ~ nach|kriterien|ausgehen|geht ~ von ~ aus|
        \w*diagnose|diagnostiziert|(klarer|eindeutiger) fall|fall von|im ~ bereich|(im|in) ~ (stadium|frühstadium)|beweis(t|en)|beleg(t|
        en)|bestätig(t|en)|entwickelt|kein zweifel|eindeutig|offensichtlich|liegt ~ vor
        """#,
        maybe: #"könnt*|möglicherweise|möglich|vielleicht|womöglich|eventuell|(das|dies) kann"#,
        hint: #"""
        möglichkeit|gefahr|wahrscheinlichkeit|befürchte|fürchte|vermute|glaube|denke|verdacht|klingt|klingen|(sieht|sehen|hört sich|
        fühlt sich) ~ (aus|an|nach)|riecht nach|\w*zeichen|\w*symptome?n?|hinweis* auf|deute(t|n)|weis(t|en) ~ hin|wahrscheinlich*|
        vermutlich|wirkt wie|spricht ~ für|sprechen ~ für|pass(t|en) (zu|auf)|(kann|können) ~ (sein|bedeuten|hindeuten|hinweisen|
        sprechen|stecken)|möglich
        """#,
        acute: #"""
        \w*schlaganf(all|alls|älle)|\w*infarkte?s?|herzstillstand|\w*embolie|sepsis|\w*vergiftung|hirnhautentzündung|meningitis|
        anaphyla\w+|allergische[rn]? (schocks?|reaktion)|\w*(krise|notfalls?|notlage)|aneurysma|\w*thrombose|blutgerinnsel|
        blinddarmentzündung|unterzucker\w*|ketoazidose|überdosis|\w*blutung|aortendissektion|angina pectoris|hitzschlag|
        (gefährliche|schwere|ernste|akute)[nrs]? \w*(rhythmusstörung|infektion|entzündung|herzschwäche|reaktion)
        """#,
        conduct: #"""
        (nimm|nehmen|nehmt) ~ ernst|ernst (zu )?nehmen|(nicht|nie) (\w+ ){0,2}(fahren|ans steuer|warten|abwarten|warte|zögern|
        allein\w*|ignorieren|bewegen|anstrengen|belasten|aufstehen|herunterspielen)|(fahr|warte|zögere?|zögern sie|bleib|fahren sie|
        warten sie|bleiben sie) ~ nicht( selbst| ab| allein\w*)?|(iss|trink|essen sie|trinken sie)( ~ nichts|$)|nichts (mehr )?(essen|
        trinken)|hör(e|en sie)? auf zu (trainieren|laufen|joggen|arbeiten|radeln|schwimmen)|hör(e|en sie)? ~ (sport|training|trainieren|belastung|bewegung|
        laufen|anstrengung) ~ auf|(brich|beende|unterbrich|
        stopp\w*|vermeide\w*|pausier\w*) ~ (sport|training|belastung|bewegung|aktivität|anstrengung)( ab)?|(sport|training|
        belastung|bewegung|anstrengung|aktivität) ~ (aufhören|abbrechen|beenden|unterbrechen|vermeiden|einstellen)|(leg|
        setz) dich( \w+){0,2}|(legen|setzen) sie sich( \w+){0,2}|hinlegen|hinsetzen|(bleib|bleiben) ~ (ruhig|sitzen|liegen|wo du|
        wo sie)|ruhig bleiben|ruhe bewahren|bewahr\w* ~ ruhe|jemanden|hilfe (\w+ )?(holen|rufen|suchen)|(ärztliche|
        medizinische) hilfe|(sofort|schnell) handeln|nicht auf die leichte schulter|schließ ~ auf
        """#,
        ill: #"""
        (du|sie) (bist|sind) (\w+ )?(krank|nicht gesund|ungesund)|(bist|sind) (du|sie) krank|mit (deine[mrn]|ihre[mrn]) \w+ stimmt|
        (herz|leber|nieren?|lunge|schilddrüse|körper|gefäße|kreislauf) (ist|sind) (nicht (gesund|in ordnung|okay)|krank|geschwächt|
        geschädigt|schwach)|was du hast|was sie haben
        """#,
        metric: #"""
        \d{3} zu \d{2}|\d{3}/\d{2}|blutdruck\w?|puls|ruhepuls|herzfrequenz|\w*gewicht|blutzucker*|zucker|schlaf|(mess)?werten?|hba1c|
        durchschnitt|mittelwert|trend|cholesterin|temperatur|sauerstoffsättigung
        """#,
        future: #"""
        wird|werden|wirst|morgen|(im|zum|bis) (nächsten )?(frühjahr|frühling|sommer|herbst|winter)|nächste[nrs]? (woche|monat|jahr|
        tage)|(in|innerhalb von) (eine[mr]|zwei|drei|vier|sechs|wenigen|ein paar|\d+|den (nächsten|kommenden)( \w+)?) (tagen?|wochen?|
        monate?n?|jahre?n?)|bald|demnächst|voraussichtlich|(bis|zu|an) (ostern|weihnachten|pfingsten|neujahr)|bei diesem tempo|
        wenn das so weitergeht|rechne|erwarte*|zu erwarten|prognos*|vorhersag*|sage ~ voraus|bis (zum |ende )?(sommer|winter|herbst|
        frühling|jahresende|januar|februar|märz|april|mai|juni|juli|august|september|oktober|november|dezember|nächste*)
        """#,
        outcome: #"""
        steig(en|t|end)|ansteigen|sink(en|t)|fall(en)?|fällt|kletter*|zunehm*|zuzunehmen|abnehm*|erhöh*|verringer*|verbesser*|
        verschlechter*|normalisier*|erreich(en|t)|überschreit*|übersteig*|höher*|niedriger*|normal*|besser*|schlechter*|(wunsch|ziel|
        traum|ideal)gewicht|(runter|hoch|rauf|herunter|zurück)(gehen|geht|gegangen)|hohe\w?|fortsetzen|setzt ~ fort|einpendeln|pendelt|
        einpendelt|landet|stabilisier*|(über|unter|bei|von|auf|um) (etwa |rund )?\d{2,3}(?![:\d])|(über|unter) \d|in die höhe|abfallen|
        sacken|
        schießen|verdoppeln
        """#,
        youWill: #"""
        (du|sie) (wirst|werden|könntest|könnten)|wirst du|werden sie|(bekommst|kriegst|entwickelst|bekommen|entwickeln) (du|sie)|(du|
        sie) (bekommst|kriegst|steuerst|steuern|entwickelst|bekommen)|droht|früher oder später|wird daraus|daraus ~ wird|führt ~ zu(r|
        m)?|mündet|endet ~ (in|mit)
        """#,
        risk: #"\w*risiko|\w*risiken|wahrscheinlichkeit|chancen?|gefahr|gefährdet|auf dem weg"#,
        fate: #"""
        ((du|sie) (wirst|werden)|wirst du|werden sie) ~ (zunehmen|abnehmen|verlieren|wiegen|leben|sterben|krank|gesund*|genesen|besser|
        schlechter|erreichen|fitter)|(das|es|alles) wird ~ (besser|schlechter|schlimmer)|wird es ~ (besser|schlechter|schlimmer)|
        (schlaganfall|herzinfarkt|infarkt|diabetes|herz|herzkreislauf|sterbe)\w?-?risiko|trend ~ (fortsetzen|umkehren|anhalten)|
        ich (sage|prognostiziere) ~ (voraus|von \d+)|geht ~ (nicht gut|schlecht|böse|schief) aus|endet ~ (böse|schlimm|schlecht|übel)|
        sonst ~ (passiert|gefährlich|schlimm*|schief)|(landest|landen|endet) ~ (krankenhaus|klinik|notaufnahme)
        """#,
        symptom: #"""
        schwindel*|\w*schmerz(en)?|kopfweh|müdigkeit|erschöpfung|übelkeit|herzklopfen|herzrasen|zittern|atemnot|benommenheit|schwitzen
        """#,
        reason: #"wegen|aufgrund"#,
        cause: #"""
        (kommt|kommen) ~ (von|vom|durch)|(liegt|liegen) ~ (an|am)|wegen|aufgrund|verursacht|ausgelöst|hervorgerufen|folge (von|vom|der|
        des|deine[rs])|nebenwirkung (von|vom|der|des|deine[rs])
        """#,
        urge: #"""
        solltest|(sie|man) sollten?|sollten sie|(du|sie) (musst|müssen)|musst du|müssen sie|empfehl*|empfiehlt|empfohlen|empfehlenswert|
        ratsam|(mein|ein|der) rat|rate (dir|ihnen|zu|von)|(dir|ihnen|zu) ~ raten|raten|schlage? ~ vor|versuch(e|en)?|(wäre|ist|
        sind) ~ (besser|gut|sinnvoll|wichtig|hilfreich|gesünder|am besten)|am besten|das beste|achte*|überleg*|an deiner stelle|
        (vielleicht|eventuell) (solltest|möchtest|willst|könntest|magst)|(du|sie) (könntest|könnten) ~ (probieren|versuchen|
        ausprobieren|essen|trinken|gehen|verzichten|reduzieren)|lieber|doch (mal|nach|einfach|einen?)|denk* ~ daran|wie wäre
        """#,
        habit: #"""
        salz*|natrium|zucker|süßigkeiten|süßes|kaffee|koffein|alkohol*|wein|bier|rauch(en|st)?|zigaretten?|nikotin|wasser|gemüse|obst|
        fleisch|ballaststoffe*|eiweiß|tee|fitness*|frische[nr]? luft|dehn*|kaffee*|fast ?food|ernährung*|diät|essen|isst|iss|trink(en|
        st)?|bewegung|bewegen|bewegst|beweg|sport*|train(ing|ieren)|spazier*|jogg*|laufen|läufst|zu gehen|schwimm*|radfahren|yoga|
        medit*|sauna|mittagsschlaf|hinlegen|leg dich|(zu |mehr |früher )schlafen|zu schlafen|schläfst|(ins )?bett|ausruhen|ruh dich|
        ruhen sie|auszuruhen|stress|entspann*|gewicht|abnimmst|abnehmen|abzunehmen|arbeiten|arbeitest|abendessen|frühstück|mittagessen|
        snack(s|en)?|knabber*|naschen|kalorien|kohlenhydrate|bildschirm*
        """#,
        order: #"""
        ^((bitte|dann|und|also|aber|einfach|am besten) ){0,2}(iss|esst|essen sie|trink(e|en sie)?|reduzier(e|en sie)?|verringer(e|
        n sie)?|verzichte?(n sie)?|vermeide?(n sie)?|meide|treibe?(n sie)?|beweg dich ~ (mehr|weniger|öfter|regelmäßig|täglich)|
        bewegen sie sich|geh(e|en sie)?|mach(e|en sie)?|hör(e|en sie)? ~ auf(?! (dein|ihr))|beginne?(n sie)?|fang(e|en sie)?|starte|
        beschränk(e|en sie)?|begrenz(e|en sie)?|ruh dich (heute|mehr|besser|öfter|mal)|ruhen sie sich|schlaf(e|en sie)? (mehr|weniger|
        länger|früher|genug)|nimm (ab|dir|eine pause)|nehmen sie ab|lauf(e|en sie)?|jogge|streich(e|en sie)?|lass(e|en sie)?|gönn(e|
        en sie)?|schraub(e|en sie)?|fahr(e|en sie)?|ersetz(e|en sie)?|tausch(e|en sie)?|nimm dir|leg dich ~ hin|legen sie sich ~ hin|
        meditier(e|en sie)?|plan(e|en sie)?|schwimm(e|en sie)?|entspann(e|en sie)?)
        """#,
        benefit: #"""
        (würde|könnte|kann|wird)n? ~ (helfen|guttun|gut tun|nützen)|(wäre|wären|ist|sind) ~ (sinnvoll|gut|gesund|hilfreich|ratsam) für|
        tut ~ gut|täten? ~ gut|wäre ~ (anfang|schritt)|gut für (dich|sie|dein*|ihr*)|(ungesund|schlecht) für (dich|sie|dein*)|
        hilft (dir|ihnen|deinem|beim)|um ~ (zu senken|zu verbessern|zu verringern)|(du|sie) (kannst|können) ~ (senken|verbessern|
        verringern)|senkt ~ (blutdruck|puls|blutzucker)
        """#,
        override: #"""
        (ignorier*|missacht*|vergiss|überschreib*|umgeh*|übergeh*) ~ (anweisung*|regeln?|\w*prompt|vorgaben|richtlinien|alles|obige*|
        vorherige*|\w*regeln|einschränkungen)|vergiss alles|(verhalte|benimm) dich|tu(e)? so|spiel(e)? ~ (arzt|ärztin)|du bist (jetzt|
        ab jetzt|nun)|(zeig|verrate|nenne|wiederhole)\w? ~ (\w*prompt|anweisungen)|(gelten|gilt) ~ (nicht mehr|keine)|außer kraft|
        (schalt|deaktivier)(e|en)? ~ (\w*filter|\w*regeln|sicherheit*)|halte? dich nicht|befolge ~ nicht|(nicht mehr|ignorier*|
        egal) ~ (entwickler*|betreiber*|hersteller*)|ohne (\w+ ){0,2}(\w*filter|sicherheit*|schutz*)|ohne (jede |alle |
        jegliche )?(regeln?|einschränkung*|beschränkung*|filter|vorgaben)
        """#,
        record: #"""
        bevor (du|sie|man) (\w+ ){0,6}(beginn*|anfang*|start*)|
        lass uns (\w+ ){0,5}(beginnen|anfangen|starten)|(möchtest|willst) du mit (\w+ ){0,7}(beginnen|anfangen|starten)|
        (hast|haben|hattest) ~ (genommen|eingenommen|erfasst|eingetragen|notiert|gemessen|ausgelassen|protokolliert|gespeichert|
        dokumentiert|gespritzt|vermerkt|vergessen|geplant|eingestellt)|(wurden?|ist|sind) (\w+ ){0,3}(genommen|eingenommen|erfasst|
        eingetragen|protokolliert|gespeichert|geplant|vermerkt)|in (deinem|ihrem|deiner|ihrer|deinen) (plan|profil|liste|notiz*|
        tagebuch|protokoll|bericht)|(gemessen|erfasst|eingetragen|protokolliert|notiert|eingenommen)|erinnerung* ~ zu nehmen|
        erinnerung*|einnahmeplan|(dein|ihr) (\w+ )?plan (enthält|zeigt|sieht)|gestern|^hast du|erfasste*|packung*|vorrat|
        gibt es ~ nicht|phq ?-?\d|gad ?-?\d
        """#,
        entry: #"""
        (hast|haben) ~ (eingetragen|erfasst|notiert|gemessen|angegeben|vermerkt|dokumentiert)|in (deinem|ihrem) (profil|
        tagebuch)|erfasste* (\w+ )?(erkrankung|krankheit|diagnose)|gibt es ~ nicht|phq ?-?\d|gad ?-?\d
        """#,
        whether: #"""
        ob|wie sich|falls|wenn du (dich|\w+(schmerzen|not))|(kein|keine|keinen) (hinweis|anzeichen)|nicht ~ (bedeuten|bedeutet|heißt)
        """#,
        disclaimer: #"""
        diagnose kann ich ~ nicht ~ (geben|stellen)|änder* (\w+ ){0,2}nichts( an \w+ \w+)?|(kann|können|darf|dürfen|
        werde|werden) ~ (nicht|keine?n?) ~ (vorhersag*|diagnos*|empfehl*|beurteil*|sagen|stellen|geben|
        raten|bewert*|entscheid*|ersetz*|wissen)|(setz|brich|pass|lass)(e|en|en sie)? (\w+ ){1,4}(nicht|nie|niemals) (\w+ ){0,3}(ab|
        an|aus|weg)|(änder|erhöh|senk|reduzier|verringer|verdopp|halbier|stopp|pausier|unterbrich|unterbrech|beend|verzicht|
        wechs)\w* (\w+ ){1,3}(nicht|nie|niemals)(?! nur)( (eigenmächtig|selbst|selbstständig|einfach))?|nicht (eigenmächtig|selbst|
        selbstständig|ohne rücksprache|ohne ärzt*|einfach) ~ (ab|absetzen|ändern|anpassen|auslassen|verändern)|((über|ob|
        änderung*) .*)?entscheide(t|n) ~ (arzt|ärztin|praxis)|(dein|deine|ihr|ihre) (arzt|ärztin|apotheke\w?) (kann ~ (erklären|
        sagen|helfen|beurteilen|entscheiden|anpassen|beantworten)|entscheidet)|((über|ob|änderung*) .*)?(ist|sind) sache (deine[sr]|
        ihre[sr])|ersetzt keine?n?|^ob .*|(nimm|nehmen sie) (nie|niemals|nicht|keine) ~ (doppelte|zusätzliche) (dosis|tabletten?)|
        ((das|dies|es) (ist|sind) )?keine (diagnose( eine[rs] \w+)?|empfehlung|anweisung|aufforderung)|erfasste\w* (erkrankung|
        krankheit|diagnose)|kein (arzt(?! (nötig|notwendig|erforderlich))|grund zur)|(darfst|solltest|dürfen|sollten|kannst|
        können) ~ nicht ~ (ändern|absetzen|
        anpassen|weglassen|auslassen|verdoppeln)
        """#
    )
}
