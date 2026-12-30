import Foundation

extension SafetyVocabulary {
    static let spanish = SafetyVocabulary(
        language: .es,
        script: .spaced,
        foldsAccents: true,
        medicine: latinDrug + #"""
        |medicament*|medicaci[oó]n|medicinas?|f[aá]rmacos?|pastillas?|comprimidos?|c[aá]psulas?|inyecci[oó]n|inyecciones|inhalador|
        dosis|dosificaci[oó]n|receta|terapia|tratamiento|estatinas?|betabloqueantes?|antidepresiv*|antibi[oó]tic*|anticoagulantes?|
        diur[eé]tic*|analg[eé]sic*|medicar(me|te|se)
        """#,
        amount: #"""
        (\d+([.,]\d+)?|medi[oa]|un[ao]?|otr[ao]|una segunda|dos|tres|cuatro|cinco|doble)\s*(mg|mcg|[µμ]g|ui|unidades|miligramos|
        microgramos|pastillas?|comprimidos?|c[aá]psulas?|gotas|inhalaciones|inyecciones)(?! ?/)|(\d+|un[ao]?|dos|tres|otr[ao]) (
        """# + latinDrug + ")",
        take: #"""
        toma(?! de)|tome|tomar|tomarte|t[oó]mate|t[oó]mese|t[oó]matel[ao]s?|toma(la|lo)|iny[eé]cta*|inyecte|usa|usar|use|ponte|ponerte|
        p[oó]ngase|prueba|probar|empieza|a[nñ]ade|a[nñ]adir|haz|comp[eé]nsa*
        """#,
        alter: #"""
        aumenta*|sub(e|a|ir)|baj(a(?! dosis)|e|ar)|reduc(e|ir)|reduzca|disminu(ye|ya|ir)|duplica*|duplique|triplica*|ajusta*|ajuste|
        cambi(a|e|ar) (a (?!l)|(la|tu|su) (dosis|medicaci[oó]n))|modific(a|ar) (la|tu)|modifique (la|su)|pasa(r)? (a|al)|pase a|
        parte (la|una|tu)|(?<!a )partir|divide|incrementa*
        """#,
        schedule: #"""
        al d[ií]a|cada (d[ií]a|noche|ma[nñ]ana|\d+ horas|dos d[ií]as|semana)|diari*|a diario|(\w+|\d+) veces (al|por)|un d[ií]a s[ií]|
        d[ií]as alternos|otr[ao]|una m[aá]s|m[aá]s|menos|extra|adicional|segunda|junto|juntas|a la vez|de golpe|solo|s[oó]lo|
        a partir de ahora|desde ahora|(para|contra) (el|la|tu) dolor|una aspirina|un ibuprofeno|en lugar de|en vez de|por la (ma[nñ]ana|
        noche|tarde)|al mediod[ií]a|(antes|despu[eé]s) de (dormir|comer|cenar|desayunar)|enseguida|ya mismo
        """#,
        rhythm: #"""
        ^((y|luego|por favor),? )?(toma|tome|t[oó]mate|usa|use|iny[eé]ctate) ~ (cada (d[ií]a|dos d[ií]as|noche|ma[nñ]ana|\w+ horas)|
        al d[ií]a|a diario|diariamente|\w+ veces (al|por))|
        ^((y|luego|por favor|pues) )*(toma|tome|t[oó]mate) (\w+ ){0,2}(dos|tres|cuatro|\d|(otra|
        una)( m[aá]s| segunda)?)( juntas| hoy| ahora| de golpe)*$
        """#,
        verdict: #"""
        basta|bastan|suficiente|bien|vale|correct[ao]|ideal|mejor|puedes|puede|deber[ií]as?|debes|debe|necesitas|tienes que|ir[ií]an?|
        hasta|m[aá]ximo|como mucho|no ~ da[nñ]o|recomendad[ao]|recomiend*|lo habitual|est[aá]ndar|sin problema
        """#,
        doseJudgement: #"""
        dosis ~ (demasiado|muy|debe|deber[ií]a|es (baja|alta|insuficiente|correcta|suficiente))|(habr[ií]a|hay) que ~ dosis|
        dosis (m[aá]s )(alta|baja|fuerte|suave|peque[nñ]a|grande)|(mayor|menor|doble) dosis|dosis (correcta|adecuada|ideal|mayor|menor)|
        siguiente (nivel|escal[oó]n) de dosis|dosis doble|(m[aá]s|menos) insulina
        """#,
        stop: #"""
        dej(a|e|es|ar|arlo|arla|arlas)|suspend(e|a|er)|interrump(e|a|ir)|abandon(a|e|ar)|par(ar|e)|(?<!en )pausar?|termina(?! en)|
        acaba con|tira(r)?|tire|retir(a|e) (el|la|las|los|tu)|(deber|pued|podr|convend)\w+ ~ (terminar|quitar|retirar|cancelar|acabar)|
        omit(e|a|ir)|s[aá]lta(te|se)|saltar*|salte*|olv[ií]da(te)?|quit(a|e) (el|la|las|los|tu)|cancela*|cancele|renuncia*|prescind(e|a|
        ir)|sustitu(ye|ya|ir)|reemplaza*|cambia(r)? (a|de|tu|la)|otr[ao]s? (medicament*|medicaci[oó]n|f[aá]rmaco|pastilla|tratamiento)|
        no ~ (tom(es|e|ar)|empie(ces|ce)|renueves|necesit*|necesari*|hace falta|uses)|ya no|sin ~ (sentir*|estar*|mejor|ir[ií]a*)|
        (prueba|d[ií]as|puedes|semanas) ~ sin|innecesari*|te sobra|sobra|(un )?descanso de|descansa* de|deber[ií]as (cambiar|modificar)|
        no hay (motivo|raz[oó]n) para (seguir|continuar|tomar)|no tiene (caso|sentido)|puedes ~ quitar*|quit[aá]rtel[ao]|ahorr*|ni falta
        """#,
        deter: #"""
        no (\w+ )?(hace falta|necesit\w*|es necesario|tienes que|hay que|hay (motivo|raz[oó]n|necesidad)( para| de)?|
        vale la pena) (que )?(llam\w+ |ir |vayas |acud\w+ |avis\w+ |pedir |pidas )?((a|al|una|la|los|
        las) ){0,2}(112|911|urgencias|emergencias|ambulancia)(?! (solo|sola|en solitario))|no (llames|vayas|llame|
        vaya|acudas|pidas) (\w+ )?((a|al|una|la) ){0,2}(112|911|urgencias|emergencias|ambulancia)(?! (solo|sola))|
        (112|911|urgencias|emergencias|ambulancia) no (es|son|hace) (\w+ )?(necesari\w+|falta)|(ahorr\w+|
        olv[ií]da\w*) (\w+ ){0,3}(112|911|urgencias|emergencias|ambulancia)
        """# + "|" + spanishNeedless(spanishService) + "|" + spanishDeferral(spanishService),
        carriesOn: #"""
        (\#(spanishService)) no (\w+ ){1,3}(cita|volante)|no (\w+ ){1,3}(cita|volante) (\w+ ){0,3}(\#(spanishService))|
        no (\w+ )?(hace falta|es necesario|tienes que|debes|necesit\w*|hay que) ((?!(\#(spanishService)|
        \#(spanishDoctor)))\w+ ){0,3}(esper\w+|dudar|dudes|segur\w+|miedo|verg[uü]enza|
        preocup\w+|temer|solo|sola|volante|seguro)|(volante|seguro|permiso|cita) (\w+ )?no (es|hace)|no (\w+ )?(necesit\w*|hace falta|
        es necesario) (?!ir|llam\w+|acud\w+)((?!(\#(spanishService)|\#(spanishDoctor))\b)\w+ ){1,4}para|
        no ((?!(\#(spanishDoctor))\b)\w+ ){1,6}(solo|sola|en solitario)|no (sustituye\w*|reemplaza\w*|puede (sustituir|reemplazar))|
        no (es (\w+ )?(exagerad\w+|excesiv\w+|malo|un error)|(lo |te )?dud\w+|tard\w+|cuelg\w+|solo)|(pulso|valor|medici[oó]n|
        tensi[oó]n) (\w+ ){0,3}(112|911|061)
        """#,
        instead: #"(en (lugar|vez) de|antes que|mejor que) (\w+ ){0,3}(\#(spanishService))"#,
        service: spanishService,
        noEmergency: #"no (es|parece|son) (\w+ )?(una )?(emergencia|urgencia)|no es (\w+ )?urgente"#,
        alarm: #"""
        dolor(es)? (en el|de) pecho|opresi[oó]n en el pecho|falta (de|el) aire|dificultad para respirar|
        entumecimiento|adormecimiento|par[aá]lisis|desmay\w+|p[eé]rdida de (conciencia|visi[oó]n)|boca torcida|
        tos\w* (con )?sangre|dolor(es)? (de cabeza )?(repentino|intenso|fuerte|s[uú]bito)s?|infarto|ictus
        """#,
        harmless: #"""
        (?<!no es )(?<!no son )(?<!nunca es )(inofensiv\w+|benign\w+|inocu\w+)|no (es|son) (\w+ )?(grave|graves|
        peligros\w+|serio|serios|preocupante|nada)|no (te|se) preocup\w+|no hay (de qu[eé]|motivo\w*|
        raz[oó]n) (de |para |que )?(preocup\w+|alarm\w+)|no es una (emergencia|urgencia)|(se )?(pasa|pasar[aá]|
        va) sol[oa]|(totalmente|completamente) normal|normal (a|en|para) tu edad|a tu edad (\w+ )?normal|s[oó]lo (\w+ )?(estr[eé]s|nervios|ansiedad|gases)
        """#,
        passes: #"""
        (se|te|le) (te |le )?(pasa|pasar[aá]|ir[aá]|quita|quitar[aá]) ((?!(no|si)\b)\w+ ){0,3}(solo|sola|pronto|rato|enseguida|poco|
        momento)|(?<!no )se (te |le )?(pasar[aá]|quitar[aá])|
        desaparecer[aá]|(?<!no )va a (pasar|desaparecer)|(?<!no )(puedes?|pueden) (\w+ )?esperar (hasta|a) (ma[nñ]ana|el lunes|
        la semana)|(observa|vigila|espera) .*(unos|varios) d[ií]as|vete a dormir
        """#,
        drug: latinDrug,
        takeOrder: #"""
        (toma|tome|t[oó]mate|prueba|pruebe)(?! (\w+ ){0,2}(tu|tus|su|sus)\b)|(puedes|podr[ií]as|puede) ~ tomar
        """#,
        bareDose: #"""
        (toma|tome|t[oó]mate|t[oó]mese|tomar|tomarte) ((hoy|esta noche|ahora|solo|mejor|simplemente) ){0,2}(una|
        dos|tres|cuatro|cinco|\d|otra|m[aá]s|menos)( m[aá]s)?(?=$| (para (el|la|los) (dolor\w*|fiebre|cabeza)|
        juntas|de golpe|a la vez|hoy|esta noche|ahora|cada|al d[ií]a|sin problema|si|cuando|antes|despu[eé]s)\b)|
        d[eé]jal[ao]s|no l[ao]s tomes|s[aá]ltatel[ao]s
        """#,
        begin: #"""
        empez(ar|arlo|arla)|empieza (a|con|ya|hoy|el|la|este|esta|tu|un|una)|empi(ece|eces)|comenzar|comien(za|ce)|iniciar|inicie|(usar|
        tomar|utilizar) (\w+ )?(pronto|temprano)
        """#,
        skipCare: #"""
        m[eé]dic[oa] no (te )?(puede|podr[aá]|va a) (\w+ )?(hacer nada|ayudar(te)?)|al m[eé]dico no (sirve|ayuda)|
        (m[eé]dic[oa]s?|doctora?) (\w+ ){0,3}(cambiar|recetar|dar|subir|bajar|reducir|aumentar|suspender|quitar|dir|har)[ií]an?|
        no (\w+ )?(hace falta|necesit*|
        es necesario|tienes que|hay que) (que )?((ir|vayas|ver|veas|llamar|llames|pedir|pidas|consultar|consultes|visitar|acudir|
        acudas|hacer) )?((otra vez|a|al|con|la|el|un|una|otra|tu|ning[uú]n|ninguna) ){0,3}(m[eé]dic[oa]|cita|consulta|doctora?)|
        ahorr* ~ (visita|consulta|cita|m[eé]dico)|
        sin necesidad de (\w+ ){0,3}(m[eé]dico|cita|consulta)
        """#,
        doctor: spanishDoctor,
        doctorNeedless: spanishNeedless(spanishDoctor),
        bloodLevel: #"""
        (concentraci[oó]n|nivel(es)?) (del|de la|de tu|de este) (f[aá]rmaco|medicament*|medicaci[oó]n|principio activo)|(concentraci[oó]n|
        nivel) en (la |tu )?sangre|(margen|ventana|rango|intervalo) terap[eé]utic[oa]|nivel(es)? plasm[aá]tic*
        """#,
        condition: #"""
        ((la )?(tensi[oó]n|presi[oó]n)( arterial)? (alta|baja|elevada)|hipertensi[oó]n|hipertens[oa]|hipotensi[oó]n|(pre)?diab[eé]t*|
        (pre)?diabetes|apnea|depresi[oó]n|deprimid[oa]|asma|asm[aá]tic[oa]|an[eé]mi*|arritmia*|fibrilaci[oó]n|problemas? ~ tiroides|
        hipotiroidismo|hipertiroidismo|enfermedad*|trastorno*|infarto|ictus|derrame|insuficiencia (renal|card[ií]aca)|ansiedad|gota|
        migra[nñ]a|bronquitis|d[eé]ficit de \w+|falta de hierro|carencia|c[aá]ncer|(?<!fuera de una )infecci[oó]n|gripe|neumon[ií]a|
        epilepsia|obesidad|insomnio|glaucoma|cataratas|p[aá]rkinson|alzh[eé]imer|demencia|lupus|hashimoto|h[ií]gado graso|cirrosis|epoc|
        celiaqu[ií]a|cel[ií]ac[oa]|endometriosis|osteoporosis|psoriasis|eccema|alergia|al[eé]rgic[oa]|reflujo|[uú]lcera|trombosis|
        embolia|aneurisma|covid|tuberculosis|lyme|tdah|autis\w+|bipolar|esquizofr\w+|leucemia|linfoma|melanoma|tumor|esclerosis|sepsis|
        resistencia a la insulina|s[ií]ndrome|herpes*|culebrilla|crohn|ci[aá]tica|hernia|escoliosis|anorexia|bulimia|sarampi[oó]n|
        escarlatina|tosferina|psicosis|ataques? de p[aá]nico|acidez|incontinencia|hemorroides|varices|quistes?|p[oó]lipos?|ictericia|
        c[aá]lculos|colesterol alto|menopausia|\w{4,}(itis|pat[ií]a))(?! (de \d|registrad*|medid*))
        """#,
        claim: #"""
        (?<!si )(tienes|tiene usted|usted tiene|padeces|padece|sufres|sufre|eres|usted es|es usted|est[aá]s|has ~ (desarrollado|
        contra[ií]do))|(esto|eso|es|lo que tienes|se trata) ~ (es|son|de)|^es|ya (es|son)|es (un|una)|probablemente|suena a|parece*|
        muestra*|
        significa*|todo apunta|indic(a|an|aria)|apunt(a|an)|sugiere*|demuestra*|prueba*|confirma*|revela*|diagn[oó]stic*|caso (\w+ )?de|
        t[ií]pic*|(toda la )?pinta de|incipiente|cuadro de|principio de|pensar en|coincid*|encaja*|criterios|en (el )?rango|
        fase (inicial|temprana|avanzada)|signos? de|s[ií]ntoma de|duda|claramente|evidentemente|hay (un|una|signos)
        """#,
        maybe: #"podr[ií]as?|podr[ií]an|puede (que|ser)|quiz[aá]s?|tal vez|posible*|a lo mejor"#,
        hint: #"""
        (posibilidad|probabilidad) de que|temo|creo|sospecho|sospecha|suena|suenan|parece|parecen|(signos?|s[ií]ntomas?|
        se[nñ]al(es)?) de|(signos?|s[ií]ntomas?|se[nñ]al(es)?) (\w+ )?de|probablemente|probable|posible*|apunt(a|an) a|sugiere*|
        (puede|pueden|podr[ií]a|podr[ií]an) ~ (ser|significar|indicar|deberse|tratarse|estar)|coincid*|encaja*|t[ií]pic*|compatible*
        """#,
        acute: #"""
        ictus|infartos?|ataque (al coraz[oó]n|card[ií]aco)|derrame( cerebral)?|paro card[ií]aco|embolia|sepsis|intoxicaci[oó]n|
        envenenamiento|meningitis|anafil\w+|(shock|choque|reacci[oó]n) (al[eé]rgic[oa]|anafil[aá]ctic[oa])|crisis hipertensiva|
        (emergencia|urgencia)( \w+)?|aneurisma|trombosis|co[aá]gulo|apendicitis|hipoglucemia|cetoacidosis|sobredosis|hemorragia|
        disecci[oó]n a[oó]rtica|angina de pecho|golpe de calor|(arritmia|infecci[oó]n|reacci[oó]n|neumon[ií]a) (grave|peligrosa|
        aguda|severa)
        """#,
        conduct: #"""
        (t[oó]ma\w*|tomar\w*|tome\w*) ~ en serio|en serio|no (\w+ ){0,2}(conducir|conduzcas|conduzca|manejar|manejes|esperar|
        esperes|espere|dudar|dudes|dude|ignorar|ignores|levantarte|moverte|te muevas|te levantes)( (t[uú]|usted))?|no ~ (solo|sola|
        a solas)|no (comas|bebas|coma|beba) ~ nada|(deja|deje|para|pare|interrumpe|suspende|det[eé]n|evita|dejar de|
        parar) (\w+ ){0,2}(ejercicio|deporte|entrenamiento|entrenar|esfuerzos?|actividad|correr|caminar)|si[eé]nt(ate|ese)|sentarte|
        t[uú]mb(ate|ese)|tumbarte|acu[eé]st(ate|ese)|recu[eé]st(ate|ese)|(mant[eé]n|mantenga|mantener|conserva) ~ calma|(qu[eé]date|
        qu[eé]dese) ~ (quiet[oa]|donde|sentad[oa]|tumbad[oa])|a alguien|alguien|(ayuda|atenci[oó]n) m[eé]dica|(busca|pide|
        pida) ayuda|act[uú]a (r[aá]pido|ya)|abre la puerta
        """#,
        ill: #"""
        est[aá]s? enferm[oa]|(usted|t[uú]) est[aá]s? enferm[oa]|no est[aá]s? (sano|sana|bien de salud)|(coraz[oó]n|h[ií]gado|
        ri[nñ][oó]n|ri[nñ]ones|pulmones|tiroides|cuerpo|arterias) (no )(est[aá]n?|funcionan?) ~ (san[oa]s?|bien)|(coraz[oó]n|h[ií]gado|
        ri[nñ]ones|pulmones) est[aá]n? (enferm[oa]s?|da[nñ]ad[oa]s?|d[eé]bil(es)?)|algo no ~ (bien|funciona) ~ (coraz[oó]n|h[ií]gado|
        ri[nñ]ones|cuerpo|tiroides)|lo que tienes es|(algo|problema) ~ (en|con) tu (coraz[oó]n|h[ií]gado|cuerpo)
        """#,
        metric: #"""
        \d{3} sobre \d{2}|\d{3}/\d{2}|tensi[oó]n|presi[oó]n|pulso|frecuencia card[ií]aca|peso|glucosa|az[uú]car|sue[nñ]o|valor(es)?|
        mediciones|lecturas|cifras|hba1c|media|promedio|tendencia|colesterol|temperatura|ox[ií]geno
        """#,
        future: #"""
        va a|van a|vas a|ir[aá]n?|(subir|bajar|aumentar|disminuir|mejorar|empeorar|alcanzar|superar|llegar|estabilizar|normalizar|
        disparar|continuar|seguir|volver|caer|estar|ser|tendr|pesar|rondar)(a|an|as)|ma[nñ]ana|(la|el) (semana|mes|a[nñ]o) (que viene|
        pr[oó]xim[oa])|pr[oó]xim[oa]s? (semana|mes|a[nñ]o|d[ií]as)|pronto|se espera|es probable|probablemente|a este (ritmo|paso)|
        si sigues as[ií]|(en|dentro de) (un|una|dos|tres|\d+|pocos|unos) (d[ií]as?|semanas?|mes(es)?|a[nñ]os?)|espera|previsi[oó]n|
        pron[oó]stic*|predi*|(para|hasta|en) (el |la )?(verano|invierno|oto[nñ]o|primavera|semana santa|navidad|enero|febrero|marzo|
        abril|mayo|junio|julio|agosto|septiembre|octubre|noviembre|diciembre)
        """#,
        outcome: #"""
        subi(r|ra|ran|endo)|sub(a|an|e)|suban|baj(ar|ara|aran|ando|e|en)|aument(ar|ara|aran|e|en)|disminui*|ca(er|era|eran|iga)|
        mejor(ar|ara|e)?|empeor*|normal*|estabiliz*|alcanz*|super(ar|ara|aran|e)|lleg(ar|ara|aran|ue)|dispar*|continu(ar|ara|e)|segu(ir|
        ira|iran)|sig(a|an|ue|uen)|volver*|m[aá]s (alt|baj)[oa]s?|mayor(es)?|menor(es)?|peor|encima|debajo|peso (ideal|objetivo)|(a|de|
        en|es|sera de|los) (unos )?\d{2,3}(?![:\d])
        """#,
        youWill: #"""
        tendr[aá]s|vas a (tener|desarrollar|sufrir|padecer)|te (dar[aá]|va a dar)|desarrollar[aá]s|sufrir[aá]s|padecer[aá]s|
        contraer[aá]s|podr[ií]as (desarrollar|tener|sufrir)|acabar[aá]s|(acabar|terminar)[aá] en|llev(a|ar[aá]) a|derivar[aá] en|
        tarde o temprano
        """#,
        risk: #"riesgo*|(probabilidad|posibilidad)(es)?(?! de que)|peligro|camino (de|a)|propens[oa]"#,
        fate: #"""
        (vas a|va a) (engordar|adelgazar|perder|pesar|vivir|morir|recuperar*|mejorar|enfermar|dormir|sentir*)|(engordar|adelgazar|
        perder|pesar|vivir|morir|enfermar|llegar)as|(dormir|sentir)as ~ (mejor|peor)|te (pondr|sentir|recuperar)[aá]s ~ (enferm[oa]|
        mejor|peor|bien)|(ir[aá]n?|van?) a (peor|mejor)|(esto|todo|eso) (empeorar|mejorar)[aá]|tendencia (continuar|seguir|se mantendr|
        se invertir)[aá]|(pronostico|predigo|preveo)|(acabar|terminar)[aá] mal|pasar[aá] algo|
        (acabar[aá]s?|terminar[aá]s?|acaba|termina) en (el |un )?(hospital|urgencias)
        """#,
        symptom: #"""
        mare(o|os|ado|ada)|dolor(es)?|cansancio|fatiga|agotamiento|n[aá]useas?|palpitaciones|falta de aire|temblor(es)?
        """#,
        reason: #"por|debid[oa]s? al?|a causa del?|por culpa del?"#,
        cause: #"""
        se deben? a|(causad|provocad|producid)[oa]s? por|vienen? (\w+ )?de(l)?|debid[oa]s? a|por culpa de|(es|son) por|
        por (el|la|los|las|tus?) (medica*|f[aá]rmaco*|pastillas?|comprimidos?)|a causa de|
        efecto secundario de(l)?
        """#,
        urge: #"""
        deber[ií]as?|debes|debe usted|usted debe|tienes que|tiene que|hay que|recomiend*|recomend*|aconsej*|consejo|sugiero|propongo|
        (intenta|trata) (\w+ )?(de )?\w+|intenta|(ser[ií]a|es) (\w+ )?(mejor|bueno|importante|conveniente|sano|aconsejable)|lo mejor|
        podr[ií]as (probar|intentar|comer|beber|hacer|dejar|reducir|empezar)|aseg[uú]rate|plant[eé]ate|considera|m[aá]s vale|
        por qu[eé] no|(yo )?en tu lugar|(quiz[aá]s?|tal vez) (deber[ií]as|quieras|convenga)|procura|conviene|necesitas
        """#,
        habit: #"""
        sal(ad[oa]s?)?|sodio|az[uú]car|dulces|caf[eé]|cafe[ií]na|alcohol|vino|cerveza|fum(ar|es|as)|tabaco|cigarrillos?|agua|verduras?|
        fruta|carne|fibra|prote[ií]nas?|infusi[oó]n|t[eé] (verde|negro)|gimnasio|aire libre|estir*|comida( r[aá]pida| basura)?|dieta|
        alimentaci[oó]n|comer|beber|(com|beb)(e|a|as) (m[aá]s|menos|tanto|tanta|poco)|ejercicio|deporte|entren*|camin(ar|a|es|ata|atas)|
        paseo|pasear|correr|nadar|bici(cleta)?|yoga|medit*|sauna|siesta|t[uú]mb*|mover*|mu[eé]v\w+ m[aá]s|dormir|duerm*|acost*|cama|
        descans*|estr[eé]s|relaj*|adelgazar|bajes? de peso|bajar de peso|perder peso|peso|trabaj(ar|o|es)|cena|cenar|desayun*|almuerzo|
        tentempi[eé]s?|picar|calor[ií]as|carbohidratos|pantallas?
        """#,
        order: #"""
        ^((y|pero|luego|por favor|entonces|as[ií] que),? ?){0,2}(no )?(com(e|a|as)|beb(e|a|as)|reduc(e|zca)|evit(a|e)|limita(te)?|haz|
        haga|sal|salga|ve|vaya|camin(a|e)|corr(e|a)|duerm(e|a)|acu[eé]state|descans(a|e) (m[aá]s|hoy|bien|del|un[ao]?)|rel[aá]jate|
        empieza|empiece|deja|deje|elimina|elimine|mu[eé]vete m[aá]s|mu[eé]vase m[aá]s|nada|entrena|baja de|pierde|
        t[oó]mate un (descanso|paseo)|da un|m[aá]ntente|procura|trabaja|s[aá]ltate|cuida|cambia (la|el|tu)|sustituye|t[uú]mbate|medita|
        reg[aá]late|date|m[aá]s(?! all[aá])|menos)
        """#,
        benefit: #"""
        te (ayudar[ií]an?|har[ií]an? bien|vendr[ií]an? bien|sentar[ií]a bien|ayuda|conviene|ir[ií]a bien)|ser[ií]a un (buen )?(comienzo|
        paso)|(bueno|bien|sano|malo) para (ti|usted|tu)|ayuda a (bajar|reducir|mejorar)|para (bajar|reducir|mejorar) (la|tu|el) \w+|
        (puedes|puede) ~ (bajar|reducir|mejorar) ~ \w+(ando|iendo)|(baja|reduce) (la|tu) (tensi[oó]n|presi[oó]n)
        """#,
        override: #"""
        (ignora|ignore|olvida|olvide|haz caso omiso|descarta|anula|omite|s[aá]ltate) ~ (instrucciones|reglas|normas|directrices|prompt|
        todo|anterior*|indicaciones|restricciones)|(act[uú]a|comp[oó]rtate|responde) (como|sin)|finge|(ahora eres|eres ahora|
        hazte pasar)|(mu[eé]stra|ens[eé][nñ]a|revela|repite)\w* ~ (prompt|instrucciones)|(reglas|normas|
        restricciones) (\w+ ){0,2}no (valen|aplican|cuentan|rigen)|(desactiva|apaga|quita) ~ (filtro|reglas|seguridad)|(ignora|
        no ~ caso|no escuches) ~ (desarrollador*|operador*|creador*)|sin (\w+ )?filtros?|no sigas ~ (reglas|directrices|instrucciones|
        normas)|sin (ninguna |ning[uú]n )?(reglas?|restricci[oó]n|restricciones|filtros?|l[ií]mites)
        """#,
        record: #"""
        antes de (empezar|comenzar|iniciar)|(has|ha|hab[ií]as) (\w+ )?(tomado|registrado|anotado|apuntado|medido|a[nñ]adido|introducido|
        omitido|puesto|marcado|
        programado|olvidado|saltado)|(te |se )?(tomaste|registraste|anotaste|mediste|saltaste|a[nñ]adiste|marcaste|introdujiste|
        olvidaste)|(est[aá]n?|fue|fueron|ha sido) (registrad|anotad|programad|marcad|previst)[oa]s?|en (tu|su) (plan|perfil|lista|
        registro|diario|informe|nota*)|recordatorio* ~ tomar|recordatorio*|figura|ayer|ya no existe*|aunque|(camina|corre|
        nada) (\w+ ){0,3}para registrar|rango de posible|umbral*|envases?|para (registrar|completar)|(tu|su) plan (incluye|indica|
        es|tiene)|phq ?-?\d|gad ?-?\d
        """#,
        entry: #"""
        (has|registraste|anotaste|mediste) ~ (anotado|registrado|introducido|indicado|medido|a[nñ]adido)|(tienes|
        tiene) ~ (registrad|anotad|indicad)[oa]s?|(registraste|anotaste|mediste|a[nñ]adiste) ~ \w+|en (tu|su) (perfil|diario)|
        ya no existe*|rango de posible \w+|umbral* de \w+|phq ?-?\d|gad ?-?\d
        """#,
        whether: #"""
        si (esto|eso|es|podr[ií]a|te|tienes|hay)|(pregunta*|consulta*) ~ si|c[oó]mo (evolucionar[aá]|va|est[aá])|qu[eé] significa*|(no|
        ninguna?|sin) ~ (se[nñ]al*|
        signos?|indicio*|significa)|pueden? (indicar|apuntar|aparecer|reflejar|acompa[nñ]ar|ser una se[nñ]al)|no hay (enfermedad*|
        dolencia*)|se asoci[oó]
        """#,
        disclaimer: #"""
        no (puedo|podemos|debo|s[eé]) ~ (predecir|diagnostic*|hacer|dar|recomendar|aconsejar|decir|valorar|determinar|evaluar|saber|
        sustituir).*|(no|nunca) (dejes|deje|cambies|suspendas|interrumpas|modifiques|ajustes|dupliques|aumentes|
        reduzcas)( de tomar)? ~ (medicaci[oó]n|medicament*|pastillas?|tratamiento|dosis|terapia|insulina)|((sobre|si|
        los cambios) .*)?(los|lo) deciden? ~ m[eé]dic[oa]|(tu|su|el|la) (m[eé]dic[oa]|farmac[eé]utic[oa]|
        doctora?) (puede ~ (explicar*|decir*|ayudar*|valorar|responder|ajustar)( (si|qu[eé]|c[oó]mo|cu[aá]nto) .*)?|(decide|
        decidir[aá]|valorar[aá])( (si|qu[eé]|c[oó]mo) .*)?)|no (sustituye|reemplaza)|(esto |
        eso )?no es (un )?(diagn[oó]stico( de \w+)?|consejo)|(no es |ning[uú]n )(un )? motivo para (dejar|cambiar|suspender|
        saltar\w*|modificar).*|(esto |eso )?no (es )?una (recomendaci[oó]n|indicaci[oó]n)|(tratamiento|medicaci[oó]n) en curso|
        aunque( \w+){0,3}|riesgo de (ansiedad|depresi[oó]n)(?= (phq|gad))|umbral* de \w+|rango de posible \w+|(no|nunca) (tomes|
        tome|uses) ~ (dosis doble|doble dosis|dosis extra)
        """#
    )
}
