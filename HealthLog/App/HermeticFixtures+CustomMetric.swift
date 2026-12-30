import Foundation

/// The sweep account's own metric (#251, #267): one definition with a
/// target window and a description, so its page carries every action a head
/// can hold, and thirty readings. Invented values only. `nil` for every other
/// route.
enum CustomMetricFixtures {
    private static let id = "sweep-grip"
    private static let count = 30

    static func response(forPath path: String) -> (status: Int, body: Data)? {
        switch path {
        case "/api/custom-metrics":
            envelope(#"{"customMetrics":[\#(metric(latest: true))]}"#)
        case "/api/custom-metrics/\(id)":
            envelope(metric(latest: false))
        case "/api/custom-metrics/\(id)/entries":
            envelope(entries)
        default:
            nil
        }
    }

    private static func envelope(_ data: String) -> (Int, Data) {
        (200, Data(#"{"data":\#(data),"error":null}"#.utf8))
    }

    private static func instant(daysAgo: Int) -> String {
        Date.now.addingTimeInterval(-Double(daysAgo) * 86400 - 3600)
            .formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    private static func value(daysAgo: Int) -> Double {
        42 - Double(daysAgo) * 0.1 + Double(daysAgo % 4) * 0.5
    }

    private static func metric(latest: Bool) -> String {
        let enriched = latest
            ? #","latest":{"value":\#(value(daysAgo: 0)),"unit":"kg","measuredAt":"\#(instant(daysAgo: 0))"},"entryCount":\#(count)"#
            : ""
        return #"{"id":"\#(id)","name":"Griffkraft","unit":"kg","targetLow":38,"targetHigh":46,"decimals":1,"#
            + #""description":"Rechte Hand, morgens nach dem Aufstehen.","correlationEnabled":false,"#
            + #""createdAt":"\#(instant(daysAgo: 60))","updatedAt":"\#(instant(daysAgo: 1))"\#(enriched)}"#
    }

    private static var entries: String {
        let rows = (0 ..< count).map { day in
            #"{"id":"grip-\#(day)","customMetricId":"\#(id)","value":\#(value(daysAgo: day)),"unit":"kg","#
                + #""measuredAt":"\#(instant(daysAgo: day))","note":null,"createdAt":"\#(instant(daysAgo: day))"}"#
        }
        return #"{"entries":[\#(rows.joined(separator: ","))],"meta":{"total":\#(count),"limit":\#(count),"offset":0}}"#
    }
}
