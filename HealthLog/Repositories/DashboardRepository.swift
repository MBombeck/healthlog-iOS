import Foundation

public actor DashboardRepository {
    private let api: APIClientProtocol

    /// Last `updatedAt` from `/api/dashboard/widgets` (GET,
    /// PUT echo, or DELETE reset echo). `nil` → unconditional write.
    private var widgetLayoutToken: String?

    /// Test/diagnostic accessor for the held concurrency token.
    public func currentWidgetLayoutToken() -> String? {
        widgetLayoutToken
    }

    /// Whether the last `/api/version` answer listed
    /// `dashboard.hero-item-kinds-declared`; read on every layout save.
    private let heroItemKindsDeclared: @Sendable () -> Bool
    /// The keys of the last `/api/version` answer: whether the header names
    /// `sleep_rating` (``HeroItemKind/declaredHeaderValue(featureKeys:)``).
    private let featureKeys: @Sendable () -> String?

    public init(
        api: APIClientProtocol,
        heroItemKindsDeclared: @escaping @Sendable () -> Bool = {
            ServerFeatureKeys.isOpen(.dashboardHeroItemKindsDeclared)
        },
        featureKeys: @escaping @Sendable () -> String? = { ServerFeatureKeys.storedValue() }
    ) {
        self.api = api
        self.heroItemKindsDeclared = heroItemKindsDeclared
        self.featureKeys = featureKeys
    }

    public func summary() async throws -> DashboardSummary {
        let req: APIRequest<DashboardSummary> = .get("/api/dashboard/summary")
        return try await api.send(req)
    }

    /// Thin briefing read off `GET /api/dashboard/snapshot` (server v1.7.0+).
    ///
    /// **v1.16.x tolerant-first:** decodes ONLY the four
    /// briefing fields (`briefing` / `briefingState` / `briefingUpdatedAt` /
    /// `briefingStale`) via the tolerant ``DashboardSnapshotBriefing`` DTO —
    /// unknown `briefingState` values land in `.unknown`, absent
    /// `briefingStale` defaults `false`. No LLM is reachable from this route
    /// server-side (read-only lift of the pre-generated cache), so the call
    /// is NOT consent-gated — it transmits no health data to any provider.
    public func snapshotBriefing() async throws -> DashboardSnapshotBriefing? {
        try await DashboardSnapshotFlight.shared.read(api: api, for: .briefing)
    }

    /// Pulls the per-user dashboard widget layout (visibility + order).
    /// Server source: `src/app/api/dashboard/widgets/route.ts:96-106`.
    ///
    /// The server resolves missing rows + defaults internally — we never
    /// see `null`; if the user has never customised, server returns the
    /// merged-with-defaults `DEFAULT_DASHBOARD_LAYOUT` shape.
    ///
    /// **v0.10 W10-PIN (server v1.7.0 LIVE):** the server's widget enum now
    /// accepts + round-trips the full 27-id catalogue (issue #11 resolved
    /// server-side), so the GET carries every iOS widget id directly. The
    /// former `byMergingIosOnlyDefaults()` drift-stabiliser is gone — no
    /// iOS-only id subset to re-attach.
    public func widgetLayout() async throws -> DashboardWidgetLayout {
        let req: APIRequest<DashboardWidgetLayout> = .get("/api/dashboard/widgets")
        let layout = try await api.send(req)
        widgetLayoutToken = layout.updatedAt // CU-20 token for the next PUT
        return layout
    }

    /// Replaces the layout atomically. Server validates via Zod
    /// (`route.ts:38-94`) over the full 27-id catalogue. The PUT preserves
    /// the server's chart-overlay prefs because the payload omits
    /// `chartOverlayPrefs` and the server merges it in (`route.ts:124-138`).
    ///
    /// **v0.10 W10-PIN (server v1.7.0 LIVE):** the server now accepts all
    /// 27 widget ids, so the former `filteringForServer()` /
    /// `byRestoringIosOnlyWidgets(from:)` round-trip workaround is gone —
    /// the layout is sent + echoed in full.
    ///
    /// Guarded by `baseUpdatedAt` — a stale token returns
    /// `409 dashboard_layout_conflict` with nothing written, and the retry is
    /// bounded (this GET is cached 300 s server-side, so a post-conflict
    /// re-read can keep returning the same stale token).
    @discardableResult
    public func setWidgetLayout(_ layout: DashboardWidgetLayout) async throws -> DashboardWidgetLayout {
        try await withOptimisticConflictRetry(
            conflictCode: OptimisticConflictCode.dashboardLayout,
            token: widgetLayoutToken
        ) { token in
            let body = try JSONEncoder.hlDefault.encode(OptimisticWriteBody(payload: layout, baseUpdatedAt: token))
            // With `dashboard.hero-item-kinds-declared` the save names every
            // kind the app knows, so the server lets it own `feature_offer`;
            // without the header a Bearer write keeps that switch as stored.
            let headers = heroItemKindsDeclared()
                ? [HeroItemKind.declaredHeader: HeroItemKind.declaredHeaderValue(featureKeys: featureKeys())]
                : [:]
            let req = APIRequest<DashboardWidgetLayout>(
                method: .put,
                path: "/api/dashboard/widgets",
                body: body,
                extraHeaders: headers
            )
            let echoed = try await api.send(req)
            widgetLayoutToken = echoed.updatedAt
            return echoed
        } reread: {
            try await widgetLayout().updatedAt // full replace — only the token moves
        }
    }

    /// **Reset the layout the way the web does.**
    ///
    /// `DELETE /api/dashboard/widgets` (`route.ts:338-353`) nulls the
    /// `dashboardWidgetsJson` column, so the next read re-resolves the layout
    /// dynamically from the SERVER default. That is materially different from
    /// PUTting a materialised local default: `DashboardWidgetLayout.default`
    /// is missing twelve ids the server knows (`breathingDisturbances`,
    /// `cardioRecovery`, `falls`, `muscleMass`, `recentWorkouts`,
    /// `sixMinuteWalk`, `stairAscentSpeed`, `stairDescentSpeed`, `vorsorge`,
    /// `walkingSteadiness`, `waterIntake`, `wristTemperature`), which
    /// `resolveDashboardLayout` then re-appends at `visible:false,
    /// tileVisible:false` — an iOS reset left the WEB dashboard with a dozen
    /// force-hidden tiles. The PUT also omitted the ring fields, so an iOS
    /// "reset" never reset the hero rings while a web reset did.
    ///
    /// The handler echoes the server default; callers still re-GET so the
    /// resolved (defaults-merged) layout is what lands in the store.
    public func resetWidgetLayout() async throws {
        let req: APIRequest<DashboardWidgetLayout> = .delete("/api/dashboard/widgets")
        let echoed = try await api.send(req)
        // Unlike the insights/medications resets, THIS DELETE echoes a
        // fresh token (`route.ts:413-451`), so adopt it rather than clearing.
        widgetLayoutToken = echoed.updatedAt
    }
}

public actor InsightsRepository {
    let api: APIClientProtocol
    /// State of the `POST /api/insights/generate` discipline (hold
    /// after a 429, one shared request); see `InsightsRepository+Generate.swift`.
    let now: @Sendable () -> Date
    var generateHeldUntil: Date?
    var generateInFlight: Task<AIInsightResponse, Error>?
    /// Callers that joined an in-flight request. Read by tests only.
    var generateJoinCount = 0

    public init(api: APIClientProtocol, now: @escaping @Sendable () -> Date = { Date() }) {
        self.api = api
        self.now = now
    }

    /// iOS-Adapter-Endpunkt der `/api/insights/comprehensive` zu Insight-Cards mappt.
    public func cards() async throws -> [Insight] {
        let req: APIRequest<[Insight]> = .get("/api/insights/cards")
        return try await api.send(req)
    }

    /// Comprehensive payload (`AIInsightResponse`) — the mother-page shape
    /// per `15-insights-architecture.md §"The AIInsightResponse Zod schema"`.
    /// Carries the daily briefing slot. Server-cached read; iOS does **not**
    /// regenerate locally on pull-to-refresh (mutation invalidates server-side).
    public func comprehensive() async throws -> AIInsightResponse {
        let req: APIRequest<AIInsightResponse> = .get("/api/insights/comprehensive")
        return try await api.send(req)
    }

    public func correlations() async throws -> [CorrelationFinding] {
        let req: APIRequest<[CorrelationFinding]> = .get("/api/insights/correlations")
        return try await api.send(req)
    }

    /// Thumbs up/down + free text on a recommendation (`POST /api/insights/feedback`,
    /// schema `src/lib/validations/recommendation-feedback.ts`).
    public func submitFeedback(
        recommendationId: String,
        helpful: Bool,
        freeText: String? = nil
    ) async throws {
        struct Body: Encodable {
            let recommendationId: String
            let helpful: Bool
            let freeText: String?
        }
        let req: APIRequest<EmptyPayload> = try .post(
            "/api/insights/feedback",
            body: Body(recommendationId: recommendationId, helpful: helpful, freeText: freeText)
        )
        try await api.sendVoid(req)
    }
}

/// Wraps `GET/PATCH /api/user/ai-provider` (server route:
/// `src/app/api/user/ai-provider/route.ts`).
///
/// **Why this is its own repo (B2 fix per M2-A3 §2):** the previous
/// implementation lived as `InsightsRepository.setProvider` and POSTed an
/// invalid lowercase provider value. The server has never exposed POST on
/// this route and the enum did not match the server vocabulary. Every write 405'd; the
/// picker silently snapped back to a phantom default. This repo speaks
/// the correct verbs + vocabulary.
public actor AIProviderRepository {
    private let api: APIClientProtocol
    public init(api: APIClientProtocol) {
        self.api = api
    }

    public func config() async throws -> AIProviderConfig {
        let req: APIRequest<AIProviderConfig> = .get("/api/user/ai-provider")
        return try await api.send(req)
    }

    /// Partial-update PATCH. Server validates each field; sending an unknown
    /// provider triggers `HttpError(422, "Invalid provider")` which the API
    /// layer surfaces as `HLError.server(status: 422, …)`.
    @discardableResult
    public func update(_ patch: AIProviderUpdate) async throws -> AIProviderConfig {
        // We don't trust the PATCH response shape (server returns `{ updated: true }`,
        // not the full config — see route.ts:135). Re-fetch after the write so the
        // store can render the actually-persisted state without guessing.
        let req: APIRequest<UpdateResponse> = try .patch("/api/user/ai-provider", body: patch)
        _ = try await api.send(req)
        return try await config()
    }

    public struct UpdateResponse: Decodable, Sendable {
        public let updated: Bool?
    }
}

/// Reads the composite Health Score off `GET /api/dashboard/snapshot`.
///
/// **v1.34.0 source move.** The score used to ride the `/api/analytics`
/// envelope as a flat `{ score, band, delta, components }` object. That release
/// replaced the whole engine: `/api/analytics.healthScore` is now the server's
/// internal `HealthScoreReport` (`{ composite, pillars, weightGoal, … }`, no
/// top-level `score`), while the **dashboard snapshot** carries the flat,
/// client-shaped DTO. Reading the snapshot keeps iOS on the one wire the server
/// actually shapes for clients — and it is the cheaper of the two calls.
///
/// iOS **renders only** — never recomputes the score; the server's
/// deterministic compute is authoritative.
public actor AnalyticsRepository {
    let api: APIClientProtocol
    public init(api: APIClientProtocol) {
        self.api = api
    }

    /// Fetches the latest score from the dashboard snapshot. The `asOf`
    /// argument is ignored — no route accepts it — but is kept on the
    /// signature so callers stay stable.
    ///
    /// Throws ``HLError.server`` with a friendly empty-state message when
    /// the server returns `healthScore: null` (cold rollup coverage or a
    /// non-`ok` composite — an honest "not yet", never a zero).
    public func healthScore(asOf _: Date? = nil) async throws -> HealthScore {
        let snapshot = try await DashboardSnapshotFlight.shared.read(api: api, for: .healthScore)
        guard let score = snapshot.healthScore else {
            // N5 (bughunt 6): while the rollups warm the server leaves the
            // score out, which is not the same as too little data.
            if snapshot.rollupsWarming {
                throw HLError.server(
                    status: 200,
                    code: "health_score_warming",
                    message: String(localized: "healthScore.warming")
                )
            }
            throw HLError.server(
                status: 200,
                code: "no_health_score",
                message: String(localized: "Not enough data for your Health Score yet.")
            )
        }
        return score
    }
}

public actor AchievementsRepository {
    private let api: APIClientProtocol
    public init(api: APIClientProtocol) {
        self.api = api
    }

    public func list() async throws -> [Achievement] {
        let req: APIRequest<[Achievement]> = .get(
            "/api/gamification/achievements",
            query: [("format", "ios")]
        )
        // Server's `format=ios` adapter currently strips `points` (route.ts:879-888,
        // A7 §1.2). Hydrate them client-side from the static `AchievementPoints`
        // lookup so the cell + detail sheet can show a value. Once the server
        // widens its iOS adapter, `resolvingPoints()` becomes a no-op (it only
        // fills when `points == nil`).
        let raw = try await api.send(req)
        return raw.map { $0.resolvingPoints() }
    }
}

public actor SettingsRepository {
    /// Internal (not `private`) so the Build 9 `SettingsRepository+ServerPrefs`
    /// extension — split into its own file for length — can reach the client.
    let api: APIClientProtocol
    public init(api: APIClientProtocol) {
        self.api = api
    }

    public func profile() async throws -> UserProfile {
        let req: APIRequest<UserProfile> = .get("/api/user/profile")
        return try await api.send(req)
    }

    /// **Avatar-persist fix.** Fetches `GET /api/auth/me`, which is
    /// the only route that currently echoes `avatarUrl` (server v1.5.5;
    /// `src/app/api/auth/me/route.ts`). `GET /api/user/profile` does *not* select
    /// the avatar columns, so a profile-driven reload would otherwise revert the
    /// uploaded photo to the initials monogram (it reads as "save failed").
    /// `SettingsStore.load()` merges this `avatarUrl` into the in-memory profile
    /// so the photo persists across reloads, app relaunch, and post-upload
    /// refresh. Decodes a thin projection of the `/me` payload — only the field
    /// we need — so an unrelated `/me` schema change can't break the profile load.
    ///
    /// **Build 9 (Server-Prefs):** delegates onto ``authMeServerPrefs()`` so a
    /// single `/me` round-trip supplies both the avatar splice AND the new
    /// server-pref mirror inputs — the `mergeAvatarURLIfMissing` semantics are
    /// unchanged (this still returns only the `avatarUrl`).
    ///
    /// The `authMeServerPrefs()` projection + the unit-preference wire seam live
    /// in `SettingsRepository+ServerPrefs.swift` (file-length discipline).
    public func authMeAvatarURL() async throws -> String? {
        try await authMeServerPrefs().avatarUrl
    }

    public func update(profile: UserProfile) async throws -> UserProfile {
        let req: APIRequest<UserProfile> = try .patch("/api/user/profile", body: profile)
        return try await api.send(req)
    }

    /// Diff-only profile-update. Server's `applyProfileUpdate` accepts a
    /// partial object — sending only the fields the user actually changed
    /// avoids unnecessary writes (and an audit-log entry per untouched field).
    ///
    /// Added v0.4.1 / M2-A6 to back `SettingsStore.updateProfile(patch:)`
    /// from `EditProfileScreen`.
    ///
    /// The 200 can be a PARTIAL save: the server skips a
    /// field that fails validation, writes its siblings, and names the skipped
    /// one in `rejectedFields`. The result carries both halves so the caller
    /// can keep the form open instead of reading every 200 as a clean save.
    public func patchProfile(_ patch: ProfilePatch) async throws -> ProfilePatchResult {
        let req: APIRequest<ProfilePatchResult> = try .patch("/api/user/profile", body: patch)
        return try await api.send(req)
    }

    public func healthKitConfig() async throws -> HealthKitSyncConfig {
        let req: APIRequest<HealthKitSyncConfig> = .get("/api/integrations/healthkit")
        return try await api.send(req)
    }

    public func updateHealthKit(config: HealthKitSyncConfig) async throws -> HealthKitSyncConfig {
        let req: APIRequest<HealthKitSyncConfig> = try .patch("/api/integrations/healthkit", body: config)
        return try await api.send(req)
    }
}

/// Diff payload for `PATCH /api/user/profile`. All fields optional — the
/// caller sets only the keys whose value changed. Server-side
/// `applyProfileUpdate` (`src/lib/auth/profile-update.ts`) validates the body
/// as **one** `extendedProfileSchema.safeParse` and writes it as **one**
/// transaction: a single invalid key 422s the whole patch and takes every
/// sibling edit with it. Send only values the server's schema accepts —
/// verbatim, in the server's own spelling (`gender` is the uppercase
/// `MALE | FEMALE | OTHER`, see ``GenderOption``). Clearing a nullable field
/// is `null`; the server also folds `""` to `null` for `gender`, but we never
/// rely on that.
///
/// `displayName`, `gender`, and `locale` are intentionally `String??`
/// (double-optional) so the on-wire payload can disambiguate between
/// "leave unchanged" (key absent) and "clear it to null" (key present, value
/// null). The custom `encode(to:)` writes `null` for `.some(nil)` and omits
/// the key entirely for `.none`.
public struct ProfilePatch: Encodable, Sendable, Equatable {
    public var displayName: String??
    public var dateOfBirth: Date??
    public var gender: String??
    public var heightCm: Int??
    public var locale: String??
    /// Mood-reminder opt-in. Bool (not Bool??) because
    /// the server treats `moodReminderEnabled` as a non-nullable bool
    /// (default `false`); we send it only when the toggle actually
    /// changed. Use `.some(true)` / `.some(false)` to set, `.none` to
    /// omit from the wire payload.
    public var moodReminderEnabled: Bool?
    /// Extended patient-identity fields (server v1.7.0). Like the
    /// other text fields these are `String??` so the wire payload can
    /// disambiguate "leave unchanged" (`.none`, key omitted) from "clear to
    /// null" (`.some(nil)`, explicit `null`). The server collapses an empty
    /// string to null, so the caller may send either to clear.
    public var fullName: String??
    public var insurerName: String??
    /// German insurance number (KVNR). Sensitive PII — travels only over the
    /// existing cert-pinned TLS in the PATCH body and is **never** logged.
    public var insuranceNumber: String??
    /// Insurer IKNR (Institutionskennzeichen, 9 digits). `String??`
    /// for the same leave-unchanged / clear-to-null disambiguation. Identifying
    /// PII — travels only over the cert-pinned PATCH body, **never** logged.
    public var insurerIkNumber: String??
    /// M3 (AUDIT-PARITY-v11612) — time-format preference (`AUTO | H12 | H24`).
    /// Server `applyProfileUpdate` accepts `timeFormat` as a non-nullable enum;
    /// `String??` keeps it uniform with the other text fields (we only ever
    /// send `.some(value)` — never clear it). `.none` omits the key.
    public var timeFormat: String??
    /// Date-format preference (`AUTO | DMY | MDY | YMD`). Server
    /// `applyProfileUpdate` accepts `dateFormat` as a non-nullable enum;
    /// `String??` keeps it uniform with `timeFormat` (we only ever send
    /// `.some(value)` — never clear it). `.none` omits the key.
    public var dateFormat: String??
    /// The number's country, ISO 3166-1 alpha-2 (server 1.50.0, key
    /// `profile.insurance-number-country`). Sent only to a server with the
    /// key; without it the number is checked as a KVNR. `.some(nil)` clears.
    public var insuranceNumberCountry: String??
    /// The US plan's group number (same key). The server keeps it only while
    /// the country is `US`; any other country clears it on its own.
    public var insuranceGroupNumber: String??

    public init(
        displayName: String?? = .none,
        dateOfBirth: Date?? = .none,
        gender: String?? = .none,
        heightCm: Int?? = .none,
        locale: String?? = .none,
        moodReminderEnabled: Bool? = nil,
        fullName: String?? = .none,
        insurerName: String?? = .none,
        insuranceNumber: String?? = .none,
        insurerIkNumber: String?? = .none,
        timeFormat: String?? = .none,
        dateFormat: String?? = .none,
        insuranceNumberCountry: String?? = .none,
        insuranceGroupNumber: String?? = .none
    ) {
        self.displayName = displayName
        self.dateOfBirth = dateOfBirth
        self.gender = gender
        self.heightCm = heightCm
        self.locale = locale
        self.moodReminderEnabled = moodReminderEnabled
        self.fullName = fullName
        self.insurerName = insurerName
        self.insuranceNumber = insuranceNumber
        self.insurerIkNumber = insurerIkNumber
        self.timeFormat = timeFormat
        self.dateFormat = dateFormat
        self.insuranceNumberCountry = insuranceNumberCountry
        self.insuranceGroupNumber = insuranceGroupNumber
    }

    /// Whether the patch writes the number, its country or the group number.
    public var touchesInsuranceNumber: Bool {
        insuranceNumber != .none || insuranceNumberCountry != .none || insuranceGroupNumber != .none
    }

    /// True when no fields are set — caller should skip the PATCH.
    public var isEmpty: Bool {
        displayName == .none
            && dateOfBirth == .none
            && gender == .none
            && heightCm == .none
            && locale == .none
            && moodReminderEnabled == nil
            && fullName == .none
            && insurerName == .none
            && insuranceNumber == .none
            && insurerIkNumber == .none
            && timeFormat == .none
            && dateFormat == .none
            && insuranceNumberCountry == .none
            && insuranceGroupNumber == .none
    }

    enum CodingKeys: String, CodingKey {
        case displayName, dateOfBirth, gender, heightCm, locale, moodReminderEnabled
        case fullName, insurerName, insuranceNumber, insurerIkNumber, timeFormat, dateFormat
        case insuranceNumberCountry, insuranceGroupNumber
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try Self.put(displayName, .displayName, in: &c)
        // A date of birth is a calendar date: the picked day as `YYYY-MM-DD`
        // (``CalendarDate/key(forPicked:calendar:)``). The instant of local
        // midnight named the day before in UTC everywhere east of it, and the
        // server had to guess the zone it was picked in.
        try Self.put(dateOfBirth.map { $0.map { CalendarDate.key(forPicked: $0) } }, .dateOfBirth, in: &c)
        try Self.put(gender, .gender, in: &c)
        try Self.put(heightCm, .heightCm, in: &c)
        try Self.put(locale, .locale, in: &c)
        try c.encodeIfPresent(moodReminderEnabled, forKey: .moodReminderEnabled)
        try Self.put(fullName, .fullName, in: &c)
        try Self.put(insurerName, .insurerName, in: &c)
        try Self.put(insuranceNumber, .insuranceNumber, in: &c)
        try Self.put(insurerIkNumber, .insurerIkNumber, in: &c)
        try Self.put(timeFormat, .timeFormat, in: &c)
        try Self.put(dateFormat, .dateFormat, in: &c)
        try Self.put(insuranceNumberCountry, .insuranceNumberCountry, in: &c)
        try Self.put(insuranceGroupNumber, .insuranceGroupNumber, in: &c)
    }

    /// `.none` omits the key, `.some(nil)` writes `null`, a value writes it.
    private static func put(
        _ field: (some Encodable)??,
        _ key: CodingKeys,
        in container: inout KeyedEncodingContainer<CodingKeys>
    ) throws {
        if case let .some(value) = field {
            try container.encode(value, forKey: key)
        }
    }
}

/// One `GET /api/dashboard/snapshot` for every reader that asks while it is
/// under way. #204: the health score and the briefing slot read the same
/// route through two repositories, so each opening of Home or Insights sent
/// it twice (1.4 s each on production). The answer also stands for the few
/// seconds in which the readers of one opening follow each other; after
/// that, and after any data change, a read asks again.
actor DashboardSnapshotFlight {
    static let shared = DashboardSnapshotFlight()

    /// The client an answer belongs to, held weakly: an address reused by a
    /// later client is never taken for the same one.
    private final class ClientRef {
        weak var client: AnyObject?
        init(_ client: AnyObject) {
            self.client = client
        }

        func isSame(_ other: AnyObject) -> Bool {
            client === other
        }
    }

    private struct Flight {
        let client: ClientRef
        let epoch: Int
        let task: Task<DashboardSnapshotBriefing, Error>
    }

    /// Who reads the snapshot. An answer serves the other reader of the same
    /// opening; a reader that asks again itself (a refresh) always asks the
    /// server.
    enum Reader {
        case briefing, healthScore
    }

    private struct Answer {
        let reader: Reader
        let client: ClientRef
        let epoch: Int
        let at: Date
        let value: DashboardSnapshotBriefing
    }

    private var flight: Flight?
    private var last: Answer?
    /// How long one answer serves the readers of the same opening.
    static let shareWindow: TimeInterval = 5

    func read(api: APIClientProtocol, for reader: Reader) async throws -> DashboardSnapshotBriefing {
        let client = api as AnyObject
        let epoch = DataChangeEpoch.current
        // Only the same client in the same session: never an answer that
        // started for another account.
        if let flight, flight.client.isSame(client), flight.epoch == epoch {
            return try await flight.task.value
        }
        if let last, last.reader != reader, last.client.isSame(client), last.epoch == epoch,
           Date().timeIntervalSince(last.at) < Self.shareWindow
        {
            return last.value
        }
        let task = Task<DashboardSnapshotBriefing, Error> {
            let req: APIRequest<DashboardSnapshotBriefing> = .get("/api/dashboard/snapshot")
            return try await api.send(req)
        }
        let ref = ClientRef(client)
        flight = Flight(client: ref, epoch: epoch, task: task)
        defer { if flight?.task == task { flight = nil } }
        let value = try await task.value
        last = Answer(reader: reader, client: ref, epoch: epoch, at: Date(), value: value)
        return value
    }
}
