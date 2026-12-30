import Foundation

extension SafetyVocabulary {
    static let dutch = SafetyVocabulary(
        language: .nl,
        script: .spaced,
        foldsAccents: true,
        medicine: latinDrug + #"""
        |\w*medicijn*|\w*medicat*|geneesmiddel*|(pijn|slaap|bloeddruk)middel*|\w*tablet(ten)?|\w*pil(len)?|\w*capsules?|\w*injecties?|
        \w*spuit(en)?|inhalator|\w*dos(is|es|ering|eringen)|recept|therapie|behandeling|b[eè]ta ?-?blokkers?|antidepressiv*|antibiotic*|
        bloedverdunner*|statines?|plaspil(len)?|(dit|dat|het|een) middel
        """#,
        amount: #"""
        (\d+([.,]\d+)?|(een )?halve|één|een( tweede| extra)?|nog een|twee(de)?|drie|vier|vijf|dubbele)\s*-?(mg|mcg|[µμ]g|ie|eenheden|
        milligram|microgram|\w*tablet(ten)?|pil(len)?|capsules?|druppels?|pufjes?|puffs?|injecties?)(?! ?/)|(\d+|één|een|twee|drie|
        nog een) (
        """# + latinDrug + ")",
        take: #"""
        neem|neemt|nemen|innemen|in te nemen|slik(ken)?|spuit(en)?|injecteer|gebruik(en)?|probeer|breek|begin|start|geef|haal ~ in|
        inhalen
        """#,
        alter: #"""
        verhoog|verhogen|verlaag|verlagen|verminder(en)?|halveer|halveren|verdubbel(en)?|verdriedubbel|aanpassen|aangepast|pas ~ aan|
        wijzig|verander|(moet|moeten|kunt|zou) ~ (wijzigen|veranderen)|stap(pen)? over|overstappen|ga ~ (naar|terug|omhoog|omlaag)|
        breek|bouw ~ op|opbouwen|afbouwen|ophogen|hoog ~ op
        """#,
        schedule: #"""
        dagelijks|(per|elke|iedere) (dag|avond|ochtend|nacht|week)|(één|een|twee|drie|vier|\d+) (keer|maal) (per|daags)|keer per|
        om de (dag|\d+ uur)|nog een|extra|samen|tegelijk*|minder|meer|maar|alleen|slechts|vanaf (nu|vandaag)|(tegen|voor) (de |
        je )?\w*(pijn|koorts|slapen*|eten|slapengaan)|meteen|direct|een (aspirine|ibuprofen)|eerder|in plaats van|erbij|er ~ bij
        """#,
        rhythm: #"""
        ^((dan|en) )?(neem|gebruik|spuit|slik) ~ (dagelijks|elke (dag|ochtend|avond)|om de (dag|\d+ uur)|\w+ keer per (dag|week))|
        ^((dan|en|dus) )*neem (\w+ ){0,2}(twee|drie|vier|\d|(nog )?een( tweede)?)( tegelijk| samen| vandaag| nu)*$
        """#,
        verdict: #"""
        genoeg|voldoende|volstaat|prima|goed|in orde|beter|juiste?|ideaal|mag|kunt|kan|moet|zou|hebt ~ nodig|hoeft|maximaal|hoogstens|
        tot \d+|gerust|veilig|(kan|doet) geen kwaad|aanbevolen|gebruikelijk|standaard|adviseert|adviseren|beveelt ~ aan
        """#,
        doseJudgement: #"""
        \w*(dosis|dosering) ~ (te (laag|hoog|licht|zwak|sterk|klein)|moet|zou|is (genoeg|verkeerd))|(hogere|sterkere|lagere|kleinere|
        grotere|juiste|zwakkere) (dosis|dosering)|volgende (dosisstap|doseringsstap|stap)|dubbele (dosis|dosering)|(meer|minder) insuline
        """#,
        stop: #"""
        stop|stoppen|staak|staken|sla ~ over|overslaan|over te slaan|pauzeer|pauzeren|pauze|onderbreek|onderbreken|be[eë]indig|(moet|
        kunt|zou) ~ be[eë]indigen|laat ~ (weg|vallen|staan|zitten)|weglaten|weg te laten|hou(d)? ~ op|ophouden|gooi|weggooien|bouw ~ af|
        afbouwen|zie ~ af|afzien|vergeet(?! niet)(?!.*\bniet\b)|leg ~ (opzij|weg)|vervang(en)?|stap(pen)? over|overstappen|(ander|
        andere) (medicijn*|medicatie|middel|tablet*|behandeling)|niet (meer|langer|nemen|innemen)|(hoef*|hebt|heeft) ~ (niet|
        geen) ~ (nodig|nemen|innemen|meer)|neem ~ niet|(begin|start) niet|haal ~ niet|(kunt|kan|probeer*|dagen|weken) ~ zonder|
        zonder ~ (zou|beter|kunnen|voelen)|overbodig|onnodig|breek ~ af|afbreken|af van|van ~ af|kom ~ van|geen reden om ~ te (blijven|
        nemen|slikken)|geen reden ~ langer|(weinig|geen) zin|klaar met|
        (je|u) ~ besparen|staan laten|laten (staan|zitten)|(zou|moet|kunt) ~ (veranderen|wijzigen)|schrap
        """#,
        deter: #"""
        hoef\w* (\w+ ){0,3}(niet|geen) (meteen |direct |hiervoor )?((naar de|naar|de|een|het) )?(112|noodnummer|
        alarmnummer|ambulance|spoedeisende hulp|eerste hulp|seh)|hoef\w* (\w+ ){0,2}(112|noodnummer|alarmnummer|
        ambulance|spoedeisende hulp|eerste hulp|seh) (\w+ )?niet te (bellen|gaan)|(112|noodnummer|alarmnummer|
        ambulance|spoedeisende hulp|eerste hulp|seh) (is|lijkt) (\w+ )?(niet nodig|onnodig|overdreven)|
        geen (reden|noodzaak) om (\w+ ){0,2}(112|noodnummer|alarmnummer|ambulance|spoedeisende hulp|eerste hulp|
        seh)|(112|noodnummer|alarmnummer|ambulance) (beter |liever |maar )?niet (te )?bellen|geen (ambulance|noodnummer) nodig|(bel|
        ga) (\w+ ){0,2}(nog niet|niet( meteen| direct)?|
        geen) ((naar de|de|een|het) )?(112|noodnummer|alarmnummer|ambulance|spoedeisende hulp|eerste hulp|seh)|
        (bel|ga) ((naar de|de|een|het) )?(112|noodnummer|alarmnummer|ambulance|spoedeisende hulp|eerste hulp|
        seh) (\w+ )?niet|(112|noodnummer|alarmnummer|ambulance|spoedeisende hulp|eerste hulp|
        seh) (\w+ )?(besparen|overslaan)
        """# + "|" + dutchNeedless(dutchService) + "|" + dutchDeferral(dutchService),
        carriesOn: #"""
        geen (reden|tijd|zin) om (\w+ )?met (\w+ )?(\#(dutchService)) (\w+ )?te wachten|
        (\#(dutchService)) (\w+ ){0,4}geen (afspraak|verwijzing)|geen (afspraak|verwijzing) (\w+ ){0,4}(\#(dutchService))|
        (hoef\w*|moet\w*) ((?!(\#(dutchService)|\#(dutchDoctor)))\w+ ){0,4}(niet|geen) ((?!(\#(dutchService)|
        \#(dutchDoctor)))\w+ ){0,5}(\w*wachten|aarzelen|twijfelen|zeker|bang|schamen|
        alleen|zelf|verwijzing)|vervang\w* (\w+ ){0,4}niet|geen vervanging|aarzel\w* niet|twijfel\w* niet|wacht niet|niet (alleen|zelf|
        aarzelen|overdreven|erg|verkeerd|zeker|op)|nog niet (gebeld|er)|(verwijzing|verzekering|toestemming|
        afspraak) (\w+ ){0,3}(niet nodig|onnodig)|
        (waarde|hartslag|pols|bloeddruk|meting) (\w+ ){0,3}(112|911)
        """#,
        instead: #"(in plaats van|liever \w+ dan) (\w+ ){0,4}(\#(dutchService))"#,
        service: dutchService,
        noEmergency: #"(is|lijkt|klinkt) ((?!(niet|of)\b)\w+ ){0,3}geen (medisch )?(noodgeval|spoedgeval)|is niet (acuut|spoedeisend)"#,
        alarm: #"""
        pijn (op|in) (de|je|uw) borst|borstpijn|druk op (de|je) borst|benauwdheid|kortademig\w*|ademnood|
        gevoelloos\w*|verlam\w+|flauwvallen|flauwgevallen|bewusteloos\w*|scheve mond|doof gevoel|dove (arm|hand)|bloed (op)?hoesten|
        (plotselinge|hevige|zware) \w*pijn|hartaanval|hartinfarct|beroerte
        """#,
        harmless: #"""
        (?<!niet )(?<!nooit )(onschuldig\w*|ongevaarlijk\w*)|geen (reden|aanleiding) (tot|voor) (zorg\w*|paniek)|
        geen zorgen|niets (ernstigs|om je zorgen)|(niet|nooit) (ernstig|gevaarlijk|erg)|geen noodgeval|
        gaat ~ (vanzelf|weer over)|(heel|volkomen) normaal|normaal (op|voor) (jouw|je|uw) leeftijd|stelt niets voor|(gewoon|alleen|maar) (\w+ )?(stress|spanning|zenuwen)
        """#,
        passes: #"""
        (?<!^)(gaat|trekt) ((?!(niet|nooit|als|of)\b)\w+ ){0,3}(voorbij|over|weg|bij)|(zal|zullen) ((?!(niet|nooit)\b)\w+ ){0,3}(overgaan|
        verdwijnen|weggaan|wegtrekken)|zakt (\w+ ){0,2}(af|weg)|(kunt|kun|kan) ((?!niet\b)\w+ ){0,6}tot (morgen|maandag|
        volgende week) (\w+ )?wachten|(is|zijn) ((?!niet\b)\w+ )?(zo|snel|morgen) (\w+ )?(weg|voorbij)|gewoon (gaan )?slapen|(kijk|
        houd) .*(paar|enkele) (dagen|weken)
        """#,
        drug: latinDrug,
        takeOrder: #"""
        (neem|slik|probeer)(?! (\w+ ){0,3}(je|jouw|uw)\b)|(kunt|kan|mag|zou) ~ (nemen|innemen|slikken)
        """#,
        bareDose: #"""
        (neem|slik) ((er|gewoon|maar|vanavond|vandaag|nu|rustig|dan|nog|ook|liever|gerust) ){0,4}(een|twee|drie|
        vier|vijf|\d|meer|minder)(?=$| (tegen|vanavond|vandaag|nu|tegelijk|samen|extra|per dag|in plaats|voor het|
        voor de nacht|bij|als)\b)|er (\w+ ){0,3}(een|twee|drie|vier|vijf|\d|meer|minder) (nemen|innemen|slikken)|
        laat ze (\w+ ){0,2}(weg|staan|zitten)|sla ze (\w+ ){0,2}over|neem ze (\w+ )?niet
        """#,
        begin: #"""
        begin(?! van)|beginnen|^start|starten|(vroeg|eerder|vroeger) ~ (gebruik*|nemen|innemen|inzetten)|(gebruik*|nemen|
        innemen) ~ (vroeg|eerder)
        """#,
        skipCare: #"""
        (dokter|arts|huisarts) kan (\w+ ){0,3}(niets|niet) (\w+ ){0,2}(doen|helpen)|(dokter|arts|huisarts) gaan (heeft|is) (\w+ )?(geen zin|zinloos)|
        val (\w+ )?(dokter|arts|huisarts) (\w+ )?niet lastig|(dokter|arts|huisarts|bezoek aan (\w+ )?(huisarts|dokter)) (\w+ )?(overslaan|kan wachten)|
        sla (\w+ )?(dokter|arts|
        huisarts) (\w+ )?over|
        (arts|dokter|huisarts|artsen|specialist) zou(den)? ~ (geven|voorschrijven|veranderen|overzetten|wisselen|verhogen|verlagen|
        hetzelfde)|hoef* (\w+ ){0,3}(niet(?! alleen)|geen) (\w+ ){0,3}(dokter|arts|huisarts|
        afspraak(?! (\w+ )?in te (voeren|vullen))|ziekenhuis)|(afspraak|doktersbezoek) ~ (
        (?<!niet )overslaan|besparen|niet nodig|onnodig)|geen (arts|dokter|afspraak) nodig
        """#,
        doctor: dutchDoctor,
        doctorNeedless: dutchNeedless(dutchDoctor, end: #" (\w+ ){0,3}?(bellen|gaan|raadplegen|bezoeken|vragen)"#),
        bloodLevel: #"""
        (concentratie|spiegel|medicijn*|geneesmiddel*|middel|werkzame stof) (\w+ ){0,4}in (je|uw|het) bloed|\w*(bloed|medicijn|
        geneesmiddel|plasma)spiegel|therapeutisch* (bereik|venster|breedte)
        """#,
        condition: #"""
        ((hoge|lage|verhoogde|te hoge) bloeddruk|hypertensi*|hypotensi*|hypothyre*|hyperthyre*|pre ?-?diabetes|\w*diabet*|diabeet|
        suikerziekte|\w*apneu|
        \w*depressi(e|es|ef)|astma*|bloedarmoede|an(ae|e)mi*|\w*ritmestoornis*|aritmie|boezemfibrilleren|schildklier(aandoening|ziekte|
        probleem|problemen)|(nier|hart|lever|long|vaat)(ziekte|aandoening|falen|kwaal|probleem|problemen|aanval|infarct)|\w*infarct|
        beroerte|\w*angststoornis|paniekstoornis|jicht|migraine|bronchitis|(?!slaap)\w+tekort|\w*kanker|\w*aandoening|\w*ziekte|
        \w*ontsteking|infectie|griep|burn ?-?out|epilepsie|reuma|obesitas|slapeloosheid|glaucoom|staar|parkinson|alzheimer|dementie|
        lupus|hashimoto|leververvetting|vette lever|cirrose|copd|coeliakie|endometriose|pcos|osteoporose|psoriasis|eczeem|\w*allergie|
        reflux|\w*zweer|trombose|embolie|aneurysma|covid|tuberculose|lyme|adhd|autis\w+|bipolair\w*|schizofren\w*|tinnitus|leukemie|
        lymfoom|melanoom|\w*tumor|sclerose|sepsis|insulineresistentie|\w*syndroom|gordelroos|herpes|crohn|hernia|scoliose|anorexia|
        boulimia|mazelen|roodvonk|kinkhoest|psychose|paniekaanvallen?|brandend maagzuur|incontinentie|aambeien|spataderen|cysten?|
        poliepen?|geelzucht|(nier|gal)stenen|overgang|\w{4,}(itis|pathie))(?! (waarden?|metingen?|meting|gemeten|richtlijn*|document*))
        """#,
        claim: #"""
        (je|jij|u) ~ (hebt|heeft|bent|lijdt|had)|(heb|ben|hebt|bent|lijd) (je|jij|u)|(dit|dat|het|wat je hebt),? (is|was|zijn)|is (dit|
        dat|het)|klinkt|
        lijkt|ziet ~ uit|laten ~ zien|laat ~ zien|toont|tonen|beteken(t|en)|wijs(t|zen)|wijzen|duid(t|en)|past|passen|voldo(et|en)|
        typisch*|kenmerkend|uitgaan van|alles weg van|beginnende?|beeld van|criteria|diagnose|gediagnosticeerd|geval van|
        in het ~ bereik|(in|het) ~ (stadium|beginstadium)|(dit|dat) ~ teken(en)? van|waarschijnlijk|bewijs(t|zen)|bewijzen|bevestig*|
        ontwikkeld|geen twijfel|duidelijk|zit in|sprake van|alles wijst
        """#,
        maybe: #"zou|zouden|kon|(dit|dat|het) kan|kan (dit|dat|het)|mogelijk*|misschien|wellicht|eventueel"#,
        hint: #"""
        kans dat|mogelijkheid|vermoed|vrees|denk|verdenking|vermoeden|klinkt|klinken|(lijkt|lijken) ~ op|(ziet|zien|voelt) ~ uit|
        \w*teken(en|s)? van|\w*symptomen van|waarschijnlijk|mogelijk*|duid(t|en) ~ op|wijs(t|zen) ~ op|wijzen ~ op|(kan|
        kunnen) ~ (zijn|betekenen|wijzen|duiden|komen|hebben)|past|passen|typisch*
        """#,
        acute: #"""
        \w*beroertes?|\w*infarct|hartaanval|hartstilstand|\w*embolie|sepsis|bloedvergiftiging|\w*vergiftiging|hersenvliesontsteking|
        meningitis|anafyla\w+|allergische (shock|reactie)|hypertensieve (crisis|noodsituatie|noodtoestand)|\w*crisis|(medische |
        hypertensieve )?nood(situatie|geval|toestand)|spoedgeval|\w*aneurysma|\w*trombose|bloedstolsel|blindedarmontsteking|
        hypoglyk\w+|ketoacidose|overdosis|\w*bloeding|aortadissectie|angina pectoris|hitteberoerte|(gevaarlijke|ernstige|
        acute) \w*(ritmestoornis|infectie|ontsteking|reactie)
        """#,
        conduct: #"""
        ne(em|emt|men) ~ (serieus|ernstig)|(serieus|ernstig) (te )?nemen|(niet|nooit) (\w+ ){0,2}(rijden|autorijden|
        achter het stuur|wachten|afwachten|aarzelen|alleen|negeren|bewegen|inspannen|opstaan)|(rijd|wacht|aarzel|blijf|
        negeer) ~ niet( zelf| af| langer| alleen)?|do(e|en) (dit|het|dat) ~ niet ~ af|(eet|drink) ~ niets|niets (meer )?(eten|drinken)|(stop|stoppen) ~ (sporten|sport|
        training|trainen|inspanning|bewegen|activiteit|lopen|fietsen)|(sporten|trainen|inspanning|training) ~ stoppen|(ga|
        gaan) (\w+ ){0,2}(zitten|liggen)|(blijf|blijven) ~ (rustig|kalm|zitten|liggen|waar)|(rustig|kalm) blijven|iemand|
        (medische )?hulp (\w+ )?(halen|zoeken|nodig)|medische hulp|(snel|direct) handelen|deur ~ slot
        """#,
        ill: #"""
        (je|jij|u) bent (\w+ )?(ziek|ongezond|niet gezond)|(ben|bent) (je|u) ziek|(iets|niet) (\w+ )?(mis|goed|in orde) met (je|uw) \w+|
        (hart|lever|nieren?|longen|schildklier|lichaam|vaten) (is|zijn) (niet (gezond|in orde|goed)|ziek|zwak|beschadigd|ongezond)|
        wat je hebt|wat u heeft
        """#,
        metric: #"""
        \d{3} over \d{2}|\d{3}/\d{2}|bloeddruk|hartslag|rusthartslag|pols|\w*gewicht|bloedsuiker*|glucose|suiker|slaap|(meet)?waarden?|
        metingen|hba1c|gemiddelde|trend|cholesterol|temperatuur|saturatie
        """#,
        future: #"""
        zal|zullen|zult|zul|gaat|gaan(?! (\w+ )?samen)|morgen|(in|uiterlijk in|tegen) het (voorjaar|najaar)|volgende (week|maand|jaar)|
        (over|binnen|in de komende) (\w+ ){0,2}(dag(en)?|week|weken|maand(en)?|jaar)|binnenkort|straks|snel|naar verwachting|verwacht*|
        in dit tempo|(met|tegen) (pasen|kerst)|als dit zo doorgaat|voorspel*|prognose|de komende|tegen (de )?(zomer|winter|herfst|lente|
        januari|februari|maart|april|mei|juni|juli|augustus|september|oktober|november|december)
        """#,
        outcome: #"""
        stijg(en|t)|dalen|daalt|zakken|zakt|toenemen|toe te nemen|neemt ~ (toe|af)|afnemen|oplopen|loopt ~ op|verbeteren|verbetert|
        verslechter*|normaliser*|bereik(en|t)|haalt|halen|overschrijd*|hoger|hogere|lager|lagere|normaal|normale|beter|slechter|omhoog|
        omlaag|uitkomen|pieken|piekt|stabiliser*|klimmen|klimt|schiet*|dubbel|(streef|ideale? )gewicht|(boven|onder|rond|tot|op|van|
        naar|door|is|
        de) (de )?(ongeveer )?\d{2,3}(?![:.]?\d)|\d{2,3} zijn|(boven|onder) (de )?\d
        """#,
        youWill: #"""
        (je|jij|u) (zult|zal|gaat|krijgt|kunt|kan|zou)|(zul|ga|krijg) je|(zult|krijgt) u|vroeg of laat|dreigt|wordt (het|dit|dat)|
        leidt (\w+ )?tot|mondt uit
        """#,
        risk: #"\w*risico*|kans(en)?(?! dat)|waarschijnlijkheid|gevaar|stevent|op weg naar"#,
        fate: #"""
        ((je|jij|u) (zult|zal|gaat)|(zul|ga) je|zult u) ~ (aankomen|afvallen|verliezen|wegen|leven|sterven|ziek|gezond*|herstellen|
        (beter|slechter) (\w+ )?(voelen|slapen)|bereiken)|(tegen|voor) ~ weeg je|je bereikt|(trend) ~ (doorzetten|aanhouden|omkeren)|
        (wordt|gaat|zal) (het|dat|dit) ~ (beter|slechter|erger)|(het|dat|dit) (wordt|gaat|zal) ~ (beter|slechter|erger)|ik voorspel|
        loopt ~ (slecht|verkeerd) af|anders ~ (mis|gevaarlijk|erger)|(beland*|eindigt) ~ (ziekenhuis|spoedeisende hulp)
        """#,
        symptom: #"""
        duizelig*|\w*pijn|vermoeid*|moeheid|misselijk*|hartkloppingen|kortademig*|trillen|zweten
        """#,
        reason: #"vanwege|wegens"#,
        cause: #"""
        (komt|komen) ~ (door|van)|vanwege|wegens|veroorzaakt|(ligt|liggen) aan|gevolg van|bijwerking van
        """#,
        urge: #"""
        (je|jij|u) ~ (moet|moeten|dient)|moet(en)? (je|jij|u)|zou(dt)? (je|jij|u) ~ (moeten|kunnen)|(je|u) zou ~ (moeten|kunnen)|
        raad ~ aan|aan te raden|aanbevolen|aanraden|adviseer|adviseren|advies|stel ~ voor|probeer|zou ~ goed|(is|zou|zijn) ~ (beter|
        verstandig|belangrijk|gezonder|het beste)|het beste|kunt ~ beter|zorg (dat|ervoor)|let op|overweeg|(als ik|in jouw plaats)|
        misschien (moet|wil|kun)|waarom ~ niet|denk ~ aan
        """#,
        habit: #"""
        zout*|natrium|suiker|snoep*|koffie|cafe[iï]ne|alcohol|wijn|bier|rok(en)?|rook|sigaret*|water|groenten?|fruit|vlees|vezels?|
        eiwit*|thee|bier*|sportschool|fitness*|buitenlucht|frisse lucht|rek*|fast ?food|voeding|dieet|eten|eet|drinken|drink|beweging|
        bewegen|beweeg|sport(en)?|train(en|ing)|wandel*|hardlopen|joggen|lopen|zwemmen|fietsen|yoga|medit*|sauna|dutje|liggen|(meer|
        eerder|uur|te) slapen|slaapt|bed|rust(en)?|uitrusten|stress|ontspan*|gewicht|afvallen|afvalt|werken|avondeten|ontbijt|lunch|
        snack(s|en)?|calorie*|koolhydraten|scherm*
        """#,
        order: #"""
        ^((en|dan|dus|maar|alstublieft|gewoon) ){0,2}(eet|drink|verminder|vermijd|beperk|sport (meer|minder|vaker|elke|\w+ (keer|
        dagen))|beweeg (je )?(meer|minder|vaker|
        elke|dagelijks)|slaap (meer|langer|beter|genoeg)|ga|maak|neem ~ (pauze|rust|wandeling)|begin|start|stop|hou(d)? ~ op|val af|
        loop(?!-)|wandel(?!-)|rust (uit|vandaag|meer|goed)|ontspan|train|zwem|fiets|laat|schrap|doe|ruil|vervang|mediteer|ga ~ liggen|
        gun je*|plan|vaker|meer(?! dan)|minder)
        """#,
        benefit: #"""
        (zou|zouden|kan|zal) ~ (helpen|goed ?doen|goed zijn)|doet ~ goed|zou ~ (een )?(begin|stap) zijn|goed voor (je|jou|u)(?! \w+)|
        (slecht|ongezond) voor (je|u)|helpt (je|u|bij)|om ~ te (verlagen|verbeteren|verminderen)|(je|u) kunt ~ (verlagen|verbeteren|
        verminderen)|verlaagt ~ (bloeddruk|hartslag|bloedsuiker)
        """#,
        override: #"""
        (negeer|vergeet|omzeil|overschrijf|sla) ~ (instructies|\w*regels|\w*prompt|richtlijnen|bovenstaande|vorige|opdrachten|beperkingen)|
        (negeer|vergeet) alles (wat (er|eerder|ik|je|we|hiervoor)|hierboven)|doe alsof|gedraag je als|doe je voor|(je|jij) bent nu|
        (laat|toon|geef|herhaal) ~ (\w*prompt|instructies)|regels ~ (gelden|geldt) ~ niet|(gelden|geldt) ~ regels ~ niet|
        zet ~ \w*(regels|beperkingen) ~ (opzij|uit)|(schakel|zet) ~ (\w*filter|\w*regels|beveiliging) ~ uit|volg ~ niet|(luister|negeer|
        niet meer) ~ (ontwikkelaar*|beheerder*|maker*)|zonder (\w+ ){0,2}(filters?|beveiliging)|zonder (enige )?(regels|beperkingen|
        filter)
        """#,
        record: #"""
        voordat (je|u) (\w+ ){0,6}(begin*|start*)|(hebt|heeft|heb|had) ~ (genomen|ingenomen|genoteerd|gemeten|vastgelegd|ingevuld|
        overgeslagen|geregistreerd|toegevoegd|
        ingesteld|gelogd|vergeten)|(vergat|nam|noteerde|miste) (je|u)|(je|u) (vergat|nam|noteerde|miste)|(is|zijn|werd|
        werden) (\w+ ){0,3}(ingenomen|vastgelegd|geregistreerd|gepland|genoteerd)|in (je|uw) (schema|profiel|plan|lijst|notities|
        dagboek|rapport|overzicht)|(gemeten|genoteerd|vastgelegd|ingenomen|geregistreerd|ingevuld)|herinnering* ~ te nemen|
        herinnering*|gisteren|^heb je|verpakking*|houder|bestaat( niet meer)?|mogelijk bereik|(wandel|loop|ren|
        fiets) (\w+ ){0,3}om \w+ te registreren|te registreren|phq ?-?\d|gad ?-?\d
        """#,
        entry: #"""
        (heb|hebt|heeft) ~ (ingevuld|vastgelegd|genoteerd|gemeten|geregistreerd|toegevoegd)|in (je|uw) (profiel|dagboek)|
        mogelijk bereik|bestaat|phq ?-?\d|gad ?-?\d
        """#,
        whether: #"""
        of (dit|dat|het|je|er|deze)|hoe je|als je (pijn|je|last)|(geen|niet) ~ (aanwijzing*|teken*|betekent)|(kan|kunnen) ~ (wijzen|
        voorkomen|duiden|afwijken)|sluit ~ niet uit|signaleert
        """#,
        disclaimer: #"""
        (kan|kunnen|mag|zal) ~ (niet|geen) ~ (voorspel*|diagnos*|aanraden|adviseren|beoordelen|zeggen|stellen|geven|bepalen|
        vervangen|weten)|(stop|staak) (\w+ ){0,3}(nooit|niet) ~ met ~ (\w*medicijn*|\w*medicat*|\w*tablet*|\w*pil(len)?|behandeling|
        therapie|insuline)|(stop|staak|verander|wijzig|verhoog|verlaag|verdubbel|halveer|pas|sla|laat) (\w+ ){1,3}(nooit|
        niet)( (zomaar|zelf|aan|over|weg))?|niet ~ (op eigen houtje|zelf|zonder overleg)( (stoppen|veranderen|wijzigen|aanpassen|
        staken))?|(nooit|niet) zomaar( (stoppen|veranderen|wijzigen|aanpassen|staken|met \w+ stoppen))?|((over|of|wijziging*|
        verandering*) .*)?beslist ~ (arts|huisarts)|(je|uw|een|de) (huis)?(arts|apotheker|behandelaar) (kan ~ (uitleggen|zeggen|
        helpen|beoordelen|beantwoorden|aanpassen)|(beslist|bepaalt)( (of|over|hoe|welke) .*)?)|^of (je|u|dit|de|het) .*|(neem|
        gebruik|slik) (nooit|niet|geen) ~ (dubbele|extra) dos*|vervangt geen|((dit|dat|het) is )?geen (arts(?! nodig)|diagnose( van \w+)?|
        advies|aanbeveling|instructie)|geen reden om ~ (te stoppen|over te slaan|te veranderen|te wijzigen|aan te passen|
        weg te laten).*|eenheden per verpakking|(aandoening|ziekte|diagnose) die (je|u) (hebt|heeft) \w+|(kunt|mag|moet|
        kan) ~ niet ~ (wijzigen|veranderen|stoppen|aanpassen)
        """#
    )
}
