import Foundation

/// The one order in which the iPhone and the Watch offer readings to choose
/// from: the four most people track first, then the rest as they come, which is
/// newest first. The kinds are `MetricKind` raw values, so the Watch needs no
/// app model.
enum WidgetValueCatalog {
    static let leadingKinds = ["bloodPressure", "weight", "glucose", "pulse"]

    static func ordered<Item>(_ items: [Item], kindRaw: (Item) -> String) -> [Item] {
        let leading = leadingKinds.compactMap { kind in items.first { kindRaw($0) == kind } }
        return leading + items.filter { !leadingKinds.contains(kindRaw($0)) }
    }
}
