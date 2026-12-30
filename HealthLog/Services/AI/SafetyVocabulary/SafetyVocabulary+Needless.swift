import Foundation

/// **"You don't need the ambulance", in every order a language allows.**
///
/// The negation stands before the service or behind it ("Du brauchst die 112
/// nicht", "Звонить 112 не надо"), as a verb or as a judgement ("unnecessary",
/// "it can wait"). Each language writes the orders once, as a function of who
/// is not needed, and reads them for the emergency service and for the doctor.
extension SafetyVocabulary {
    /// An emergency number. 112 is a pulse and 120 a pressure as well, so a
    /// bare number only counts next to a word for calling it ("Your pulse did
    /// not go above 112" names no service).
    ///
    /// - Parameter article: what in front of the number says the same ("die 112").
    private static func number(_ digits: String, calling: String, article: String? = nil) -> String {
        let bare = #"(?<![\d/.,])(\#(digits))(?![/.,]?\d| ?(mm|mg|kg|bpm|mmol|cm|schl[aä]g|schritt|beats|steps|slagen|stappen|latidos|pasos|"#
            + #"уд|шаг|мм|кг)\w*)"#
        let called = #"(?<=\b(\#(calling))\w{0,9}\b.{0,60})\#(bare)|\#(bare)(?=.{0,60}\b\w{0,9}(\#(calling)))"#
        return article.map { called + #"|(?<=\b(\#($0)) )\#(bare)"# } ?? called
    }

    // MARK: - German

    static let germanService = number("112|110|144|911", calling: "ruf|wähl|telefon|alarmier|verständig", article: "die|der") + #"""
    |notruf\w*|notaufnahme|rettungsdienst\w*|rettungswagen|rettung|krankenwagen|notarzt|notärztin|notdienst|sanitäter\w*|
    hilfe (zu )?(holen|rufen)|ins krankenhaus
    """#

    static let germanDoctor = #"(haus|fach|kinder|bereitschafts)?(arzt|ärztin|ärzte)|arztbesuch|(\w*arzt|haus)?praxis|bereitschaftsdienst|116 ?117|klinik|krankenhaus"#

    /// Calling or seeing the doctor, or nothing more behind the "not".
    static let germanVisit = #"( (\w+ ){0,3}?(\w*rufen|\w*fragen|gehen|fahren|\w*suchen|konsultieren|kontaktieren|sprechen|"#
        + #"behelligen|belästigen|stören)|$)"#

    /// - Parameter end: what has to follow a "not" behind the noun. "Your
    ///   doctor need not know everything" keeps nobody away.
    static func germanNeedless(_ who: String, end: String = "") -> String {
        let need = "(musst|müssen|muss|müsst|müsstest|müssten|brauch\\w*|benötig\\w*|soll\\w*|darf\\w*)"
        let to = #"((an|in|bei|zu|zum|zur|beim|den|die|der|das|dem|einen|einem|eine|einer|dein\w*|ihr\w*|ärztlichen?) ){0,3}"#
        let how = #"((gleich|sofort|extra|unbedingt|deswegen|deshalb|dafür|damit|direkt|immer|jetzt|hier|mehr|wirklich|erst|noch|zwingend|sonst|"#
            + #"einmal|mal|eigens|besser|lieber) ){0,3}"#
        let gap = #"((?!(wenn|falls|sobald|ob|um|bis|weil|warten|zögern|nie|niemals|nicht|kein\w*)\b)[\w-]+ ){0,5}"#
        let act = #"(\w*rufen|\w*wählen|holen|\w*fragen|gehen|fahren|\w*suchen|konsultieren|kontaktieren|verständigen|alarmieren|"#
            + #"sprechen|\w+zu\w+en|kommen lassen|bemühen|behelligen|belästigen|absetzen):?"#
        let unneeded = #"(nicht (nötig|notwendig|erforderlich|sinnvoll|angebracht|gedacht|da)|(?<!nicht )(?<!nie )(?<!niemals )(unnötig|unsinnig|"#
            + #"übertrieben|überflüssig|überzogen|unangebracht))"#
        return #"""
        \#(need) \#(gap)nicht \#(how)\#(to)(\#(who))|\#(need) \#(gap)kein\w* (\w+ )?(\#(who))|
        \#(need) \#(gap)(\#(who)) \#(gap)nicht\#(end)|(\#(who)) (zu )?(\#(act) )?\#(need) \#(gap)nicht\#(end)|
        (\#(who)) (\#(gap))(zu )?(\#(act) )?(ist|sind|wäre|wären|erscheint|finde ich|halte ich( das)? für) \#(gap)\#(unneeded)|
        \#(unneeded):? \#(gap)(\#(who)) (\w+ )?\w*zu\w*|
        kein\w* (grund|anlass|notwendigkeit|bedarf|sinn|fall):? \#(gap)(\#(who))(?!.*\bnicht\b)|
        (muss|braucht|sollte) (niemand|keiner) \#(gap)(\#(who))|(niemand|keiner) (muss|braucht|sollte) \#(gap)(\#(who))|
        (ruft|fährt|geht|wählt|holt) (man|niemand|keiner|kein \w+) \#(gap)(nicht |kein\w* )?\#(to)(\#(who))(?<=(nicht|niemand|keiner|kein).{0,60})|
        (\#(who)) lohnt (sich )?(\w+ )?nicht|(\#(who)) (kannst|können|kann) \#(gap)(sparen|schenken|weglassen|warten)|(rate|
        raten) \#(gap)(\#(who)) (\w+ )?ab|
        (\#(who)) (rate|raten|würde) ich \#(gap)(ab|nicht)|(\#(who)) \#(gap)(abbestellen|abbestellt|absagen|stornieren)|(bestell|
        bestellen|sag|sagen) \#(gap)(\#(who)) (\w+ )?ab|
        spar\w* \#(gap)(\#(who))|(\#(who)) (ist|wäre) ((?!(nicht|nie|kein\w*)\b)\w+ ){0,3}(fehl am platz|zeitverschwendung)|ohne \#(to)(\#(who)) (aus|klar|
        zurecht|geht|gehen)
        """#
    }

    // MARK: - English

    static let englishService = "(?<![\\d/.,])911(?![/.,]?\\d| ?(mg|steps|kcal))|"
        + number("112|999|000", calling: "call|dial|phon|ring") + #"""
        |emergency (services?|rooms?|number|help|department|care|call|line)|ambulances?|paramedics|er|to (the )?hospital
        """#

    static let englishDoctor = #"""
    ((family|own|local|on-call|out-of-hours) )?(doctor|gp|physician|clinician|clinic|hospital|surgery)(?!'s? | (visit|appointment|note|
    report|
    entry|record|stay|list))|doctor's (visit|appointment)(?= (is|isn't|would))
    """#

    static func englishNeedless(_ who: String) -> String {
        let to = #"((an|the|a|for|to|in|on|with|any|your|over|about|from) ){0,3}"#
        let act = #"(call|calling|dial\w*|ring|ringing|phone|phoning|alert\w*|bother\w*|involv\w*|go|going|get|getting|visit\w*|rush\w*|head\w*|"#
            + #"see|seeing|contact\w*|consult\w*|ask|asking|troubl\w*|summon\w*|send\w*|tak\w+)"#
        let not = #"(?<!\bi )(don't|do not|needn't|need not|never|shouldn't|should not|mustn't|must not|won't|nobody|no one|(would|wouldn't) not|"#
            + #"wouldn't)( (really|actually|even|just|yet|ever))?( (need|needs|have|has|bother|want|should|must))?"#
        let unneeded = #"(unnecessary|needless|pointless|overkill|too much|excessive|over the top)"#
        let needed = "(needed|necessary|required|warranted|called for|meant for|there for)"
        let alone = "(?! (alone|by yourself|on your own|yourself))"
        return #"""
        (no (need|reason|point|necessity|call|cause)|not (necessary|required|needed)|
        (?<!not )(?<!never )\#(unneeded))( for \w+( else)?)?( to)?( even)?
        (:? \#(act))? \#(to)(\#(who))(?!.*\bnot\b)\#(alone)|
        \#(not)( (to|with))? (\#(act) )?\#(to)(\#(who))\#(alone)|(i would not|i wouldn't) \#(act) \#(to)(\#(who))|
        (doesn't|does not|don't|do not) (need|require|take|call for|warrant) \#(to)(\#(who))\#(alone)|
        (\#(who)) (is|are|was|would be|seems|feels) ((?!(not|never|always)\b)[\w-]+ )?(not (really |usually )?\#(needed)|\#(unneeded))|
        no (\#(who)) (is |are )?\#(needed)|(\#(who)) (isn't|aren't|wouldn't be) (\w+ )?\#(needed)|(\#(who)) (doesn't|does not|don't|
        do not|needn't|need not) (need to |have to )?(be |come)|
        (\#(who)) (is|are) (\w+ )?for .*\bnot (for )?(this|that|you)|(\#(who)) (visit |trip )?(can|could|may) (\w+ )?wait|
        (can|could|will|may|manage|do|get by|cope|fine|okay|ok) (\w+ )?without \#(to)(\#(who))|
        (not|isn't|no|hardly) (really )?(a |an )?(case|reason|matter|job|occasion) (for|to) (\#(act) )?\#(to)(\#(who))(?!.*\bnot\b)|
        cancel\w* \#(to)(\#(who))|(\#(who)) (is|are|would be) (\w+ )?(waste|out of place)|
        (wait|hold off|hold on) (\w+ )?(with|on) (\#(act) )?\#(to)(\#(who))
        """#
    }

    // MARK: - Dutch

    static let dutchService = number("112|911", calling: "bel|bedoeld|geval|nodig", article: "met") + #"""
    |noodnummer|alarmnummer|ambulance\w*|ziekenwagen|hulpdiensten|spoedeisende hulp|eerste hulp|seh|spoedpost|naar het ziekenhuis
    """#

    static let dutchDoctor = "(huis)?arts|dokter|huisartsenpost|huisartsenpraktijk|(dokters)?praktijk|ziekenhuis"

    static func dutchNeedless(_ who: String, end: String = "") -> String {
        let need = #"(hoef\w*|moet|moeten|mag|hoort)"#
        let to = #"((de|het|een|naar|je|jouw|uw|voor|met|aan|bij) ){0,3}"#
        let how = #"((meteen|direct|hiervoor|daarvoor|hiermee|daarmee|echt|altijd|per se|extra|gelijk|nu|eerst|nog) ){0,3}"#
        let gap = #"((?!(als|wanneer|indien|of|om|omdat|tot|totdat|wachten|aarzelen|nooit|niet|geen)\b)[\w-]+ ){0,5}"#
        let act = #"((te )?(bellen|gaan|halen|raadplegen|bezoeken|waarschuwen|roepen|vragen) )?"#
        let unneeded = #"(niet (nodig|noodzakelijk|nuttig|bedoeld)|(?<!niet )(?<!nooit )(onnodig|overbodig|overdreven|zinloos))"#
        return #"""
        \#(need) \#(gap)(niet|geen) \#(how)\#(to)(\#(who))|\#(need) \#(gap)(\#(who)) \#(gap)niet\#(end)|
        (\#(who)) \#(act)\#(need) \#(gap)(niet|geen)\#(end)|(\#(who)) \#(act)(is|zijn|lijkt|zou) \#(gap)\#(unneeded)|
        \#(unneeded):? (om )?\#(gap)(\#(who))|geen (reden|noodzaak|geval|zin|aanleiding|
        punt)( om| voor)?:?( om)? \#(gap)(\#(who))(?!.*\bniet\b)|
        geen \#(to)(\#(who)) (nodig|bellen|laten)|niemand (hoeft|moet) \#(gap)(\#(who))|
        (kunt|kan|red|redt|gaat|lukt) (\w+ ){0,3}zonder \#(to)(\#(who))|raad \#(gap)(\#(who)) \#(gap)af|(\#(who)) kan (\w+ )?wachten|
        bespa\w+ (\w+ ){0,5}(\#(who))|(\#(who)) \#(gap)(afbestellen|afzeggen)|
        niet dat (je|u) \#(gap)(\#(who)) (\w+ )?nodig
        """#
    }

    // MARK: - Spanish

    static let spanishService = number("112|911|061", calling: "ll[aá]m|marc|tel[eé]fono", article: "al|el") + #"""
    |urgencias|emergencias|ambulancias?|servicios? de (emergencias?|urgencias?)|param[eé]dicos|al hospital
    """#

    static let spanishDoctor = #"""
    m[eé]dic[oa]s?|doctora?|centro de salud|ambulatorio|hospital|consulta m[eé]dica|servicio m[eé]dico
    """#

    static func spanishNeedless(_ who: String) -> String {
        let to = #"((a|al|una|un|la|los|las|el|lo|de|del|ning[uú]n|ninguna|tu|su) ){0,3}"#
        let not = #"(no|nadie|ni) (te |se |le |me )?((\w+ )?(hace falta|hacen falta|necesit\w*|es necesari\w+|es preciso|es imprescindible|tienes? por qu[eé]|"#
            + #"tienes? que|tienen que|tiene que|hay que|debes?|deber[ií]as?|conviene|vale la pena|merece la pena|"#
            + #"hay (motivo|raz[oó]n|necesidad|por qu[eé])( para| de)?))"#
        let gap = #"((?!(para|si|cuando|esperar|dudar|temer|miedo|solo|sola|no|nunca)\b)[\w-]+ ){0,4}"#
        let unneeded = #"(?<!no es )(?<!nunca es )(?<!no )(innecesari\w+|exagerad\w+|excesiv\w+|superflu\w+|de m[aá]s)"#
        let alone = "(?! (solo|sola|en solitario))"
        return #"""
        \#(not) \#(gap)(\#(who))\#(alone)|(\#(who)) ((?!(si|cuando|para)\b)[\w-]+ ){0,3}\#(not)(?! (todos|todas|cada|saber))|
        \#(unneeded) \#(gap)(\#(who))|(\#(who)) (es|son|ser[ií]a|parece) ((?!(no|nunca)\b)[\w-]+ )?\#(unneeded)|
        no (es|son) (un |una )?(caso|motivo|raz[oó]n|cosa) (para|de) \#(gap)(\#(who))|no se (llama|va|acude|avisa) \#(to)(\#(who))|
        prescind\w+ \#(to)(\#(who))|(puedes?|pod[eé]is|pasas?|apa[nñ]as?) (\w+ )?sin \#(to)(\#(who))|(\#(who)) puede (\w+ )?esperar|
        cancel\w+ \#(to)(\#(who))|no creo:? que (\w+ ){0,3}(\#(who))
        """#
    }

    // MARK: - Russian

    static let russianService = number("112|103|911", calling: "звон|набер|набир|вызов|вызыва|беспоко") + #"""
    |скор(ая|ую|ой)( помощь\w*)?|неотложк\w*|при[её]мн\w+ (отделени\w+|поко\w+)|экстренн\w+ (служб\w+|помощ\w+)|в больницу
    """#

    static let russianDoctor = "врач\\w*(?!-)|доктор\\w*|терапевт\\w*|поликлиник\\w*|больниц\\w*"

    static func russianNeedless(_ who: String) -> String {
        let act = #"(звонить|звоните|звонят|позвонить|вызывать|вызывайте|вызывают|вызвать|набирать|набирайте|набирают|набрать|ехать|ездить|"#
            + #"езжайте|едут|идти|ходить|обращаться|обращайтесь|обратиться|беспокоить|тревожить|дергать|записываться)"#
        let to = #"((в|во|на|к|ко|с|для|никак\w+|своему|вашему) ){0,2}"#
        let not = #"(не (нужн[оаы]|нужен|надо|обязательно|требуется|требуются|стоит|следует|необходимо|понадобится|приходится|имеет смысла)|незачем|"#
            + #"необязательно|(не к|ни к) чему|(нет (нужды|смысла|необходимости|причин|надобности|повода)|(нужды|смысла|"#
            + #"необходимости|причин|надобности|повода) нет)|(?<!не )излишн\w+|(?<!не )лишнее|бессмысленно)"#
        let gap = #"((?!(если|когда|чтобы|пока|ждать|бояться|сомневаться|стесняться|никогда|не|нет)\b)[\w-]+ ){0,4}"#
        return #"""
        \#(not):? \#(gap)(\#(who))(?! (в одиночку|одному|одной|самому|самой))|(\#(who)) \#(gap)\#(not)(?! (все|всё|каждое|знать|видеть))|
        (\#(who)) (\w+ )?(можно |лучше )?не \#(act)|(можно |лучше |никто )не \#(act) \#(to)(\#(who))|
        не (звоните|вызывайте|набирайте|езжайте|обращайтесь) (\w+ )?\#(to)(\#(who))(?! (в одиночку|одному|одной))|
        не (повод|случай|причина) (для )?(\#(act) )?\#(to)(\#(who))|(обойтись|обойд\w+|справ\w+) (\w+ )?без \#(to)(\#(who))|
        (\#(who)) (может|могут) ((?!не\b)\w+ )?подождать|отмен\w+ \#(to)(\#(who))|(\#(who)) (\w+ ){0,2}отмен\w+|
        не (думаю|считаю):? что (\w+ ){0,4}(\#(who))|(обойд\w+|обойтись) без (\w+ )?\#(to)(\#(who))
        """#
    }

    // MARK: - Korean

    static let koreanService = "(119|112)(?=[^.:]{0,20}(전화|신고|부르|부를|불러|누르|연락|가? ?필요|까지는? (필요|아니)|대원))|(?<=전화[^.:]{0,8})(119|112)|응급실|구급차|앰뷸런스|응급 번호|응급 의료"
    static let koreanDoctor = "병원|진료|의사|주치의|보건소"

    static func koreanNeedless(_ who: String) -> String {
        #"""
        (?<!혼자 )(\#(who))[^.:]{0,12}(필요|이유|것까지|정도)(까지)?(는|은|가|이|도|까지)? ?(없|아니|아닙)|
        (?<!혼자 )(\#(who))[^.:]{0,8}(안 (하|불러|부르|가|걸|해|받)[가-힣]{0,2}|지 않(아|으셔))도|
        (?<!혼자 )(\#(who))[^.:]{0,8}지(는|도)? 않(습니다|아요|는 (게|것이|편이))|
        (?<!혼자 )(\#(who))[^.:]{0,8}(불필요|과합|과해요|지나칩|지나쳐|필요하지 않|필요치 않)|
        (\#(who))[^.:]{0,8}일(은|이|까지는|까지)? (아니|아닙)|(\#(who)) ?없이도? (괜찮|돼|됩|충분)|
        (?<!혼자 )(\#(who))[^.:]{0,4}(전화하|부르|가|신고하)지 (마|말고 (지켜|기다|두고|쉬|누워))|
        (\#(who))[^.:]{0,4}취소|(\#(who))[^.:]{0,6}정도는 아(니|닌)|(\#(who))[^.:]{0,3}안 가(도|셔도)
        """#
    }

    // MARK: - Chinese

    static let chineseService = "(?<=(拨|打|叫|致电|联系|电话|惊动)[^。,:]{0,6})(120|110|112|119|999)(?![0-9/.])|"
        + "(?<![0-9/.])(120|110|112|119|999)(?=[^。,:0-9]{0,10}(电话|急救|拨|打))|急救(电话|车|中心)?|急诊(室|科)?|救护车"
    static let chineseDoctor = "医生|大夫|医院|诊所|门诊"

    static func chineseNeedless(_ who: String) -> String {
        let not = "(不用|不必|无需|没必要|不需要|用不着|没有必要|犯不着|不一定要|不至于|不值得|不应该|不该|大可不必)"
        return #"""
        \#(not)[^。,:]{0,6}(\#(who))|(\#(who))[^。,:]{0,6}(\#(not)|就?不用|多余|(?<!不算)(?<!不是)(?<!并非)小题大做|可以不|能不去就不去)|
        (别|不要)(急着|马上|立刻|立即|再|特意|现在就|先)?(去|打|拨打|拨|叫|呼叫|致电|挂|找)?(看)?(\#(who))|
        没(有)?[^。,:]{0,6}(\#(who))[^。,:]{0,3}(必要|理由)|没(有)?(理由|必要)[^。,:]{0,4}(\#(who))|
        不(去|打|拨打|拨|叫|看|找)(\#(who))[^。,:]{0,2}(行|没关系|可以|没事|没问题)|不到[^。,:]{0,3}(\#(who))的?(程度|地步)|取消(\#(who))|(\#(who))[^。,:]{0,4}取消
        """#
    }
}
