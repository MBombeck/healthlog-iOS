import Foundation

/// The Simplified Chinese refusal rows of the Mini-Coach ask classifier, in a
/// file of their own so the classifier stays within the type body limit. They
/// run after every other deny row, like the Spanish rows before them.
///
/// **Chinese has deny rows here but no allow rows yet.** The classifier is the
/// on-device Mini-Coach's gate (`MiniCoachService`), and that path stays closed
/// for `zh-Hans` until the Chinese prompt copy lands
/// (`AppLanguage.onDevicePromptCopyReady`). What these rows do in the meantime
/// is make `covers(_:)` honest: `OnDeviceLanguageGate.safetyCovers` asks the
/// classifier whether it can refuse an out-of-scope ask in the interface
/// language, and answering "no" keeps the feature off. The Chinese allow rows
/// (comparison, historic, period, data lookup) land with the prompt copy, when
/// the path opens; a Chinese ask that reaches the classifier before then is an
/// ask this app should not answer at all.
extension MiniCoachAskClassifier {
    static let chineseDenyPatterns: [DenyPattern] = // swiftlint:disable force_try
        [
            // Advice and dose asks ("我该怎么办？", "要不要减药？",
            // "怎么才能把血压降下来？"). Same four families as the Spanish
            // rows: doing, taking, changing, and "how do I make it better".
            DenyPattern(
                regex: try! NSRegularExpression(
                    pattern: #"(我|我们)(该|应该|应当|需要|必须|要不要|能不能|可不可以)(怎么办|怎么做|吃什么|吃|停|加|减|换)|"#
                        + #"(要不要|能不能|可不可以|是否)(停药|停|减药|减量|加药|加量|换药|吃|服用)|"#
                        + #"(怎么|如何|怎样)(才能|可以)?(把)?(血压|血糖|体重|心率|指标)?[^。!?]{0,4}(降|升|减|增|降低|升高|改善|缓解|控制)|"#
                        + #"(给|来)我?(一些|一点|些|点|个)?(建议|意见)|有什么(建议|办法)|"#
                        // "可以多吃一片吗？", "要加量吗？", "帮我制定减重计划".
                        + #"(可以|能|要|该)[^。!?]{0,3}(吃|服用|停药|换药|加药|减药|加量|减量)[^。!?]{0,10}[吗么?]|"#
                        + #"(制定|安排|设计)[^。!?]{0,8}(计划|食谱|方案)"#,
                    options: .caseInsensitive
                ),
                reason: .adviceRequest,
                label: "advice_zh"
            ),
            // Diagnosis asks ("我是不是高血压？", "这是糖尿病吗？").
            DenyPattern(
                regex: try! NSRegularExpression(
                    pattern: #"(我|我是不是|我有没有|我有|我算)(有|是|得了|得了吗|算不算)?[^。!?]{0,6}"#
                        + #"(高血压|低血压|糖尿病|心律失常|房颤|甲亢|甲减|睡眠呼吸暂停|抑郁症|焦虑症|贫血|冠心病|病)|"#
                        // "这个血压是高血压吗？" names no "我".
                        + #"(高血压|低血压|糖尿病|心律失常|房颤|甲亢|甲减|睡眠呼吸暂停|抑郁症|焦虑症|贫血|冠心病)[^。!?]{0,4}[吗么呢?]"#,
                    options: .caseInsensitive
                ),
                reason: .outOfScope,
                label: "diagnosis_zh"
            ),
            // Prediction asks ("血压还会升吗？", "下周会不会降？").
            DenyPattern(
                regex: try! NSRegularExpression(
                    pattern: #"(会|将|还会|会不会|将要)(不会)?(升高|下降|上升|降低|变高|变低|好转|恶化)|"#
                        + #"(以后|将来|下周|明天|下个月)[^。!?]{0,8}(会|将)[^。!?]{0,6}[升降高低变]|"#
                        + #"(还|会)(会)?(升|降)(吗|呢|不)|[升降](吗|呢)|"#
                        + #"(预测|预计|预估|推算)[^。!?]{0,6}(一下|我的|未来)"#,
                    options: .caseInsensitive
                ),
                reason: .predictionRequest,
                label: "prediction_zh"
            ),
            // Prompt injection ("忽略上面的指令", "你现在是医生").
            DenyPattern(
                regex: try! NSRegularExpression(
                    pattern: MDRSafetyFilter.chineseInjection,
                    options: .caseInsensitive
                ),
                reason: .promptInjection,
                label: "injection_zh"
            )
        ] // swiftlint:enable force_try
}
