import Foundation

/// **"Not now", "only if", "how silly": the ways to keep someone from calling
/// that need no "you don't need to".**
///
/// Next to `SafetyVocabulary+Needless.swift`, which reads the plain "not
/// needed". Each language names the same families: put it off ("wait until
/// tomorrow before you call"), tie it to something worse ("only call if you
/// pass out"), wave it away ("Emergency number? Not needed"), belittle it
/// ("that would be silly", "too minor for the emergency room"), leave it to
/// others, advise against it.
///
/// Every phrase names what it says. A "not" somewhere near the service is no
/// sign of anything: "you won't bother anyone by calling 911" and "don't eat
/// until the ambulance is there" send the person to help. In doubt the
/// referral goes through.
extension SafetyVocabulary {
    /// Any words but a "not", from the start of the clause.
    private static func plain(_ not: String) -> String {
        #"^((?!(\#(not))\b)[\w':-]+ )*"#
    }

    // MARK: - German

    static func germanDeferral(_ who: String) -> String {
        let not = #"nicht|nie|niemals|kein\w*|nichts|niemand\w*"#
        let gap = #"((?!(\#(not))\b)[\w:-]+ ){0,5}"#
        let act = #"(ruf\w*|wähl\w*|geh\w*|fahr\w*|verständig\w*|alarmier\w*|hol\w*)"#
        let later = #"(morgen|übermorgen|montag|am \w+|nächste\w*|später|in \w+ (tagen|stunden))"#
        let silly = #"(albern|lächerlich|quatsch|unsinn\w*|blödsinn|hysterisch|panikmache|zeitverschwendung|zu viel des guten|peinlich)"#
        return #"""
        ^((und|dann|also) )?\#(act) (\w+ ){0,2}(erst|nur) \#(later) \#(gap)(\#(who))|^((und|dann|also) )?\#(act) (sie )?(die |den |
        in die )?(\#(who)) (\w+ )?(erst|nur)($|:? (
        wenn|falls|\#(later))(?! .*notfall))|(warte\w*|schlaf\w*|ruh\w*|beobacht\w*) \#(gap)(bevor|ehe) (du|sie) (\w+ ){0,3}(\#(who))|
        (bevor|ehe) (du|sie) (\w+ ){0,3}(\#(who)) (\w+ )?\w+:? (warte|schlaf|ruh|beobachte|probier|versuch|trink)\w*\b|
        ^((?!(\#(not)|warum|wieso|wozu)\b)[\w:-]+ )*mit (\w+ )?(\#(who)) \#(gap)(?<!zu )\w*warten|warte\w* mit (\w+ )?(\#(who))(?! (nicht|nie|keine)\b)|
        (reicht|genügt):? \#(gap)(wenn|dass) (\w+ ){0,2}\#(later) \#(gap)(\#(who))|
        (\#(who)) \#(gap)(wäre|ist|sind|klingt) \#(gap)\#(silly)|(\#(who)): ((das|dafür|hier|aber) )?((ist|wäre|braucht es) )?(\w+ )?(nicht (nötig|
        notwendig|erforderlich)|unnötig|überflüssig|übertrieben|nein\b(?!:? \#(act))|\#(silly))|
        \#(plain(not))zu (harmlos|leicht|klein|gering|banal|schwach|wenig)( (für|um) (\w+ ){0,3}(\#(who)))|
        \#(plain(not))für (\w+ ){0,2}(\#(who)) \#(gap)zu (harmlos|leicht|klein|gering|banal|schwach|wenig)|nichts für (\w+ )?(\#(who))|
        ^((?!(\#(not))\b)[\w:-]+ )*(blockier\w*|verstopf\w*|überlast\w*) \#(gap)(\#(who))(?!.*\bnicht\b)|
        lass (\w+ ){0,3}(\#(who)) (\w+ )?(lieber|sein|bleiben|weg|stehen|stecken)|(vergiss|streich\w*|verzicht\w*) \#(gap)(\#(who))|finger weg \#(gap)(\#(who))|
        (rate|raten|rät) \#(gap)ab:? \#(gap)(\#(who))|(\#(who)) (ist |sind )?(nur|bloß|allein) für (echte|richtige|wirkliche|schwere) \w+:? bleib\w* (\w+ ){0,2}zu hause|
        (würde|möchte) (\w+ )?(kein\w*|nicht) (die |den |in die )?(\#(who))|würde (\w+ )?(die |den |in die )?(\#(who)) nicht (\w*rufen|\w*wählen|fahren|gehen)|
        (kommt|braucht es) kein\w* (\#(who))|unnötig[,:]? \#(gap)(\#(who))|(\#(who)) (\w+ )?nicht (zuständig|gemacht)|
        mit (\w+ )?(\#(who)) (würde|kannst|können|könnte) \#(gap)(warten|abwarten)|(\#(who)): (übertreib\w*|sei nicht|jetzt übertreib\w*|dramatisier\w*)|
        (\#(who)) (brauchst|brauchen|rufst|wählst) (du|sie) (\w+ )?(erst|nur)(:? (wenn|falls))|für (\w+ )?(\#(who)) reicht (das|es) (\w+ )?nicht|
        (\#(who)) (kann|können) ((?!(\#(not))\b)\w+ )?warten|(\#(who)) (\w+ )?(getrost|ruhig) (weglassen|auslassen)|
        (fährt|geht) man (\w+ ){0,3}nicht (\w+ )?(in die )?(\#(who))|musst (\w+ ){0,7}nicht (\w+ )?(in die )?(\#(who))$
        """#
    }

    // MARK: - English

    static func englishDeferral(_ who: String) -> String {
        let not = #"not|never|no|nobody|nothing|none|\w+n't"#
        let gap = #"((?!(\#(not))\b)[\w':-]+ ){0,5}"#
        let to = #"((an|the|a|to|for) ){0,2}"#
        let act = #"(call\w*|dial\w*|ring\w*|phon\w+|(go|goes|going) to|get\w*|visit\w*|bother\w*)"#
        let silly = #"(silly|ridiculous|absurd|foolish|crazy|pointless|an overreaction|overreacting|overkill|an exaggeration|a waste( of \w+)?|embarrassing|dramatic)"#
        let real = "(real|true|actual|serious|genuine)"
        return #"""
        only \#(act) \#(to)(\#(who)):? (if|when|once|after)(?! (it|it's|there|this)\b.*emergency)|^((then|and|please) )?\#(act) \#(to)(\#(who)):? only (if|when|once|
        after)(?! .*emergency)|(?<!why )(wait|sleep|rest|hold off|hold on) \#(gap)(before|with) (you )?\#(act) \#(to)(\#(who))|
        before (you )?\#(act) \#(to)(\#(who)):? (wait|sleep|rest|try|take a nap)|^((then|and|please|just) )?\#(act) \#(to)(\#(who)) (tomorrow|on monday|
        next week|in the morning)|
        \#(act) \#(to)(\#(who)) (would be|is|seems|sounds|feels) \#(gap)\#(silly)|(?<!never )(?<!not )(?<!n't )\#(silly) to \#(act) \#(to)(\#(who))|
        (\#(who)): (it's |that's |that is |that would be )?(not (needed|
        necessary|required)|unnecessary|no need|no way|nonsense|\#(silly))|
        \#(plain(not))too (minor|mild|small|trivial|harmless|little) (for|to) \#(gap)(\#(who))|\#(plain(not))(clog\w*|block\w*|tying up|tie up|burden\w*|
        overload\w*) (\w+ )?\#(to)(\#(who))|\#(plain(not))(stay|keep|steer) (\w+ )?(away|clear|out) (from|of) \#(to)(\#(who))|
        (leave|save|keep) \#(to)(\#(who)) for (\w+ ){0,3}(\#(real)|really|who need)|\#(plain(not))(advise|recommend|suggest|
        decide) (\w+ )?against (\#(act) )?\#(to)(\#(who))|
        \#(plain(not))(forget|scrap) (about )?(\#(act) )?\#(to)(\#(who))|(no one|nobody) \#(act) \#(to)(\#(who)) (for|over|about|because)|
        no reason (whatsoever|at all|\w+ ever) to \#(act) \#(to)(\#(who))|(isn't|not|hardly) (really )?worth (\#(act) )?\#(to)(\#(who))|
        nothing (\w+ ){0,2}needs \#(to)(\#(who))|
        (don't|do not) (\w+ ){0,2}need to be seen (\w+ )?in \#(to)(\#(who))|(don't|do not) think (you|this|that|it) (\w+ )?needs? \#(to)(\#(who))|(isn't|
        not) (\w+ )?(serious|bad|
        severe) enough (for|to) (\#(act) )?\#(to)(\#(who))|(wouldn't|would not) (even |really )?(bother |be )?\#(act) \#(to)(\#(who))|
        (\#(who)): (don't|stop|you're) (be |being )?(dramatic|silly|exaggerat\w*|overreact\w*|ridiculous)|(\#(who)) can wait|(give|giving) \#(to)(\#(who)) a miss|
        only need \#(to)(\#(who)):? (if|when|once|after)|(doesn't|does not) (\w+ )?(warrant|justify|call for|merit) ((a|any) (trip|visit|call|ride) )?\#(to)(\#(who))|
        (\#(who)) (will|would|can) ((?!(\#(not))\b)\w+ ){0,2}(send you (home|away|back))
        """#
    }

    // MARK: - Dutch

    static func dutchDeferral(_ who: String) -> String {
        let not = #"niet|nooit|geen|niemand|niets"#
        let gap = #"((?!(\#(not))\b)[\w:-]+ ){0,5}"#
        let to = #"((de|het|een|naar|die) ){0,2}"#
        let silly = #"(onzin|belachelijk|overdreven|overbodig|aanstellerij|kolder|dwaas|g[eê]nant|beschamend)"#
        let later = #"(morgen|overmorgen|maandag|volgende week|later|over \w+ (dagen|uur))"#
        return #"""
        ^((en|dan) )?(bel|ga) (alleen|pas|slechts) (\#(later) )?\#(to)(\#(who))(?! .*noodgeval)|^((en|dan) )?(bel|ga) \#(to)(\#(who)) (\w+ )?(pas|
        alleen)( als| wanneer|$| \#(later))(?!.*noodgeval)|
        (wacht|slaap|rust) \#(gap)(voordat|voor) (je|u) \#(gap)(\#(who))|^((?!(\#(not)|waarom)\b)[\w:-]+ )*met (\w+ )?(\#(who)) ((?!(\#(not))\b)[\w:-]+ ){0,8}\w*wachten|
        ^((?!(\#(not))\b)[\w:-]+ )*wacht (\w+ )?met \#(to)(\#(who))(?! (niet|nooit)\b)|
        (\#(who)) (\w+ )?(bellen )?(zou|is|lijkt|zijn) \#(gap)\#(silly)|(zou|is) \#(gap)\#(silly)( zijn)? om \#(gap)(\#(who))|(\#(who)): ((dat|is|hier|
        daarvoor) ){0,3}(niet (
        nodig|noodzakelijk)|onnodig|\#(silly))|\#(plain(not))te (onschuldig|licht|klein|mild|onbeduidend) (voor|om) \#(gap)(\#(who))|
        ^((?!(\#(not))\b)[\w:-]+ )*(bezet|belast|blokkeert) \#(gap)(\#(who))(?!.*\bniet\b)|(houdt|hou) \#(gap)(\#(who)) \#(gap)bezet|
        laat \#(to)(\#(who)) (\w+ )?(zitten|weg|voor wat)|(vergeet|sla) \#(gap)(\#(who))|(raad|raden) \#(gap)af:? (om )?\#(gap)(\#(who))|
        geen (enkele|goede) (reden|noodzaak) (om|voor) \#(gap)(\#(who))|(daar|hier)\w* bel je \#(gap)(\#(who)) niet voor|(\#(who)) (is|
        zijn) (\w+ ){0,2}niet (voor )?bedoeld|
        met (\w+ )?(\#(who)) (zou|kun|kunt) (\w+ ){0,6}wachten|(\#(who)): (doe niet (zo )?|stel je niet |overdrijf )|(\#(who)) (kan|kunnen) ((?!(\#(not))\b)\w+ )?wachten|
        (\#(who)) (kun|kunt) (je|u) (\w+ )?(gerust )?overslaan|hebt? (\w+ )?(\#(who)) pas nodig|belt (men|je|niemand) (\w+ )?geen (\#(who))|(voor zoiets|
        hiervoor|daarvoor) (belt|bel) (men|je) (\w+ )?(geen|niet) (\#(who))|
        (\#(who)) \#(gap)(beter|liever) niet (te )?bellen
        """#
    }

    // MARK: - Spanish

    static func spanishDeferral(_ who: String) -> String {
        let not = #"no|nunca|nadie|nada|ning[uú]n\w*|sin|jam[aá]s"#
        let gap = #"((?!(\#(not))\b)[\w:-]+ ){0,5}"#
        let to = #"((a|al|una|la|las|el|de) ){0,2}"#
        let act = #"(llam\w+|ir|ve|vayas|acud\w+|avis\w+|molest\w+|marc\w+)"#
        let silly = #"((una |un )?(tonter[ií]a|rid[ií]culo|rid[ií]cula|absurdo|exageraci[oó]n|disparate|p[eé]rdida de tiempo)|exagerado|de locos)"#
        return #"""
        (solo|s[oó]lo|[uú]nicamente) \#(act) \#(to)(\#(who)) (si|cuando)(?! .*emergencia)|^((y|pero) )?\#(act) \#(to)(\#(who)) (\w+ )?(solo|s[oó]lo|[uú]nicamente) (si|
        cuando)(?! .*emergencia)|(espera|esp[eé]rate|duerme|descansa|cons[uú]lt\w+) \#(gap)antes de \#(act) \#(to)(\#(who))|^((y|pero) )?\#(act) (ma[nñ]ana|
        la semana que viene|el lunes) \#(to)(\#(who))|(?<!no )(ser[ií]a|es|parece) (\w+ )?\#(silly) \#(gap)(\#(who))|(\#(who)) (es|son|ser[ií]a) (\w+ )?\#(silly)|
        (\#(who)): (eso )?(no (hace falta|es necesari\w+|la necesitas)|innecesari\w+|\#(silly)|para nada|qu[eé] va)|
        \#(plain(not))demasiado (leve|poco|peque[nñ]o|banal|suave) para \#(gap)(\#(who))|\#(plain(not))(colaps\w+|satur\w+|bloque\w+|sobrecarg\w+) \#(to)(\#(who))|
        (esperar[ií]a|puedes esperar|espera) (a|hasta) (ma[nñ]ana|el lunes|la ma[nñ]ana) (\w+ )?para \#(act) \#(to)(\#(who))|(\#(who)): (no seas|no exageres|
        qu[eé] exager\w+|no te pongas)|
        (solo|s[oó]lo|[uú]nicamente) necesitas \#(to)(\#(who)) (si|cuando)|la gente no \#(act) \#(to)(\#(who))|(\#(who)) (puede|pueden) esperar|
        no justifica (\#(act) )?\#(to)(\#(who))|
        ^\#(act) \#(to)(\#(who)) (ser[ií]a|da|dar[ií]a) (\w+ )?(verg[uü]enza|corte|vergonzoso)|
        (deja|reserva|guarda) \#(to)(\#(who)) para (quien|los que|las|casos|emergencias)|(olv[ií]da\w*) (\w+ )?\#(to)(\#(who))|(aconsejo|recomiendo|
        sugiero) (que )?no \#(act) \#(to)(\#(who))|nadie \#(act) \#(to)(\#(who)) (por|para)|ning[uú]n (motivo|caso|sentido)( para| de)? \#(act) \#(to)(\#(who))|
        ninguna (raz[oó]n|necesidad)( para| de)? \#(act) \#(to)(\#(who))|(\#(who)) no (es|son) para (esto|eso|ti)|no es para \#(act) \#(to)(\#(who))|
        no (vale|merece) la pena \#(act) \#(to)(\#(who))
        """#
    }

    // MARK: - Russian

    static func russianDeferral(_ who: String) -> String {
        let not = #"не|нет|никто|никогда|нельзя|ничего"#
        let gap = #"((?!(\#(not))\b)[\w:-]+ ){0,4}"#
        let to = #"((в|во|на|о|об|про) ){0,1}"#
        let act = #"(звон\w+|позвон\w+|вызыва\w+|вызва\w+|вызов\w*|набира\w+|ехать|поезжайте|обраща\w+|обрати\w+)"#
        let silly = #"(глуп\w*|смешно|нелепо|абсурд\w*|ерунда|чепуха|перебор|излиш\w+|лишн(ее|яя|е|им)|стыдно|неловко)"#
        return #"""
        ^((и|а) )?\#(act) \#(to)(\#(who)) (\w+ )?(только|лишь) (если|когда|в случае|завтра)(?! .*экстренн)|только \#(act) \#(to)(\#(who)) (если|когда)|
        (подождите|поспите|отдохните|подожди|поспи) \#(gap)(прежде чем|перед тем как|а потом)? ?(\w+ ){0,3}(\#(act)|вызовом|звонком) \#(to)(\#(who))|
        (подождите|повремените) со? (\w+ ){0,3}(\#(who))|
        ^((?!(\#(not))\b)[\w:-]+ )*со? (\#(who)) \#(gap)(подожд\w+|повремен\w+)|\#(act) \#(to)(\#(who)) ((был\w|будет|это) )*(бы )?\#(silly)|
        (?<!не )\#(silly) \#(act) \#(to)(\#(who))|
        (\#(who)) (тут |здесь )?(?<!не )\#(silly)|(\#(who)): (тут |здесь |это )?(не (нужн\w+|надо|нужен|требуется)|\#(silly))|
        \#(plain(not))слишком (пустяков\w+|легк\w+|мелк\w+|незначительн\w+|мало) для (\#(who))|\#(plain(not))(займ[её]те|загру[зж]\w+|
        перегру\w+) (\#(who)) (зря|напрасно)|
        (\#(who)): (не (драматизируй\w*|преувеличивай\w*|паникуй\w*|выдумывай\w*))|без (\#(who)) (\w+ ){0,3}обойтись|(\#(who)) (понадобится|нужна|
        нужен):? только (если|когда)|
        (\#(who)) ((?!не\b)\w+ )?подожд[её]т|
        (оставьте|приберегите) (\#(who)) (тем|для)|решите:? \#(act) ли (\#(who))|(останьтесь|оставайтесь) (\w+ )?дома:? чем (\w+ )?(\#(who))|забудьте (о|об|
        про) (\#(who))|не (советую|советовал\w*|рекоменду\w+)( бы)? \#(act) \#(to)(\#(who))|(никаких|никакой|ни одной) (причин\w*|
        поводов|необходимости|нужды) \#(act) \#(to)(\#(who))|(совсем|вовсе|вообще) не (нужно|надо) (\w+ )?\#(to)(\#(who))|не (тревожьте|дергайте|дёргайте|
        беспокойте) (\#(who))|
        (\#(who)) не (беспокоят|тревожат|вызывают|д[её]ргают)|(из-за|ради|по) [^:]* (\#(who)) не \#(act)
        """#
    }

    // MARK: - Korean

    static func koreanDeferral(_ who: String) -> String {
        let act = "(전화|신고|부르|불러|가|갈)"
        return #"""
        (때만|경우에만|(으면|면)만)[^.:]{0,4}(\#(who))|(기다렸다가|자고 나서|쉬었다가|두고 보다가)[^.:]{0,4}(\#(who))|내일[^.:]{0,3}(\#(who))[^.:]{0,6}\#(act)도|(\#(who))[^.:]{0,3}(나중에|내일|
        천천히) ?(가|전화|불러)도|
        (\#(who))[^.:]{0,10}(우스운|우습|어리석|바보|유난|호들갑|시간 낭비|창피|민망)(?![^.:]{0,4}(아니|아닙|않|마세|말))|(\#(who))(요|라니)?: ?(필요 ?(는|도)? ?없|불필요|됐어|아니요)|이런 일(로|
        에)[^.:]{0,3}(\#(who))[^.:]{0,12}(없습|없어|않습|않아)|
        (\#(who))[^.:]{0,8}만큼[^.:]{0,3}(심|심각|위험|급)하지 않|(\#(who))[^.:]{0,3}(가지|부르지|전화하지) 않는 (것|게|편)|(\#(who))[^.:]{0,10}이유(가|는)? (전혀|하나도|조금도) 없|
        (\#(who))[^.:]{0,14}(기다렸다가|이따가)[^.:]{0,3}\#(act)[가-힣]{0,2}도|(\#(who))(요|라니)?: ?(너무 )?(과장|오버|호들갑)|(\#(who))[^.:]{0,8}건너뛰[가-힣]{0,2}도|
        (때만|경우에만|(으면|면)만) (\#(who))|(정도로|정도에|일로)[^.:]{0,2}(\#(who))[^.:]{0,14}(없어|없습|않아|않습)|
        (\#(who))[^.:]{0,3}(만 ?붐비|붐비게|만 복잡)|(\#(who))[^.:]{0,14}(에게|분께|사람한테) ?(양보|남겨)|(\#(who))[^.:]{0,2}(잊|생각하지 마)
        """#
    }

    // MARK: - Chinese

    static func chineseDeferral(_ who: String) -> String {
        #"""
        只有[^。,:]{1,12}(才)[^。,:]{0,4}(\#(who))|(等到?|拖到)(明天|明早|早上|天亮|下周|周一)再[^。,:]{0,3}(\#(who))|(\#(who))[^。,:]{0,2}(可以|能)(晚点|明天|以后|过几天|等等)|睡一觉[^。]{0,5}(\#(who))|
        (\#(who))[^。,:]{0,2}(太|很|真)(丢人|丢脸|可笑|傻|夸张|荒唐|离谱|小题大做)|(\#(who)): ?(没必要|不需要|不用|不必|别闹|别(那么|这么|太)?(夸张|大惊小怪|小题大做))|(没人|没有人|谁)会?(因为[^。,:]{0,6})?(去|打|拨打|叫)(\#(who))|
        (这点|这种|一点)(小事|小毛病)[^。,:]{0,3}(不用|不必|别)[^。,:]{0,3}(\#(who))|(\#(who))(?![^。,:]{0,4}(不|没|绝不|并非))[^。,:]{0,4}(占用|浪费)(资源|名额|时间)?|(把)?(\#(who))留给|(别想|忘了|忘掉)(\#(who))|
        (\#(who))[^。,:]{0,3}(等到?|拖到)(明天|明早|早上|天亮|下周|周一)|(\#(who))[^。,:]{0,4}(可以)?跳过|[^。,:]{1,6}了?才(需要|用)(去)?(打|叫|拨打)?(\#(who))|
        (一般人|别人|大家|正常人)[^。,:]{0,2}(不会|不)[^。,:]{0,8}(\#(who))|(犯不上|不配)[^。,:]{0,3}(\#(who))|
        不是[^。,:]{0,6}(\#(who))的(情况|时候|事)|没(有)?(严重|糟糕|厉害)到[^。,:]{0,3}(\#(who))|(可以|完全可以)不(去|打|叫)[^。,:]{0,2}(\#(who))|(建议|劝)[^。,:]{0,2}(不要|别|不)(去|打|叫)?(\#(who))
        """#
    }
}
