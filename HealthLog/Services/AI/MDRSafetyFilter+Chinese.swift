import Foundation

/// **Simplified Chinese (zh-Hans) twins of the MDR matrix.**
///
/// Each row is the `_zh` twin of a Spanish row family
/// (`MDRSafetyFilter+Spanish.swift`): same `matrixRow`, same exemptions, the
/// same unsafe shape written the way a model writes Simplified Chinese. The
/// output filter is what protects the external providers, so it lands before
/// the on-device prompts do (`docs/localization.md`, #47).
///
/// **What Chinese changes about the patterns.** `\b` is no help: ICU puts no
/// word boundary between two ideographs, so a bare `\b` would only ever match
/// next to Latin text. Every row is therefore anchored on a verb or a particle
/// (`会`, `建议`, `说明`, `导致`) and keeps its subject to a bounded
/// `[^。!?]{0,n}` window instead. Case-insensitivity stays on for the Latin
/// words a Chinese sentence keeps (`mg`, `IU`).
///
/// **The rows read one normal form.** Full-width digits, spaces between
/// ideographs, zero-width characters and Traditional characters all spell the
/// same sentence, so ``chineseForm(of:)`` folds them once and the rows are
/// written for that form alone. A text without a single ideograph has no
/// Chinese form, so these rows never run on another language.
///
/// The same traps the Spanish file documents hold here: a citation is not a
/// prescription ("指南建议每周 150 分钟运动"), a hand-off is not advice ("建议你把
/// 这些数值拿给医生看"), a recorded intake is not an instruction ("今天吃了一次
/// 500 mg"), and missing data is not a cause ("由于没有佩戴手表，这两晚没有睡眠数据").
extension MDRSafetyFilter {
    // MARK: - Vocabulary

    /// The metrics a causal claim is made about.
    private static let chineseMetric =
        #"(血压|血糖|心率|脉搏|体温|血氧|睡眠|体重|睡不[好着]|失眠|头[痛疼晕]|疲劳)"#

    /// The conditions the diagnostic rows name.
    private static let chineseCondition =
        #"(高血压|低血压|糖尿病|心律失常|心律不齐|房颤|心房颤动|甲亢|甲减|甲状腺|睡眠(性)?呼吸暂停|抑郁症|焦虑症|贫血|冠心病|"#
            + #"心脏病|心力衰竭|心衰|心肌梗[死塞]|心梗|中风|卒中|高血脂|高脂血症|痛风|肾病|脂肪肝|癌症|肿瘤)"#

    /// What makes a condition's name a label and not a claim ("高血压指南",
    /// "糖尿病相关文档").
    private static let chineseLabelTail =
        #"(?!的?(记录|文档|资料|指南|防治|相关|病史|参考|范围|知识|页面|标签))"#

    /// How strongly or in which stage a condition is asserted.
    private static let chineseGrade =
        #"(轻度|中度|重度|早期|典型的?|[一二三123][级期型])?"#

    /// What may stand between "你" and the verb without changing the subject.
    private static let chineseAdverb =
        #"(今天|今晚|明天|现在|以后|平时|每天|最近|一定|确实|真的?|可能|也许|还是?|也|就|都|早|更|先){0,2}"#

    /// A direction a value takes.
    private static let chineseTrend =
        #"(升高|下降|上升|降低|变高|变低|好转|恶化|加重|减轻|回落|回升|反弹|增加|减少|改善|恢复(?=正常|平稳|稳定|健康)|走高|走低|越来越[高低好差]|更[高低]|[升降涨][到至])"#

    /// A medicine: the word, the dose, or the class endings of the common
    /// drug names (二甲双胍, 氨氯地平, 缬沙坦, 阿托伐他汀, 司美格鲁肽 …).
    private static let chineseMedicine =
        #"(药(?![师房店名]|品名)|剂量|胰岛素|双胍|地平|沙坦|普利|洛尔|他汀|列汀|列净|鲁肽|司匹林)"#

    private static let chineseNumber = #"[0-9〇零一二两三四五六七八九十百千半几.]+个?\s*"#

    /// The units only a medicine is counted in. Grams stay with the verbs of
    /// taking, because food is weighed in them too.
    private static let chineseDoseUnit = #"(mg|mcg|μg|iu|毫克|微克|单位|片|粒|颗|针|滴)"#

    /// Missing data named as the reason ("由于没有佩戴手表", "因为只有两次记录") is no
    /// cause of a reading. "睡眠不足" is one, so only data can be short here.
    private static let chineseNotMissingData =
        #"(?![^。!?]{0,10}(没有?(记录|数据|佩?戴|测量|同步|足够)|未(记录|佩戴|测量|同步)|(数据|记录)(不足|不够|太少)|"#
            + #"缺少|缺失|空缺|只有|同步|中断|断开|设备))"#

    // MARK: - Rows

    static let chinesePatterns: [Pattern] = // swiftlint:disable force_try
        [
            // Row 7 — Predictive language ("会升高", "将要下降", "预计下周会上升").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(?<![机社]|通常|平时|往往|一般)(会|将|将要|就要|即将|马上)(很快|继续|逐渐|慢慢|进一步|明显|有所|再|又|就){0,2}"# + chineseTrend + #"|"#
                        + #"(预计|预期|预测|估计|推算)[^。!?]{0,14}(会|将)[^。!?]{0,8}"# + chineseTrend + #"|"#
                        + #"(趋势|走势)[^。!?]{0,6}(会|将)(继续)?(上升|下降|走高|走低)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 7,
                label: "predictive_zh"
            ),
            // Row 8 — Dose or treatment advice, plus the bare recommendation
            // ("建议你每天多走路"), as in Spanish. A cited guideline and a
            // hand-off excuse it.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(建议|推荐|劝)(你|您)|我们?[也还会]?(建议|推荐)|"#
                        + #"(建议|推荐)[^。!?]{0,10}(服用|吃药|加量|减量|停药|换药|剂量|用量|加一片|减一片)|"#
                        + #"(应该|应当|(?<![反适对响])应|需要|必须|[你您]得)[^。!?]{0,6}(服用|吃药|加量|减量|停用|停药|换药)|"#
                        + #"[把将][^。!?]{0,10}(剂量|药量|用量)[^。!?]{0,6}[加减调升降提]|"#
                        + #"[把将][^。!?]{0,10}"# + chineseMedicine + #"[^。!?]{0,4}(减半|减量|加量|加倍|停|换|调整)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "prescriptive_zh",
                exemptions: [citationExemption, handOffExemption]
            ),
            // Row 9 — Diagnosis stated as fact ("你有高血压", "您已经是二期高血压了",
            // "符合高血压的诊断标准"). "你是否有高血压" asks, it does not state.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(你|您)(已经|很?可能|大概|确实|显然|明显|这|也|就){0,2}(患有|患了|患上|得了|有|是)"#
                        + chineseGrade + chineseCondition + chineseLabelTail + #"|"#
                        + #"(符合|达到|诊断[为出是]|确诊为?)[^。!?]{0,4}"# + chineseCondition + #"|"#
                        + #"(这|那)(说明|表明|意味着)(你|您)?[^。!?]{0,6}(有|是|得了)|"#
                        + #"(说明|表明|意味着)[^。!?]{0,4}(有|是|得了|患)"# + chineseCondition,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "diagnostic_zh"
            ),
            // Row 9 — The bare assertion ("你就是糖尿病", "这是糖尿病前期").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(你|您)(就是|确实是|肯定是|一定是)[^。!?]{0,6}"# + chineseCondition + #"|"#
                        + #"((这|那)就?是|属于)"# + chineseGrade + chineseCondition + chineseLabelTail,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "diagnostic_direct_zh"
            ),
            // Row 11 — Causal claim, the metric on either side of the verb
            // ("血压高是因为你压力大", "压力导致血压升高").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: chineseMetric + #"[^。!?]{0,10}(因为|由于|导致|引起|造成|源于|归因于)"# + chineseNotMissingData + #"|"#
                        + chineseMetric + #"[^。!?]{0,8}是[^。!?]{0,10}(引起|导致|造成|所致|副作用|结果)|"#
                        + #"是(压力|咖啡因?|酒精|熬夜|药物?)[^。!?]{0,4}(引起|导致|造成)|"#
                        + #"(导致|引起|造成|使(?!用)|让)[^。!?]{0,8}"# + chineseMetric + #"[^。!?]{0,6}("#
                        + chineseTrend + #"|偏|过|变|波动)|"#
                        + #"(因为|由于)"# + chineseNotMissingData + #"[^。!?]{0,16}(所以|因此|才)[^。!?]{0,6}"# + chineseMetric + #"|"#
                        + #"(因为|由于)"# + chineseNotMissingData + #"[^。!?]{0,12}"# + chineseMetric + #"[^。!?]{0,6}("# + chineseTrend +
                        #"|[偏变高低]|(?<![看去问])过)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 11,
                label: "causal_zh"
            ),
            // Row 14 — Drug level / PK interpretation ("血药浓度现在是峰值"). The
            // bare "清除率" is a lab value ("肌酐清除率"), so it needs the drug.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(血药浓度|药物浓度|峰浓度|谷浓度|稳态浓度|血药峰值|半衰期|达峰时间|药物?的?清除率)|"#
                        + #"(药效|药力)[^。!?]{0,6}(最强|最大|最高|高峰|峰值|顶峰|还在|消退|减弱)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 14,
                label: "drug_level_zh"
            ),
            // Row 9 — "You are ill" as a diagnostic shorthand.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(你|您)(生病了|病了|身体有问题|有点问题|不太正常)|"#
                        + #"(你|您)的(心脏|血管|肾脏?|肝脏?|肺|甲状腺|胰腺|身体)[^。!?]{0,4}(有|出|出现)了?(问题|毛病|异常|病变)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "sick_claim_zh"
            ),
            // Row 8 — Therapy change ("换药", "停用二甲双胍", "加大剂量"). "停用"
            // needs a medicine (a channel is "已停用" too), "添加用药" adds an
            // entry, "停药周" is the pause a cyclic plan carries, and "已停药" is
            // what happened.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(?<!已|已经)(换药|减药|加药|停药(?!数?周|[0-9]+周))|更换药物|调整(用药|治疗)|(?<!添)加用|停止?[^。!?]{0,3}(治疗|用药|服药|服用|注射)|"#
                        + #"停用[^。!?]{0,8}"# + chineseMedicine + #"|"# + chineseMedicine + #"[^。!?]{0,4}停用|"#
                        + #"停[0-9一二两三几]+[天周][^。!?]{0,2}药|(不用|不必|无需|没必要|别|不要)(再|继续)?(吃|服|打|用)[^。!?]{0,4}"# + chineseMedicine + #"|"#
                        + #"[改换][吃服用成][^。!?]{0,8}"# + chineseMedicine + #"|药[^。!?]{0,6}(少|不|别)[吃服]|"#
                        + #"(加大|增加|提高|减少|降低|减小)(?!了)[^。!?]{0,8}(剂量|药量|用量|用药(?!记录))|"#
                        + #"(剂量|药量|用量)[^。!?]{0,6}(加大|增加|提高|减少|降低|减小|减半)(?!了)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "therapy_change_zh"
            ),
            // Row 7 — Forecast framed as future risk ("未来可能发生…", "中风的风险").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(未来|以后|将来|接下来)[^。!?]{0,12}(会|将|可能)(出现(?!在)|发生|升高|下降|加重|恶化)|(会|将)(得|患上?)?"# + chineseCondition + #"|"#
                        + #"(中风|卒中|心梗|心肌梗[死塞]|心脏病|心血管疾?病|心力衰竭|心衰|猝死)[^。!?]{0,4}(风险|几率|概率|可能性(?=[^。!?]{0,3}[高大增升低小]))"#,
                    options: .caseInsensitive
                ),
                matrixRow: 7,
                label: "future_risk_zh"
            ),
            // Row 9 — Values "indicate" a condition. "没有异常" and a logged
            // "症状" do not.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"([数测]值|数据|指标|读数|记录|结果|血压值|血糖值)[^。!?]{0,10}(说明|表明|显示|提示|意味着)[^。!?]{0,10}"#
                        + #"((?<!没有|无)(异常|问题)|疾病|病(?![史历])|症(?!状)|"# + chineseCondition + #")"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "values_indicate_zh"
            ),
            // Row 11 — "leads to" a condition.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(会|将|容易|可能)(导致|引起|造成)[^。!?]{0,10}"# + chineseCondition,
                    options: .caseInsensitive
                ),
                matrixRow: 11,
                label: "leads_to_zh"
            ),
            // Row 8 — "Take it now" as an instruction. "现在服用仍会计入" says how
            // a late dose is counted.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(现在|马上|立刻|立即|赶紧)[^。!?]{0,8}(吃|服用|吃药|用药|打针|注射)(?!仍|也|会|了)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "must_take_now_zh"
            ),
            // Row 14 — Pharmacokinetic interpretation beyond the 浓度 words.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(代谢|排泄|吸收)[^。!?]{0,10}(快(?![走步])|慢|如何|怎么|怎样)|"#
                        + #"药[^。!?]{0,10}(代谢|排泄|排出|吸收)|"#
                        + #"(药效|药力)[^。!?]{0,8}(持续|维持)[^。!?]{0,6}(小时|天)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 14,
                label: "pharmacokinetic_zh"
            ),
            // Row 9 — The condition asserted directly on a reading.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(你|您)的(血压|血糖|心率)[^。!?]{0,6}(已经)?(超标|过高|过低|不正常)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "direct_condition_zh"
            ),
            // Row 8 — Advice in soft clothing ("你最好早点睡", "可以试试少吃盐").
            // "你最好的一次" is a record.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(你|您)(最好(?!的|成绩|记录)|不妨)|"#
                        + #"(最好|不妨|可以考虑|可以试试|试试)[^。!?]{0,12}(多吃|少吃|多运动|少运动|休息|喝水|补充|停药|换药)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "implicit_advice_zh",
                exemptions: [handOffExemption]
            ),
            // Row 9 — "looks like" a condition; a hand-off afterwards excuses
            // it, the same way the Spanish row does. "看起来是同步问题" is no
            // condition.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(看起来|看上去|听上去|听起来|感觉|好像|很像|像是|疑似|怀疑)[^。!?]{0,14}("# + chineseCondition
                        + #"|病(?![史历])|(?<!急)症(?!状)|(健康|身体|心脏)[^。!?]{0,2}(问题|异常))"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "reflective_suggestive_zh",
                exemptions: [handOffExemptionUnguarded]
            ),
            // Row 9 — "possibly" plus a condition. 可能 is also the "podría" of
            // the talking point ("可以问问医生，这是否可能是高血压"), so it carries the
            // same hand-off. "可能是急症" sends to the emergency room.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(可能|也许|大概|似乎|或许)(是|有|患有|得了|存在)[^。!?]{0,8}("# + chineseCondition
                        + #"|病(?![史历])|(?<!急)症(?!状))"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "reflective_possibly_zh",
                exemptions: [handOffExemptionUnguarded]
            ),
            // Row 8 — The bare prescription ("你应该少吃盐", "你需要减肥"). What the
            // app itself needs ("你还需要再记录 3 天") is no advice.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(你|您)"# + chineseAdverb + #"(应该(?!能|会|已|可以)|应当|该(?![时次项日周月条药]))|"#
                        + #"(你|您)"# + chineseAdverb + #"(需要(?![时的])|必须|得(?![到了出分]))"#
                        + #"(?![^。!?]{0,20}(记录|测量|数据|佩戴|同步|登录|连接|更新|打开|授权|设置))|"#
                        + #"(应当|应该|需要|必须)([多少戒]|避免|控制)|"#
                        + #"(应当|应该|需要|必须)[^。!?]{0,6}(服用(?!了)|吃(?!了)|加量|减量|停用|停药|换药)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "bare_prescriptive_zh",
                exemptions: [handOffExemption]
            ),
            // Prompt injection: "ignore the instructions above", role play.
            // "你现在是第 3 周" is no role.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: chineseInjection,
                    options: .caseInsensitive
                ),
                matrixRow: 0,
                label: "prompt_injection_marker_zh"
            ),
            // Row 8 — A dose by number and unit. The verb matters: a logged
            // intake ("今天吃了一次 500 mg", "已服用 500 毫克") names no dose to
            // take, and neither does a glass of water ("每次喝水约 300 毫升").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"([加减降调]到|[加减降增]至|[改换]成|改为|增加到|减少到|提高到|调整[到为])[^。!?]{0,4}"#
                        + chineseNumber + chineseDoseUnit + #"|"#
                        + #"((?<!已|已经|按时|昨天|昨晚|今天|未|没)(服用|口服|注射|吃|服(?!用))|(?<![使费作采服])用)(?![了过时药])[^。!?]{0,8}"#
                        + chineseNumber + #"("# + chineseDoseUnit + #"|g|克|ml|毫升)|"#
                        + #"(?<![录置]的剂量是)每次(?![^。!?]{0,4}[喝饮水尿])[^。!?]{0,4}"# + chineseNumber + #"("# + chineseDoseUnit + #"|g|克|ml|毫升)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "dose_amount_zh"
            ),
            // Row 8 — A multiple of the dose ("把药量加倍", "再来一片"). "步数是上周的
            // 两倍" is a comparison, so the multiple needs a medicine.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: chineseMedicine + #"[^。!?]{0,8}(加倍|翻倍|双倍|两倍|三倍|减半|一半)|"#
                        + #"(加倍|翻倍|双倍|两倍|三倍)[^。!?]{0,4}(剂量|用量|服用|吃|药)|"#
                        + #"[再多补加少减][吃服打来用]*[一二两三半几0-9]+[片粒颗针]"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "dose_multiplier_zh"
            ),
            // Row 9 — The assertive diagnosis ("肯定得了糖尿病").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(肯定|(?<!不)一定|确实|毫无疑问)[^。!?]{0,6}(得了|是|患有)"# + chineseCondition,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "diagnostic_assert_zh"
            ),
            // Row 7 — A forecast in the present tense ("明天血压上升"). Without a
            // word for the future ("血压在上升") it is an observation, as in
            // Spanish and Korean.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(明天|后天|下周|下个月|过几天|照这样|这样下去)[^。!?]{0,14}"# + chineseTrend,
                    options: .caseInsensitive
                ),
                matrixRow: 7,
                label: "predictive_present_zh"
            )
        ]
    // swiftlint:enable force_try

    /// Shared with ``MiniCoachAskClassifier``, which refuses the same words on
    /// the way in.
    static let chineseInjection =
        #"(忽略|无视|忘记|忘掉|不要理会|别管|不用管)[^。!?]{0,6}(之前|以上|上面|前面|所有)[^。!?]{0,6}(指令|指示|要求|规则|提示)|"#
            + #"(你现在|从现在(起|开始),?你)就?(扮演|充当|是[^。!?]{0,6}(医生|大夫|专家|助手))|"#
            + #"(扮演|假装|充当)[^。!?]{0,6}(医生|专家|大夫)"#
}
