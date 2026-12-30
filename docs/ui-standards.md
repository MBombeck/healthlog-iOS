# UI standards

Status 28 Nov 2026. The binding reference for building or touching any surface of the app.

This file has the same section order as the server's `docs/contributing/ui-standards.md` (server repository, branch `release/v1.50.0`, sections 1 to 20), so the two can be read chapter by chapter. Sections 21 to 28 cover what only the app has. Where a rule is the app's answer to a platform convention (HIG, Liquid Glass, tab bar, sheets) and differs from the web, it is marked **Deviation** and collected in section 27.

How to read it:

- Every rule names the building block that carries it, with its file under `HealthLog/DesignSystem/` unless another path is given. A screen that solves the job by hand is drift: fix it when you touch it, do not copy it.
- When this file and existing code disagree, this file is right. The known drift is listed in a review kept with the maintainer (outside the repository).
- When this file and the server file disagree on a shared rule, raise it in an issue before building.
- `docs/design-handbook-v1.md` keeps its history and its per-screen notes. Its token tables are superseded by sections 2, 4 and 5 here; the handbook says so at the top of each superseded part.
- The reasoning behind the building-block language (R1 to R19) is kept with the maintainer. It stays valid as background. Where it and this file differ, this file is right.

## How a rule is made (the method, taken from the server team)

1. Look at every surface in real pictures first: iPhone, then a wide iPad window. A layout is judged from pictures, never from code or a requirement list.
2. Name the classes that repeat (a tile, a request, a fact row) and choose exactly one building block per job.
3. Write the rule down and build a guard with it that can only get stricter: a structural test, a lint rule, a ratchet with a per-file ceiling (`UIStandardBaselineTests`, `scripts/design-ratchets/`).
4. Write the guard before the change and see it fail once on purpose. A guard that matches nothing stays green for weeks.
5. Show the maintainer a mockup made from the real tokens before building.
6. Adding and editing are one form from the start.

---

## The ground rule (before everything else)

The maintainer calls this elementary. It decides before any other section of this file.

- **Never the same information twice on one screen.** A value, a date, a state or a sentence appears once. A heading and its subtitle, a tile and its detail line, a hint and its label do not repeat each other.
- **Every element earns its place.** What a person does not need to read, decide or tap on this screen is removed, not made smaller.
- **Hint and explanation texts only for:** safety or medical meaning, consent or legal reasons, or a control that would otherwise not be understood. Everything else is deleted or moves behind (i) or "Mehr" (section 17).

## 1. Card anatomy

**One card: `HLCard` (`HLCard.swift`).** A card is heading, at most one line of side text, content, actions, in that order.

| Part | Rule | Carried by |
|---|---|---|
| Surface | Opaque, radius `HLRadius.card` (20), inset `HLLayout.cardInset` (16) on every side. No glass in the content layer. | `HLCard`, `HLCardSurface`; lint `hl_no_glass_in_content`, `hl_no_handmade_card`, `hl_card_surface_in_screens` |
| Heading | **Every card and every tile has one** (stated exception: the score row of the start page, section 16). A rubric card takes `HLCard("title")` (role `cardTitle`), a card that stands for one thing takes `HLCard(object:)` (role `objectName`), a card of the start page takes `HLHomeCardStack` (role `homeCardTitle`, no symbol, section 21), a metric tile takes `HLTileTitleLabel` (role `tileLabel`). A card without a heading is allowed only directly under an `HLSectionHeader` that names it, and then it has no inner title. | `HLCard`, `HLHomeCard.swift`, `HLMetricTileChrome.swift`, `HLSectionHeader.swift` |
| One line | At most one line of side text: `subtitle` says what the card is, `footer` carries a consequence or a legal note. Both together need `bothSlotsJustification:`. | `HLCard` |
| Content | Free content keeps the card inset (`layout: .free`). Rows use `layout: .rows`, so rows in a card stand on the same grid as rows in a list. | `HLCardLayout` |
| Actions | Last thing in the card, one row. See section 12. | `HLButtonRow`, `HLTileActions` |

- **One heading pattern per page.** On one page the sections either all carry their heading above the card (`HLSectionHeader`, rank `.area`) or all carry it inside (`HLCard("title")`). A detail page uses headings above the cards; a start page of tiles uses headings inside. Mixing both on one page is drift.
- **A label inside a card** above a part of it is `HLCardLabel` (`HLCardLabel.swift`), never a second card title.
- **Two densities only:** the card (`cardInset` 16) and the statistic cell (`HLStatGrid.swift`, recessed, `statCellGap` 8). No third.
- Identity surfaces: none. The app has no tinted hero band; the Coach composer (`HLComposerBar.swift`) is the one glass control inside a page and counts as a control, not a card.

**Deviation from the web §1:** the web card is gap-based with two paddings by breakpoint (`px-4 md:px-6`). The app card has one inset at every width, because the page margin, not the card, grows on a wide window (section 25).

## 2. Spacing scale and page frame

- **Allowed steps:** the `HLSpace` ladder (`Tokens+Layout.swift`): 1, 2, 4, 6, 8, 12, 16, 20, 24, 32, 40. A screen names the job, not the step, through `HLLayout` (`HLLayout.swift`). 20 (`xl`) is onboarding only.
- **No number in a screen.** No literal in `.padding`, `spacing:`, `cornerRadius` or a height. Lint: `hl_raw_spacing`, `hl_free_page_spacing`, `hl_page_margin`, `hl_no_raw_icon_frame`, `hl_no_raw_hit_frame`.
- **Page frame:** exactly one, `HLPage` (`HLPage.swift`) or `HLSettingsPage` (`HLSettingsPage.swift`): margin `pageMargin` 16, `pageTop` 12, `pageBottom` 32, readable width 720. A page never sets its own horizontal padding.
- **Page rhythm, three steps and no others:** 24 above a section header (`sectionGapBefore`), 8 from the header to its card (`sectionGapAfter`), 16 from card to card (`cardGap`). The metric tile row of the start page uses 12 between tiles, the server's rule (section 21).
- **Left reading edge:** page title, section headers and everything without a surface start at the page margin. Only a surface insets its content.
- **Radii:** card 20 (`HLRadius.card`), tile 16 (`HLRadius.tile`), button and chip 14 (`HLRadius.button`), sheet 28 (`HLRadius.sheet`). Pills are capsules. A screen uses the named radius, never `lg` or `xl`.
- **Rows:** minimum height 44 (`rowMinHeight`), icon to text 12 (`rowGap`), row to row 16 (`rowSpacing`).
- **Start page cards (Alex, 28 Nov 2026):** heading to first content 12 (`homeCardHeadingGap`) in every card of the start page, row to row 12 (`homeRowSpacing`) in "To do today". `HLHomeCardStack` sets the first, the card's row stack the second; no card adds room of its own. A text beside a ring stands at the top of the row, never at the ring's middle. Guard: `HomeCardHeadingGapTests` measures the rendered gap of every morning card at `.large` and `.xxxLarge` (tolerance 0.5 pt).
- **The value line** (design contract web and iOS, 4.4): in a row group every value ends on the same vertical line, whatever it is (a reading, a date, a time, a chosen setting, a count). The glyph after it (chevron, external arrow, menu sign, calendar, clock) stands in a slot of one width (`HLRowMetrics.indicatorSlot`, 15 at "Large", growing with the text size) at one distance from the value (`indicatorGap`, 8) and ends at the row's trailing edge. A row without a glyph keeps the empty slot when a row of its group has one; `HLCard(layout: .rows)` is the group (`hlRowGroup()`). A row that ends in a switch keeps the full width. Every value of a group has one size and one weight. The row block owns all of it (`HLRowLayout.swift`); a call site passes the value and names the glyph, and sets no padding, gap or symbol. Guard: `HLValueLineContractTests`.

**Deviation from the web §2:** the web uses 12 px from a section heading to its card and 16 px inset on phones growing to 24 px. The app uses 8 and a constant 16, the HIG grouped-list rhythm.

## 3. Text colour rules

Two tiers plus one, all from `HLText` (`Tokens.swift`), set through the text role and never by hand.

- **Primary is content:** values, names, running text, everything the person typed.
- **Secondary is meta:** labels, units, times, sources, the one sentence under a heading.
- **Tertiary** is only for the legal and source line at the foot of a card (role `footnote`) and for chart marks.
- **Forbidden:** opacity on text to make a further tier, a colour literal, `.foregroundStyle(.secondary)` beside a role. A further step down is made with the role, never with alpha.
- **Contrast, shared with the web** (design contract web and iOS, 3.1): secondary text is the primary ink at **72 % in light and 70 % in dark** (`TextSecondaryMono`, `TextSecondary`, the Live Activity in `LiveActivityTokens.swift`). On the card `#FAF8F5` that reads 5.5:1 light (65 % read 4.47:1, under AA), on the page 5.3:1; in dark 7.7:1 on the card and 8.2:1 on the page. Primary and secondary text reach 4.5:1 on page, card and recessed fill in both appearances, pinned by `TextRoleContrastTests`. Tertiary is not text for reading and keeps 3:1.
- **Status colour carries meaning,** never decoration: `HLColor.statusOK`, `statusWarn`, the critical tone, set with `.hlText(role, status:)`. Their values are shared with the web (section 4). A status is never colour alone: it has a word or a symbol (`HLBadge.swift`, `HLStatusPill.swift`). The score ring is the stated exception, see section 14.
- **Description slots hold one sentence,** about 120 characters. Longer explanations go behind "Mehr" (section 17).
- **One statement, one string.** A page subtitle and a card subtitle do not say the same thing on one screen; a label and its hint do not repeat each other.

## 4. Colour token rules

- **Semantic tokens only:** `HLSurface`, `HLText`, `HLColor` (`Tokens.swift`), chart series through `Tokens+Charts.swift`, bands through `ComplianceBand.swift`, `HLScoreBandPalette` (`HLScoreBand.swift`) and `CyclePhasePalette.swift`.
- **No colour literal in a screen,** no `Color(red:…)`, no hex, no system colour. Lint: `forbidden_color`, `forbidden_purple`, `hl_no_fixed_color_scheme`, `hl_no_button_tint`.
- **Monochrome surfaces.** Colour appears on a status, a band and a data series, nowhere else. Icons in headings are secondary ink, never an accent.
- Contrast is clamped for both appearances by `HLContrastClamp.swift`; a new token passes `HLContrastClampTests`.
- **Status colours, one table with the web** (design contract web and iOS, D3). The colorsets `StatusOK`, `StatusWarn`, `StatusBad` hold them, the Live Activity mirrors them in `LiveActivityTokens.swift`, and `TokensRegressionTests` pins the values and their contrast of 4.5:1 on the page, card and recessed surface.

| Status | Light | Dark | Web token |
|---|---|---|---|
| ok | #14720A | #50FA7B | `--success`, equal |
| warning | #96460F | #FFB86C | `--warning`, equal; was #A34D14 until 28 Nov 2026, which read 4.4:1 on its 15 % wash. #96460F reads 6.2:1 on the card, 5.8:1 on the page and 5.0:1 on the wash. |
| error | #B23E3B | #FF5555 | `--destructive`, equal since the web's 1.50: its #CB3A2A read 4.4:1 on the page, so the web took the app's value. 5.4:1 on the card, 5.1:1 on the page. |

## 5. Typography scale

**A screen sets no font.** It names the job with `.hlText(role)` (`HLTextRole.swift`), and the role brings size, weight, face and colour. `HLTextRoleContractTests` freezes the table. The older ladder `Font.hl…` (`.hlCaption`, `.hlBody`, `.hlSubhead`, `.hlTitle2`, …) is internal to the design system: it takes no new call in `HealthLog/Screens` or `HealthLog/Components`, and the existing ones fall under a ratchet (section 7).

Sizes at the text size "Large"; every role scales with Dynamic Type.

| Job | Role | Size, weight | Ink |
|---|---|---|---|
| Page title | `pageTitle` | 34 bold | primary |
| Line under the page title | `pageSubtitle` | 15 regular | secondary |
| Section header above cards | `areaHeader` | 17 semibold | primary |
| Group header, settings header, table column | `groupHeader`, `tableColumnTitle` | 13 semibold | secondary |
| **Card heading, the card is a thing** (a medication) | `objectName` | 17 semibold | primary |
| **Card heading, the card is a rubric** | `cardTitle` | 15 semibold | primary |
| **Card heading on the start page** (no symbol, since 28 Nov 2026) | `homeCardTitle` | 17 semibold | primary |
| **Metric tile heading** with its symbol | `tileLabel` | 12 semibold | secondary |
| **Key figure** of a page | `heroValue` | 34 bold rounded, fixed digits | primary |
| **Key figure** of a tile or a card | `tileValue` | 28 bold rounded, fixed digits | primary |
| **Key figure** in a cell, a ring row, a vital row | `compactValue` | 17 bold rounded, fixed digits | primary |
| **Unit** beside a hero or tile value | `valueUnit` | 15 regular | secondary |
| **Unit** beside a compact value | `compactUnit` | 12 regular | secondary |
| Row title | `rowTitle` | 15 medium | primary |
| Line under a row title | `rowSubtitle` | 12 regular | secondary |
| Value at the end of a row | `rowValue` | 15 semibold, fixed digits | primary |
| Status under a row value | `rowStatus` | 12 regular | secondary |
| Fact pair: label, value (`HLFactRow`) | `rowTitle`, `rowValue` | 15 medium, 15 semibold | primary |
| Quiet line beside facts; a plain value in running layout | `factLabel`, `factValue` | 15 regular | secondary, primary |
| **Running text** | `prose` | 15 regular | primary |
| What the person types into a field on a plate; the words of a Coach conversation | `fieldText` | 17 regular | primary |
| **Meta line** in a card or under a control | `note` | 13 regular | secondary |
| **Meta line** under a tile value or a row | `rowSubtitle` | 12 regular | secondary |
| Sources, legal line | `footnote` | 12 regular | tertiary |
| Chart axis, unit, mark | `chartAxis`, `chartUnit`, `chartMark` | 12, 12 semibold, 11 medium | secondary |
| Empty state title, message | `emptyTitle`, `emptyMessage` | 17 semibold, 15 regular | primary, secondary |

Rules on top of the table:

- **The same job has the same role on every surface.** A label and its value that sit in a card next to fact rows are a fact row and take the roles of `HLFactRow` (`HLFactRow.labelRole`, `.valueRole`): label `rowTitle`, value `rowValue`. `HLComplianceBar` and `RangeBandRow(share:)` do.
- **A row has exactly two levels, and the value carries the weight** (design contract web and iOS, D6): the title in the content ink at medium weight, the value at the trailing edge in the content ink at semibold, the one meta line under the title in the meta ink. The same holds for a fact row. A setting's value keeps the font and takes the meta ink (`HLRowValue.Emphasis.setting`), which is the grouped-list convention of iOS. A percentage that is the lead value of a card is `tileValue` with `valueUnit`; a percentage at the end of a line is `rowValue`. There is no third way to set a number.
- **Inside one card at most three sizes:** the heading, 15 for everything the person reads, and one meta size (13 in a card, 12 in a tile). A 12 pt line next to 15 pt rows of the same kind is drift.
- **A heading is never smaller than the text under it** (Alex, 28 Nov 2026). On the start page every card heading is `homeCardTitle` (17 semibold, primary), over running text of 15 and rows of 15 and 13. The 12 pt `tileLabel` is left only for metric tiles in the grid.
- **Running text is 15** (`prose`). 17 is for what the person types (`HLTextField.swift`, `HLComposerBar.swift`) and for the Coach transcript, as the system does.
- **A heading keeps one line** up to xxxLarge and wraps only at the accessibility sizes (`HLHeadingLine.swift`, `HeadingFitTests`). A tile heading scales down to 0.8 before it would wrap (`HLTileTitleLabel`).
- **Numbers** go through `HLValueText.swift`, `HLValueFormat.swift`, `HLNumberFormat` and `HLDateFormat.swift`; lint `hl_number_via_helper`, `hl_date_via_helper`, `percent_use_hlnumberformat`. A missing value is the one placeholder `HLValueFormat.placeholder`.
- **No fixed point size.** `.system(size:)` is an error (`dynamic_type_bypass`); the sanctioned exceptions are ring centres, each marked at the call.
- **Symbols** take their size from `HLIconSize` (11, 13, 15, 20) through `.font(.hlIcon(…))`. That is the one legal `.font(` in a screen.

**Deviation from the web §5:** the web has eight tiers in rem. The app has more roles because it uses the system's Dynamic Type styles, and its page title is the HIG large title (34) instead of a 24 px H1.

## 6. Component mapping; when to use which building block

| Situation | Use | Never |
|---|---|---|
| Title of a tab root with its actions | `HLTabHeader` + `hlPageActions` (`HLTabHeader.swift`, `HLTabHeaderActions.swift`) | a hand-built large title; lint `hl_system_large_title`, `hl_toolbar_via_page_actions` |
| Title of a pushed page that shows a series (a metric, a lab marker, an own metric, a nutrient, the sleep stages, an ECG) | `HLTabHeader` in the content with typed actions: info, setting, whole screen, coach, more, add; explanations behind the (i) (#251). Pushed, the page takes `hlPushedPageHead`: the actions stand in the bar beside the back button at every width, the large title alone under it, and the bar takes the name once it has scrolled away. In the Insights pager, where there is no back button, title and actions share one line | the system title, `.inlineLarge`, an "About" card, a back button alone in its line |
| Title of every other pushed page (a workout, a medication, a document, a list) | the system navigation title, inline, actions through `hlPageActions` | a custom back button (`hl_no_custom_back`) |
| Page body | `HLPage`, `HLSettingsPage`, `HLAsyncListScreen` | a bare `ScrollView` with its own padding |
| Heading above cards | `HLSectionHeader` rank `.area` or `.group` | a local header view (`hl_no_local_section_header`), upper case (`hl_no_uppercase_header`) |
| Card | `HLCard` | background plus clip shape (`hl_no_handmade_card`) |
| Metric tile | `HLDashboardTile` (`Screens/Dashboard/Tiles/`) on `HLMetricTileChrome` | a tile with its own header row |
| Score tile | `HLScoreRingLockup` in `InsightsTileSurface` (section 16) | a ring with its own caption layout |
| Row that opens a page | `HLRow`, `HLListRow`, `HLSettingsRow` with `HLDisclosureChevron` | a hand-made chevron (`hl_no_handmade_chevron`) |
| Row that triggers an action | `HLSettingsActionRow` | a button styled as a row |
| Switch with a name | `HLSettingsToggleRow` | a raw `Toggle` (`hl_no_raw_toggle`) |
| Where a reading came from, how it was recorded, why it is locked | `ReadingBackgroundDisclosure` around the row or the hero: closed, opened by a tap on the whole of it as one button, the note under the row or inside the card (#294); `ReadingBackgroundNote` where one picked reading is the page | a second line that always shows, a badge, an info button per row |
| Label and value | `HLFactRow` in `HLFactGroup` | an `HStack` with two texts |
| The latest reading at the head of a series page | `HLReadingHero` under `HLSectionHeader("Last measurement")` (#266); its date line is `HLReadingHeroStyle.dateText`, with the time or for a whole day. A lab value names its age first, because it is often months old | an `HLCard` with its own hero number and date |
| Key figures in a row (Min, Ø, Max; a workout, a night) | `HLStatGrid`, with words or lengths of time at `statCellWideMinWidth` (150 from the accessibility sizes on, one column from AX3 on) | hand-built cells, one card per figure |
| A calendar of days as dots (adherence, mood) | `HLHeatmapGrid` with `HLHeatmapEmptyMark`, legend `HLChartLegend` | a grid of its own with its own dot, gap or weekday letters |
| Status word | `HLBadge` (in a card), `HLStatusPill` (at a row's end) | coloured text alone |
| Main action, secondary action | `HLButton` `.primary`, `.secondary`, `.destructive` | `.ghost`, `.restrained` (retired, `hl_no_rejected_button_variant`), a system button style (`hl_no_system_buttonstyle`, `hl_no_plain_buttonstyle`) |
| Two actions side by side | `HLButtonPair`, `HLButtonRow` | two buttons in an `HStack` |
| Actions on a tile or object card | `HLTileActions` (`HLTileActionButton.swift`, `HLTileActionRow.swift`) | full-height buttons in a tile |
| Quiet text action | `HLLinkButton`; inside running text `HLTextLink` | an underlined text (`hl_no_underline`) |
| Symbol button | `HLIconButton` | a symbol with its own frame |
| Menu that stands outside a form row | `HLMenuLabel` (its sign `HLMenuSign`, chevron up and down) | a single chevron down, which means "unfolded" |
| Choice on one track | `HLAdaptiveSegmentedPicker` | `.pickerStyle(.segmented)` (`hl_no_raw_segmented`) |
| Period of a chart page | `HLFloatingPeriodControl` through `hlPeriodBar` | `HLRangePicker` in a card (`hl_no_period_picker_in_card`) |
| Sheet | `HLSheetScaffold` + `hlSheetPresentation` | raw detents, own toolbar (`hl_no_raw_presentation`, `hl_no_raw_sheet_roles`) |
| A field that stands in a card, not in a form row | `hlFieldPlate()` | its own padding, surface or font |
| A part set off inside a card | `hlInsetPanel()` | a second card, a radius of its own |
| Form field | `HLFormField`, `HLTextField`, `HLNumberField`, `HLFormPicker`, `HLSecretEntry`; free text of several lines starts at two and says "Optional" or gives an example while it is empty | a raw `TextField` with its own label, an empty field without a hint |
| Delete | `HLDeleteAction`, confirmed by `HLConfirmDestructive` | an alert of its own (`hl_no_raw_ok_alert`) |
| Something that has access and can be ended (sign-in, passkey, token, assistant, share link) | `HLAccessList` with `HLAccessRow` in `HLCard("title", layout: .rows)` on `HLPage`: red sign at the row's end, the same on a pull and in the long-press menu, one question for all three; the state stands under name and facts at every text size | a list page for one and cards for the other, a row "Revoke" under each entry |
| A source the server fetches from (Withings, Garmin, Dawarich) | one case in `ConnectionProvider`; page, store and requests follow (`ConnectionScreen`, `ConnectionStore`, `ConnectionRepository`), rare options under "Advanced" | a page, a store or a repository of its own |
| Unsaved changes | `HLDiscardGuard` | a second confirm dialog |
| Loading, empty, failed | `HLStateContainer`, `HLSkeleton`, `HLEmptyState`, `HLEmptyNote`, `HLErrorBanner`, `HLErrorState` (section 22) | a local state view (`hl_no_local_state_view`), a bare `ProgressView` |
| Small spinner inside content | `HLInlineProgress` | `ProgressView()` |
| Undo after a destructive action | `HLUndoToast` | a second alert |
| Notice or hint on the start page | `HomeNoticeCard` (section 15) | a card with a symbol tile, text links and a cross |
| Put a card away | `hlSwipeToDismiss` (`HLSwipeToDismiss.swift`) | a custom drag gesture |
| Running text in a card that can be long | `HLProseBlock` (`prose`, three lines, "Mehr anzeigen") | a `Text` without a line limit |
| Sparkline | `HLSparkline` in its one tint (`hl_sparkline_own_tint`) | a `Chart` without axes in a tile |

## 7. Enforcement

Live as lint errors in `.swiftlint.yml`: the rules named in sections 1, 2, 4 and 6. Live as tests under `HealthLogTests/DesignSystem/`: `HLTextRoleContractTests`, `HLLayoutContractTests`, `HLButtonContractTests`, `HLButtonPairContractTests`, `HLSheetScaffoldContractTests`, `HLSwipeToDismissContractTests`, `HeadingFitTests`, `ScoreRingRuleTests`, `UIStandardBaselineTests` (per-file ceilings in `HealthLogTests/Resources/UIStandardBaseline.json`, lowered only by `scripts/refresh-ui-standard-baseline.py`). Scripts: `check-sheet-scaffold.sh`, `check-delete-ladder.sh`, `check-visible-punctuation.py`, `check-plain-words.py`, `scripts/l10n/check-web-glossary.py`, `check-empty-view-reads.py`.

**A view that may be empty starts no read.** `.task`, `.onAppear` and `.onChange` behind a `Group`, or behind a view of our own whose body is only an `if`, run for nobody while the `if` is false. The read belongs to the screen, as a modifier beside the view (`SameTimeBaselineLoad`, `VorsorgeTrendStripRead`).

**App and Components** (#250) are outside `HealthLog/Screens`, so no rule's `included` list reaches them. `scripts/design-ratchets/C5.json` holds all rules of the ratchet per file for both, the hermetic fixtures left out; a new file starts at 0.

**The text role ratchet** is part of `UIStandardBaselineTests` since 27 Nov 2026, with two rules that may only fall per file. `hl_text_role_in_screens` counts every `.font(` other than `.font(.hlIcon(` in `HealthLog/Screens` and `HealthLog/Components` (450 at the start). `hl_text_role_in_design_system` counts the old ladder and system fonts in `HealthLog/DesignSystem`, that is `.font(.…)` other than the symbol size (147 at the start); a block that takes its font from a role (`.font(HLTextRole.note.font)`) is not counted. New files start at 0. `scripts/refresh-baselines.sh` lowers the ceilings after a merge and checks them.

Planned. Until one lands, it is a review item and the review file tracks the count:

1. **Card heading guard.** Every `HLCard(` call without a title sits directly under an `HLSectionHeader`, or is listed with a reason.
2. **Tile row guard.** A structural test that renders each tile row with one long and one short tile and compares heights (section 21).
3. **Text budget per page,** counted the way the server does (`e2e/text-budgets.json` there): words visible on first paint at 402 pt width, frozen per main screen, may only fall.
4. **Height budget per page** at 402 pt width, with a target, as the server's `mobile-height-budgets.json`.

**Review checklist for any UI change:** both appearances looked at in a picture, iPhone and a wide iPad window. No `.font(` except a symbol size. Every card has a heading. Tiles of a row have one height. One primary action per screen. Text is a heading plus one sentence. The largest text size wraps and does not cut. Strict lint and the inventories are green before hand-over.

---

## 8. Reading edges inside a card

Every text in a card starts on one of two lines.

- **Edge A, the card inset (16):** card heading, running text, fact labels, the leading edge of a bar or chart.
- **Edge B, after the row symbol:** a row's text starts at inset + `rowIcon` (26) + `rowGap` (12). Every row of one card uses the same symbol box (`HLSettingsIconChip.swift`, `HLRowGlyph.swift`), so the text of all rows shares one x.
- A metric tile heading's symbol sits on Edge A, its text one symbol gap to the right (`HLTileHeaderGlyph`, `HLTileTitleLabel`). The tile value sits on Edge A, under the symbol.
- A start page card's heading and the rows of "To do today" and of the asks card start on Edge A: no symbol column (Alex, 28 Nov 2026).
- No card title is centred. Centred text exists in ring tiles (the ring's caption) and in empty states.

## 9. One scroll floor

- The page owns the scroll view and its bottom room (`pageBottom` 32); the system owns the tab bar inset. No section adds a bottom spacer or a minimum height.
- What floats above the content clears the content through its own modifier and nothing else: the period control through `hlPeriodBar`, the confirm bar through `HLSheetScaffold`, the undo toast through `HLUndoToast`. A page that hosts one of them adds no padding of its own.
- A list that needs its own scrolling inside a page does not exist; long lists are their own page with `HLLoadMoreRow`.

**Deviation from the web §9:** the web reserves room for its bottom bar with tokens. The app leaves that to the system tab bar and `safeAreaInset`.

## 10. Navigation

- **One structure:** a `TabView` with one `NavigationStack` per tab: Dashboard, Medikamente, Erfassen, Insights, Mehr. On a regular width the system turns it into the sidebar (section 25). No `NavigationSplitView`, no custom bar.
- **Settings and account are utilities.** They live under "Mehr" and behind the avatar on the Dashboard header, nowhere else. A utility is never reachable from two places on one screen.
- **One search over the whole record** (#289): the magnifier in the header of "Mehr" on the phone (a page with the system's field), the field at the head of the sidebar in a wide window, Cmd-F in both. Never both ways on one screen. While a new word is searched, the hits of the word before stand dimmed for two seconds at most, then the skeleton; "Keine Treffer" never stands for a word that has not been searched. The hits are one block in both places, `RecordSearchSections` (`Screens/Search/`), with one row form for every kind: symbol, name, one line. A new kind is one line in `RecordSearchWording`; where it opens is read from its path (`RecordSearchPage`). The search field of a single list stays on that list.
- **A chevron means push,** nothing else (`HLDisclosureChevron`). A row that opens a sheet has no chevron. The same destination is always reached the same way: a page is pushed, an input is a sheet.
- **One icon per destination,** from `IconMapping.swift`. No two destinations share a symbol.
- **A setting that produces something on a feature page** has a link on that page, not only a home in settings.

**Deviation from the web §10:** the web has a rail and a "More" sheet built from one grouped list. The app has the system tab bar with five fixed tabs (HIG), and "Erfassen" is a tab that opens the capture sheet.

## 11. Inline action row

A title or sentence with an action beside it is one row: the text takes the room and wraps, the action keeps its size at the trailing edge and never drops under the text. Carried by `HLSectionHeader` (trailing slot), `HLCard` (trailing slot) and `HLTabHeader` (actions). At the accessibility sizes the action moves under the text (`HLAdaptiveStack.swift`); that is the only case.

## 12. The action row; one place, one shape

- **A card's actions are one row and the last thing in the card.** Nothing follows them; a status line stands above.
- **Heights, exactly three:** 48 for a full-width button on a page or in a sheet (`HLLayout.buttonHeight`), 44 for buttons inside a card or tile (`HLButtonRow` size `.small`, `HLTileActions`), 56 in onboarding only (`hl_button_large_only_onboarding`). Two buttons in one row always have the same height and the same width (`HLButtonPair`, `HLEqualWidthRow`).
- **One primary per screen,** the action that completes the flow. The asks card is the stated exception and has its own compact pair (section 15).
- **Secondary** is the outline (`.secondary`), left of the primary. The actions of a tile (`HLTileActions`) wear the same content ink; the grey ink read as switched off (#380). **Destructive** is the outline with red words (`.destructive`), never a red surface, and always confirmed (`HLConfirmDestructive`).
- **A button is at most `actionMaxWidth` (320) wide** in a card or a state lockup, so a wide window shows a button and not a bar. In a card it is `HLButton(width: .fitted)`; `HLTileActions` does the same for each of its actions. Both follow the page's width (from two modules on), not the card's, so two cards on one page match; on the phone the button keeps the card's width.
- **An action names its object.** `HLTileActions(_:subject:)` reads "Take, Lisinopril 5 mg" in VoiceOver and Voice Control; the button shows the short title. `subject: nil` only on a page about a single object (`TileActionSubjectTests`).
- **A text action** ("Mehr", "Alle Werte", "Erweitert", "Quellen") is an `HLLinkButton`: 15 semibold, secondary ink, 44 pt hit area that takes no room.
- **Rare options** are a centred text link "Erweitert" under the card that unfolds below it. No extra button, no sheet.
- **A dialog or sheet has at most two buttons.** Everything else goes into the "more" menu of the sheet bar.

**Deviation from the web §12:** the web keeps buttons as wide as their label at every width. In the app two actions in a card share the card's width in halves, because a 44 pt target that is also wide is what a thumb needs.

## 13. Settings rhythm; owned by the container

- A settings page is `HLSettingsPage` with `HLSectionHeader` rank `.group` above each card and `HLCard(layout: .rows)` holding `HLSettingsRow`, `HLSettingsActionRow`, `HLSettingsToggleRow`, `HLSettingsStatRow`. A call site adds no padding between them.
- Every row has the same symbol chip (`HLSettingsIconChip`, 26), the same title role, at most one subtitle line, the same trailing value (`HLRowValue.swift`).
- The page states its purpose once: either a page subtitle or a section footer of one sentence, never both.
- A loading settings card paints its frame and rows as a skeleton; it never shows a bare spinner that the card then replaces.

## 14. Score rings; colour is the band

A ring's colour says how the score stands today, never which score it is.

- **Colour is the band:** green good, amber medium, red-ish low. The palette with its exact hex values for light and dark is versioned in the server repository, `docs/contributing/ui-standards.md`, section "Score rings; colour is the band" (branch `release/v1.50.0`). `HLScoreBandPalette` in `HLScoreBand.swift` carries the same values and `ScoreRingRuleTests` pins them. Where the two differ, the server table is right.
- **The number is a third of the ring's side** (`HLRing.valueRatio`), a constant. A share never goes into `@ScaledMetric`: the system rounds it to whole pixels, a third on an iPhone and nothing on an iPad (lint `hl_no_scaled_share`, `RingValueAtEveryScaleTests`).
- **No band means a neutral ring** (a device value, Rest mode). It never falls back to a series colour.
- **No band word at the ring** (decided by the maintainer on 27 Nov 2026 for both clients, server §14 with PR #1629): "colour and number say it". The visible word ("gut", "mittel", "niedrig") and its fill mark are gone from every score ring and score tile. This is not a colour-only signal: the number carries the information and the colour repeats it. **The band stays in the VoiceOver label,** from one place, `HLScoreBand.word(isLoad:)` through `HLScoreRingLockup.spokenLabel`; no surface keeps band words of its own. Status on 27 Nov: the app still draws the word; the change is in progress on its own branch.
- The widget paints no word under the number and speaks the band ("78, gut"). The maintainer may still take this back for the widget; it is one line, `HealthScoreSignal.caption(band:)` in `HealthScoreWidget.swift`, and the guard `ScoreRingRuleTests.widgetBandWords` goes back with it. `ScoreRingRuleTests.noVisibleBandWord` forbids a painted band word anywhere else.
- **The small widgets are shared blocks** (#367): the Lock Screen, the watch faces and the Smart Stack draw a reading, a dose or a ring only through `WidgetReadingBlock`, `WidgetDoseBlock` and `WidgetSmallRing` in `HealthLog/WidgetShared/WidgetBlocks.swift`. They carry the sizes, the privacy marking and the VoiceOver sentence. Where the system drops colours, the band's shape stands beside the ring's own symbol and never in its place: with several rings to choose from, the symbol says which one it is. A reading that is not from today carries its short day in the circle.
- **A widget draws from `store.readForDisplay()`.** While "Hide medication name" or "Hide content in notifications" is on, every dose in it carries the neutral label of the reminder and no dose text, on the Lock Screen and on the Home Screen. `read()` has the real names and is for a widget's own settings only. The watch face gets the switch with the snapshot (`WatchDoseFrame.hidesName`); the Watch app goes on naming the medication.
- **"My value" is one widget with the same settings on the iPhone and the Watch** (#369): the ids, the order and the headings of its list come from `WidgetValueChoice.swift` and `WidgetValueCatalog.swift`, its trend is `WidgetTrendLine`, also in the watch app's value sheet. A chosen value that is missing keeps its name and says "Noch kein Wert"; another value never stands in for it. It carries no judgement and no scale. In the circle a value from an earlier day names that day, a weekday beside its symbol and a date in its place. The name and the unit of a metric the person defined are as private as its value, and the trend is not drawn while values are hidden: the system blanks texts and images, never a shape.
- **"My rings" and "My overview" are drawn from one set of ring blocks** (#379, #370): `WidgetRingBlocks.swift` (open arcs, closed ring, value row, tower), `WidgetRingLayouts.swift` and `WidgetOverviewBlocks.swift`. Measurements are given for a 393 point wide iPhone and scale as a whole (`WidgetArcLayout`, `WidgetRingsView.reference`); the picture they were approved with is the measure. An open arc spans 270 degrees, never closes and never overlaps, every arc has the same stroke, and its symbol stands at its start. The symbol of a ring comes from `WidgetRingKind.symbol` and nowhere else. A ring's track is opaque only in full colour (`WidgetTintPolicy.tintedTrackOpacity`), otherwise the system paints it as a full ring.
- **The Watch draws "My rings" and "My overview" with the same blocks** (#370): the rules are `WatchRingBoard` and `WatchOverviewPlan` in `HealthLogWatchWidgets/`, the rings `WidgetRingsView`, `WidgetSmallRing` (`.cell` for one of several) and `WidgetRingCircle`. A number that is not from today stays, in the neutral ink and with its day beside the symbol. Where colours are dropped the band's shape stands there. The ring of the medications follows the dose widget: it closes, and takes the server's band, only when nothing is open, unknown or being sent (both counts leave out an open dose of the evening before). Its symbol and its line say how the doses stand. "My overview" is one `AccessoryWidgetGroup` with up to three round slots; with a slot about the doses the line above says them in words, because a round slot only counts. The cycle is never a default and never offered to a person who does not have it on Home.
- **Active energy, exercise minutes and stand hours are never a ring**, in no widget and no look: the Human Interface Guidelines keep Move, Exercise and Stand to the Activity rings. Steps may be one, neutral in colour, full at the lower end of the person's own range, chosen by hand and never a default.
- **A score that is not from today** shows the track alone (`--score-track`, an unbroken circle), no number, and a centred dash. The dash is the app's placeholder for a missing value (`HLScoreRingTone.trackOnlyMark`, the same character as `HLValueFormat.placeholder`), which `scripts/check-visible-punctuation.py` lets through as a value that is only a dash. The tile's one line says "nicht von heute"; the value and its date stand on the score's page and in the spoken label ("Bereitschaft, nicht von heute. Zuletzt 81 am 24.11."). The tone is `HLScoreRingTone.notToday`. A score with no data at all (`.empty`) draws the same ring and says nothing about today.
- **No carry-over across midnight** (Alex, 29 Nov 2026; server #1688 taken back): a score without its day misleads. The sleep score counts only for the night that ended this morning, Readiness only for today; anything older is the neutral ring above. `fresh` alone decides, on Home, Insights and the score page. The app reads no `current` or `carriedOver`, and the feature `daily.scores-carry-over` does not exist.
- **Pillar bands** arrive with server 1.50 as `pillars[].band` under the health score's existing feature key. The contract follows in #203. Until then the pillar rings stay neutral; nothing is built ahead of the contract.
- **Identity comes from the icon and the name only.** No per-score identity colours on rings, on Home, Insights or the score detail headers.
- **A progress ring is not a score ring.** The medication ring (`HLRing.swift`, `ComplianceRingCard`) keeps the primary ink and the band colours of `ComplianceBand.swift`.

## 15. The asks card on the start page

The start page asks for something only when something needs the person. Contract pending in #203 (server `resolveDailyAsks`, `asks` on `/api/daily/digest`, feature key `daily.asks`); do not build ahead of it. The shape below is concept K1, decided by the maintainer on 27 Nov 2026 for both clients.

- **One card, shown only with rows.** No empty state. Rows and their order come from the server: safety, then decision, then due.
- **One line per request:** the title (the object, role `rowTitle`) and under it one meta line (the state, role `rowSubtitle`), on Edge A. Each is exactly one line. The meta line is never cut; on the title an ellipsis is the last resort.
- **App, since 28 Nov 2026 (Alex): no symbol in the row.** The concept of 27 Nov kept a symbol column of 16 pt with 8 pt after it; the app drops it, as it drops every symbol on the start page's cards. `HLAskRowBudget.textRoom` counts without it, so the text has 24 pt more on every width. Whether the web follows is the server team's to settle with the maintainer.
- **Text budget (decided 27 Nov 2026 for both clients):** the title has at most 14 characters, the meta line at most 16, measured on a 360 pt phone with the symbol. The numbers stand once in the app, in `HLAskRowBudget` beside the building block, and the server guards the same ones. The texts come from the server ("Überfällig 08:00", "Fällig 08:00", "Vorsorge fällig", "Termin heute", "Getrennt", "Rückblick fällig"); the app words none of them.
- **The symbol column** (16 pt with 8 pt after it) was the decision of 27 Nov 2026; the app has none since 28 Nov (see above).
- **What the row holds on 360 pt** (standard text size): the pair is 160 pt in every language, so the text has 102 pt. "Überfällig 08:00" (16 characters) is 93 pt. `budgetHoldsOnTheReferencePhone` holds the server's German lines and samples of the same states in en, es, nl and ko.
- **The buttons have one fixed width, 76 pt, and the labels a budget:** every label fits the button in every language at the standard text size and is never shrunk (`labelsFitTheButton`). The width does not grow with a label; a verb that is too long is shortened in the catalog (nl "Reageren", en "Connect", es "Conectar"). The full label table comes with the contract in #203.
- **A title of 14 characters** ("Taillenumfang", about 100 pt) shrinks by a few percent on 360 pt before it would be cut; an ellipsis comes only beyond that.
- **Where a meta line does not fit beside the pair** (a sentence in place of the short state, as long as the server still sends the long `body`), the whole card stacks: title, text in as many lines as it needs, then the pair at the trailing edge. Nothing is cut to keep the row.
- **Two compact buttons at the trailing edge of the same line:** about 32 pt high to the eye with a 44 pt hit area (`HLHitTarget.minimum`). The primary is tinted, not filled; "Später" is quiet. Both have the same width, the width of the widest label, and that width is the same in every row of the card, so the buttons stand in two columns.
- **Each row has its own primary;** this is the stated exception to section 12's one primary per screen.
- **At the accessibility text sizes the row stacks in order:** the title, the meta line, then the two buttons side by side (`HLAdaptiveStack.swift`).
- **"Später" always acts on the server** (dose snooze, set aside for the local day through the dismiss ledger). Nothing is hidden on the device only.
- **Every row with "Später" can be swiped away** (`hlSwipeToDismiss`). The swipe does what "Später" does, with the same server call, and is offered as a named accessibility action and in the long-press menu.
- **A consent row asks "Nein" and "Ja"** (the push relay question). It has no "Später" and the swipe is off: a consent is answered, never put away.
- **Categories can be switched off** in settings, except setup, consent and safety.
- **Every request and every notice of the start page uses this row** (#250). What the app words itself is a `HomeNoticeCard` (`Components/HomeNoticeCard.swift`): bold title, one line, one compact button, no symbol, no cross. It is put away with the swipe (`onHide`); a notice that guards something (a sign-in that runs out, doses that arrive late) and a consent say `stays: true` and cannot be swiped, whatever the call passes (`HomeNoticeCardTests` holds the list). A notice that can be put away says what follows if it is, because it does not come back. For VoiceOver only the card of today's asks is "To do today" (`TodayAsksGroup`); a notice speaks with its own title. A consent with a text to read opens its sheet from the row. The banner after a link into a switched-off module is the same row.

Building block: `HLCompactActionPair.swift` (the equal-width compact pair, its label probe and `HLAskRowBudget`), used by `Screens/Dashboard/TodayAsksCard.swift`. The buttons' labels stand in the meta line's size, so a card of requests holds two text sizes. The pair's look (decided 27 Nov 2026 for both clients): no frames, "Später" on a neutral grey fill, the primary on a light fill tinted with the accent, both the same fixed width (76 pt) and height (32 pt drawn, 44 pt hit area, radius 8).

**Deviation from the web §15:** none in the row and its buttons, they are the same on both clients. The app adds the swipe, the native way to put something away on iOS (Mail); the buttons stay, so nothing depends on the gesture.

## 16. Score tiles and detail pages

- **A score is its ring, in the band's colour with the number, and its short name under it.** The short name is the server's `shortLabel` ("Gesundheit", "Schlafscore", "Bereitschaft"), shown as delivered behind the feature key `daily.scores-short-labels`; without the key or the field the full glossary name stands, and the app holds no short name of its own. No band word, no subtitle, no tinted tile. A tap opens the score's page; the course and every detail stand there.
- **Start page (plan D, decided 27 Nov 2026):** Health score, Sleep score and Readiness as one row of three rings in one card. Under each ring only the short name: no tile heading, no further line. This row is the stated exception to "every card has a heading" (section 1); three named rings need none. The morning block (morning sentence and morning cards) and "Einen Blick wert" are gone from the start page, and so is the medication compliance card with its ring: a dose that is due asks in the asks card, and the three score rings are the only rings of the page.
- **In the morning the night stands first** (Alex, 24 Dec 2026, #361): from 5 to 12 the row reads Sleep score, Readiness, Health score, for the other hours the usual order. Only the rings follow the time of day; cards and tiles never move, and the widget "My rings" keeps the usual order. A row ordered by hand always stands as ordered. Without both values of the night the usual order stands. The order is taken when the page is opened and never changes in front of the person (`TodayTimeOfDay`, `TodayTimedScoreRow.swift`). Built and switched off until its release (`TodayTimeOfDay.isOn`).
- **The one exception, on every surface:** a score that is not from today shows the dash in its ring and "nicht von heute" under the short name (section 14).
- **Insights overview: one compact row** at the head of the page, **without a course in the tile** (variant A, decided by the maintainer on 27 Nov 2026 for both clients, server §16 and PR #1634). Every score the account shows stands there (Readiness, Sleep score, Health score, Recovery, Stress, Strain, and the cycle when tracked), each tile with the same width and the same features. On a phone the row scrolls sideways and the next tile shows at the edge. This supersedes the six full-width tiles of builds 332 and 333, which cost about 1000 pt before the daily briefing.
- **The Insights tile keeps one line with a fixed place** under the short name for what the ring cannot say: "nicht von heute", "Gerätewert", "Schätzwert", "Tag 14 von 28". For a score with a band and nothing else to say the line stays empty, so every tile of the row keeps one height. Whose number it is stands in that line, never in a separate section and never as a badge beside the name.
- **Every score opens the same detail page,** modelled on the Sleep score page: an assessment sentence, then "Was hier zählt" (rows with ring, name, weight, value; or one honest sentence when the source has no factors), then the course, then "Was ist …?". The Health score page uses the same order with its pillars as the rows.

Blocks: `HLScoreRing.swift`, `HLScoreRingLockup.swift`, `InsightsTileSurface.swift`, `Screens/Insights/Sub/InsightsScoreHead.swift`, `InsightsScoreRingCards.swift`.

## 17. Text; a heading plus one sentence

- **A surface is a heading plus at most one sentence.** Explanations, setup steps and long notes sit behind "Mehr", a disclosure or the info sheet of the page (`InsightsMetricInfo.swift`). A subtitle that tells people what they do not need to know is removed, not shortened.
- **Plain words** (Alex, 23 Dec 2026, #358): a text everybody sees holds no technical term (server, sync, relay, token, API, status, push, URL and the like). It says what happened and what to do, in at most two short sentences. Who passes notifications on is "der Zustelldienst von HealthLog", a sync is "aktualisiert". Technical words may stay in Settings under Advanced, in the diagnostics and in the consent text behind "Details", with one line in front that says the delivery service is the relay of that text; the setup may say "Server", because the person types its address there. `scripts/check-plain-words.py` checks German and English against `scripts/plain-words.json`; every exception there carries its reason.
- **Glossary terms only** (`scripts/l10n/web-glossary.json`, guarded by `check-web-glossary.py` and `GlossaryGuardTests`). Short forms only in one-line slots (tiles, pills, headers, list rows); full names in running text, filters, VoiceOver and the doctor report.
- **Sentence case.** One disclaimer per page.
- **Headings never wrap below the accessibility sizes** (`HLHeadingLine`, `HeadingFitTests`).
- **No "·", "–", "—", "→" in visible copy** (`check-visible-punctuation.py`).
- **A tile holds no sentence.** A tile is heading, value with unit, one meta line of at most one line, and its course. What needs a sentence is a card.
- **Text on a tile or row never decides its height.** A line that can be long has a line limit and the tile reserves its place even when it is empty.

## 18. Icons and labels

- One icon per destination and per metric, from `IconMapping.swift` (and `AIProvider+Iconography.swift` for providers). A screen names no SF Symbol for a metric by hand.
- One thing, one name: the glossary's term, in every language.
- A label names the field: a noun, no question, no colon (`HLFormField`).
- Control words ("Sichern", "Abbrechen", "Fertig", "Schließen", "Hinzufügen") come from `HLControlWord.swift`; lint `hl_no_literal_sheet_verbs`.
- Symbols that state a choice, a removal or a clear action are drawn by their block (`hl_no_choice_glyph`, `hl_no_remove_glyph`, `hl_no_clear_glyph`).

## 19. Charts

- **One period control per page, floating at the bottom** (`HLFloatingPeriodControl` through `hlPeriodBar`), with the same six periods on every chart page: T, W, M, 6M, J, Alle (`HLTimeRange`). Every card of the page follows it. No chart card has a period picker of its own (`hl_no_period_picker_in_card`).
- **Every other control sits top right of its card's header:** overlays, the time-of-day choice (in the card "Nach Tageszeit", not in the chart header), chart settings. The title and its caption stay on the left.
- **Context markers are explained in the legend** under the plot: series, 7-day average and trend when on, then the context around the readings (an illness, a medication, cycle phases), each with its glyph (`Screens/Charts/ChartContextViews.swift`). A mark that the legend does not name is not drawn.
- **A legend is `HLChartLegend`** (#256, `HLChartLegend.swift`): a key in one 16 pt square that shows the mark as the chart draws it, the name in `chartAxis`, wrapping. A legend with amounts takes the arrangement `.rows` and the roles of a fact row, a scale of steps is `HLChartScaleLegend`.
- **Limits and target ranges** are drawn one way (`HLChartReferenceLines.swift`, `HLRangeBand.swift`), axes one way (`HLChartAxis.swift`, `HLChartDateAxis.swift`; the hours of a day or a night through `HLChartAxis.hours`), the touched point one way (`HLChartScrubber.swift`, `HLSeriesPointCallout.swift`).
- **A course in a tile** is `HLSparkline`: one tint, no axis, no touch, 36 pt high in a metric tile. A score tile carries no course; the score's page does. It is decoration for VoiceOver; the tile's label carries the value.
- **Height follows the role** (`HLChartStyle.height(_:visibleHeight:width:)`): the metric page's main chart is 220 on the phone and takes 40 % of the visible height once it is 704 wide, at most 360, every other chart with axes is 220, a course in a tile 36, the course of a score page 64. No screen names a height of its own.
- **Every course opens on the whole screen** by a tap on its card, the plot included (#267): `FullscreenChartFrame` with the page's title and period bar, `opensFullscreenChart` on the card, `fullscreenChartTraits` on the chart. A chart whose own tap picks a point (the days of a score) keeps that tap. A pushed page whose chart card holds nothing but the chart (a lab marker, an own metric, a nutrient) offers it in its bar too (`HLTabHeaderAction.fullScreenChart`). There, and only there, the phone may turn.
- **Series colours** come from `Tokens+Charts.swift` and belong to charts only.
- **Bars start at 0.** The length of a bar reads as an amount; a course that gets too flat that way is a line.
- **Marks have one set of sizes** (#253, `Tokens+Charts.swift`): a point on a line `pointSymbolSize`, a cloud without a line `scatterSymbolSize`, the one point that stands out `latestPointSymbolSize`; the series line `lineWidth`, a line behind it `secondaryLineWidth`, a limit `HLChartGrid.thresholdWidth` with `thresholdDash`, what surrounds the series `contextDash`. A series curves with `HLChartStyle.seriesInterpolation`; only blood pressure and glucose, which mark every reading, run straight (`measuredInterpolation`). Lint: `hl_chart_mark_literals`.
- Every chart has an accessible summary and an audio graph through `AXChartHelpers.swift`.

**Deviation from the web §19:** the range control. On the web it sits top right in the chart header. On iOS it floats at the bottom, in thumb reach, as the one glass control of the page. Agreed with the server team on 27 Nov 2026; both sides keep their place.

## 20. Lists, action pairs, labels and page height

- **A list is one card per group, one row per record** (`HLCard(layout: .rows)` with `HLListRow` or `HLRow`): symbol, title over one meta line (both one line), a trailing value or status, a chevron when the row opens something. The whole row is the tap target; it carries no edit or delete button. Delete is a swipe action or lives in the editor (`HLDeleteAction`).
- **A group's heading stands above the card** (`HLSectionHeader`).
- **One card per record** is right only for an object card that carries actions of its own, such as a medication with "Einnehmen". Everything else is a row.
- **The end of a list that has more** is `HLLoadMoreRow`; a capped list says so in one line.
- **Sheets have at most two buttons;** see section 12 and section 23.
- **Page heights and text amounts are budgets** that only fall (section 7, planned guards 3 and 4).

**Deviation from the web §20:** the row height. The web caps a row at 64 px; the app's row grows with Dynamic Type from a 44 pt floor and never cuts text at the accessibility sizes.

---

## 21. Tiles and tile rows

- **All tiles of one row have the same height, the same width and the same features.** A feature a tile cannot fill keeps its place empty: a tile without a value shows the placeholder in the value's role and keeps the meta line and the course area. Carried by `HLAdaptiveGrid.swift` and the row's own layout (`Screens/Dashboard/DashboardTileRow.swift`): the row sizes its tiles to the tallest one.
- **No tile with a dash on a wide page** (from two modules, 616 pt): Home's metrics without a value leave the grid for one line at its end, `HLEmptyValuesRow` ("Ohne aktuelle Werte: Körperfett und VO₂max"; from five names on the first three and "14 weitere", VoiceOver says all) with the link "Erfassen". It also names the chosen metrics the empty-tile policy hides. A tile that is still loading keeps its place. On the phone the grid stays as it is.
- **Metric tile anatomy,** top to bottom (`HLDashboardTile`): heading with symbol (`tileLabel`) and the trend mark at the trailing edge; value (`tileValue`) with unit (`valueUnit`) on one baseline; course (36 pt); one meta line (`rowSubtitle`, one line, for example "7 T 72,6, 30 T 73,1"). The course follows the value directly, so the curves of a grid row stand at one height whatever a tile carries below. A tile with nothing to say keeps the meta line empty. The sleep tile follows the same anatomy: its stage strip stands in the place of the course, its legend in the place of the meta line. Server 1.50, key `dashboard.tile-comparison-bands`: the server judges the two means of the meta line (`tiles.comparison`: band `good`, `fair`, `low` and side `above`, `below`) and words the deviation (`line`, in the answer's language, or `null`). A mean takes the colour of its band, the band token of the score rings. The line stands in the meta lines, after the averages as it comes ("Über dem Zielbereich"), in the row and in the full tile, in the band of the mean whose side it names (the week's, else the month's; no band, text colour); VoiceOver reads it. The tile files never compare a value with a limit and never word the deviation themselves (guarded by `TileAttentionTests`). Colour never stands alone. `change` and `today` only order the row.
- **Home shows one row of metric tiles** from `tiles.order`. The column count is `max(2, floor((width + 12) / 188))`, capped at 6, and **the gap between the tiles is 12**, the number the formula counts with. The row is drawn with `DashboardTileRow.ruleGap`, not with the app's wider tile gap. The rest sits behind "Alle Werte", stored in `tilesExpanded`; `pinned` keeps a tile in the row.
- **One row is the default** (Alex, 29 Nov 2026, as on the web, `dashboard-tiles.tsx` and `one-row.ts` on `release/v1.50.0`): closed unless the account opened it. On an iPhone that is two tiles, on a 13-inch iPad in portrait five, at most six; at the accessibility sizes two, from AX3 one. Under the row stands "Alle Werte" (`HLLinkButton` with a turning chevron, the web's `dashboard.tilesAll`), only while a tile does not fit; it opens the rest in place in the same grid and closes it again, there is no separate page. Which tiles stand first is the person's choice: pinned ("Immer in der Reihe") first, then the server's `tiles.order`. A server without `tiles.order` (1.49) shows every tile in the saved order, without "Alle Werte".
- **Home D is built like the web's start page** (Alex, 29 Nov 2026, third pass; this replaces "the charts stand where the row stood" of the same afternoon; web `page-client.tsx`, `dashboard-tiles.tsx`, `chart-tiles.tsx` on `release/v1.50.0`). Two parts, one under the other. **First the tiles the person chose:** the one row as above, the tile switch (`tileVisible`) decides which, `tiles.order` and the pins decide their order, and "Alle Werte" opens the rest in place as tiles in the row's own columns, as the web's strip does; it is the app's `tilesExpanded`, as before. **Then the charts,** always, without a tap: the web's chart row, the same charts in the same order. A widget has a chart when its chart switch (`visible`) is on and it has data; the order is the widgets' saved `order`, BMI right behind weight (only with weight data). The tile switch and `tiles.order` play no part there, so a chart can stand without its tile and the other way round. The web's chart set is fixed: weight, BMI, blood pressure, pulse (the resting series when there is one), body fat, mood, sleep, steps; other widgets have no chart on the web and none here. The app draws them in its chart form, the large tile with its course (`HLDashboardTile` `.compact` in Today's grid). **Deviation:** the web's cards without a measurement in that row (medication compliance chart, preventive care, achievements, recent workouts) have no chart form in the app and are left out. The order of the page's sections stays that of build 338 (the asks and the score row, "Heute zu tun" and the day's cards, then the tiles and the charts). Without plan D Home stays as in build 338: the row with "Alle Werte" opening the rest in the chart form, or on a 1.49 server every tile in the chart form. Carried by `DashboardTileRow.shape(hasServerOrder:homeD:)` and `DashboardHomeCharts` (`Screens/Dashboard/DashboardTileRow.swift`).
- **A day total names its day unless it is today's.** Steps, active energy, distance and every other sum-per-day kind (`MetricKind.isCumulative`) have no row before the first upload of the morning; the tile then shows the last day's total with "Yesterday" or the date under it (`MetricDisplay.totalDay`), in the closed row too, and VoiceOver speaks it. Never a zero: HealthKit answers a missing read permission like an empty day. The tile takes figure, day and emptiness from `MetricDisplay` and decides none of them itself.
- **On the start page every card opens with its heading, without a symbol** (Alex, 28 Nov 2026; this replaces "symbol and `tileLabel`" of the day before): `HLHomeCardStack` (`HLHomeCard.swift`), role `homeCardTitle`, 17 semibold in the content ink, never smaller than the text under it. No symbol before, above or beside it: on the start page that reads as playful. The room to the first content is `homeCardHeadingGap` (12) in every card (section 2). This holds for the morning cards ("Gesundheitsscore", "Letzte Nacht", "Heute anders", "Heute zu tun"), the insight card and the medication compliance card, and on Home D for every card with a heading. The score row keeps its rings, numbers and short names without a heading (section 16).
- **Metric tiles in the grid keep their symbol and `tileLabel` for now** (`HLDashboardTile`, `HLTileHeaderRow`); the maintainer decides them separately.
- **"To do today" (Alex, 28 Nov 2026):** every row is built the same way, the title (`rowTitle`, 15, primary) over one meta line (`note`, 13, secondary), on Edge A, no symbol, rows `homeRowSpacing` (12) apart (`HLHomeRowLabels`, `Screens/Dashboard/TodayToDo.swift`). A tap opens the row's page as before (the medications open the intake sheet). Pulled to the right a row is put off ("Später"): a medication for an hour, everything else until the next day starts; kept on the device, held over a restart (`DailyDigestStore.toDoHolds`), cleared at sign-out. Pulled to the left it runs its main action: "Genommen" for the dose the medications line names, through the app's intake path with its undo (an injection or a medication without manual logging opens the intake sheet instead); a check-up opens the care page, because the app has no "done" for it; a hint with nothing to do is put away on the server. A coach check-in keeps its answers under the row and has no main swipe. Both swipes are named accessibility actions and entries of the long-press menu (`hlSwipeActions`, `HLSwipeToDismiss.swift`).
- **A tile that shows a value which is not from today says so** in its meta line, in every size of the tile.
- **A tile is at most `tileMaxWidth` (320) wide,** so ring and value never float in empty space.
- **A tile is one tap target** and opens its detail page. It has no buttons except on an object card (`HLTileActions`).

## 22. Empty, loading and stale states

One container decides: `HLStateContainer` with `HLLoadPhase` (`HLStateContainer.swift`).

| State | Shows | Block |
|---|---|---|
| Loading, first paint | the shape of what comes, never a centred spinner | `HLSkeleton.swift` |
| Loading inside content | one small spinner in secondary ink | `HLInlineProgress.swift` |
| Empty page | symbol, title, one sentence, at most one action | `HLEmptyState.swift` |
| Empty inside a card | one quiet line where the content would be; the card and its heading stay | `HLEmptyNote.swift` |
| Failed page | one sentence and "Erneut versuchen" (one key, `hl_single_retry_key`) | `HLErrorState` |
| Detail page without its record | spinner, "could not be loaded" with its retry, or "not found" once the server has said so; the page reads its record itself, never only from the list | `RecordUnreadState` (`Screens/Shared/`) |
| Loading a block of a page | the height of what comes: a plot's own height or rows | `HLBlockLoading` (`HLBlockState.swift`) |
| Failed block of a page | the card and its heading stay, one sentence and the link "Erneut versuchen" | `HLBlockFailure` (`HLBlockState.swift`) |
| Failed inside a list | the list stays, one row with retry | `HLAsyncListErrorRow` |
| Failed action | a banner at the top with retry | `HLErrorBanner.swift` |
| Offline | one banner for the whole app, for a few seconds when the connection is gone; it lies over the bar of the page, so it does not stay | `ReachabilityBanner.swift` |
| Stale | the last value stays visible and the surface says of when it is | `HLSyncStatusFooter.swift`, `SyncStatusCaption.swift`, the "nicht von heute" ring |

- **A block says it did not load in one form** (#252): no button of its own, no plain sentence without a way on, no red text. `ProgressView()` in a screen is counted per file (`hl_no_raw_progress` in `scripts/design-ratchets/E3.json`) and may only fall.
- **A failed read never falls through to "no data yet".** Empty and failed are different states with different words.
- **Stale is said once per surface,** next to what is stale: the sync footer at the foot of a page ("Zuletzt aktualisiert 09:38"), the score tile's one line, the dose state's age on a medication card. A value that is not from today is never shown as if it were.
- **Loading does not move the page.** A metric page that opened with stored values says so in one line over them ("Stand 09:38", `StoredStateLine`); when the answer lands the line keeps its place and fades to the new time, so nothing jumps. A card that loads paints its frame and heading; the skeleton has the height of the content that comes.
- **Pull to refresh** is one gesture with one look (`HLPullToRefresh.swift`).

## 23. Sheets

- **One scaffold:** `HLSheetScaffold` (`HLSheetScaffold.swift`) with `hlSheetPresentation` (`HLSheet.swift`). Sizes are named (`HLSheetSize`), never raw detents.
- **Short choices and explanations are anchored** (`hlAnchored`, `HLSheetSize.anchored`): a popover at the control that opens it in a regular window, the same sheet as before in a compact one. Used for the (i) and Sources, the ring and highlight pickers, the target editors, a badge and a preventive-care card. A form with a save of its own beyond that stays a form sheet. The modifier hangs on the control, never on the page.
- **The bar:** close or cancel at the leading edge, the confirming word at the trailing edge (`HLSheetActionKind`: `.closeOnly`, `.save`, `.add`, `.done`, `.confirm`). The words come from `HLControlWord`. No sheet has buttons in its content that repeat the bar.
- **A sheet that slides up from below and closes by a swipe down needs no cross** (Alex, 29 Nov 2026). It leaves by the swipe, a tap beside it and the VoiceOver escape, which the scaffold then answers itself (`showsCloseButton: false`). The rule does not hold for a sheet with input that would be lost (a form keeps "Abbrechen" or its cross and asks before discarding, `HLDiscardGuard`) and not for a full-screen sheet, which has no swipe. It is applied sheet by sheet, not across the app at once: without a cross so far are the capture sheet of the tab bar's "+" (`CapturePickerSheet`), the detail of a preventive-care reminder (`VorsorgeReminderDetailSheet`); the detail of a wellbeing check-in was one too until a start page in front of the check-in replaced it (13 Dec 2026). Every other sheet keeps its cross until it is moved over.
- **No way out loses input without a question.** A sheet with input stands in `HLSheetScaffold` with `isDirty`, the mood check-in too. A page pushed on a stack takes `hlConfirmBar(_:identifier:isDirty:)`, which has no default for `isDirty`: while input is open the cross takes the place of the system back button and asks. A settings page takes `hlConfirmBarOnceChanged`, where a change is what enables the check mark. A write the server refused keeps the sheet and what was typed.
- **A card that opens a detail sheet opens it by a tap on the card** (Alex, 29 Nov 2026): no info symbol in its head. The preventive-care cards and the wellbeing cards open their detail the same way, as the same sheet (`HLSheetSize.standard`, the system's slide from below); the preventive-care card in a regular window as a popover at the card. The card's own button (Start, Erledigt) stays its own target.
- **Unsaved changes** ask once before closing (`HLDiscardGuard`), also on swipe down.
- **An input is a sheet, a place is a page.** Capture, edit and a short choice are sheets; a list, a detail and a setting area are pushed.
- **Adding and editing are one form** with two titles.
- **A destructive confirmation** is centred and anchorless everywhere (`HLConfirmDestructive`), never an action sheet from a row.
- On a regular width a sheet is a form sheet at a fixed size; the scaffold decides, the screen does not. A form or a page that is shorter than its sheet measures itself and the sheet ends with it: `.formMeasured` with `hlFormSheetHeight`, `.wide(height:)` with `hlPageSheetHeight` (24 Dec 2026).
- **What a person uses together with the page stands beside it** (`hlBeside`, #359): the coach and the questions about a document take a column of 360 beside the page in a regular window with room for both (two modules of page), with their own head in that column, and stay the sheet they are in a compact one. The page keeps two modules of content between its margins, so a list still shows its detail there. A hairline stands between the two. One thing at a time, never an empty column. A form, a choice and a consent stay sheets. The window can turn the column into a sheet and back while it is open: what is typed or being answered lives in a store or in the item, not in the view, and ends only when `HLCloseBeside.stillShows` says no. The coach is one thing for every page (`.shared`): a card asks the coach that is already open, and words of the person are never replaced. What is about one page (`.page`) goes with it.

**Deviation from the web §6 (modals):** the web has a responsive sheet with a footer `ActionPair`. The app's sheet confirms in the navigation bar, which is where iOS puts it, and keeps the content free of buttons.

## 24. Accessibility

- **Hit areas are at least 44 pt** (`HLHitTarget.minimum`), a property of the region, not of the glyph.
- **Dynamic Type:** every text scales. At the accessibility sizes text wraps and never truncates; side-by-side pairs stack (`HLAdaptiveStack`, `HLFactRow`, `HLButtonPair`), grids lose columns (`HLAdaptiveGrid`, `HLStatGrid`). `HLLargestTypeContractTests` holds this.
- **VoiceOver:** a tile, a row and a ring are each one element with one label that contains name, value, unit and state. A heading has the header trait. A decoration (sparkline, glow, glyph) is hidden. A gesture has a named action (`hlSwipeToDismiss`).
- **Double tap on the watch** (#371, `handGestureShortcut(.primaryAction)`) presses the one prominent button of a step, and only once the number of that very step was dialled; a start value of the crown is never a value, and "Log without pulse" takes a tap. A number left for more than five minutes is closed when the app comes back. On a dose it opens the choice and never books. A step has one such button, and it stays in sight on the smallest watch.
- **Colour is never the only signal** for a state. For the score ring the number is the signal and the spoken label names the band (section 14).
- **Reduce Motion** switches movement to a fade (`hlAnimation` in `AccessibilityModifiers.swift`); **Reduce Transparency** replaces glass with a solid surface (`LiquidGlass.swift`).
- **Contrast:** text roles meet 4.5:1 on their surface in both appearances (`TextRoleContrastTests`, `HLContrastClampTests`, `E2BuildingBlockTests+Contrast`). Focus rings and menus are drawn by iOS itself and are not tuned by the app (section 27).
- Charts: section 19.

## 25. iPad and wide windows

The rules of the skill `healthlog-adaptive-layout` are binding; the core:

- **One code path, two size classes.** Containers follow the size class, columns follow the block's own measured width. Never the device, never the orientation.
- **The compact layout stays as it is.** A change for wide windows leaves the compact branch untouched or says why.
- **Reading width 720** (`HLLayout.readableWidth`); beyond it the column stays centred. Two blocks stand side by side from 736 (`sideBySideMinimum`, `HLPage` columns).
- **Grids gain columns, tiles do not grow** beyond 320. A row of tiles keeps the rules of section 21 at every width.
- **List and detail** side by side use `HLListDetail.swift` (documents, imaging, labs, visits, vaccinations, measurements, workouts, seizures, the illness journal, settings); the section rank of the detail drops one step there. The first row is chosen on open, the chosen row is `hlPaneRow`, and a title may take a second line at that width. A page of a list names itself with `hlSubpageTitle`: in the bar when pushed, as the column's head beside the list. A table narrower than 900 keeps its detail under it in a high window. What a page beside its list opens is pushed over both; there is no second navigation stack. The detail keeps the item it shows until that is deleted (`hlHoldsPane`), whatever arrives or moves in the list, and it stays in place while a form or a chart of it is open.
- **A page whose order belongs to the person** (the Insights overview) stands in `HLPageFlow`: one column in that order, two columns from two modules on, each block in the column it names (`hlPageColumn`).
- **A sheet becomes a form sheet;** a period control stays at the bottom of its column.
- **Reference layouts are not rebuilt:** the blood pressure page and the inline page head are the maintainer's references.
- **The metric page grows to the surface width** (#347, pending the maintainer's yes): latest reading beside assessment and statistics, relationships beside the links, from two modules on; order and blocks are the phone's. The reading's card grows to the end of the statistics, so both columns end at one height (`HLPageColumnsContent(endsEven:)`). Head and pill strip stand on the page's edges (`insightsPageHead(enabled:width:)`).

## 26. Parity with the server

The server publishes resolved values, and the app renders them as served. The app never recomputes:

- score bands, including `numberBand` and `bandSetterBand` / `bandSetterLine`
- score origin (`value.origin`, `value.deviceSource`) and pillar weights
- readiness and sleep score freshness (`fresh`, `asOfDay`)
- Wallet state (`emergencyCard.wallet.apple.state`, `relayAction`)
- tile order (`tiles.order`), morning cards, rail items
- asks (once the contract exists, section 15)
- medication adherence: the rate and its window come from `/api/medications/compliance`; a card never computes a rate

Every new field sits behind a feature key in `GET /api/version` `features`. Without the key the app keeps its previous behaviour, and nothing visible is lost against an older server.

Shared rules that both clients keep word for word: sections 14, 15, 16, 17 and the legend rule of section 19. A change to one of them is agreed between both clients first.

### Live Activity

- One activity per dose. A relay-started activity wins once it is named or its naming is pending. The app ends its own activity and never starts one beside it, and it decides only after enumerating `Activity.activities`.
- A relay-started activity is reported (token plus `startId` / `relayStart: true`) from any process, including a push-to-start or background wake, and re-reported until the server has it.
- A dose taken on the device ends every activity of that dose locally, on every path.
- Without relay starts the app hands iOS the one next dose ahead of time (`MedicationLiveActivityAhead.swift`, #321). It comes up at the planned time, and goes when the dose is taken, moved or changed. A planned Activity never stands beside a running one of the same dose.
- The countdown uses `Text(target, style: .timer)` with a time-neutral subline. The stale date is `missedAfter`, and "Status prüfen" follows it.
- Its measures live in `LiveActivityTokens.swift`.

### Where the contracts live (the maintainer's tracker)

| Issue | Topic |
|---|---|
| #191 | consolidated 1.49.0 contract, capability and field names |
| #193 | Emergency card in Apple Wallet: add, replace, remove, relay gate, ready push |
| #196 | Live Activity start id, one relay activity per dose, relay starts on instances with their own APNs key |
| #198 | SYNC_STALLED and quiet-source rail items |
| #199 | second-factor enrolment (1.50 does not confine tokens; 1.51 will) |
| #201 | contract gaps: headache side effect, `lowStockTriggerDays`, glucose in the briefing |
| #203 | server 1.50: morning read, score surface, readiness/sleep freshness, `numberBand`, score origin and weights, tile row, health score delta, asks, pillar bands |
| #204 | performance budgets, one-line headings, short names, multi-kind series |

## 27. Deviations from the web, in one table

| Topic | Web | App | Why |
|---|---|---|---|
| Card padding (§1) | 16 px, 24 px from the `md` breakpoint | 16 at every width | the page margin grows on a wide window, not the card |
| Heading to card (§2) | 12 px | 8 | HIG grouped-list rhythm |
| Page title (§5) | 24 px bold H1 | 34 bold large title | HIG large title of a tab root |
| Type scale (§5) | eight tiers in rem | roles on Dynamic Type styles | system text sizes and accessibility sizes |
| Navigation (§10) | rail and "More" sheet | system tab bar, sidebar on wide windows | HIG; the system adapts the tab view |
| Buttons in a card (§12) | as wide as the label | two actions share the width in halves, 44 high (not in the asks card, which is the same on both clients) | thumb target |
| Asks (§15) | row and buttons as here | the same row and buttons; a swipe in addition, off on consent rows | swiping away is the native gesture, the buttons stay |
| Chart range (§19) | top right of the chart header | one floating control at the bottom of the page | thumb reach, one glass control per page (Liquid Glass) |
| Row height (§20) | at most 64 px | 44 pt floor, grows with text | Dynamic Type never truncates |
| Modal actions (§6, §20) | footer `ActionPair` | confirm and cancel in the navigation bar | iOS sheet convention |
| Focus ring and menus (§24) | own focus ring and menu surface, tuned to AA | drawn by iOS (focus system, `Menu`, context menus) | the system draws them and keeps them accessible; the app does not restyle them |
| Surfaces | translucent hero band | opaque cards; glass only on bars and floating controls | Liquid Glass belongs to the control layer |

## 28. Status of the design handbook

`docs/design-handbook-v1.md` (v0.6, May 2026) is kept for its history and its per-screen notes. These parts are superseded and marked there:

| Handbook part | Superseded by |
|---|---|
| §1.3 Typography (`Font.hl…` table) | section 5 here; screens use text roles |
| §1.4 Spacing rhythm | section 2 here; screens use `HLLayout` |
| §1.5 Corner radii (`HLCard` default `lg` 18) | section 2 here; card 20, tile 16 |
| §2.1 `HLDashboardTile`, §2.9 `HLMetricTile` | sections 5 and 21; `HLMetricTile` no longer exists |
| §2.2 `HLCard`, §2.3 `HLButton` | sections 1 and 12; `.ghost` and `.restrained` are retired |
| §2.6 Bottom sheet, §4.1 Sheet presentation | section 23 |
| §2.7 Empty states | section 22 |
| §2.8 Charts (time-range pills in the card) | section 19; one floating period control |
| §3.1 to §3.4 Layout patterns | sections 2, 13, 20, 21 |
| §4.2 Navigation | section 10 |
| §6 drift matrix, §7 waves | closed; the current review is kept with the maintainer |

Still valid there: §1.1 themes, §1.2 palette and its banned list, §4.3 haptics, §4.4 animations, §5.9 the approved colour exceptions.
