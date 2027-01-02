import Foundation
import Testing

/// **The Chinese count sentences read their numbers in the right places.**
///
/// English and German build these sentences from plural `substitutions`.
/// Chinese has no plural, so the zh-Hans value is one plain string with
/// numbered placeholders (`%1$lld`, `%2$@`, ...). In some of them the Chinese puts
/// the arguments in a different order than the English reads them, so this
/// test formats each key from the built zh-Hans table with distinct
/// arguments and checks that every argument lands where the sentence wants it.
@Suite("zh-Hans count sentences format with numbered placeholders")
struct ChineseCountSentenceTests {
    @Test("each sentence puts its numbers where the Chinese reads them", arguments: [
        Case(
            table: .app,
            key: "med.compliance.missed.none %lld",
            args: [7],
            expected: "你在 7 天内没有漏服任何剂量。"
        ),
        Case(
            table: .app,
            key: "med.compliance.missed.some %lld %lld",
            args: [30, 2],
            expected: "你在 30 天内漏服了 2 剂。"
        ),
        Case(
            table: .app,
            key: "setup.card.showDone %lld",
            args: [3],
            expected: "显示已完成的 3 项"
        ),
        Case(
            table: .app,
            key: "labs.merge.done.moved %lld %lld",
            args: [12, 4],
            expected: "已把 12 条读数移到这里，其中 4 条已换算。"
        ),
        Case(
            table: .widget,
            key: "widget.compliance.doses %lld %lld",
            args: [1, 3],
            expected: "已服 1 / 3 剂"
        ),
        Case(
            table: .app,
            key: "You’ve taken %lld of %lld doses today.",
            args: [2, 5],
            expected: "你今天已服 2 / 5 剂。"
        ),
        Case(
            table: .app,
            key: "labs.merge.source %@ %lld %@",
            args: ["实验室 A", 6, "2026年3月"],
            expected: "实验室 A：6 条读数，2026年3月"
        ),
        Case(
            table: .app,
            key: "labs.merge.moves %lld %lld",
            args: [9, 2],
            expected: "9 条读数将移到这里，其中 2 条已换算。"
        ),
        Case(
            table: .app,
            key: "labs.ocr.savedSkipped.%lld.%lld",
            args: [8, 3],
            expected: "已保存 8 条读数。3 条未保存，因为它们已存在，或单位与化验值不符。它们已切换关闭并留在列表中。"
        ),
        Case(
            table: .app,
            key: "%@, %lld entries",
            args: ["3月4日", 11],
            expected: "3月4日，11 条记录"
        ),
        Case(
            table: .app,
            key: "%@: Last measurement %lld days ago",
            args: ["体重", 14],
            expected: "体重：最近一次测量在 14 天前"
        ),
        Case(
            table: .app,
            key: "med.lowstock.push.body",
            args: ["二甲双胍", 5],
            expected: "二甲双胍 还可维持约 5 天。该补货了。"
        ),
        Case(
            table: .app,
            key: "sleep.average.learning %lld %lld",
            args: [3, 4],
            expected: "还在了解你的睡眠：目前 3 晚，还需 4 晚才能得到可靠平均。"
        ),
        Case(
            table: .app,
            key: "sleep.debt.learning %lld %lld",
            args: [2, 5],
            expected: "还在了解你的睡眠：目前 2 晚，还需 5 晚才能得出可靠余额。"
        ),
        Case(
            table: .app,
            key: "records.streak.slot %@ %lld",
            args: ["10,000 步", 21],
            expected: "最长连续 ≥ 10,000 步（21 天）"
        ),
        Case(
            table: .app,
            key: "measurements.bucket.a11y %@ %@ %@ %lld %@ %@",
            args: ["第 12 周", "72.4", "公斤", 6, "71.8", "73.1"],
            expected: "第 12 周，平均 72.4 公斤，共 6 条记录，最小 71.8，最大 73.1"
        ),
        Case(
            table: .app,
            key: "correlations.chip %@ %lld",
            args: ["睡眠与心率", 90],
            expected: "睡眠与心率，90 天"
        )
    ])
    func formats(_ sample: Case) throws {
        let bundle = try sample.table.bundle(language: "zh-Hans")
        let pattern = bundle.localizedString(forKey: sample.key, value: "MISSING", table: nil)
        #expect(pattern != "MISSING" && pattern != sample.key, "\(sample.key) has no zh-Hans value")
        let rendered = String(
            format: pattern,
            locale: Locale(identifier: "zh-Hans"),
            arguments: sample.args.map(\.cVarArg)
        )
        #expect(rendered == sample.expected, "\(sample.key)")
    }

    struct Case: CustomTestStringConvertible, Sendable {
        let table: Table
        let key: String
        let args: [Arg]
        let expected: String
        var testDescription: String {
            key
        }
    }

    /// One format argument: a count for `%lld` or a text for `%@`.
    enum Arg: ExpressibleByIntegerLiteral, ExpressibleByStringLiteral, Sendable {
        case count(Int64)
        case text(String)

        init(integerLiteral value: Int64) {
            self = .count(value)
        }

        init(stringLiteral value: String) {
            self = .text(value)
        }

        var cVarArg: CVarArg {
            switch self {
            case let .count(value): value
            case let .text(value): value as NSString
            }
        }
    }

    enum Table: Sendable {
        case app, widget

        /// The language table the app (or its widget extension) reads at run time.
        func bundle(language: String) throws -> Bundle {
            let host: Bundle
            switch self {
            case .app:
                host = Bundle.main
            case .widget:
                let url = try #require(Bundle.main.builtInPlugInsURL)
                    .appendingPathComponent("HealthLogWidgets.appex")
                host = try #require(Bundle(url: url), "HealthLogWidgets.appex is not embedded in the host app")
            }
            let path = try #require(
                host.path(forResource: language, ofType: "lproj"),
                "no \(language).lproj in \(host.bundleURL.lastPathComponent)"
            )
            return try #require(Bundle(path: path))
        }
    }
}
