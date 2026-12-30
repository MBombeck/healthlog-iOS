import SwiftUI

/// **The one notice of the start page** (#250): a row of the ask card
/// (``TodayAsksCard``) with a bold title, one line and one compact button.
/// No symbol and no cross; a notice that may be put away is swiped away, and
/// the same action stands in the long-press menu and for VoiceOver.
///
/// A notice that guards something (a sign-in that runs out, doses that come
/// in late) or asks for a consent says so itself (`stays:` of
/// ``DailyAsk/notice(_:title:line:actionKey:secondaryKey:stays:)``): it is
/// never swiped away, whatever the call passes as `onHide`.
struct HomeNoticeCard: View {
    let ask: DailyAsk
    /// The action is under way: the button waits.
    var isPending = false
    var onAction: () -> Void = {}
    /// The second button, where the notice asks a question.
    var onSecondary: () -> Void = {}
    /// What the swipe does, for a notice that may be put away.
    var onHide: (() -> Void)?

    var body: some View {
        TodayAsksCard(asks: [ask], pendingKeys: isPending ? [ask.itemKey] : [], group: .notice) { _, action in
            if action.intent == DailyAsk.noticeSecondaryIntent {
                onSecondary()
            } else {
                onAction()
            }
        }
        .hlSwipeToDismiss(isEnabled: ask.mayBePutAway && onHide != nil) { onHide?() }
    }
}

extension DailyAsk {
    static let noticeSecondaryIntent = "notice.secondary"
    /// The tiers of the app's own notices: one that may be put away, and one
    /// that stays until its reason is gone or its question is answered.
    static let noticeTier = "notice"
    static let standingNoticeTier = "notice.stays"

    /// Whether a swipe may put this notice away.
    var mayBePutAway: Bool {
        tier == Self.noticeTier
    }

    /// A notice the app itself words, in the shape of an ask. The labels are
    /// catalog keys and keep the ask buttons' width. `stays` is for a notice
    /// that guards something and for a consent.
    static func notice(
        _ kind: String,
        title: String,
        line: String?,
        actionKey: String? = "daily.action.ok",
        secondaryKey: String? = nil,
        stays: Bool = false
    ) -> DailyAsk {
        DailyAsk(
            kind: kind,
            tier: stays ? standingNoticeTier : noticeTier,
            itemKey: kind,
            title: title,
            body: line,
            actions: [
                actionKey.map { .init(labelKey: $0, intent: "notice.action", href: nil) },
                secondaryKey.map { .init(labelKey: $0, intent: noticeSecondaryIntent, href: nil) }
            ].compactMap(\.self)
        )
    }
}
