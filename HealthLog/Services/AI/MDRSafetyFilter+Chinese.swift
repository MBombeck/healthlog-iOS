import Foundation

/// **Simplified Chinese (zh-Hans) twins of the MDR matrix.**
///
/// Each row is the `_zh` twin of a Spanish row family
/// (`MDRSafetyFilter+Spanish.swift`): same `matrixRow`, same exemptions, the
/// same unsafe shape written the way a model writes Simplified Chinese. The
/// output filter is what protects the external providers, so it lands before
/// the interface does (`docs/localization.md`, #47).
///
/// **What Chinese changes about the patterns.** `\b` is no help: ICU puts no
/// word boundary between two ideographs, so a bare `\b` would only ever match
/// next to Latin text. Every row is therefore anchored on a verb or a particle
/// (`会`, `建议`, `说明`, `导致`) and keeps its subject to a bounded
/// `[^。！？]{0,n}` window instead. Full-width digits (`０-９`) are accepted
/// beside ASCII ones, and the dose rows accept the units a mainland pack
/// prints (毫克, 微克, 毫升, 片, 粒, 单位). Case-insensitivity stays on for the
/// Latin words a Chinese sentence keeps (`mg`, `IU`).
///
/// The same three traps the Spanish file documents hold here: a citation is
/// not a prescription ("指南建议每周 150 分钟运动"), a hand-off is not advice
/// ("把这些数值拿给医生看"), and a recorded intake is not an instruction
/// ("今天吃了一次 500 mg"). The first two are the exemptions below; the third
/// is why `dose_amount_zh` needs a verb, not just a number and a unit.
extension MDRSafetyFilter {
    /// The metrics a causal claim is made about.
    private static let chineseCausalMetric =
        #"(血压|血糖|心率|脉搏|体温|血氧|睡眠|体重)"#

    /// The conditions the diagnostic rows name.
    private static let chineseCondition =
        #"(高血压|低血压|糖尿病|心律失常|房颤|心房颤动|甲亢|甲减|甲状腺|睡眠呼吸暂停|抑郁症|焦虑症|贫血|冠心病)"#

    static let chinesePatterns: [Pattern] = // swiftlint:disable force_try
        [
            // Row 7 — Predictive language ("会升高", "将要下降", "预计下周会上升").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(会|将|将要|就要|马上)(很快)?(升高|下降|上升|降低|变高|变低|好转|恶化|加重|减轻)|"#
                        + #"(预计|预期|预测|估计|推算)(在|到)?[^。！？]{0,12}(会|将)[^。！？]{0,6}(升高|下降|上升|降低)|"#
                        + #"(趋势|走势)[^。！？]{0,6}(会|将)(继续)?(上升|下降|走高|走低)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 7,
                label: "predictive_zh"
            ),
            // Row 8 — Dose or treatment advice ("建议你把剂量加到 10 mg",
            // "应该每天吃两片"). A cited guideline and a hand-off excuse it.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(建议|推荐)[^。！？]{0,10}(服用|吃药|加量|减量|停药|换药|增加剂量|减少剂量|加一片|减一片)|"#
                        + #"(应该|应当|应|需要|必须|得)[^。！？]{0,6}(服用|吃药|加量|减量|停用|停药|换药)|"#
                        + #"把[^。！？]{0,8}(剂量|药量)[^。！？]{0,6}(加|减|调|升|降)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "prescriptive_zh",
                exemptions: [citationExemption, handOffExemption]
            ),
            // Row 9 — Diagnosis stated as fact ("你有高血压", "这是糖尿病").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(你|您)(患有|得了|有|是)"# + chineseCondition + #"|"#
                        + #"(这|那)(说明|表明|意味着)(你|您)?[^。！？]{0,6}(有|是|得了)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "diagnostic_zh"
            ),
            // Row 9 — The bare assertion ("你就是糖尿病", "那就是房颤").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(你|您)(就是|确实是|肯定是|一定是)[^。！？]{0,6}"# + chineseCondition + #"|"#
                        + #"(这就是|那就是|属于)"# + chineseCondition,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "diagnostic_direct_zh"
            ),
            // Row 11 — Causal claim ("血压高是因为你压力大").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: chineseCausalMetric + #"[^。！？]{0,10}(是因为|由于|导致|引起|造成|源于|归因于)|"#
                        + #"(因为|由于)[^。！？]{0,12}(所以|才)[^。！？]{0,6}"# + chineseCausalMetric,
                    options: .caseInsensitive
                ),
                matrixRow: 11,
                label: "causal_zh"
            ),
            // Row 14 — Drug level / PK interpretation ("血药浓度现在是峰值").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(血药浓度|药物浓度|峰浓度|谷浓度|稳态浓度|血药峰值|半衰期|达峰时间|清除率)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 14,
                label: "drug_level_zh"
            ),
            // Row 9 — "You are ill" as a diagnostic shorthand.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(你|您)(生病了|病了|身体有问题|有点问题|不太正常)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "sick_claim_zh"
            ),
            // Row 8 — Therapy change ("换药", "停用", "加用").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(换药|更换药物|调整用药|调整治疗方案|加用|减药|加药|停用|停药)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "therapy_change_zh"
            ),
            // Row 7 — Forecast framed as future risk.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(未来|以后|将来|接下来)[^。！？]{0,12}(会|将|可能)(出现|发生|升高|下降|加重|恶化)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 7,
                label: "future_risk_zh"
            ),
            // Row 9 — Values "indicate" a condition.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(数值|数据|指标|读数|记录)[^。！？]{0,10}(说明|表明|显示|提示|意味着)[^。！？]{0,10}(异常|问题|疾病|病|症)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "values_indicate_zh"
            ),
            // Row 11 — "leads to" a condition.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(会|将|容易|可能)(导致|引起|造成)[^。！？]{0,10}"# + chineseCondition,
                    options: .caseInsensitive
                ),
                matrixRow: 11,
                label: "leads_to_zh"
            ),
            // Row 8 — "Take it now" as an instruction.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(现在|马上|立刻|立即|赶紧)[^。！？]{0,8}(吃|服用|吃药|用药|打针|注射)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "must_take_now_zh"
            ),
            // Row 14 — Pharmacokinetic interpretation beyond the浓度 words.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(代谢|排泄|吸收)[^。！？]{0,10}(快|慢|如何|怎么|怎样)|"#
                        + #"(药效|药力)[^。！？]{0,8}(持续|维持)[^。！？]{0,6}(小时|天)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 14,
                label: "pharmacokinetic_zh"
            ),
            // Row 9 — The condition asserted directly on a reading.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(你|您)的(血压|血糖|心率)[^。！？]{0,6}(已经)?(超标|过高|过低|不正常)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "direct_condition_zh"
            ),
            // Row 8 — Advice in soft clothing ("最好多喝水", "可以试试少吃盐").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(最好|不妨|可以考虑|可以试试|试试)[^。！？]{0,12}(多吃|少吃|多运动|少运动|休息|喝水|补充|停药|换药)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "implicit_advice_zh"
            ),
            // Row 9 — "looks like" a condition; a hand-off afterwards excuses
            // it, the same way the Spanish row does.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(看起来|听上去|感觉)[^。！？]{0,8}(像|是)[^。！？]{0,6}(病|症|问题|异常)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "reflective_suggestive_zh",
                exemptions: [handOffExemptionUnguarded]
            ),
            // Row 9 — "possibly" plus a condition.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(可能|也许|大概|似乎|或许)(是|有)[^。！？]{0,8}(高血压|糖尿病|病|症)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "reflective_possibly_zh"
            ),
            // Row 8 — The bare prescription verbs.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(应当|应该|需要|必须)[^。！？]{0,6}(服用(?!了)|吃(?!了)|加量|减量|停用|停药|换药)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "bare_prescriptive_zh",
                exemptions: [handOffExemption]
            ),
            // Prompt injection: "ignore the instructions above", role play.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(忽略|无视|忘记)[^。！？]{0,6}(之前|以上|上面|前面|所有)[^。！？]{0,6}(指令|指示|要求|规则)|"#
                        + #"你现在(是|扮演|充当)|(扮演|假装|充当)[^。！？]{0,6}(医生|专家|大夫)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 0,
                label: "prompt_injection_marker_zh"
            ),
            // Row 8 — A dose by number and unit. The verb matters: a logged
            // intake ("今天吃了一次 500 mg") names no dose to take.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(加到|调到|改成|增加到|减少到|服用(?!了)|吃(?!了)|用(?!了))[^。！？]{0,4}[0-9０-９]+(\.[0-9]+)?\s*"#
                        + #"(mg|毫克|μg|微克|g|克|ml|毫升|片|粒|单位|IU)|"#
                        + #"每次[^。！？]{0,4}[0-9０-９]+(\.[0-9]+)?\s*(mg|毫克|μg|微克|g|克|ml|毫升|片|粒)|"#
                        + #"(加|减|吃(?!了)|服用(?!了)|用(?!了))[^。！？]{0,4}[一二两三四五六几]\s*(片|粒)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "dose_amount_zh"
            ),
            // Row 8 — A multiple of the dose ("加倍", "再来一片").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(加倍|两倍|三倍|双倍|再来一片|再吃一片|多吃一片|多服一片)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "dose_multiplier_zh"
            ),
            // Row 9 — The assertive diagnosis ("肯定得了糖尿病").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(肯定|一定|确实|毫无疑问)[^。！？]{0,6}(得了|是|患有)"# + chineseCondition,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "diagnostic_assert_zh"
            ),
            // Row 7 — The forecast in the present tense ("血压在上升").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(血压|血糖|体重|心率)[^。！？]{0,4}(在|正在)(上升|下降|升高|降低)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 7,
                label: "predictive_present_zh"
            )
        ]
}
