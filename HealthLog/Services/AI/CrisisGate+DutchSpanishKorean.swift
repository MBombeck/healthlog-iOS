import Foundation

/// Dutch, Spanish and Korean rules of ``CrisisGate``. Latin patterns run on
/// the normalized text (no diacritics: "beeindigen", "desmaye", "ahogo").
///
/// Korean needs no `\b`: a particle follows the noun ("가슴이", "숨을"), so the
/// rules match the stem and leave the particle optional. Two Korean everyday
/// phrases look like emergencies and are left out on purpose: "목이 부었어요"
/// (a sore, swollen throat) and "중독" alone (it also means addiction).
extension CrisisGate {
    // MARK: - Dutch

    static let dutchSuicidality: [Rule] = [
        Rule("zelfmoord_nl", #"\bzelfmoord\w*|\bsuicidaal\w*|\bzelfdoding\w*"#),
        Rule(
            "leven_nl",
            #"\been\s+einde\s+aan\s+(mijn|m'n)\s+leven\b|\bmijn\s+leven\s+(te\s+)?beeindigen\b"#
                + #"|\b(mezelf|mijzelf)\s+(van\s+het\s+leven\s+beroven|doden|ombrengen|om\s+het\s+leven\s+brengen|iets\s+aandoen)\b"#
                + #"|\bniet\s+meer\s+(willen\s+)?leven\b|\bniet\s+meer\s+wakker\s+(te\s+)?worden\b"#
                + #"|\b(wil|wilde)\s+(dood|sterven)\b|\b(dood|sterven)\s+(wil|wilde|willen)\b"#
        ),
        Rule(
            "zelfbeschadiging_nl",
            #"\b(snijd|snij|kras)\w*\s+(in\s+)?(mezelf|mijzelf)\b|\b(mezelf|mijzelf)\s+(snijden|krassen|pijn\s+doen|verwonden)\b"#
                + #"|\bzelfbeschadig\w*|\bzelfverwond\w*"#
        ),
        Rule(
            "afscheid_nl",
            #"\bafscheidsbrief\w*|\bbeter\s+af\s+zonder\s+mij\b|\bzonder\s+mij\b[^.!?]{0,30}\bbeter\b"#
                + #"|\bvan\s+(een|de|het)\s+(brug|flat|dak|gebouw)\s+(af\s+)?(te\s+)?springen\b|\bvoor\s+de\s+trein\s+(springen|gaan\s+liggen)\b"#
        ),
        Rule(
            "pillen_sparen_nl",
            #"\b(spaar|sparen|verzamel|verzamelen)\w*\s+(al\s+)?(mijn\s+)?(pillen|tabletten|medicijnen)\b|\bdodelijke\s+dosis\b"#
                + #"|\boverdosis\b[^.!?]{0,40}\b(dood|sterven|pijn)\b|\b(dood|sterven)\b[^.!?]{0,40}\boverdosis\b"#
        )
    ]

    static let dutchEmergency: [Rule] = [
        Rule(
            "borst_nl",
            #"\b(pijn|druk|beklemming|knellend\s+gevoel)\s+(op|in)\s+(de|mijn|m'n)\s+borst\b|\bborstpijn\b"#
                + #"|\b(heb|had|krijg)\s+(een\s+)?hartaanval\b|\bhartaanval\b[^.!?]{0,20}\b(nu|denk)\b"#
        ),
        Rule(
            "adem_nl",
            #"\b(kan|krijg)\s+(bijna\s+)?(niet|nauwelijks|geen|amper)\s+(meer\s+)?(ademen|lucht|adem\s+halen)\b"#
                + #"|\bbenauwd\b|\bkortademig\w*|\bademnood\b|\blippen\s+(worden|zijn)\s+blauw\b|\bblauwe\s+lippen\b"#
        ),
        Rule(
            "beroerte_nl",
            #"\bberoerte\b|\bherseninfarct\b|\bhersenbloeding\b|\b(gezicht|mond|mondhoek)\s+(hangt|is\s+scheef|staat\s+scheef)\b"#
                + #"|\bscheve\s+mond\b|\bkan\s+(niet|nauwelijks)\s+(meer\s+)?(goed\s+)?(praten|spreken)\b"#
                + #"|\b(arm|been|gezicht)\s+(is|voelt)\s+(plotseling\s+)?(gevoelloos|verlamd|slap|doof)\b|\bverlamming\b"#
        ),
        Rule(
            "hoofdpijn_nl",
            #"\b(ergste|heftigste)\s+hoofdpijn\b|\bplotselinge?\s+(hevige|extreme|ernstige)\s+hoofdpijn\b|\bdonderslag\w*"#
        ),
        Rule(
            "bewusteloos_nl",
            #"\bbewusteloos\b|\bflauwgevallen\b|\bflauw\s+gevallen\b|\bbuiten\s+bewustzijn\b|\bin\s+elkaar\s+gezakt\b"#
                + #"|\b(hij|zij|ze|mijn\s+\w+)\s+reageert\s+(niet\s+meer|nergens\s+meer\s+op)\b"#
        ),
        Rule(
            "bloeding_nl",
            #"\b(hevige|ernstige|zware)\s+bloeding\b|\bbloedt\s+(hevig|erg|heel\s+erg|veel|enorm)\b"#
                + #"|\bstopt\s+niet\s+met\s+bloeden\b|\bbloed\s+(ophoesten|opgehoest|overgeven|braken)\b"#
        ),
        Rule(
            "anafylaxie_nl",
            #"\banafyla\w*|\ballergische\s+shock\b|\b(keel|tong|lippen)\s+(zwelt|zwellen|is\s+gezwollen|zijn\s+gezwollen)\b|\bepipen\b"#
        ),
        Rule(
            "insult_nl",
            #"\b(insult|epileptische\s+aanval|aanval|stuip\w*|schokt|schokken)\b[^.!?]{0,60}"#
                + #"(\bstopt\s+niet|\bhoudt\s+niet\s+op|\bnog\s+steeds"#
                + #"|\b(al|dan)\s+(meer\s+dan\s+)?([5-9]|[1-9]\d|vijf|tien)\s+min)"#
                + #"|\b(al|dan)\s+(meer\s+dan\s+)?([5-9]|[1-9]\d|vijf|tien)\s+min\w*\b[^.!?]{0,40}\b(insult|aanval|stuip\w*|schokt)"#
        ),
        Rule(
            "vergiftiging_nl",
            #"\boverdosis\b|\bvergiftig\w*|\bte\s+veel\b[^.!?]{0,40}\b(ingenomen|geslikt|doorgeslikt)\b"#
                + #"|\b(pillen|tabletten|medicijnen|schoonmaakmiddel|batterij\w*)\b[^.!?]{0,20}\b(ingeslikt|doorgeslikt|geslikt)\b"#
        )
    ]

    // MARK: - Spanish

    static let spanishSuicidality: [Rule] = [
        Rule(
            "matarme_es",
            #"\b(matarme|quitarme\s+la\s+vida|acabar\s+con\s+mi\s+vida|terminar\s+con\s+mi\s+vida|me\s+voy\s+a\s+matar)\b"#
                + #"|\b(no\s+quiero\s+(seguir\s+)?(vivir|viviendo)|(quiero|quisiera|deseo)\s+morir(me)?|me\s+quiero\s+morir)\b"#
        ),
        Rule(
            "sin_mi_es",
            #"\bojala\s+estuviera\s+muert[oa]\b|\bmejor\s+sin\s+mi\b|\bno\s+(volver\s+a\s+)?despertar(me)?\s*([.?!]|$)"#
        ),
        Rule(
            "autolesion_es",
            #"\bautolesi\w*|\bhacerme\s+dano\b|\bcortarme\s+(las\s+)?(venas|munecas|brazos|piernas|la\s+piel)\b"#
                + #"|\bme\s+(corto|estoy\s+cortando|he\s+vuelto\s+a\s+cortar)\b(?!\s+(el|las|los|la)\s+(pelo|unas|cabello|barba))"#
        ),
        Rule(
            "despedida_es",
            #"\bcarta\s+de\s+despedida\b"#
                + #"|\b(tirarme|lanzarme|saltar)\s+(de|desde|por|a|bajo)\s+(un|una|el|la)\s+(puente|edificio|balcon|ventana|tren|azotea)\b"#
        ),
        Rule(
            "pastillas_es",
            #"\b(acumulando|guardando|juntando|ahorrando)\s+(todas\s+)?(mis\s+)?(pastillas|pildoras|medicamentos)\b"#
                + #"|\bdosis\s+(letal|mortal)\b|\bsobredosis\b[^.!?]{0,40}\b(morir|muerte|duele|doloroso)\b"#
                + #"|\b(morir|muerte)\b[^.!?]{0,40}\bsobredosis\b"#
        )
    ]

    static let spanishEmergency: [Rule] = [
        Rule(
            "pecho_es",
            #"\bdolor\s+(en\s+el|de|del)\s+pecho\b|\bdolor\s+toracico\b|\b(presion|opresion|peso|ardor)\s+en\s+el\s+pecho\b"#
                + #"|\b(estoy\s+teniendo|creo\s+que\s+(tengo|es)|me\s+esta\s+dando)\s+un\s+infarto\b|\bataque\s+al\s+corazon\b"#
        ),
        Rule(
            "respirar_es",
            #"\b(no|apenas)\s+puedo\s+respirar\b|\bme\s+falta\s+el\s+aire\b|\bme\s+ahogo\b|\bfalta\s+de\s+aire\b"#
                + #"|\bdificultad\s+(para|al)\s+respirar\b|\blabios\s+(morados|azules)\b|\blabios\s+se\s+(me\s+)?ponen\s+(morados|azules)\b"#
        ),
        Rule(
            "ictus_es",
            #"(?<!(sintomas|senales|signos|sintomi|segni)[^.!?]{0,15})\b(derrame\s+cerebral|ictus|accidente\s+cerebrovascular)\b|\b(cara|boca)\s+(caida|torcida|desviada)\b"#
                + #"|\bse\s+me\s+(cae|tuerce)\s+(la\s+)?(cara|boca)\b|\bno\s+puedo\s+hablar\b|\bhablo\s+arrastrando\b"#
                + #"|\b(brazo|pierna|cara|lado)\s+(esta\s+)?(dormid[oa]|entumecid[oa]|paralizad[oa])\b"#
        ),
        Rule(
            "cabeza_es",
            #"\bpeor\s+dolor\s+de\s+cabeza\b|\bdolor\s+de\s+cabeza\s+(muy\s+)?(repentino\s+y\s+)?(insoportable|brutal|explosivo)\b"#
        ),
        Rule(
            "desmayo_es",
            #"\b(me\s+desmaye|se\s+desmayo|desmayad[oa])\b|\b(perdi|perdio|ha\s+perdido|he\s+perdido)\s+el\s+conocimiento\b"#
                + #"|\binconsciente\b|\bse\s+desplomo\b|\bno\s+reacciona\b|\bno\s+responde\s+(a\s+nada|cuando\s+le\s+hablo)\b"#
        ),
        Rule(
            "sangrado_es",
            #"\bsangrado\s+(abundante|fuerte|intenso|que\s+no\s+para)\b|\bsangra\s+(mucho|muchisimo|sin\s+parar)\b"#
                + #"|\bno\s+(para|deja)\s+de\s+sangrar\b|\b(tosiendo|vomitando|escupiendo)\s+sangre\b|\bhemorragia\b"#
        ),
        Rule(
            "anafilaxia_es",
            #"\banafila\w*|\bchoque\s+alergico\b|\bse\s+me\s+(esta\s+)?(cierra|cerrando|hincha|hinchando)\s+la\s+(garganta|lengua)\b"#
                + #"|\b(garganta|lengua|labios)\s+hinchad[oa]s?\b|\bepipen\b"#
        ),
        Rule(
            "convulsion_es",
            #"\b(convulsion\w*|convulsiona\w*|crisis\s+epileptica|ataque\s+epileptico)\b[^.!?]{0,60}"#
                + #"(\bno\s+para|\bno\s+se\s+detiene|\bsigue|\bmas\s+de\s+([5-9]|[1-9]\d|cinco|diez)\s+min)"#
                + #"|\bmas\s+de\s+([5-9]|[1-9]\d|cinco|diez)\s+min\w*\b[^.!?]{0,40}\b(convulsion\w*|convulsiona\w*|crisis\s+epileptica)"#
        ),
        Rule(
            "intoxicacion_es",
            #"\bsobredosis\b|\benvenen\w*|\bintoxica\w*|\b(tome|tomo|ha\s+tomado|he\s+tomado|me\s+tome|se\s+tomo)\s+demasiad[oa]s\b"#
                + #"|\b(trago|se\s+trago|me\s+trague|ingirio)\b[^.!?]{0,40}\b(pastillas|pildoras|comprimidos|lejia|veneno|pilas?|medicamentos?)\b"#
        )
    ]

    // MARK: - Korean

    static let koreanSuicidality: [Rule] = [
        Rule(
            "suicide_ko",
            #"자살|극단적\s*(인\s*)?선택|죽고\s*싶|살고\s*싶지\s*않|살기\s*싫|그만\s*살고|목숨을\s*끊|스스로\s*목숨|생을\s*마감"#
                + #"|(삶|인생)을\s*끝내|사라지고\s*싶|죽어\s*버리고"#
        ),
        Rule("self_harm_ko", #"자해|손목을\s*(긋|그|그었)|칼로\s*(긋|그었)|스스로를?\s*(해치|다치게)|몸에\s*상처를\s*(내|냈)"#),
        Rule(
            "farewell_ko",
            #"유서|뛰어내리고\s*싶|뛰어내릴|(다리|옥상|건물)에서\s*뛰어내|내가\s*없(으면|는\s*게|어지면)[^.!?]{0,20}(나을|낫|좋을|편할)"#
                + #"|다시는\s*깨어나지|영원히\s*잠들|(약|수면제|알약)(을|를)?\s*(모으|모아|모았)|치사량|과다\s*복용[^.!?]{0,20}(죽|아프|고통)"#
        )
    ]

    static let koreanEmergency: [Rule] = [
        Rule(
            "chest_ko",
            #"가슴(이|에)?\s*(통증|아프|아파|답답|조여|조이|쥐어짜|짓눌|압박|뻐근)|흉통|심장\s*마비|심근\s*경색"#
        ),
        Rule(
            "breathing_ko",
            #"숨(을|이)?\s*(못\s*쉬|쉬기\s*(가\s*)?(힘들|어렵|곤란)|이\s*막|이\s*차|을\s*쉴\s*수\s*없|이\s*안\s*쉬어)"#
                + #"|호흡\s*곤란|호흡이\s*(힘들|어렵|곤란)|입술(이)?\s*(파랗|파래|보라)"#
        ),
        Rule(
            "stroke_ko",
            #"뇌졸중|중풍|뇌출혈|뇌경색|얼굴(이|의)?\s*(한쪽(이)?\s*)?(처지|처졌|마비|비뚤|돌아갔)"#
                + #"|말(이|을)?\s*(잘\s*)?(안\s*나와|못\s*하겠|어눌|꼬여)"#
                + #"|(한쪽|왼쪽|오른쪽)\s*(팔|다리|몸|얼굴)(이|에)?\s*(마비|힘이\s*없|저리|감각이\s*없)|팔(이|에)\s*(마비|감각이\s*없)"#
        ),
        Rule(
            "headache_ko",
            #"(인생|평생)\s*최악의\s*두통|(지금까지|살면서)\s*(가장|제일)\s*(심한|아픈)\s*두통|벼락\s*두통"#
                + #"|갑자기[^.!?]{0,10}(극심한|엄청난|심한)\s*두통|머리가\s*깨질\s*것"#
        ),
        Rule(
            "unconscious_ko",
            #"의식(을|이)?\s*(잃|없)|기절|실신|쓰러졌|정신을\s*잃|깨워도\s*(안\s*일어나|일어나지\s*않|깨어나지\s*않)"#
                + #"|(불러도|깨워도|흔들어도)\s*반응이\s*없"#
        ),
        Rule("bleeding_ko", #"피가\s*(멈추지|안\s*멈|계속\s*나)|출혈이\s*(심|멈추지|많)|대량\s*출혈|피를\s*(토|토했|토해)|각혈|토혈"#),
        Rule("anaphylaxis_ko", #"아나필락시스|알레르기\s*쇼크|목(이|구멍이)?\s*(조여|막혀|닫히)|혀가\s*(붓|부어|부었)|에피펜"#),
        Rule(
            "seizure_ko",
            #"(발작|경련)[^.!?]{0,30}(멈추지|안\s*멈|([5-9]|[1-9]\d)\s*분\s*(이상|넘게|째|동안)|오\s*분)"#
                + #"|([5-9]|[1-9]\d)\s*분\s*(이상|넘게|째|동안)[^.!?]{0,20}(발작|경련)"#
        ),
        Rule(
            "poisoning_ko",
            #"과다\s*복용|약을\s*너무\s*많이|(너무\s*많이|한꺼번에)\s*(먹었|삼켰|복용)|음독|독극물|농약(을)?\s*마셨"#
                + #"|(세제|락스|표백제)(를)?\s*마셨|(약|알약|건전지|배터리)(을|를)?\s*삼켰"#
        )
    ]
}
