import Foundation

/// **Server 1.50 — one row of tiles on Home** (HealthLog#1577).
///
/// Under `-uitest-tilerow` (with the sweep) the snapshot carries
/// `tiles.order`, `tiles.attention` and `tiles.comparison` (drawn with
/// the key `dashboard.tile-comparison-bands`): blood pressure above its
/// range first, then the rest. Without the argument the sweep answers as a 1.49
/// server, which is the picture before. Invented values only.
enum TileRowFixtures {
    static let argument = "-uitest-tilerow"

    /// With it, "All values" stands open (`tilesExpanded: true`).
    static let openArgument = "-uitest-tilerow-open"
    /// With it, the top card is off (`todayCardVisible: false`), so the
    /// phone's first screen reaches the tiles without scrolling.
    static let noTopCardArgument = "-uitest-tilerow-notop"
    /// With it, the row leads with steps, sleep and resting pulse.
    static let storeOrderArgument = "-uitest-tilerow-store"
    /// With it, Home stands with three tiles and no chart: the account that
    /// only has what the server knows, the usual case on an iPad (#350).
    static let thinArgument = "-uitest-tilerow-thin"
    static let thinWidgets: Set = [DashboardWidgetId.weight, DashboardWidgetId.sleep, DashboardWidgetId.steps]

    static func response(forPath path: String, method: String) -> (status: Int, body: Data)? {
        let arguments = FixtureSwitches.arguments
        guard method == "GET" else { return nil }
        switch path {
        case "/api/dashboard/snapshot" where arguments.contains(argument):
            // The store pictures lead with tiles that do not stand as a
            // chart further down (blood pressure, pulse and weight do).
            let json = arguments.contains(storeOrderArgument)
                ? snapshotJSON.replacingOccurrences(
                    of: #""order":["bp","pulse","weight","steps","sleep","restingHeartRate","hrv","glucose","#,
                    with: #""order":["steps","sleep","restingHeartRate","hrv","glucose","bp","pulse","weight","#
                )
                : snapshotJSON
            return (200, Data(json.utf8))
        case "/api/dashboard/widgets" where arguments.contains(thinArgument):
            let widgets = DashboardWidgetLayout.default.widgets.map { widget in
                DashboardWidgetConfig(
                    id: widget.id, visible: false, tileVisible: thinWidgets.contains(widget.id), order: widget.order
                )
            }
            return (try? JSONEncoder().encode(DashboardWidgetLayout(widgets: widgets))).map { (200, $0) }
        case "/api/dashboard/widgets" where arguments.contains(openArgument) || arguments.contains(noTopCardArgument):
            return layout(open: arguments.contains(openArgument), topCard: !arguments.contains(noTopCardArgument))
        default: return nil
        }
    }

    private static func layout(open: Bool, topCard: Bool) -> (status: Int, body: Data)? {
        let base = DashboardWidgetLayout.default
        let layout = DashboardWidgetLayout(
            widgets: base.widgets,
            todayCardVisible: topCard ? nil : false,
            tilesExpanded: open ? true : nil
        )
        return (try? JSONEncoder().encode(layout)).map { (200, $0) }
    }

    private static let snapshotJSON = #"""
    {"healthScore":{"score":74,"band":"green","delta":3,"confidence":{"score":82,"band":"high"},
    "composition":["BLOOD_PRESSURE","ACTIVITY","SLEEP","WELLBEING"],
    "scoreBasis":{"domains":4,"recommended":4,"tier":"full","physiological":true}},
    "tiles":{"order":["bp","pulse","weight","steps","sleep","restingHeartRate","hrv","glucose",
    "oxygenSaturation","bodyFat","mood","vo2Max"],"attention":{"bp":"range","pulse":"change","weight":"today"},
    "comparison":{"bp":{"avg7":{"band":"fair","side":"above"},"avg30":{"band":"good","side":null},
    "line":"Über dem Zielbereich"},
    "weight":{"avg7":{"band":"good","side":null},"avg30":{"band":"fair","side":"above"}}}}}
    """#
}
