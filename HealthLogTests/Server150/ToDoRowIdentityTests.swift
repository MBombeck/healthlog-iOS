// App-target symbols (the Home views) aren't in the SPM library; skip under
// the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **Beta 328, image 12: one row of "To do today" drawn twice.** Two
    /// `worthALook` rows without an `itemKey` got the same identity
    /// `hint:dose_window:<title>`, and `ForEach` drew the first one in both
    /// places. Every hint list whose identity comes from its content now gets
    /// one identity per row.
    @MainActor
    @Suite("To do today and Worth a look: one identity per row")
    struct ToDoRowIdentityTests {
        private static func hint(
            kind: String = "dose_window",
            key: String? = nil,
            title: String = "Medication due",
            href: String? = "/medications"
        ) -> DailyPriorityItem {
            DailyPriorityItem(
                kind: kind,
                itemKey: key,
                title: title,
                body: nil,
                status: nil,
                actions: [.init(labelKey: "dose.log", intent: "dose.log", href: href)],
                moduleKey: nil
            )
        }

        @Test("two dose rows without itemKey, same title and link, get two identities")
        func duplicateRowsWithoutKey() {
            let entries: [TodayMorningPresentation.ToDoEntry] = [
                .hint(Self.hint()),
                .hint(Self.hint())
            ]
            let ids = TodayMorningPresentation.ids(entries)
            #expect(ids.count == 2)
            #expect(Set(ids).count == 2)
            #expect(ids == ["hint:dose_window:/medications", "hint:dose_window:/medications#2"])
        }

        @Test("the identity is not taken from the title: two titles on one link stay apart, a retitled row keeps its identity")
        func identityIsNotTheTitle() {
            let ids = TodayMorningPresentation.ids([
                .hint(Self.hint(title: "Lisinopril due", href: "/medications/a")),
                .hint(Self.hint(title: "Lisinopril due", href: "/medications/b"))
            ])
            #expect(Set(ids).count == 2)
            let renamed = TodayMorningPresentation.ids([.hint(Self.hint(title: "Lisinopril fällig", href: "/medications/a"))])
            #expect(renamed.first == ids.first)
        }

        @Test("the rows that stand keep the identity they have in the whole list")
        func foldingKeepsIdentity() {
            let entries: [TodayMorningPresentation.ToDoEntry] = [
                .fact(.init(title: "Medications", detail: "1 of 2 taken")),
                .hint(Self.hint()),
                .hint(Self.hint()),
                .hint(Self.hint())
            ]
            let folded = TodayMorningPresentation.identifiedToDoEntries(entries, expanded: false)
            let unfolded = TodayMorningPresentation.identifiedToDoEntries(entries, expanded: true)
            #expect(folded.count == 3)
            #expect(unfolded.count == 4)
            #expect(folded.map(\.id) == Array(unfolded.prefix(3)).map(\.id))
            #expect(Set(unfolded.map(\.id)).count == 4)
        }

        @Test("a keyed row keeps its key; two rows with the same key are still two")
        func keyedRows() {
            let ids = TodayMorningPresentation.ids([
                .hint(Self.hint(kind: "milestone", key: "milestone:a")),
                .hint(Self.hint(kind: "milestone", key: "milestone:a"))
            ])
            #expect(ids == ["key:milestone:a", "key:milestone:a#2"])
            let cards = TodayHeroWorthALookSection.cardIDs([
                Self.hint(kind: "milestone", key: "milestone:a"),
                Self.hint(),
                Self.hint(kind: "milestone", key: "milestone:a")
            ])
            #expect(Set(cards).count == 3)
        }
    }

#endif
