import Foundation

#if canImport(SpeziChat)
    import SpeziChat
#endif

/// The persistence + transcript-append helpers, split out of
/// `CoachConversationStore.swift` to keep that file under the SwiftLint
/// 600-line ceiling. All `@MainActor`-isolated instance methods that only touch
/// the public `chat` array + the injected `persistence` / `userIDProvider`.
/// Accumulates the server-arm SSE token stream so the
/// turn runner can render it progressively. `@MainActor` because every mutation
/// happens inside the store's MainActor-isolated `onToken` callback (and the
/// `upsertStreamingAssistant` render it drives is MainActor too). Tracks whether
/// the trailing assistant turn has been appended yet so the first token appends a
/// new bubble and later tokens replace it in place — mirroring the on-device
/// arm's `didAppend` / `isFirstPartial` contract.
@MainActor
final class ServerStreamRender {
    private(set) var text = ""
    private(set) var didAppend = false

    /// `true` until the first token has been rendered, so the first
    /// `upsertStreamingAssistant` appends a fresh assistant bubble.
    var isFirstPartial: Bool {
        !didAppend
    }

    func append(_ token: String) {
        text += token
    }

    /// Marks that the accumulated text has been rendered into the transcript, so
    /// subsequent tokens replace the trailing bubble rather than appending a new
    /// one.
    func markAppended() {
        didAppend = true
    }

    /// Set once the MDR filter trips on the text so far; no
    /// further token is painted (the final verdict decides what settles).
    private(set) var isHeld = false

    func hold() {
        isHeld = true
    }
}

extension CoachConversationStore {
    // MARK: - Cadence-suggestion bridge

    /// Bridge the app-side inline
    /// ``CoachServerService/CoachReminderSuggestion`` (SSE-frame twin) to the
    /// render-surface ``CoachCadenceSuggestion`` value model the proactive
    /// Insights card consumes. The inline frame carries no distinct row id, so the
    /// model keys on `cadenceId`; the non-optional inline `measurementType` widens
    /// to the model's tolerant `String?`. `nonisolated static` — a pure value
    /// transform with no store state.
    nonisolated static func bridgeCadenceSuggestion(
        _ inline: CoachServerService.CoachReminderSuggestion
    ) -> CoachCadenceSuggestion {
        CoachCadenceSuggestion(
            id: inline.cadenceId,
            cadenceId: inline.cadenceId,
            measurementType: inline.measurementType,
            label: inline.label
        )
    }

    // MARK: - MDR safety filter (R11 — 1.0.3, App Review 1.4.1)

    /// **The decision: what a coach reply is allowed to say.**
    ///
    /// Until 1.0.3 the ``MDRSafetyFilter`` guarded six AI output paths and
    /// **none of the three coach arms** — the one conversational surface where
    /// the model is asked the most open-ended questions was the only one that
    /// shipped its raw output straight into a bubble (audit row 2). This is the
    /// pure decision, driven directly by the suite; the WIRING into each arm is
    /// pinned by a source-text test, the same split
    /// ``emptyGenerationOutcome(didRenderAnything:)`` uses and for the same
    /// reason: a modelled fix must not be able to stand in for a real one.
    ///
    /// A flagged reply is replaced wholesale rather than edited — the house
    /// contract everywhere else (`MDRSafetyFilter.scrub` returns a refusal, it
    /// never rewrites). Partial redaction would leave the model's framing
    /// standing with the incriminating clause cut out, which reads like an
    /// endorsement with a gap in it.
    nonisolated static func safeReplyText(
        _ text: String,
        refusal: String,
        filter: MDRSafetyFilter
    ) async -> String {
        await filter.containsForbiddenPattern(in: text) ? refusal : text
    }

    /// Store-side convenience: filter one arm's final text against the store's
    /// filter. Every arm calls exactly this before it commits a reply to the
    /// transcript and to disk.
    ///
    /// **R19a (fix round 1).** The refusal used to borrow
    /// `MiniCoachPrompt.refusalCopy`, which is an **input** refusal — "I can
    /// only explain the data you logged" tells the person their question was
    /// out of bounds. Here the question was fine and the *answer* was withheld,
    /// so that copy blames the wrong party and sends the person away with no
    /// idea what to do next. `coach.filtered.refusal` says what happened, says
    /// the question was in order, and names the two routes on from here.
    ///
    /// When the withheld answer named an emergency, the crisis card stands
    /// below the refusal, which itself names no number.
    func filteredReply(_ text: String) async -> String {
        let refusal = String(localized: "coach.filtered.refusal")
        let reply = await Self.safeReplyText(text, refusal: refusal, filter: safetyFilter)
        if reply == refusal, !Task.isCancelled, let notice = CrisisGateNotice.forWithheldAnswer(text) {
            crisisNotice = notice
        }
        return reply
    }

    // MARK: - Prompt composition

    /// Compose the final on-device prompt: enrich the raw user text
    /// with the current `HealthSnapshot` via
    /// `PrivacyFirstPromptBuilder.compose`. When no provider is wired,
    /// falls back to `HealthSnapshot.empty` — the composer still
    /// produces a valid (context-less) prompt in that branch.
    ///
    /// **Internal** so tests can pin the composition path without
    /// going through `send(_:)`.
    ///
    /// **Deterministic clock:** `now` is passed
    /// explicitly so the composer is a pure function of its inputs.
    /// Production sites pass `.now`; tests pin a fixture date through
    /// the optional `nowProvider`-equivalent if needed in future.
    ///
    /// **Locale:** the composer now picks its guardrail language
    /// from the session locale, so the parameter is explicit here rather than
    /// defaulted deep inside the builder — and a test can pin a language
    /// instead of inheriting the runner's. The default is the interface
    /// language, not the device language (a French device reads English).
    func composePrompt(userText: String, locale: Locale = AppLanguage.current.locale) -> String {
        let snapshot = snapshotProvider?() ?? HealthSnapshot.empty
        return PrivacyFirstPromptBuilder.compose(
            userText: userText,
            snapshot: snapshot,
            now: .now,
            locale: locale
        )
    }

    // MARK: - Hydrate

    /// Re-hydrates `chat` from the SwiftData persistence layer for the
    /// current partition. Called from `init` automatically; safe to
    /// invoke again (e.g. after a partition switch) since
    /// `chat` is wholesale replaced with the fetch result.
    public func hydrate() {
        guard let persistence else { return }
        let userID = userIDProvider()
        let messages = persistence.fetch(userID: userID)
        #if canImport(SpeziChat)
            chat = messages.map { row in
                let role: ChatEntity.Role = switch row.role {
                case .user: .user
                case .assistant: .assistant
                }
                return ChatEntity(role: role, content: row.text)
            }
        #else
            chat = messages.map { row in
                let rolePrefix = row.role == .user ? "user: " : "assistant: "
                return rolePrefix + row.text
            }
        #endif
        // M11: the visible transcript and the server thread come back
        // together. Without a transcript there is nothing to continue.
        serverConversationID = chat.isEmpty
            ? nil
            : conversationIDDefaults?.string(forKey: Self.conversationIDKey(partition: userID))
    }

    // MARK: - Persistence helper

    /// Persists one row. Quietly no-ops when no `persistence` is wired (covers
    /// the spin-up-without-disk test path).
    func persistMessage(role: CoachChatRole, text: String) {
        guard let persistence else { return }
        let userID = userIDProvider()
        let row = CoachChatMessage(
            userID: userID,
            role: role,
            text: text
        )
        persistence.insert(row)
    }

    // MARK: - Server-arm helpers

    /// The locale for the server Coach's request body, read from the interface
    /// language rather than the device language. A Dutch interface sends `nl`
    /// only to a server known to take it (1.46.2+); otherwise none, because an
    /// older body schema refuses "nl" with a 422, and without the field the
    /// server resolves the reader's language itself
    /// (``AppLanguage/chatServerCode(defaults:)``).
    func serverLocaleCode() -> String? {
        AppLanguage.current.chatServerCode()
    }

    /// Id of the most recently appended transcript entity — used by the
    /// server arm to map the freshly appended assistant turn onto the server
    /// message id from the `done` frame (message index). `nil` on the
    /// SpeziChat-less fallback configuration (plain strings carry no id).
    func lastEntityID() -> UUID? {
        #if canImport(SpeziChat)
            return chat.last?.id
        #else
            return nil
        #endif
    }

    // MARK: - Append helpers

    /// Appends a complete user turn to the transcript.
    func appendUser(_ text: String) {
        #if canImport(SpeziChat)
            chat.append(ChatEntity(role: .user, content: text))
        #else
            chat.append("user: " + text)
        #endif
    }

    /// Appends a complete assistant turn to the transcript.
    func appendAssistant(_ text: String) {
        #if canImport(SpeziChat)
            chat.append(ChatEntity(role: .assistant, content: text))
        #else
            chat.append("assistant: " + text)
        #endif
    }

    /// **Streaming render seam.** Appends a new assistant turn on
    /// the first partial, then replaces that same trailing turn in place on each
    /// later partial so the insight grows (headline → body → actions) instead of
    /// stacking fragments. Only the trailing stream-authored turn is replaced.
    func upsertStreamingAssistant(_ text: String, isFirstPartial: Bool) {
        #if canImport(SpeziChat)
            if isFirstPartial || chat.isEmpty || chat[chat.count - 1].role != .assistant {
                chat.append(ChatEntity(role: .assistant, content: text))
            } else {
                chat[chat.count - 1] = ChatEntity(role: .assistant, content: text)
            }
        #else
            let row = "assistant: " + text
            if isFirstPartial || chat.isEmpty || !chat[chat.count - 1].hasPrefix("assistant: ") {
                chat.append(row)
            } else {
                chat[chat.count - 1] = row
            }
        #endif
    }

    /// **Fail-closed seam for a stream that throws.** Removes the trailing
    /// turn the stream painted, so a generation that broke off (for example
    /// the on-device model leaving out `talkingPoints`, which the framework
    /// reports as a parsing error) never stands as a half insight. Touches
    /// nothing when the stream painted nothing or the trailing turn is not an
    /// assistant turn.
    func dropStreamingAssistant(didAppend: Bool) {
        guard didAppend, !chat.isEmpty else { return }
        #if canImport(SpeziChat)
            if chat[chat.count - 1].role == .assistant { chat.removeLast() }
        #else
            if chat[chat.count - 1].hasPrefix("assistant: ") { chat.removeLast() }
        #endif
    }

    /// **What a turn that rendered nothing must say.**
    ///
    /// The on-device arm streams partials and appends them in place. When the
    /// stream completes having rendered nothing at all, the turn used to end
    /// with the user's message alone in the transcript and `lastError == nil` —
    /// a state that reads, to the operator and to the test suite alike, exactly
    /// like a deliberate non-answer. The suite could not even express the case,
    /// which is why it asserted an either/or over two branches and passed while
    /// the third outcome happened under load.
    ///
    /// A pure decision so it can be driven directly: the on-device runtime
    /// itself has no seam in the gate (`streamResponse` hands back a concrete
    /// `LanguageModelSession.ResponseStream`), so the DECISION is tested here
    /// and the WIRING is pinned in `CoachConversationStore.swift`'s source text
    /// — the same technique 22-01 used on `InsightsScreen`'s refresh block, for
    /// the same reason: a modelled fix must not be able to stand in for one.
    ///
    /// The other two arms have said this honestly for a while
    /// (`CoachServerError.emptyReply`, `BYOLLMError.decode` on an empty body);
    /// this is the on-device arm's word, folded into the existing
    /// `.modelResponseFailed` case so no error-copy switch changes shape.
    static func emptyGenerationOutcome(didRenderAnything: Bool) -> LocalLLMError? {
        didRenderAnything ? nil : .modelResponseFailed(LocalLLMEmptyGenerationError())
    }
}

// MARK: - Server turn limits (N13, bughunt 6)

extension CoachConversationStore {
    /// The server's message cap (`coachChatRequestSchema`) and the two codes
    /// the banner names.
    static let serverMessageLimit = 4000
    static let messageTooLongCode = "coach.message.tooLong"
    static let conversationGoneCode = "coach.conversation.notFound"

    /// A message over the cap used to come back as a bare 422. It is refused
    /// before sending, with its own reason. `true` when refused.
    func refusesOverlongServerMessage(_ text: String) -> Bool {
        guard text.utf16.count > Self.serverMessageLimit else { return false }
        lastError = .serverFailed(CoachServerError.provider(Self.messageTooLongCode))
        return true
    }

    /// The typed cause of a failed server turn goes to the banner. N13: when
    /// the running conversation was deleted (here or on the web), every turn
    /// would 404 until "New conversation"; the id is dropped so the next turn
    /// starts a fresh thread, and the banner says so.
    func noteServerTurnFailure(_ error: Error, prior: String?) {
        if prior != nil, case let HLError.server(status, code, _) = error,
           status == 404, code == Self.conversationGoneCode
        {
            serverConversationID = nil
            rememberConversationID(nil)
            lastError = .serverFailed(CoachServerError.provider(Self.conversationGoneCode))
            return
        }
        lastError = .serverFailed(error)
    }

    // MARK: - Server conversation id (M11)

    static func conversationIDKey(partition: String) -> String {
        "coach.serverConversationID.\(partition)"
    }

    /// Stores (or forgets) the id for the current partition.
    func rememberConversationID(_ id: String?) {
        guard let conversationIDDefaults else { return }
        let key = Self.conversationIDKey(partition: userIDProvider())
        if let id {
            conversationIDDefaults.set(id, forKey: key)
        } else {
            conversationIDDefaults.removeObject(forKey: key)
        }
    }
}
