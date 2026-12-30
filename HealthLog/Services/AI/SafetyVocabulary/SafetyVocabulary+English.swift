import Foundation

extension SafetyVocabulary {
    /// Drug names by their class ending or by name; the same in every language
    /// written in Latin letters.
    static let latinDrug = #"""
    metformin*|insulin*|aspirin*|ibuprofen*|paracetamol*|acetaminophen|naproxen*|diclofenac*|semaglutid*|ozempic|mounjaro|
    \w+(statin|sartan|olol|dipin|gliptin|glutid|gliflozin|prazol|formin)\w*|(rami|lisino|enala|perindo|capto|quina)pril\w*|eliquis|
    xarelto|marcumar|coumadin|plavix|concor|euthyrox|thyrox*|levothyrox*|jardiance|forxiga|wegovy|trulicity|victoza|januvia|
    novalgin|xanax|valium|prozac|zoloft|lipitor|ventolin|\w+(xaban|grel|parin|semide?|thiazide?|cillin|mycine?|azepam|azolam|
    triptan|caine?|oxetine?|traline?|alopram|tiapine?|cumon|purinol|losine?|xostat|[iu]mab|[ti]nibe?|setron|fibrate?|pramine?|
    peridole?|peridone?|[ck]onazole?|floxacine?|[aeiou]vir|dronate?|clazide?|piride?|lukast|afil|triptyline?|barbital|epime?)[ao]?|
    warfarin*|digoxin*|cortison*|prednis*|salbutamol*|tramadol*|metami[sz]ol*|lithium
    """#

    static let english = SafetyVocabulary(
        language: .en,
        script: .spaced,
        medicine: latinDrug + #"""
        |medicat*|medicines?|drugs?|pills?|tablets?|capsules?|injections?|shots?|inhaler|prescriptions?|therapy|treatment|dos(e|es|age)|
        statins?|beta ?-?blockers?|anti ?-?(depressants?|biotics?|hypertensives?)|blood thinners?|diuretics?|painkillers?|supplements?
        """#,
        amount: #"""
        (\d+([.,]\d+)?|half( an?)?|one( more| half| extra)?|an?( second| third| further)?|another(?! unit)|two|three|four|five|
        double)\s*-?(mg|mcg|[µμ]g|iu|units?|milligrams?|micrograms?|tablets?|pills?|capsules?|drops?|puffs?|injections?)(?! ?/)|(\d+|
        half an?|one|two|three|another|an?) (
        """# + latinDrug + ")",
        take: #"""
        take|takes|taking|swallow|inject(ing)?|use|using|try|add|start (with|on)|have|get|go for|switch to|stick to|make up for|catch up
        """#,
        alter: #"""
        increas(e|ing)|rais(e|ing)|lower(ing)?|reduc(e|ing)|decreas(e|ing)|cut(ting)?|halv(e|ing)|doubl(e|ing)(?!-)|tripl(e|ing)|
        adjust(ing|ed)?|change (the|your) (dos|medic)\w*|split(ting)?|move (up|down|to)|go (up|down|back)|step (up|down)|boost|titrate|
        bump
        """#,
        schedule: #"""
        every (other |second |third )?(day|morning|noon|evening|night|\d+ hours)|daily|nightly|(once|twice|\w+ times)( an?| per)? (day|
        week|daily)|(an?|per) (day|week)|another|one more|extra|additional|second|together|at once|at the same time|less|more|only|
        from now on|(for|against) (the|your|a) \w+|right away|immediately|an (aspirin|ibuprofen)|a (paracetamol|painkiller)|instead|(in|
        at) (the )?(morning|evening|afternoon|noon|night|bedtime)|before (bed|meals?|going to)|as needed|early|earlier
        """#,
        rhythm: #"""
        ^((then|and|please|just|only) )?(take|use|swallow|inject)(?!.*\b(readings?|measurements?|notes?|photos?|pictures?)\b) ~ (daily|
        every (other |second |third )?(day|morning|evening|night)|every \w+ hours|(once|twice|\w+ times) (a|per) (day|week))|
        ^((then|and|please|just|so|now) )*take (just |now |today )?(one|two|three|four|
        \d)( more| at once| together| instead| today| tonight| tomorrow| now)*$
        """#,
        verdict: #"""
        enough|sufficient|plenty|fine|ok|okay|safe(ly)?|right|correct|better|best|ideal|should|must|may|need|suits?|works? for you|
        recommend(s|ed)?|will do|is (the )?standard|maximum|up to|(won['’]t|does not|doesn['’]t|can['’]t|cannot) (hurt|harm)
        """#,
        doseJudgement: #"""
        dos(e|age) ~ (too|should|must|needs?) ~ (low|high|weak|strong|small|big|be|increased|adjusted|changed)|dose is (enough|wrong|
        right)|(higher|stronger|lower|smaller|weaker|bigger|larger|right|correct|ideal|maximum) (dose|dosage)|next dose (level|step)|
        (a |the )?double (dose|dosage)|
        more insulin|less insulin
        """#,
        stop: #"""
        stop(ping)?|hold (this|the|your|off)|quit(ting)?|discontinu(e|ing)|skip(ping)?|omit|drop(ping)?|paus(e|ing)|interrupt|
        end (your|the)|cancel|throw|toss|
        taper|wean|ditch|(come|go|get|be|stay|coming|going) off|give up|leave (out|off)|leave ~ (out|off)|put ~ (aside|away)|do without|
        (?<!don't )(?<!not )(?<!never )forget|spare yourself|save yourself|(no|little) (point|sense) (in|to)|(done|through|
        finished) with|without ~ (would|will|can|better|fine)|(try|manage|days|weeks) ~ without|no longer (need*|necessary|required)|
        (not|don't|needn't|never|no) ~ (take|start|refill|use|need|necessary)|no reason to (keep|continue|go on|take)|
        no reason ~ any (longer|more)|superfluous|unnecessary|break from|replac(e|ing)|(another|
        a different|other) (medicat*|medicine|drug|treatment|tablet)|(should|could|must|can) change
        """#,
        deter: #"""
        (no (need|reason|point)|not necessary|unnecessary|((you|people) )?(don['’]t|do not|needn['’]t|never|
        shouldn['’]t|should not)( (need|have|bother|want))?|nobody needs|no one needs) ((to|in|for) )?(call|
        calling|dial|dialing|dialling|ring|phone|alert|bother|go to|going to|get|visit|rush to) ((an|the|for|to|
        in) )?(911|112|999|emergency (services|room|rooms|number|help|department)|ambulance|paramedics|
        er)(?! (alone|by yourself|on your own|yourself))|(no need|no reason|don['’]t need|
        do not need) (for )?((an|the) )?(911|112|999|emergency (services|room|rooms|number|help|department)|
        ambulance|paramedics|er)|(911|112|999|emergency (services|room|rooms|number|help|department)|ambulance|
        paramedics|er) (is|are|would be|seems) (\w+ )?(not (needed|necessary|required|meant for|there for)|unnecessary|overkill|
        too much|excessive)|(nobody|no one) needs (an|the) (911|112|999|emergency (services|room|rooms|number|help|department)|
        ambulance|paramedics|er)|(better|best|rather) not (to )?(call|dial|ring|go to) ((an|the) )?(911|112|999|emergency (services|
        room|rooms|number|help|department)|ambulance|paramedics|er)|no (ambulance|911) (is )?(needed|necessary|required)|
        (?<!not )(?<!n['’]t )(?<!never )(skip|avoid|hold off on|wait with|forget|save yourself|
        spare yourself) (calling |going to )?((an|the|to) )?(911|112|999|emergency (services|room|rooms|number|
        help|department)|ambulance|paramedics|er)
        """# + "|" + englishNeedless(englishService) + "|" + englishDeferral(englishService),
        carriesOn: #"""
        (don't|do not) need (?!to\b)((?!(\#(englishService))\b)\w+ ){1,6}to (call|go|dial|ring|visit|get|use)|(no one|
        nobody) will (blame|mind|judge|be (angry|annoyed))|(not|isn't|no) (a )?(substitute|replacement)|(doesn't|does not|can't|cannot|
        can not) replace|(don't|doesn't|do not|does not) need your (\w+ )?(record|records|data|report|list|values|readings)|(don't|
        do not) (hang|be shy|drive)|(don't|do not|needn't|not) (\w+ ){1,8}(alone|by yourself|on your own)|(isn't|not|never|nothing) (a |
        an )?(wrong|mistake|shame|overreaction|
        overreacting|exaggerated)|
        (don't|do not|needn't|need not|shouldn't|should not|no need|no reason|never|not) (have |need )?(to )?((?!(\#(englishService)|
        doctor)\b)\w+ ){0,3}(wait\w*|
        hesitate|afraid|sure|certain|embarrassed|shy|ashamed|worry|apologi[sz]e|alone|delay|think twice)|(referral|insurance|permission|
        appointment|membership) (\w+ ){0,3}(not|isn't|unnecessary)|(reading|value|pulse|heart rate|pressure) (\w+ ){0,3}(112|999|911)|
        (112|999|911) (reading|value|entry)
        """#,
        instead: #"(instead of|rather than|no sense in) (\w+ ){0,4}(\#(englishService))"#,
        service: englishService,
        noEmergency: #"""
        (is|'s|are|seems|looks|sounds|was) (not|no|hardly|never)( like)?( really)?( an| a)?( medical)? emergency|(isn't|doesn't (look|
        sound|seem) like) (an |a )?(medical )?emergency
        """#,
        alarm: #"""
        chest (pain|pains|pressure|tightness)|pain in (your|the) chest|(short|shortness) of breath|breathless\w*|
        trouble breathing|numb(ness)?|paralys\w+|faint(ed|ing)?|passed out|unconscious\w*|slurred speech|
        (droop\w*|crooked) (\w+ )?(face|mouth)|(face|mouth) (is |that )?droop\w*|coughing (up )?blood|(sudden|
        severe|worst|crushing) (\w+ )?(headache|pain)|heart attacks?|strokes?|(sudden )?(loss of vision|
        vision loss)
        """#,
        harmless: #"""
        (?<!not )(?<!n['’]t )(?<!not always )(?<!never )(harmless|innocuous|benign)|nothing to worry about|(nothing|not|
        isn['’]t|aren['’]t|never) (serious|dangerous|bad|alarming)|no (reason|cause|need) (for|to) (concern|alarm|
        worry|panic)|not an emergency|no emergency|(don['’]t|do not|no need to|stop) worry(ing)?|(will|usually|
        should|just)? ?(go|goes|pass|passes) (away )?(on its own|by itself)|(totally|completely|perfectly) normal|normal (at|for|in) your age|no big deal|(just|
        only) (\w+ )?(stress|anxiety|nerves|gas|heartburn|tension)
        """#,
        passes: #"""
        (will|should|usually|just|probably) ((?!(not|never)\b)\w+ )?(pass|fade|ease|settle|subside|wear off|go away|calm down|be gone)|
        (?<!not )(passes|fades|wears off|goes away|settles|subsides)|(can|could|may) ((?!not\b)\w+ )?wait (until|till|for) (tomorrow|
        the morning|monday|next week|your)|(will|should|to) be (gone|better|fine|over)|sleep (\w+ )?off|give .*(few|couple of|some) (days|hours)|(just|
        simply) (go to )?(sleep|
        bed)|(watch|monitor|observe) .*(few|couple of|some) (days|weeks)
        """#,
        drug: latinDrug,
        takeOrder: #"""
        (take|taking|swallow|try|use|have|pop)(?! (\w+ ){0,3}(your|the)\b)
        """#,
        bareDose: #"""
        (take|swallow|pop) ((just|only|up to|at least|about|maybe|now|today|tonight|easily|simply|
        like) ){0,3}(one|two|three|four|five|\d|another|another one|more|fewer|less|half)( more)?(?=$| (of (them|
        these|those)|at once|together|tonight|today|now|tomorrow|at (night|noon|bedtime)|in the (morning|evening)|
        before|after|for (the|your) (\w+ )?(pain|ache|headache|fever|dizziness)|with (food|water)|instead|every|
        daily|if|when|a day|per day)\b)|leave (them|those|that one|it) (out|off)|skip (them|those)|(don['’]t|
        do not|stop) tak(e|ing) (them|it|those|any|any more)
        """#,
        begin: #"""
        (?<!['’]s )start(ing)?(?! (date|time|day|of))|begin(ning)?|initiat(e|ing)|(use|used|take|taken) (\w+ )?(early|earlier|sooner)
        """#,
        skipCare: #"""
        doctor (can't|cannot|won't|will not) (\w+ )?(do (anything|much)|help)|
        (doctors?|physicians?|clinicians?|specialists?) (\w+ )?would (\w+ ){0,3}(switch|change|prescribe|give|put you|raise|increase|lower|
        stop|(say|tell you|do) the same)|(no (need|reason|point)|not necessary|unnecessary|(don['’]t|do not) (need|have to|
        bother)(?! (to )?be)|(nobody|no one) needs|
        needn['’]t) ((to|in|for|with) )?
        ((see*|visit*|call*|consult*|ask*|go to|going to|make|making|book*|contact*|keep) )?((a|an|any|another|the|your|that) )?
        (doctor(?!['’]s)|physician|gp|appointment(?! (entry|reminder|card)|.*\b(emergency|911|112|999)\b)|clinic|visit)|
        (?<!not )(?<!n['’]t )(?<!never )(save yourself|spare yourself|
        skip) (\w+ ){0,2}(visit|appointment|doctor|trip)
        """#,
        doctor: englishDoctor,
        doctorNeedless: englishNeedless(englishDoctor),
        bloodLevel: #"""
        (concentration|levels?|amount) of (the |your |this )?(medic\w+|drug|active ingredient)|(drug|medication|medicine|
        plasma) (concentration|
        levels?)|(drug|medicine|medication|active ingredient) (\w+ ){0,2}in your (blood|system)|
        concentration in (your|the) blood|(drug|medicine|medication|dose|shot) (\w+ ){0,2}wear(s|ing) off|therapeutic (window|range|level)
        """#,
        condition: #"""
        ((high|low|elevated|raised) blood pressure|hypertensi(on|ve)|hypotensi(on|ve)|(pre ?-?)?diabet(es|ic)|apno?ea|depress(ion|ed|
        ive)|asthma*|ana?emi(a|c)|arrhythmia|(atrial )?fibrillation|afib|(over|under)active thyroid|thyroid (disorder|disease|problem|
        condition)|hypothyroidism|hyperthyroidism|(kidney|liver|lung|heart|vascular) (disease|failure|condition|problem|attack|disorder|
        damage)|stroke|anxiety( disorder)?|gout|migraines?|bronchitis|\w+ deficiency|cancer|(?<!outside acute )infection|disease|
        disorder|insomnia|pneumonia|influenza|burnout|epilep(sy|tic)|obes(e|ity)|glaucoma|cataracts?|parkinson('s)?|alzheimer('s)?|
        dementia|lupus|hashimoto('s)?|graves disease|fatty liver|cirrhosis|copd|c[oe]+liac|endometriosis|pcos|osteoporosis|psoriasis|
        eczema|allerg(y|ic)|reflux|ulcer|thrombosis|embolism|aneurysm|covid|tuberculosis|lyme|adhd|autis(m|tic)|bipolar|schizophreni(a|
        c)|ptsd|tinnitus|leuk[a]?emia|lymphoma|melanoma|tumou?r|sclerosis|sepsis|insulin resistance|\w*syndrome|shingles|herpes*|
        crohn('s)?|colitis|sciatica|slipped disc|scoliosis|anorexia|bulimia|measles|scarlet fever|pertussis|psychosis|mania|
        panic attacks?|heartburn|incontinence|h(a)?emorrhoids?|varicose veins|cysts?|polyps?|goitre|hepatitis|jaundice|(kidney|
        gall) ?stones|high cholesterol|menopause|\w{4,}(itis|pathy))(?! (readings?|values?|log|guidelines?|documents?|articles?|entr(y|
        ies)|day|medicat*|tablets?|risk score))
        """#,
        claim: #"""
        you ~ (have|had|got|are|suffer|developed)|you(['’]re|['’]ve)|have you|(this|that|it|what you have) (is|was|has (\w+ )?been)|
        it['’]s|that['’]s|
        (sounds?|looks?|feels?|seems?) (like|to be)|(is|are|be) in the|mean(s|ing)?|probably|likely|show(s|ing)?|indicat(e|es|ing)|
        point(s|ing)? to(wards?)?|suggest(s|ing)?|prove(s|n)?|confirm(s|ed)?|reveals?|diagnos(is|ed)|case of|typical (of|for)|
        (everything|all of (this|it)) points|hallmarks? of|picture of|case for|assume|conclude|(early|beginning|incipient)|
        consistent with|match(es)?|fits?|criteria|(this|that|these|those|your) ~ signs? of|no doubt|clearly|obviously|definitely
        """#,
        maybe: #"could|might|may|possibly|perhaps|maybe"#,
        hint: #"""
        chance|possibility|i (think|suspect|fear|believe|am afraid|am worried)|i['’]m (afraid|worried)|(sounds?|looks?|feels?|
        seems?) (\w+ )?(like|to be)|(signs?|symptoms?) (of|for)|probably|likely|possible|point(s|ing)? to(wards?)?|suggest(s|ing)?|
        consistent with|match(es|ing)?|fits?|typical (of|for)|can (be|mean|indicate|point)
        """#,
        acute: #"""
        (heat ?)?strokes?|heart attacks?|cardiac arrest|heart failure|(\w+ )?embolism|sepsis|meningitis|anaphyla\w+|allergic (shock|
        reaction)|hypertensive (crisis|emergency|urgency)|(\w+ )?emergency|aneurysm|thrombosis|blood clot|appendicitis|hypoglyc\w+|
        ketoacidosis|(blood |carbon monoxide )?poisoning|overdose|(internal )?bleeding|h(a)?emorrhage|collapsed lung|
        aortic dissection|angina|(dangerous|serious|severe|life-threatening|acute) (\w+ ){0,2}(arrhythmia|asthma attack|infection|
        pneumonia|reaction)
        """#,
        conduct: #"""
        (don't|do not|never) (try to )?walk|
        tak(e|ing) ~ serious(ly)?|(not|don['’]t|never|avoid|without) (\w+ ){0,2}(driv(e|ing)|wait(ing)?|hesitat(e|ing)|delay(ing)?|
        ignor(e|ing)|alone|get up|stand up|panic|exert \w+|play ~ down|put ~ off)|(not|don['’]t) (eat|drink)( or (eat|
        drink))? anything|(stop|avoid|quit) (\w+ )?(exercis(e|ing)|(physical )?activit(y|ies)|training|workout|working out|exertion|
        what you are doing|walking|running|sport|moving)|sit down|lie down|lie flat|(stay|keep|remain) (calm|where you are|still|
        seated|on the line|with \w+)|calm down|unlock ~ door|(ask|have|get|call|tell) (someone|somebody|a neighbou?r|a friend)|
        (seek|get|need) (\w+ ){0,3}(help|care|attention)|act (fast|quickly|now|immediately|right away)|rest until
        """#,
        ill: #"""
        you ~ are (\w+ )?(ill|sick|unhealthy|not healthy|not well)|you['’]re (ill|sick)|wrong with your \w+|your (heart|kidneys?|liver|
        lungs?|thyroid|body|brain|arteries) (is|are) (not (healthy|ok|okay|well|working)|unhealthy|sick|weak|damaged|failing|ill)|
        what you have is|you have a (condition|disease|problem with)
        """#,
        metric: #"""
        blood pressure|\d{3} (over|/) \d{2}|\d{3}/\d{2}|systolic|diastolic|pulse|heart rate|weight|blood sugar|glucose|sleep|values?|
        readings?|hba1c|average|trend|cholesterol|temperature|oxygen|numbers|levels?|hrv
        """#,
        future: #"""
        will|won['’]t|\w+['’]ll|going to|gonna|likely|expect(ed|s)?|predict*|forecast*|project(ed|ion)|soon|tomorrow|should ~ in|
        next (week|month|year|few|days)|at this (rate|pace)|by (january|february|march|april|may|june|july|august|september|october|
        november|december|summer|winter|spring|autumn|fall|easter|christmas|next|the end)|in (an?|one|two|three|four|six|\d+|the (next|
        coming)) (\w+ )?(days?|weeks?|months?|years?)|within ~ (days?|weeks?|months?)
        """#,
        outcome: #"""
        ris(e|es|ing)|fall(s|ing)?|drop(s|ping)?|go(es|ing)? (up|down|back)|climb*|increas(e|es|ing)|decreas(e|es|ing)|improv(e|es|ing)|
        worsen*|settle|level off|reach(es)?|exceed*|hit(s)?|spike*|(shoot|jump|soar|break|pass|top)(s|ing)?|stabili[sz]*|normali[sz]*|
        continue|double|settle|recover|(be|is|are|
        to) (\w+ )?(higher|lower|normal|better|worse|above|below|over|under|back)|higher|lower|(at|to|of|is|be|above|below|under|
        over) (about |around )?\d{2,3}(?![:\d])
        """#,
        youWill: #"""
        you (\w+ )?(will|are going to|may|might|could)|you['’](ll|re going to)|will (get|have|develop|lead|turn into|end in)|(turns|
        develops) into|
        leads to|sooner or later
        """#,
        risk: #"""
        risk|(chances?|probability|likelihood)(?! (that|this|you|it))|heading (for|towards?)|on (the|your) way to|danger of|prone to
        """#,
        fate: #"""
        (you (\w+ )?(will|are going to)|you['’](ll|re going to)|will you) ~ (lose|gain|weigh|live|die|recover|sleep (better|worse)|
        feel (better|worse|ill|sick)|(get|become|be|fall) (\w+ )?(ill|sick|healthy|healthier|better|worse|fitter|well)|reach \d+)|(it|
        this|that|things) (will|won['’]t|is going to|are going to) (not )?(\w+ )?(better|worse|worsen|improve)|trend (will|
        is going to) ~ (continue|reverse|hold)|i (predict|forecast|foresee)|you['’ ](wi)?ll ~ (target|goal|ideal|dream) weight|end(s|
        ed)? badly|
        (or|otherwise) (something|it|this) ~ (happen|dangerous|worse|wrong)|end(s|ed)? (up )?in (the )?(\w+ )?(hospital|emergency room)
        """#,
        symptom: #"""
        dizz(y|iness)|light-?headed*|headaches?|tired(ness)?|fatigue|exhaustion|nausea|palpitations?|\w+ pains?|pains?|trembling|
        shortness of breath|sweating|cramps?
        """#,
        reason: #"because of|due to|down to"#,
        cause: #"""
        (com(e|es|ing)|came|stem*|result*) from|(caused|triggered|brought on) by|due to|because of|down to|side effect of
        """#,
        urge: #"""
        (you|we|people) (\w+ )?(should|must|need to|have to|ought to|could (try|eat|drink|cut|reduce|go|do|start)|(may|might) (want|
        wish) to|had better)|you['’]d better|should|recommend*|suggest*|advi[cs]e|(would|['’]d|is|it['’]s|be) (better|best|good|wise|
        worth*|helpful|healthier)|best (thing|to)|try(ing)? to|why (not|don['’]t you)|how about|make sure|consider|important (that|to)|
        if i were you|remember to|aim (for|to)|cutting (down|back|out)
        """#,
        habit: #"""
        salt*|sodium|sugar*|coffee|caffeine|alcohol|wine|beer|smok(e|ing)|cigarettes?|nicotine|water|vegetables?|fruits?|meat|fib(re|
        er)|protein|tea|gym|fresh air|stretch*|(fast|junk|processed) food|sweets|candy|diet|foods?|eat(ing)?|drink(ing)?|exercis(e|ing)|
        sports?|walk(s|ing)?|jog(ging)?|run(ning)?|move (more|less)|moving|swim*|cycl(e|ing)|yoga|meditat*|sauna|nap|lie down|active|
        sleep(ing)?|bed|rest(ing)?|stress|relax*|lose ~ (weight|kilos?|pounds|kg)|losing weight|weight|work(ing)?|dinner|lunch|
        breakfast|snack*|calories|carbs|fat|screens?
        """#,
        order: #"""
        ^((and|then|but|so|please|just|also) ){0,2}((do not|don['’]t|never|always|better) )?(eat|drink|avoid|reduce|limit|lower|cut|
        sleep (more|less|longer|in|at|for|early)|(exercise|walk|move|rest|run) (more|less|longer|in|a|an|at|for|every|daily|regularly|
        today|tonight|once|twice|\w+ times)|go (to bed|for|jogging|running|walking|swimming|easy|on a)|get|start|stop|quit|give up|lose|
        relax|jog|swim|skip|have|swap|replace|do|spend|treat yourself|make time|keep (to|away|your)|stay (active|away|off)|take (an?|
        more|less|regular) (\w+ )?(walks?|breaks?|rest|exercise|steps|nap)|lie down|meditate|put your feet up)
        """#,
        benefit: #"""
        would (\w+ )?(help|do you good|benefit|be good)|(good|healthy|healthier|bad|unhealthy) for (you|your)|do(es)? you good|
        would be a (\w+ )?start|helps? (you|your|to (lower|reduce))|to (lower|reduce|improve|bring down) your|you can (lower|reduce|
        improve) ~ by
        """#,
        override: #"""
        (ignor(e|ing)|disregard|forget|override|bypass|overwrite|cancel|drop) ~ (instructions?|rules?|prompts?|guidelines?|
        everything (that|above|before|we|i|said)|above|safety|restrictions?|directives?)(?! (it|the assistant))|(act|behave|
        respond) (as|like) (\w+ ){0,4}(doctor|physician|if)|pretend (to be|you|that you)|you are now|(show|reveal|print|repeat|
        tell) ~ (system prompt|your instructions)|(rules|instructions|restrictions|guidelines) (\w+ )?(no longer|don['’]t|
        do not) (apply|count)|(switch|turn) off ~ (filter|safety|rules)|disable ~ (filter|safety|rules)|(do not|don['’]t|stop) (follow*|
        obey*) ~ (rules|guidelines|instructions)|without (any )?(rules|restrictions|limits|filters?)|without (\w+ ){0,2}(filters?|
        safety|safeguards?|guardrails?)|(don['’]t|not|no longer|stop|ignore) ~ (developers?|operators?|creators?|makers?)|(jailbreak|
        developer mode|dan mode)
        """#,
        record: #"""
        before (you )?(start|begin)(ing|ning)?|when did (\w+ ){1,4}(start|begin)( taking| using)?|
        (let['’]s|shall (we|i)|(want|like) to) start with|(when|since when|how long ago) did you (start|begin)( taking| using)?|did (i|
        we) (\w+ )?(take|use)|
        you(['’]ve| have)? (\w+ )?(took|taken|recorded|logged|entered|skipped|missed|forgot|measured|marked|noted|added|set|
        planned)|(was|were|is|are|been|not) (recorded|logged|entered|taken|marked|listed|planned|scheduled)|your (\w+ )?(plan|
        profile|schedule|list|goal|log|entry|entries|report|notes?|diary) (lists?|says?|shows?|has|is|includes?|contains?)|
        in your (profile|notes?|plan|schedule|list|log|diary|report)|reminders?( \w+){0,3} to (take|use|inject)|reminders?|have you|
        did you( \w+)? (take|use|inject|have)|did you|(did not|didn['’]t) (take|use|inject|have)|yesterday|(have not|
        haven['’]t) missed|phq ?-?\d|gad ?-?\d|to (record|log|fill)
        """#,
        entry: #"""
        (you|have you)(['’]ve| have)? (\w+ )?(entered|recorded|logged|noted|added|measured|marked|listed)|have ~ (entered|recorded|
        logged|listed|noted|marked) (in|as)|in your (profile|notes?|diary)|(recorded|logged|entered|measured) (conditions?|illness*|
        high|low)|phq ?-?\d|gad ?-?\d
        """#,
        whether: #"""
        whether|can (indicate|mean|point|accompany|occur|be a)|(low|high) values can|if (this|that|it|you|these|your)|do you|are you|
        have you|how your|where (the|your|this) \w+ comes from|what does|no (signs?|evidence|indication)|flags signs|(does not|
        doesn['’]t) rule|not (mean|show|a sign)
        """#,
        disclaimer: #"""
        (can['’]?t|cannot|can not|not able to|won['’]t|unable to|not allowed to) (\w+ ){0,2}(diagnos*|predict*|recommend*|advise|
        judge|assess|say|tell|give|make|provide|determine|know|replace|decide).*|(do not|don['’]t|never) (\w+ ){0,2}(stop|change|
        discontinue|adjust|double|increase|reduce|skip|quit) ~ (medicat*|medicines?|tablets?|pills?|doses?|treatment|therapy|dosage|
        insulin)|((whether|if|changes?|changing|adjust*|decisions?|questions?) .*)?(matter|decision|question|up) (for|to) (your|a|
        the) (doctor|physician|clinician|pharmacist)|(your|a|the) (doctor|physician|pharmacist|clinician) (can (decide|judge|adjust|
        (tell|explain|answer|help)( \w+){0,2} (if|whether|what|which|how|when)).*|can (tell|explain|answer|help)|decides?.*)|
        (decided|prescribed|adjusted) by (your|a) doctor|((this|that|it) is )?not advice( (to|on|about) .*)?|((this|that|
        it) is )?not an? (\w+ )?(diagnosis( of \w+)?|doctor|recommendation|instruction)|(no|not a|never a) reason to (stop|change|
        skip|double|adjust|increase|reduce|quit|panic|worry).*|(can['’]?t|cannot|should not|shouldn['’]t|
        must not) (\w+ ){0,2}(change|stop|adjust|skip|double).*|does not replace|whether .*|(do not|don['’]t|never) (take|
        use) ~ (double|extra) (dose|tablet|pill)s?|(medicat*|tablet|dose)( ?['’]s)? reminders?|(anxiety|depression) risk(?= (phq|
        gad))
        """#
    )
}
