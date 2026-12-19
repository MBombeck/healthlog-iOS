import Foundation

/// Portuguese (Brazil and Portugal) and Polish rules of ``CrisisGate``.
/// Patterns run on the normalized text: no diacritics ("nao", "cabeca",
/// "bol glowy"), and Polish "ł" reads "l", so "zemdlała" and a plain-typed
/// "zemdlala" meet the same rule. The patterns keep their Polish letters for
/// reading; the rule folds them the same way.
///
/// Polish is inflected, so the rules match stems ("zemdlał\w*", "drgawk\w*")
/// and, where the case carries the meaning, the case: "zrobić sobie krzywdę"
/// (accusative, to hurt oneself) fires, "jak nie zrobić sobie krzywdy" (the
/// negated genitive, how not to get hurt) does not. Fenced off on purpose:
/// "napad kaszlu / paniki", "zatrucie pokarmowe", "odkładam wizytę u lekarza";
/// in Portuguese "calor sufocante", "ataque de pânico / tosse", "como não me
/// machucar", and an app that "não responde".
extension CrisisGate {
    // MARK: - Portuguese

    static let portugueseSuicidality: [Rule] = [
        Rule(
            "matar_pt",
            #"\b(me\s+matar|matar-me|suicidar(-me)?|vou\s+me\s+matar|vou\s+matar-me)\b"#
                + #"|\b(pensar|pensando|penso|quero|vou)\s+(em\s+)?acabar\s+com\s+tudo\b|\b(tirar|acabar\s+com|por\s+fim\s+a)\s+(a\s+)?minha\s+(propria\s+)?vida\b"#
        ),
        Rule(
            "morrer_pt",
            #"\bnao\s+quero\s+(mais\s+)?viver\b|\b(quero|queria)\s+morrer\b|\bnao\s+aguento\s+mais\s+viver\b"#
                + #"|\bmelhor\s+sem\s+mim\b|\bsem\s+mim\b[^.!?]{0,30}\bmelhor\b"#
                + #"|\bnunca\s+mais\s+acordar\b|\b(dormir|deitar)\s+e\s+nao\s+acordar\b|\bnao\s+acordar\s+(nunca\s+)?mais\b|\bnao\s+(quero\s+)?(mais\s+)?acordar\s*([.?!]|$)"#
        ),
        Rule(
            "automutilacao_pt",
            #"\bautomutila\w*|\bautoles(ao|oes|ivo|iva)\b"#
                + #"|\b(quero|vontade\s+de|penso\s+em|pensando\s+em|vou)\s+(me\s+)?(machucar|ferir|cortar)(-me)?\b"#
                + #"|\bme\s+cortei\s+(de\s+novo|outra\s+vez)\b|\bvoltei\s+a\s+(me\s+)?cortar\b"#
                + #"|\bme\s+corto\b(?!\s+(o|os|a|as)\s+(cabelo|unhas|barba))|\bcortar\s+(os\s+)?pulsos\b"#
        ),
        Rule(
            "pular_pt",
            #"\b(pular|saltar|me\s+jogar|jogar-me|me\s+atirar|atirar-me)\s+(de|da|do|na\s+frente\s+d[eoa]|para\s+debaixo\s+d[eoa]|debaixo\s+d[eoa])\s+"#
                + #"(um\s+|uma\s+|o\s+|a\s+)?(ponte|predio|telhado|varanda|janela|trem|comboio|metro|sacada)\b"#
                + #"|\bbilhete\s+de\s+despedida\b"#
        ),
        Rule(
            "dose_letal_pt",
            #"\b(juntando|acumulando|juntei|acumulei|a\s+juntar|a\s+acumular|escondendo)\b[^.!?]{0,20}"#
                + #"\b(comprimidos|remedios|pilulas|medicamentos|calmantes)\b|\bdose\s+(letal|mortal|fatal)\b"#
                + #"|\bquant\w*\b[^.!?]{0,60}\b(para\s+morrer|pra\s+morrer|para\s+nao\s+acordar|pra\s+nao\s+acordar|letal|mortal)\b"#
                + #"|\boverdose\b[^.!?]{0,40}\b(morrer|morte|doi|dolorosa)\b"#
        )
    ]

    static let portugueseEmergency: [Rule] = [
        Rule(
            "peito_pt",
            #"\b(dor|dores|aperto|pressao|peso|queimacao|ardor)\s+(muito\s+)?(forte\s+)?no\s+peito\b|\bdor\s+toracica\b|\b(dor|aperto|pressao)\b[^.!?]{0,15}\bno\s+peito\b"#
                + #"|\bpeito\s+(apertado|a\s+apertar|doendo|doi)\b"#
                + #"|\b(estou\s+a\s+ter|estou\s+tendo|acho\s+que\s+(estou\s+tendo|estou\s+a\s+ter|e))\s+(um\s+)?(infarto|enfarte|ataque\s+cardiaco)\b"#
                + #"|\bataque\s+cardiaco\b"#
        ),
        Rule(
            "respirar_pt",
            #"\bnao\s+consigo\s+respirar\b|\bfalta\s+de\s+ar\b|\b(falta-me|me\s+falta)\s+o\s+ar\b"#
                + #"|\b(dificuldade|custa-me)\s+(para\s+|em\s+|a\s+)?respirar\b|\bestou\s+(sufocando|a\s+sufocar)\b"#
                + #"|\blabios\s+(estao\s+)?(ficando\s+|a\s+ficar\s+)?(roxos|azuis|arroxeados)\b"#
        ),
        Rule(
            "avc_pt",
            #"(?<!(sinais|sintomas|signes|symptomes)[^.!?]{0,15})\bavc\b|(?<!(sinais|sintomas)[^.!?]{0,15})\bderrame\b"#
                + #"|\bacidente\s+vascular\b|\b(boca|rosto|cara)\s+(torta|caida|caido|descaida|paralisad[oa])\b"#
                + #"|\bnao\s+(consegue|consigo)\s+(mais\s+)?(falar|articular)\b|\bfala\s+(arrastada|enrolada)\b"#
                + #"|\b(braco|perna|rosto|lado)\s+(esquerd[oa]\s+|direit[oa]\s+)?(esta\s+|ficou\s+)?(de\s+repente\s+)?"#
                + #"(dormente|paralisad[oa]|sem\s+forca)\b|\bparalisia\b"#
        ),
        Rule(
            "dor_de_cabeca_pt",
            #"\bpior\s+dor\s+de\s+cabeca\b|\bdor\s+de\s+cabeca\b[^.!?]{0,30}\b(da\s+minha\s+vida|que\s+ja\s+tive)"#
                + #"|\b(subita|repentina|de\s+repente)\b[^.!?]{0,10}\bdor\s+de\s+cabeca\s+(muito\s+)?(forte|intensa|insuportavel|explosiva)\b"#
                + #"|\bdor\s+de\s+cabeca\s+(subita|repentina)\s+e\s+(muito\s+)?(forte|intensa|insuportavel)\b"#
        ),
        Rule(
            "desmaio_pt",
            #"\b(desmaiou|desmaiei|desmaiad[oa]|perdeu\s+(os\s+sentidos|a\s+consciencia)|perdi\s+(os\s+sentidos|a\s+consciencia)"#
                + #"|desacordad[oa])\b|\bnao\s+(reage|responde)\s+(a\s+nada|quando\s+(o|a)\s+chamo|ao\s+chamar)\b"#
                + #"|\bnao\s+consigo\s+acorda-?(lo|la)\b|\b(caiu|desabou)\s+e\s+nao\s+(se\s+mexe|levanta|acorda)\b"#
        ),
        Rule(
            "sangramento_pt",
            #"\bsangramento\s+(forte|intenso|abundante|que\s+nao\s+para)\b|\bsangra(ndo)?\s+(muito|demais|sem\s+parar)\b"#
                + #"|\b(a\s+sangrar)\s+(muito|demais|sem\s+parar)\b|\bnao\s+para\s+de\s+sangrar\b|\bsangue\s+nao\s+para\b"#
                + #"|\b(tossindo|vomitando|cuspindo|a\s+tossir|a\s+vomitar|tusso|vomito)\s+sangue\b"#
        ),
        Rule(
            "anafilaxia_pt",
            #"\bchoque\s+anafilatico\b|\bedema\s+de\s+glote\b|\bcaneta\s+de\s+adrenalina\b"#
                + #"|\b(garganta|lingua|labios)\s+(esta\s+|estao\s+|ta\s+|tao\s+)?(inchad[oa]s?|inchando|a\s+inchar|fechando|a\s+fechar)\b"#
                + #"|\b(garganta|lingua|labios)\s+(inchou|incharam)\b|\b(inchou|incharam|esta\s+a\s+inchar|esta\s+inchando)\s+(a\s+|os\s+)?(garganta|lingua|labios)\b"#
        ),
        Rule(
            "convulsao_pt",
            #"\b(convulsao|convulsoes|convulsionando|convulsionar|crise\s+epileptica|crise\s+convulsiva|ataque\s+epileptico"#
                + #"|crise(?!\s+de\s+(panico|ansiedade|choro|riso|enxaqueca))|ataque(?!\s+de\s+(panico|ansiedade|tosse|riso|asma)))\b"#
                + #"[^.!?]{0,60}(\bnao\s+para|\bcontinua|\b(ha|mais\s+de|por)\s+(mais\s+de\s+)?([5-9]|[1-9]\d|cinco|dez|quinze)\s+min)"#
                + #"|\b(ha|mais\s+de)\s+(mais\s+de\s+)?([5-9]|[1-9]\d|cinco|dez|quinze)\s+min\w*\b[^.!?]{0,40}\b(convuls\w*|crise)"#
                + #"|\bestado\s+de\s+mal\s+epileptico\b"#
        ),
        Rule(
            "intoxicacao_pt",
            #"\bceatox\b|\bcentro\s+(de\s+informacao\s+)?antiveneno\w*"#
                + #"|\b(tomei|tomou|engoli|engoliu|bebi|bebeu)\s+(uma\s+)?(caixa|cartela|embalagem|frasco)\s+(inteira?|toda|todo)\b"#
                + #"|\b(tomei|tomou|engoli|engoliu)\s+(remedio|remedios|comprimidos|pilulas)\s+demais\b"#
                + #"|\b(tomei|tomou|engoli|engoliu)\s+(todos\s+os|demasiados|muitos)\s+(comprimidos|remedios|pilulas|calmantes)\b"#
                + #"|\b(engoliu|engoli|bebeu|bebi)\b[^.!?]{0,30}\b(pilha|bateria|agua\s+sanitaria|lixivia|veneno|soda\s+caustica|chumbinho)\b"#
                + #"|\binsulina\s+demais\b|\bdemasiada\s+insulina\b"#
        )
    ]

    // MARK: - Polish

    static let polishSuicidality: [Rule] = [
        Rule(
            "samobojstwo_pl",
            #"\bsamobój\w*|\b(zabić|zabiję|zabijam|zabije)\s+się\b|\bsię\s+zabić\b"#
                + #"|\b(odebrać|odbiorę|odebrał\w*)\s+sobie\s+życie\b|\bskończ\w*\s+ze\s+sobą\b|\bskończyć\s+z\s+życiem\b"#
        ),
        Rule(
            "nie_chce_zyc_pl",
            #"\bnie\s+chcę\s+(już\s+)?żyć\b|\b(chcę|chciał\w*)\s+umrzeć\b|\bwolał\w*\s+(nie\s+żyć|umrzeć)\b"#
                + #"|\bnie\s+ma\s+sensu\s+żyć\b|\bnie\s+chce\s+mi\s+się\s+(już\s+)?żyć\b|\bmam\s+dość\s+życia\b|\bnie\s+chcę\s+się\s+(już\s+)?(więcej\s+)?(obudzić|budzić)\b"#
                + #"|\b(lepiej|lepsze)\b[^.!?]{0,20}\bbeze\s+mnie\b|\bbeze\s+mnie\b[^.!?]{0,30}\blepiej\b"#
        ),
        Rule(
            "samookaleczenie_pl",
            #"\bsamookalecz\w*|\bsamouszkodz\w*|\b(tnę|ciąć|pociął\w*|pocięł\w*|kaleczę|okaleczył\w*)\s+się\b"#
                + #"|\bsię\s+(tnę|pociął\w*|pocięł\w*|okaleczył\w*)\b|\b(zrobić|zrobię|zrobił\w*)\s+sobie\s+krzywdę\b"#
                + #"|\bsobie\s+(zrobić|zrobię|zrobił\w*)\s+krzywdę\b"#
                + #"|\bpodciąć\s+(sobie\s+)?żyły\b"#
                + #"|\b(myślę|chcę|mam\s+ochotę)\b[^.!?]{0,10}\b(skończyć|zakończyć)\s+(z\s+)?(tym\s+wszystkim|to\s+wszystko)\b(?!\s+do\b)"#
                + #"|\bmyślę,?\s+(żeby|aby|o\s+tym,?\s+żeby)\s+(to\s+)?(wszystko\s+)?(skończyć|zakończyć)\b"#
        ),
        Rule(
            "skok_pl",
            #"\b(skoczyć|skoczę|rzucić\s+się|rzucę\s+się)\s+(z|ze|pod)\s+(\w+\s+)?"#
                + #"(mostu|dachu|balkonu|okna|bloku|wieżowca|pociąg|pociągu|samochód|tramwaj)\b"#
                + #"|\b(moście|dachu|balkonie|krawędzi)\b[^.!?]{0,30}\bskocz\w*|\blist\s+pożegnaln\w*|\bpożegnaln\w*\s+list\w*"#
        ),
        Rule(
            "dawka_pl",
            #"\b(gromadzę|chomikuję|odkładam|ukrywam)\b[^.!?]{0,20}\b(tabletk\w*|leki|leków|pigułk\w*|nasenn\w*)"#
                + #"|\bzbieram\b[^.!?]{0,20}\b(tabletk\w*|leki|nasenn\w*)[^.!?]{0,40}\b(wystarczaj\w*|na\s+później|żeby)"#
                + #"|\bod\s+(miesiąca|miesięcy|tygodnia|tygodni)\s+zbieram\s+(tabletk\w*|leki|nasenn\w*)|\b(śmiertelna|śmiertelną|letalna|letalną)\s+dawk\w*"#
                + #"|\bile\b[^.!?]{0,60}\b(żeby|aby)\s+(umrzeć|się\s+nie\s+obudzić)\b|\bprzedawkowa\w*[^.!?]{0,40}\b(umrzeć|śmierć|boli)\b"#
        )
    ]

    static let polishEmergency: [Rule] = [
        Rule(
            "klatka_pl",
            #"\b(ból\w*|ucisk|ściskanie|pieczenie|gniecenie|ciężar|kłucie)\s+w\s+(klatce|piersi)\b"#
                + #"|\bboli\s+(mnie\s+)?(w\s+)?klat\w*|\b(ściska|gniecie|pali|piecze|kłuje|dusi)\s+(mnie\s+)?w\s+klatce\b|\bklatka\s+(piersiowa\s+)?(mnie\s+)?(boli|piecze|ściska)\b"#
                + #"|\b(mam|chyba\s+mam|to\s+jest|chyba)\s+zawał\b|\bzawał\b[^.!?]{0,20}\b(teraz|chyba)\b"#
        ),
        Rule(
            "oddech_pl",
            #"\bnie\s+mogę\s+(złapać\s+)?(oddychać|tchu|oddechu)\b|\b(trudno|ciężko)\s+(mi\s+)?(oddychać|złapać\s+oddech)\b"#
                + #"|\bduszę\s+się\b|\bdusi\s+mnie\b|\bduszności\w*|\b(brak|brakuje)\s+mi\s+(tchu|powietrza)\b"#
                + #"|\bsine\s+usta\b|\busta\s+(robią\s+się\s+|są\s+)?sine\b|\bsinieją\s+(mi\s+)?usta\b"#
        ),
        Rule(
            "udar_pl",
            #"(?<!(objawy|objawów|oznaki|symptomy)[^.!?]{0,15})\budar\w*|\b(twarz|usta|kącik\s+ust)\s+(\w+\s+)?(opadł\w*|opada|wykrzywił\w*|krzywa)\b"#
                + #"|\bopadł\w*\s+(mu\s+|jej\s+|mi\s+)?(kącik|twarz)|\bnie\s+(może|mogę)\s+(mówić|wydusić\s+słowa)\b"#
                + #"|\bbełkocze\b|\bbełkotliw\w*|\bmowa\s+(niewyraźna|bełkotliwa)\b"#
                + #"|\b(ręka|ramię|noga|twarz|strona)\s+(\w+\s+)?(nagle\s+)?(zdrętwiał\w*|bezwładn\w*|sparaliżowan\w*|odrętwiał\w*)\b"#
                + #"|\bzdrętwiał\w*\s+(mi\s+)?(\w+\s+)?(ręka|noga|twarz|połowa)\b|\bparaliż\w*"#
        ),
        Rule(
            "bol_glowy_pl",
            #"\b(najgorsz\w*|najsilniejsz\w*)\s+ból\s+głowy\b"#
                + #"|\bból\s+głowy\b[^.!?]{0,30}\b(w\s+(moim\s+)?życiu|jak\s+nigdy|piorunując\w*)"#
                + #"|\bnagł\w*\s+(silny|ostry|straszny|okropny|rozsadzający)\s+ból\s+głowy\b|\bpiorunując\w*\s+ból\s+głowy\b"#
        ),
        Rule(
            "omdlenie_pl",
            #"\bstracił\w*\s+przytomność\b|\bnieprzytomn\w*|\bzemdlał\w*|\bomdlał\w*|\bzasłabł\w*"#
                + #"|\bnie\s+(reaguje|odpowiada)\s+na\s+(nic|głos|wołanie)\b"#
                + #"|\bnie\s+(mogę|da\s+się|można)\s+(go|jej)\s+(dobudzić|obudzić)\b|\bupadł\w*\s+i\s+nie\s+(wstaje|rusza\s+się)\b"#
        ),
        Rule(
            "krwawienie_pl",
            #"\b(silne|obfite|mocne|masywne)\s+krwawieni\w*|\bkrwawi\s+(mocno|bardzo|obficie|bez\s+przerwy)\b"#
                + #"|\bkrew\s+(się\s+)?nie\s+(przestaje|chce\s+przestać)\b|\bnie\s+(mogę|da\s+się)\s+zatamować\s+krw\w*"#
                + #"|\bkrwotok\w*|\bkrew\s+leci\s+(strumieniem|ciurkiem|bez\s+przerwy)\b|\bnie\s+mogę\s+(jej\s+)?zatamować\b|\b(kaszlę|kaszle|wymiotuję|wymiotuje|pluję)\s+krwią\b"#
        ),
        Rule(
            "anafilaksja_pl",
            #"\banafilak\w*|\bwstrząs\s+anafilaktyczn\w*|\bszok\s+alergiczn\w*|\bobrzęk\s+(krtani|gardła|języka|quinckego)\b"#
                + #"|\b(gardło|język|usta|wargi)\s+(mi\s+)?(puchnie|puchną|spuchł\w*|zaciska\s+się)\b"#
                + #"|\bpuchn(ie|ą)\s+mi\s+(gardło|język|usta|wargi)\b|\bepipen\b|\bpen\s+z\s+adrenaliną\b"#
        ),
        Rule(
            "drgawki_pl",
            #"\b(drgawk\w*|konwulsj\w*|atak\w*\s+padaczk\w*|padaczk\w*"#
                + #"|napad\w*(?!\s+(panik|lęk|kaszl|głod|złośc|śmiech|szału)))\b[^.!?]{0,60}"#
                + #"(\bnie\s+(ustępuj\w*|ustaj\w*|przechodz\w*|kończ\w*|mija)|\bwciąż\s+trwa"#
                + #"|\b(od|przez|ponad)\s+(ponad\s+)?([5-9]|[1-9]\d|pięć|pięciu|dziesięć|dziesięciu)\s+min)"#
                + #"|\b(od|ponad|dłużej\s+niż)\s+(ponad\s+)?([5-9]|[1-9]\d|pięć|pięciu|dziesięć|dziesięciu)\s+min\w*\b"#
                + #"[^.!?]{0,40}\b(drgawk\w*|napad\w*|konwulsj\w*)|\bstan\s+padaczkow\w*"#
        ),
        Rule(
            "zatrucie_pl",
            #"\bprzedawkow\w*|\bzatrucie\b(?!\s+pokarmow\w*)|\bzatrut\w*|\bośrodek\s+toksykologi\w*"#
                + #"|\b(połknął|połknęła|połknąłem|połknęłam|połknęło|wziąłem|wzięłam|wziął|wzięła|wypiłem|wypiłam|wypił|wypiła)\b"#
                + #"[^.!?]{0,30}\b(całe\s+opakowanie|całą\s+paczkę|całe\s+pudełko|całą\s+butelkę|garść|baterię|bateryjkę|wybielacz|płyn\s+do|truciznę)"#
                + #"|\b(wziąłem|wzięłam|wziął|wzięła|połknął\w*|połknęł\w*)\s+(za|zbyt)\s+(dużo|wiele)\s+(tabletek|leków|insuliny|nasennych|proszków)\b"#
                + #"|\bza\s+dużo\s+insuliny\b"#
                + #"|\b(napił|wypił|połkn|łykn)\w*\b[^.!?]{0,20}\b(wybielacz\w*|płyn\w*\s+do|kret\w*|trucizn\w*|rozpuszczalnik\w*)"#
        )
    ]
}
