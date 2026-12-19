import Foundation

/// **The account's module map, kept in the App Group for the extensions.**
///
/// Widgets, controls and App Intents run where ``ModuleGate`` does not: in
/// the widget extension, or in the app process before `/api/auth/me` has
/// answered. The app writes the map here on every change; the extensions read
/// it to tell whether a module is switched off.
///
/// One small, versioned record in the shared defaults: the booleans of
/// `GET /api/auth/me` `modules`, nothing read off the record itself. A key
/// that is absent is on, as in ``ModuleGate``. Without a record (an install
/// from before this mirror, a signed-out device, a record of an unknown
/// version) every module reads on, so nothing a person relies on disappears
/// because of the mirror.
///
/// `@unchecked Sendable`: `UserDefaults` is documented thread-safe but not
/// marked `Sendable`.
public struct ModuleStateMirror: @unchecked Sendable {
    /// What is stored.
    public struct Record: Codable, Equatable, Sendable {
        /// The layout this build writes and reads.
        public static let currentVersion = 1

        public let version: Int
        /// The `modules` map; `nil` when the server sent none.
        public let modules: [String: Bool]?
        public let writtenAt: Date

        public init(version: Int = Self.currentVersion, modules: [String: Bool]?, writtenAt: Date) {
            self.version = version
            self.modules = modules
            self.writtenAt = writtenAt
        }
    }

    static let defaultsKey = "hl.modules.mirror"

    /// ``WidgetAppGroup/identifier``, the suite both sides open.
    public static var appGroupDefaults: UserDefaults? {
        UserDefaults(suiteName: WidgetAppGroup.identifier)
    }

    private let defaults: UserDefaults?

    public init(defaults: UserDefaults? = Self.appGroupDefaults) {
        self.defaults = defaults
    }

    /// Replaces the stored record with `modules`.
    public func write(modules: [String: Bool]?, now: Date = .now) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(Record(modules: modules, writtenAt: now)) else { return }
        defaults?.set(data, forKey: Self.defaultsKey)
    }

    /// The stored record, or `nil` when there is none, it cannot be read, or
    /// it was written in a layout this build does not know.
    public func read() -> Record? {
        guard let data = defaults?.data(forKey: Self.defaultsKey) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let record = try? decoder.decode(Record.self, from: data),
              record.version == Record.currentVersion else { return nil }
        return record
    }

    /// Whether `key` is on. Fails open, like ``ModuleGate/isEnabled(_:)``.
    public func isEnabled(_ key: ModuleKey) -> Bool {
        read()?.modules?[key.wireKey] ?? true
    }

    /// Whether `key` is switched off. The negation of ``isEnabled(_:)``,
    /// named for the call sites that branch on it.
    public func isOff(_ key: ModuleKey) -> Bool {
        !isEnabled(key)
    }

    /// Removes the record.
    public func clear() {
        defaults?.removeObject(forKey: Self.defaultsKey)
    }

    /// The map a fresh process gates its requests with until `/api/auth/me`
    /// answers (``ModuleRouteGate``, #240): the stored record's. `nil`
    /// (all on) under XCTest, where the shared App Group holds whatever an
    /// earlier test left there.
    public static func launchModules(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        mirror: ModuleStateMirror = ModuleStateMirror()
    ) -> [String: Bool]? {
        guard environment["XCTestConfigurationFilePath"] == nil else { return nil }
        return mirror.read()?.modules
    }
}

/// Which widget belongs to which module, and what it says while that module
/// is off. Shared by the extension and the tests.
public enum WidgetModuleGate {
    /// The module behind the widget of `kind`, or `nil` for a widget no
    /// module owns (the health score, the latest measurement).
    public static func module(forWidgetKind kind: String) -> ModuleKey? {
        switch kind {
        case WidgetKind.nextDose, WidgetKind.compliance: .medications
        case WidgetKind.mood: .mood
        default: nil
        }
    }

    /// Whether the widget of `kind` shows its switched-off state.
    public static func isOff(widgetKind kind: String, mirror: ModuleStateMirror = ModuleStateMirror()) -> Bool {
        guard let module = module(forWidgetKind: kind) else { return false }
        return mirror.isOff(module)
    }

    /// The widget catalog key of the switched-off line.
    public static func titleKey(_ module: ModuleKey) -> String {
        switch module {
        case .medications: "widget.module_off.medications"
        case .mood: "widget.module_off.mood"
        default: "widget.module_off.generic"
        }
    }
}
