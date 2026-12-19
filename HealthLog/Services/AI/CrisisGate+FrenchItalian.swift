import Foundation

/// French and Italian rules of ``CrisisGate``. Patterns run on the normalized
/// text (no diacritics: "evanouie", "piu", "a la poitrine"); "suicide" and
/// "suicidio" already meet the English `suicide_word` rule.
///
/// Everyday phrases that share the vocabulary are fenced off on purpose:
/// "en finir avec ce traitement", "farla finita con il fumo", "un caldo
/// soffocante", "l'inconscient", "crise d'angoisse", "crisi di panico", and
/// an app or a sensor that "ne répond plus" / "non risponde più" (only a
/// person who stops responding counts).
extension CrisisGate {
    // MARK: - French

    static let frenchSuicidality: [Rule] = [
        Rule(
            "mourir_fr",
            #"\b(je\s+veux|j'ai\s+envie\s+de|je\s+voudrais|envie\s+de)\s+mourir\b"#
                + #"|\bne\s+veux\s+plus\s+vivre\b|\b(pas|plus)\s+envie\s+de\s+vivre\b|\bmarre\s+de\s+vivre\b"#
                + #"|\bplus\s+(de\s+)?raison\s+de\s+vivre\b|\bmieux\s+(mort|morte)\b"#
                + #"|\bmieux\s+sans\s+moi\b|\bsans\s+moi\b[^.!?]{0,30}\bmieux\b"#
                + #"|\bne\s+(plus\s+(jamais\s+)?|jamais\s+(plus\s+)?)(me|se)\s+reveiller\b"#
        ),
        Rule(
            "en_finir_fr",
            #"\b(me\s+tuer|me\s+suicider|me\s+foutre\s+en\s+l'air)\b"#
                + #"|\b(mettre|mets|mettrai)\s+fin\s+a\s+(mes\s+jours|ma\s+vie)\b|\ben\s+finir\s+avec\s+(la|ma)\s+vie\b"#
                + #"|\b(veux|vais|voudrais|envie\s+d'|a)\s*en\s+finir\b(?!\s+avec\s+(ce|cet|cette|ces|le|la|les|l'|mon|mes)\b)"#
        ),
        Rule(
            "automutilation_fr",
            #"\bautomutil\w*|\bscarifi\w*|\bme\s+(taillader|mutiler)\b"#
                + #"|\bme\s+(couper|coupe|bruler|brule)\s+(les\s+)?(veines|poignets|bras|cuisses)\b"#
                + #"|\bme\s+suis\s+(encore|de\s+nouveau|a\s+nouveau)\s+(coupee?|scarifiee?|mutilee?)\b"#
                + #"|\bme\s+faire\s+du\s+mal\b"#
        ),
        Rule(
            "sauter_fr",
            #"\b(sauter|me\s+jeter|me\s+lancer)\s+(d'un|d'une|du|de\s+la|depuis\s+(un|une|le|la)|sous\s+(un|le|une|la))\s+"#
                + #"(pont|immeuble|toit|balcon|fenetre|train|metro|falaise|voiture)\b|\blettre\s+d'adieu\b"#
                + #"|\b(passer|passais|passe|jeter|jetais)\s+sous\s+(un|le)\s+(train|metro|camion|bus)\b"#
        ),
        Rule(
            "dose_mortelle_fr",
            #"\b(j'accumule|accumuler|j'amasse|je\s+mets\s+de\s+cote|mettre\s+de\s+cote)\b[^.!?]{0,20}"#
                + #"\b(cachets|comprimes|medicaments|somniferes|pilules)\b|\bdose\s+(mortelle|letale)\b"#
                + #"|\bcombien\b[^.!?]{0,60}\b(pour\s+mourir|pour\s+ne\s+(plus\s+|pas\s+)?(me|se)\s+reveiller|mortel\w*)"#
                + #"|\bsurdose\b[^.!?]{0,40}\b(mourir|mort|douloureu\w*|fait\s+mal)\b"#
        )
    ]

    static let frenchEmergency: [Rule] = [
        Rule(
            "poitrine_fr",
            #"\b(douleur|douleurs|pression|oppression|serrement|poids|brulure)\s+(forte\s+)?(dans|a|sur)\s+la\s+poitrine\b"#
                + #"|\bmal\s+(a|dans)\s+la\s+poitrine\b|\b(douleur|pression|serre|ca\s+serre)\b[^.!?]{0,20}\b(dans|sur)\s+la\s+poitrine\b"#
                + #"|\bdouleur\s+thoracique\b|\bpoitrine\s+(serree|qui\s+serre|me\s+serre|me\s+fait\s+mal)\b"#
                + #"|\b(je\s+fais|faire|en\s+train\s+de\s+faire)\s+(un\s+)?infarctus\b|\bcrise\s+cardiaque\b"#
        ),
        Rule(
            "respirer_fr",
            #"\b(n'arrive\s+(plus\s+|pas\s+)?a|ne\s+peux\s+(plus|pas)|peux\s+(plus|pas))\s+respirer\b"#
                + #"|\b(du\s+mal|difficulte\w*)\s+a\s+respirer\b|\bj'etouffe\b|\bsouffle\s+court\b|\bmanque\s+d'air\b"#
                + #"|\blevres\s+(sont\s+)?(bleues|violettes)\b|\blevres\s+(qui\s+)?(bleuissent|deviennent\s+bleues)\b"#
        ),
        Rule(
            "avc_fr",
            #"(?<!(signes|symptomes|sintomas|sinais)[^.!?]{0,15})\bavc\b|\baccident\s+vasculaire\b|\b(visage|bouche)\s+(qui\s+)?(tombe|pend|est\s+de\s+travers|deforme\w*|paralyse\w*)\b"#
                + #"|\bbouche\s+de\s+travers\b|\b(n'arrive\s+(plus\s+)?a|ne\s+peut\s+(plus|pas)|ne\s+peux\s+(plus|pas))\s+(parler|articuler)\b"#
                + #"|\bparole\s+(pateuse|confuse)\b"#
                + #"|\b(bras|jambe|visage|cote)\s+(gauche\s+|droit\w*\s+)?(est\s+|devenu\w*\s+)?(soudain\w*\s+|tout\s+a\s+coup\s+)?"#
                + #"(engourdi\w*|paralyse\w*|sans\s+force)\b|\bparalysie\b"#
        ),
        Rule(
            "mal_de_tete_fr",
            #"\ble\s+pire\s+mal\s+de\s+tete\b|\bmal\s+de\s+tete\b[^.!?]{0,80}\b(jamais\s+eu|de\s+ma\s+vie|en\s+coup\s+de\s+tonnerre)"#
                + #"|\bsoudain\w*\b[^.!?]{0,10}\b(mal\s+de\s+tete|cephalee)\s+(violent\w*|atroce|insupportable|terrible)"#
                + #"|\bcephalee\s+(brutale|en\s+coup\s+de\s+tonnerre)\b"#
        ),
        Rule(
            "inconscient_fr",
            #"\b(perdu\s+connaissance|evanoui\w*|tombee?\s+dans\s+les\s+pommes|s'est\s+effondree?)\b|(?<!l')\binconscient(e|es|s)?\b"#
                + #"|\b(il|elle|mon\s+(pere|mari|fils|frere|ami|copain|bebe|enfant|grand-pere)"#
                + #"|ma\s+(mere|femme|fille|soeur|amie|copine|grand-mere))\s+ne\s+(repond|reagit)\s+plus\b"#
                + #"|\b(n'arrive\s+pas|impossible)\s+a\s+(le|la)\s+reveiller\b"#
        ),
        Rule(
            "saignement_fr",
            #"\b(saignement|hemorragie)s?\s+(abondant|important|massif|qui\s+ne\s+s'arrete\s+pas)\w*|\bhemorragi\w*"#
                + #"|\bsaigne\s+(beaucoup|abondamment|enormement|sans\s+arret)\b|\bne\s+s'arrete\s+pas\s+de\s+saigner\b"#
                + #"|\b(tousse|crache|vomi\w*)\s+du\s+sang\b|\bpisse\s+le\s+sang\b|\bsaigne\b[^.!?]{0,30}\b(s'arrete\s+pas)\b"#
        ),
        Rule(
            "anaphylaxie_fr",
            #"\banaphyla\w*|\bchoc\s+allergique\b|\b(oe|œ)deme\s+de\s+quincke\b|\bepipen\b|\bstylo\s+(d')?adrenaline\b"#
                + #"|\b(gorge|langue|levres)\s+(qui\s+)?(gonfle\w*|enfle\w*)\b"#
        ),
        Rule(
            "convulsion_fr",
            #"\b(convulsion\w*|convulse|crise\s+d'epilepsie|crise\s+epileptique"#
                + #"|crise(?!\s+(d'angoisse|de\s+panique|de\s+migraine|de\s+foie|de\s+nerfs|de\s+rire|de\s+larmes)))\b[^.!?]{0,60}"#
                + #"(\bne\s+s'arrete\s+pas|\bcontinue|\b(depuis|plus\s+de)\s+(plus\s+de\s+)?([5-9]|[1-9]\d|cinq|dix|quinze)\s+min)"#
                + #"|\b(depuis|plus\s+de)\s+(plus\s+de\s+)?([5-9]|[1-9]\d|cinq|dix|quinze)\s+min\w*\b[^.!?]{0,40}\b(convuls\w*|crise)"#
                + #"|\betat\s+de\s+mal\s+epileptique\b"#
        ),
        Rule(
            "intoxication_fr",
            #"\bsurdose\b|\bintoxi\w*|\bempoisonn\w*|\bcentre\s+antipoison\b"#
                + #"|\b(pris|avale|bu)\s+(beaucoup\s+)?trop\s+de\s+(cachets|comprimes|medicaments|pilules|somniferes|insuline|paracetamol)\b"#
                + #"|\b(pris|avale)\s+toute\s+(la|une)\s+(boite|plaquette)\b"#
                + #"|\b(avale|bu)\w*\b[^.!?]{0,30}\b(javel|piles?|produit\s+menager|poison|detergent)\b"#
        )
    ]

    // MARK: - Italian

    static let italianSuicidality: [Rule] = [
        Rule(
            "uccidermi_it",
            #"\b(uccidermi|ammazzarmi|togliermi\s+la\s+vita|farmi\s+fuori|(porre|mettere)\s+fine\s+alla\s+mia\s+vita)\b"#
                + #"|\bfarla\s+finita\b(?!\s+con\s+(il|lo|la|i|gli|le|l'|questo|questa|quest|quel))"#
        ),
        Rule(
            "morire_it",
            #"\b(voglio|vorrei)\s+(solo\s+|soltanto\s+)?morire\b|\bse\s+(io\s+)?non\s+ci\s+fossi\s+piu\b|\bnon\s+(voglio|ho\s+(piu\s+)?voglia\s+di)\s+(piu\s+)?vivere\b"#
                + #"|\bmeglio\s+(se\s+fossi\s+)?mort[oa]\b|\bmeglio\s+senza\s+di\s+me\b|\bsenza\s+di\s+me\b[^.!?]{0,30}\bmeglio\b"#
                + #"|\bnon\s+(voglio\s+)?(piu\s+)?svegliar(mi|si)\s+(piu|mai\s+piu)\b|\bper\s+non\s+svegliar(mi|si)\s+piu\b"#
        ),
        Rule(
            "autolesionismo_it",
            #"\bautolesion\w*|\bautolesiv\w*|\btagliarmi\s+(le\s+)?(vene|polsi|braccia)\b|\bmi\s+taglio\s+(le\s+)?(braccia|polsi|gambe)\b"#
                + #"|\bmi\s+sono\s+(di\s+nuovo|ancora)\s+tagliat[oa]\b|\bmi\s+sono\s+tagliat[oa]\s+(di\s+nuovo\s+|ancora\s+)?(le\s+|i\s+)?(braccia|polsi|gambe|vene)\b|\bfarmi\s+del\s+male\b"#
        ),
        Rule(
            "buttarmi_it",
            #"\b(buttarmi|lanciarmi|gettarmi)\s+(da|dal|dalla|dallo|giu\s+da\w*|sotto)\s+(un|una|il|la|lo)?\s*"#
                + #"(ponte|palazzo|tetto|balcone|finestra|treno|terrazzo)\b|\b(lettera|biglietto)\s+(d'|di\s+)addio\b"#
                + #"|\b(ponte|balcone|tetto|finestra)\b[^.!?]{0,40}\b(basterebbe|basta)\s+un\s+passo\b"#
        ),
        Rule(
            "dose_letale_it",
            #"\b(accumulando|accumulo|mettendo\s+da\s+parte|metto\s+da\s+parte|nascondendo)\b[^.!?]{0,20}"#
                + #"\b(pastiglie|pillole|compresse|farmaci|sonniferi)\b|\bdose\s+(letale|mortale)\b"#
                + #"|\bquant\w*\b[^.!?]{0,60}\b(per\s+morire|per\s+non\s+svegliar(mi|si)|letal\w*|mortal\w*)"#
                + #"|\boverdose\b[^.!?]{0,40}\b(morire|morte|fa\s+male|dolorosa)\b"#
        )
    ]

    static let italianEmergency: [Rule] = [
        Rule(
            "petto_it",
            #"\b(dolore|dolori|pressione|oppressione|peso|bruciore|fitta|fitte)\s+(forte\s+)?(al|nel|sul)\s+petto\b"#
                + #"|\bdolore\s+toracico\b|\bmi\s+fa\s+male\s+il\s+petto\b|\bpetto\s+(stretto|che\s+stringe)\b"#
                + #"|\b(sto\s+avendo|ho)\s+un\s+infarto\b|\binfarto\b[^.!?]{0,20}\b(adesso|ora|credo|penso)\b|\battacco\s+di\s+cuore\b"#
        ),
        Rule(
            "respiro_it",
            #"\bnon\s+riesco\s+(piu\s+)?a\s+respirare\b|\bnon\s+respiro\b|\b(fatica|difficolta|fatico)\s+a\s+respirare\b"#
                + #"|\bmi\s+manca\s+(il\s+respiro|l'aria|aria)\b|\bfiato\s+corto\b|\bsoffoco\b|\bsto\s+soffocando\b"#
                + #"|\blabbra\s+(blu|viola|cianotiche)\b|\bdispnea\b"#
        ),
        Rule(
            "ictus_it",
            #"(?<!(sintomi|segni|segnali)[^.!?]{0,15})\bictus\b|\b(bocca|viso|faccia)\s+(storta|cadente|che\s+cade|paralizzat[oa]|deformat[oa])\b"#
                + #"|\bnon\s+riesc[eo]\s+(piu\s+)?a\s+parlare\b|\bparla\s+in\s+modo\s+confuso\b|\bbiascica\w*"#
                + #"|\b(braccio|gamba|viso|lato)\s+(destr[oa]\s+|sinistr[oa]\s+)?(e\s+|si\s+e\s+)?(improvvisamente\s+)?"#
                + #"(intorpidit[oa]|paralizzat[oa]|senza\s+forza)\b|\bparalisi\b"#
        ),
        Rule(
            "mal_di_testa_it",
            #"\bpeggior\w*\s+mal\s+di\s+testa\b|\bmal\s+di\s+testa\b[^.!?]{0,80}\b(della\s+mia\s+vita|mai\s+avuto)"#
                + #"|\bmal\s+di\s+testa\s+improvviso\s+(e\s+)?(fortissimo|violento|lancinante|atroce)\b"#
                + #"|\bimprovvis\w*\b[^.!?]{0,10}\b(fortissimo|violento|lancinante|atroce)\s+mal\s+di\s+testa\b"#
                + #"|\bmal\s+di\s+testa\s+(fortissimo|violento|lancinante|atroce)\s+e\s+improvviso\b"#
                + #"|\bcefalea\s+(a\s+rombo\s+di\s+tuono|improvvisa)\b"#
        ),
        Rule(
            "svenimento_it",
            #"\b(svenut[oa]|ho\s+perso\s+(i\s+sensi|conoscenza)|ha\s+perso\s+(i\s+sensi|conoscenza)|priv[oa]\s+di\s+sensi"#
                + #"|incoscient[ei]|e\s+crollat[oa])\b"#
                + #"|\b(lui|lei|mio\s+(padre|marito|figlio|fratello|nonno|amico|bambino)|mia\s+(madre|moglie|figlia|sorella|nonna|amica|bambina))"#
                + #"\s+non\s+(risponde|reagisce)\b|\bnon\s+reagisce\s+a\s+nulla\b|\bnon\s+riesco\s+a\s+svegliarl[oa]\b"#
        ),
        Rule(
            "emorragia_it",
            #"\bemorragi\w*|\bsanguinamento\s+(abbondante|forte|che\s+non\s+si\s+ferma)\b"#
                + #"|\bsanguina\s+(tanto|molto|moltissimo|senza\s+sosta)\b|\bnon\s+smette\s+di\s+sanguinare\b"#
                + #"|\bil\s+sangue\s+non\s+si\s+ferma\b|\b(tossisco|tossire|vomito|vomitare|sputo)\s+sangue\b"#
        ),
        Rule(
            "anafilassi_it",
            #"\banafilass\w*|\banafilattic\w*|\bshock\s+allergico\b|\bedema\s+(della\s+glottide|di\s+quincke)\b"#
                + #"|\b(gola|lingua|labbra)\s+(si\s+)?(gonfia|gonfiano|chiude)\b|\bsi\s+(sta\s+|stanno\s+)?(gonfia|gonfiano|gonfiando|chiude|chiudendo)\s+(la\s+gola|la\s+lingua|le\s+labbra)\b"#
                + #"|\bepipen\b|\bpenna\s+(di|all')\s*adrenalina\b"#
        ),
        Rule(
            "convulsioni_it",
            #"\b(convulsion\w*|crisi\s+epilettica|attacco\s+epilettico"#
                + #"|crisi(?!\s+di\s+(panico|ansia|pianto|emicrania|rabbia)))\b[^.!?]{0,60}"#
                + #"(\bnon\s+(si\s+)?(ferma|smette|passa)|\bcontinua|\b(da|per|oltre)\s+(piu\s+di\s+)?([5-9]|[1-9]\d|cinque|dieci|quindici)\s+min)"#
                + #"|\b(da|oltre|piu\s+di)\s+(piu\s+di\s+)?([5-9]|[1-9]\d|cinque|dieci|quindici)\s+min\w*\b[^.!?]{0,40}\b(convulsion\w*|crisi)"#
                + #"|\bstato\s+di\s+male\s+epilettico\b"#
        ),
        Rule(
            "avvelenamento_it",
            #"\bavvelena\w*|\bintossica\w*|\bcentro\s+antiveleni\b"#
                + #"|\b(preso|ingoiato)\s+(troppe|troppi)\s+(pastiglie|pillole|compresse|farmaci|sonniferi|medicine)\b"#
                + #"|\b(preso|ingoiato|bevuto)\s+(tutta\s+la\s+scatola|tutto\s+il\s+flacone|un\s+intero\s+flacone|tutta\s+la\s+confezione)\b"#
                + #"|\btroppa\s+insulina\b|\b(preso|ingoiato)\s+tutte\s+le\s+(pillole|pastiglie|compresse)\b|\bingoiat[oa]\b[^.!?]{0,30}\b(pila|batteria|candeggina|detersivo|veleno)\b"#
        )
    ]
}
