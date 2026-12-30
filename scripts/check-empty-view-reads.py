#!/usr/bin/env python3
"""No read may hang on a view that draws nothing until the read is in.

SwiftUI hands `.task`, `.onAppear`, `.onChange` and `.onReceive` to the views
that are really there. A `Group` hands them to its children, and an `if` that
is false has none; a view of our own whose `body` is such an `if` is just as
empty for whoever writes the modifier behind it. The read never starts, the
state it would fill stays empty, and the view stays away for good, without an
error and without a red test. Seven surfaces of the app stood like that.

Measured on macOS with one probe per shape: none of these starts a `.task`
while it is empty: a `Group` around an `if`, two `if` in a row, an `else` or
a `switch` case that holds `EmptyView()`, a `ForEach` without elements, and a
view of our own whose body is one of them. A `VStack`, `Color.clear` and any
view that always draws do.

What to do instead: hang the read on the screen, on a view that is always
there, or on a stack around the `if` where a slot of zero height does no harm.
A read in a modifier of its own (`.modifier(SameTimeBaselineLoad(…))`) is the
same read: it belongs on the screen too.

The check follows what a view builder block is made of. The block can be empty
when every statement in it can: an `if` with a missing or empty branch, a
`switch` with an empty case, `EmptyView()`, a `ForEach` over data, a `Group` of
those, and a view, property or function of our own that is made of those. What
it does not know counts as drawn. It then looks for a read behind such a view:
one of the modifiers in `READ`, or one of our own that starts one.

A view that is empty only later (`else if !settled { Loading() }`) counts too.
Its first read runs, but when the page comes back there is nothing left to
start the next one, and a `.task` that waits for something ends with the view.
Where that is right, name the place in `ALLOWED`.

Usage:
  scripts/check-empty-view-reads.py [--root <repository>]
  scripts/check-empty-view-reads.py --self-test

Exit: 0 clean, 1 a read that never starts, 2 nothing was scanned.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import sys

# Already repaired on a branch that is not merged here yet. An entry that no
# longer matches fails, so it goes with the merge that brings the repair.
PENDING: dict[str, str] = {}

# Views that always draw, though the check cannot see it from their body.
ALWAYS_DRAWN = {
    "HLSettingsActionRow": "each initialiser sets exactly one of value, destination and action",
    "HomeNoticeCard": "always hands its one ask to the card",
}

# Places (`path#view`) where a read behind a view that can be empty is right:
# once the view is empty there is nothing more to read. An entry that no longer
# matches fails.
ALLOWED = {
    "HealthLog/Screens/Charts/BloodPressureTimeOfDaySection.swift#section":
        "draws while it loads; empty only after a 404, on a server without the route",
    "HealthLog/Screens/Dashboard/TodayTimedScoreRow.swift#TodayScoreRow":
        "reads nothing: it fixes the order while the row stands, and without tiles there is none to fix",
    "HealthLog/Screens/Dashboard/Sub/DashboardSlots.swift#tiles":
        "empty only without a summary, and the read refreshes the summary that is there",
    "HealthLog/Screens/Illness/EpisodeSymptomsSection.swift#content":
        "draws while it loads; empty only without a symptom where none can be added here",
    "HealthLog/Screens/Insights/Sub/InsightsScoreHead.swift#InsightsScoreHead":
        "both reads serve tiles that stand only in a row with a score",
    "HealthLog/Screens/Shared/RelatedRecordDestination.swift#content":
        "draws while it loads; empty only without the app's container",
    "HealthLog/Screens/Workouts/WorkoutsScreen.swift#WorkoutsPagingFooter":
        "the row on screen is the trigger for the next page; at the end there is none",
}

SOURCES = ("HealthLog", "HealthLogWatch", "HealthLogWidgets", "HealthLogWatchWidgets")
READ = re.compile(r"^\.(task|onAppear|onChange|onReceive|hlFreshTask)$")
# What makes a modifier of our own a read. A watcher in one is mostly about
# focus or motion, which an empty view has none of.
STARTS = re.compile(r"\.(task|onAppear|hlFreshTask)\b")
TYPE = re.compile(r"\b(?:struct|extension|class|enum|actor)\s+([A-Za-z_]\w*)[^{}\n]*(?:\n[^{}]*?)?\{")
VIEW = re.compile(r"\bstruct\s+(\w+)(?:<[^>{]*>)?\s*:[^{]*\bView\b[^{]*\{")
MODIFIER = re.compile(r"\bstruct\s+(\w+)(?:<[^>{]*>)?\s*:[^{]*\bViewModifier\b[^{]*\{")
PART = re.compile(r"\b(?:var\s+(\w+)\s*:\s*some\s+View\s*(?=\{)|func\s+(\w+)\b)")
CONSTANT_ROWS = re.compile(r"\(\s*(?:\d+\s*(?:\.\.<|\.\.\.)\s*\d+|[\w.]+\.allCases)\b")


def blank(text: str) -> str:
    """The source with comments and the inside of strings blanked, same length."""
    out, i, n = list(text), 0, len(text)

    def wipe(start: int, end: int) -> None:
        for k in range(start, min(end, n)):
            if out[k] != "\n":
                out[k] = " "

    while i < n:
        if text.startswith("//", i):
            end = text.find("\n", i)
            end = n if end < 0 else end
            wipe(i, end)
            i = end
        elif text.startswith("/*", i):
            depth, k = 1, i + 2
            while k < n and depth:
                if text.startswith("/*", k):
                    depth, k = depth + 1, k + 2
                elif text.startswith("*/", k):
                    depth, k = depth - 1, k + 2
                else:
                    k += 1
            wipe(i, k)
            i = k
        elif text.startswith('"""', i):
            end = text.find('"""', i + 3)
            end = n if end < 0 else end + 3
            wipe(i, end)
            i = end
        elif text[i] == '"':
            k = i + 1
            while k < n and text[k] not in '"\n':
                k += 2 if text[k] == "\\" else 1
            wipe(i, k + 1)
            i = k + 1
        else:
            i += 1
    return "".join(out)


def closing(text: str, opening: int) -> int:
    """The index of the bracket that closes the one at `opening`."""
    pairs = {"{": "}", "(": ")", "[": "]"}
    stack = []
    for i in range(opening, len(text)):
        char = text[i]
        if char in pairs:
            stack.append(pairs[char])
        elif stack and char == stack[-1]:
            stack.pop()
            if not stack:
                return i
    return len(text) - 1


def skip_space(text: str, i: int) -> int:
    while i < len(text) and text[i].isspace():
        i += 1
    return i


def skip_line(text: str, i: int) -> int:
    """The end of the line at `i`, past any bracket it opens."""
    while i < len(text) and text[i] != "\n":
        i = closing(text, i) + 1 if text[i] in "({[" else i + 1
    return i


def arguments(text: str, i: int) -> int:
    """The end of the parentheses and trailing closures behind a name."""
    while True:
        j = i
        while j < len(text) and text[j] in " \t":
            j += 1
        if j < len(text) and text[j] in "({":
            i = closing(text, j) + 1
            continue
        label = re.match(r"\s*\w+:\s*\{", text[i:]) if text[i - 1] == "}" else None
        if not label:
            return i
        i = closing(text, i + label.end() - 1) + 1


def modifiers(text: str, i: int):
    """(start, end, name) of the modifiers behind the expression ending at `i`."""
    while True:
        at = skip_space(text, i)
        # `#if canImport(UIKit)` between two modifiers.
        while text.startswith("#", at):
            at = skip_space(text, skip_line(text, at))
        found = re.match(r"\??(\.\w+)", text[at:at + 80])
        if not found:
            return
        i = arguments(text, at + found.end())
        yield at, i, found.group(1)


def condition_end(text: str, i: int) -> int:
    """The brace that opens the block of the `if` or `switch` at `i`."""
    while i < len(text) and text[i] != "{":
        # A closure inside the condition: `if items.contains(where: { … }) {`.
        i = closing(text, i) + 1 if text[i] in "([" else i + 1
    return i


class Source:
    """Every view, view part and modifier the app declares."""

    def __init__(self, files: dict[str, str]):
        self.texts = {path: blank(source) for path, source in files.items()}
        self.types: dict[str, list[tuple[int, int, str]]] = {}
        # Name -> [(path, start, end)] of the block.
        self.views: dict[str, list[tuple[str, int, int]]] = {}
        # (type, name) -> blocks; a function overloaded by arguments has several.
        self.parts: dict[tuple[str, str], list[tuple[str, int, int]]] = {}
        self.readers: set[str] = set()
        self.known: dict[tuple[str, int], bool] = {}
        for path, text in self.texts.items():
            self.types[path] = [
                (found.end(), closing(text, found.end() - 1), found.group(1)) for found in TYPE.finditer(text)
            ]
            for found in PART.finditer(text):
                self.add_part(path, text, found)
            for found in VIEW.finditer(text):
                for block in self.parts.get((found.group(1), "body"), []):
                    if block[0] == path and found.end() <= block[1] <= closing(text, found.end() - 1):
                        self.views.setdefault(found.group(1), []).append(block)
            for found in MODIFIER.finditer(text):
                if STARTS.search(text, found.end(), closing(text, found.end() - 1)):
                    self.readers.add(found.group(1))

    def add_part(self, path: str, text: str, found: re.Match) -> None:
        opening = found.end()
        if found.group(2):
            opening = text.find("(", found.end())
            if opening < 0:
                return
            opening = closing(text, opening) + 1
            result = re.match(r"\s*(?:async\s*)?->\s*some\s+View\b[^{}\n]*\{", text[opening:])
            if not result:
                return
            opening += result.end() - 1
        owner = self.owner(path, found.start())
        name = found.group(1) or found.group(2)
        end = closing(text, opening)
        if owner == "View":
            if STARTS.search(text, opening, end):
                self.readers.add(name)
            return
        self.parts.setdefault((owner, name), []).append((path, opening + 1, end))

    def owner(self, path: str, at: int) -> str:
        """The innermost type around `at`."""
        inside = [(start, name) for start, end, name in self.types[path] if start <= at < end]
        return max(inside)[1] if inside else ""

    def block_is_open(self, path: str, start: int, end: int) -> bool:
        """Whether the view builder block can draw nothing."""
        key = (path, start)
        if key not in self.known:
            # A view that holds itself is not looked into twice.
            self.known[key] = False
            self.known[key] = self.statements(path, start, end)[0]
        return self.known[key]

    def statements(self, path: str, i: int, end: int, in_case: bool = False) -> tuple[bool, int]:
        text, is_open = self.texts[path], True
        while True:
            i = skip_space(text, i)
            if i >= end:
                return is_open, end
            if in_case and re.match(r"(case|default|@unknown)\b", text[i:i + 10]):
                return is_open, i
            if text[i] in "#;" or re.match(r"(let|var|@\w+)\b", text[i:i + 40]):
                i = skip_line(text, i) if text[i] != ";" else i + 1
                continue
            part_open, i = self.statement(path, i, end)
            is_open = is_open and part_open

    def statement(self, path: str, i: int, end: int) -> tuple[bool, int]:
        text = self.texts[path]
        if re.match(r"if\b", text[i:i + 3]):
            is_open = False
            while True:
                brace = condition_end(text, i)
                close = closing(text, brace)
                is_open = self.block_is_open(path, brace + 1, close) or is_open
                i = skip_space(text, close + 1)
                if not re.match(r"else\b", text[i:i + 5]):
                    return True, close + 1
                i = skip_space(text, i + 4)
                if text.startswith("{", i):
                    close = closing(text, i)
                    return self.block_is_open(path, i + 1, close) or is_open, close + 1
        if re.match(r"switch\b", text[i:i + 7]):
            brace = condition_end(text, i)
            close, is_open, i = closing(text, brace), False, brace + 1
            while (i := skip_space(text, i)) < close:
                # The label, up to its colon.
                while i < close and text[i] != ":":
                    i = closing(text, i) + 1 if text[i] in "([{" else i + 1
                case_open, i = self.statements(path, i + 1, close, in_case=True)
                is_open = is_open or case_open
            return is_open, close + 1
        found = re.match(r"(?:self\.)?([A-Za-z_]\w*)", text[i:i + 120])
        if not found or found.group(1) == "return":
            return (False, skip_line(text, i)) if not found else self.statement(path, skip_space(text, i + found.end()), end)
        after = arguments(text, i + found.end())
        is_open = self.is_open(path, i, i + found.end(), found.group(1), after)
        for _, stop, _ in modifiers(text, after):
            after = stop
        # An operator or a subscript behind it: no view we know.
        return is_open, max(after, i + 1)

    def is_open(self, path: str, at: int, name_end: int, name: str, end: int) -> bool:
        """Whether the view written at `at` can draw nothing."""
        text = self.texts[path]
        behind = text[name_end:end].lstrip()
        if name == "EmptyView":
            return behind.startswith("(")
        if name == "Group":
            brace = text.find("{", name_end, end)
            return brace >= 0 and self.block_is_open(path, brace + 1, closing(text, brace))
        if name == "ForEach":
            return bool(behind) and not CONSTANT_ROWS.match(behind)
        if name in ALWAYS_DRAWN:
            return False
        if name in self.views:
            blocks = self.views[name]
            # A private view of the same name in two files: the one in this file.
            blocks = [block for block in blocks if block[0] == path] or blocks
            return behind.startswith(("(", "{")) and len(blocks) == 1 and self.block_is_open(*blocks[0])
        blocks = self.parts.get((self.owner(path, at), name), [])
        return bool(blocks) and all(self.block_is_open(*block) for block in blocks)

    def reads(self, path: str, at: int, end: int, name: str) -> bool:
        if READ.match(name) or name[1:] in self.readers:
            return True
        if name != ".modifier":
            return False
        inner = re.match(r"\.modifier\s*\(\s*(\w+)", self.texts[path][at:end])
        return bool(inner) and inner.group(1) in self.readers


def scan(files: dict[str, str]) -> list[tuple[str, str]]:
    """(place, problem) of every read behind a view that can be empty."""
    source = Source(files)
    names = {"Group", "ForEach", "EmptyView", *source.views, *(name for _, name in source.parts)}
    problems = []
    for path, text in sorted(source.texts.items()):
        for found in re.finditer(r"(?<![\w.@$])(?:self\.)?([A-Za-z_]\w*)", text):
            name = found.group(1)
            if name not in names or re.search(r"\b(struct|extension|class|func|var|let|case)\s+$", text[max(0, found.start() - 12):found.start()]):
                continue
            end = arguments(text, found.end())
            reads = [
                (at, modifier)
                for at, stop, modifier in modifiers(text, end)
                if source.reads(path, at, stop, modifier)
            ]
            if reads and source.is_open(path, found.start(), found.end(), name, end):
                for at, modifier in reads:
                    line = text.count("\n", 0, at) + 1
                    problems.append((f"{path}#{name}", f"{path}:{line}: {modifier} hangs on `{name}`, which can draw nothing and then starts no read"))
    return problems


def self_test() -> int:
    def run(**files: str) -> int:
        return len(scan({f"{name}.swift": source for name, source in files.items()}))

    bare = "Group {\n if let value {\n Text(value)\n }\n}\n"
    hollow = "struct Hint: View {\n var body: some View {\n if store.isOpen { Text(\"a\") }\n }\n}\n"
    part = """struct C: View {
     var body: some View { content.padding().task {} }
     @ViewBuilder private var content: some View { switch s { case .hidden: %s
     case let .shown(v): A(v) } }
    }"""
    load = "struct Load: ViewModifier { let kind: Kind\n func body(content: Content) -> some View { %s } }"
    cases = [
        ("a task on an empty group", 1, dict(a=bare + ".task { await load() }")),
        ("behind another modifier", 1, dict(a=bare + ".accessibilityElement(children: .combine)\n.onAppear { load() }")),
        ("a watcher on an empty group", 1, dict(a=bare + ".onChange(of: day) { _, _ in load() }")),
        ("the fresh task", 1, dict(a=bare + ".hlFreshTask(id: day) { await load() }")),
        ("an else draws", 0, dict(a=bare.replace(" }\n}\n", " } else { Loading() }\n}\n") + ".task {}")),
        ("a chain without a last else", 1, dict(a="Group { if a { A() } else if let b { B(b) } }.task {}")),
        ("a state that ends later", 1, dict(a="Group { if a { A() } else if !settled { B() } }.task {}")),
        ("a second statement may draw", 0, dict(a="Group { if a { A() }\n Text(b) }.task {}")),
        ("no read behind it", 0, dict(a=bare + ".padding()")),
        ("the read of the next view", 0, dict(a=bare + "Text(b).task {}")),
        ("a stack is there", 0, dict(a=bare.replace("Group", "VStack") + ".task {}")),
        ("a closure in the condition", 1, dict(a="Group { if rows.contains(where: { $0.isOpen }) { A() } }.task {}")),
        ("a view with an empty body, read from outside", 1, dict(a=hollow, b="Hint().task { await load() }")),
        ("the same view without a read", 0, dict(a=hollow, b="Hint().padding()")),
        ("a body that always draws", 0, dict(a=hollow.replace("if store.isOpen { Text(\"a\") }", "Text(\"a\")"), b="Hint().task {}")),
        ("two views of one name", 0, dict(a=hollow, b=hollow.replace("if store.isOpen", "VStack"), c="Hint().task {}")),
        ("a comment is no code", 0, dict(a="// Group { if a { A() } }.task {}\n")),
        ("an else that holds nothing", 1, dict(a="Group { if a { A() } else { EmptyView() } }.task {}")),
        ("two ifs in a row", 1, dict(a="Group { if a { A() }\n if b { B() } }.task {}")),
        ("a declaration draws nothing", 1, dict(a="Group { let b = items.map { $0.id }\n if b.isEmpty { A() } }.task {}")),
        ("a switch with an empty case", 1, dict(a="Group { switch s { case .off: EmptyView()\n case let .on(v): A(v) } }.task {}")),
        ("a switch that always draws", 0, dict(a="Group { switch s { case .off: B()\n case let .on(v): A(v) } }.task {}")),
        ("an if inside a case", 1, dict(a="Group { switch s { case .off: B()\n default: if case .on = s { A() } } }.task {}")),
        ("a list of data", 1, dict(a="ForEach(rows) { row in A(row) }.task {}")),
        ("a fixed list", 0, dict(a="ForEach(0 ..< 3, id: \\.self) { A($0) }.task {}")),
        ("a list of all cases", 0, dict(a="ForEach(Kind.allCases) { A($0) }.task {}")),
        ("a computed part", 1, dict(a=part % "EmptyView()")),
        ("a computed part that draws", 0, dict(a=part % "Color.clear.frame(height: 0)")),
        ("a function", 1, dict(a="struct C: View {\n var body: some View { row(1).task {} }\n"
                                "func row(_ n: Int) -> some View { ForEach(n) { A($0) } }\n}")),
        ("a part in another file", 1, dict(a="struct C: View { var body: some View { part.task {} } }",
                                            b="extension C { var part: some View { if a { A() } } }")),
        ("a part of another view", 0, dict(a="struct C: View { let part: P\n var body: some View { part.task {} } }",
                                           b="struct D: View { var part: some View { if a { A() } } }")),
        ("a modifier behind an #if", 1, dict(a="Group { if a { A() } }\n#if os(iOS)\n.sheet(item: $b) { B() }\n#endif\n.task {}")),
        ("a modifier that reads", 1, dict(a=bare + ".modifier(Load(kind: kind))", b=load % "content.task { await load() }")),
        ("a modifier that does not", 0, dict(a=bare + ".modifier(Load(kind: kind))", b=load % "content.padding()")),
        ("an extension that reads", 1, dict(a=bare + ".loads()", b="extension View { func loads() -> some View { task {}.task {} } }")),
        ("a modifier that reads, on a stack", 0, dict(a="VStack { if a { A() } }.modifier(Load(kind: kind))",
                                                      b=load % "content.task { await load() }")),
        ("a private view of the same name next door", 1, dict(a=hollow + "Hint().task {}", b=hollow.replace("if store.isOpen", "VStack"))),
        ("a brace in a string", 1, dict(a="Group { if a { Text(\"}\") } }.task {}")),
    ]
    failed = [name for name, wanted, files in cases if run(**files) != wanted]
    for name in failed:
        print(f"check-empty-view-reads self-test: FAIL {name}", file=sys.stderr)
    if not failed:
        print(f"check-empty-view-reads self-test: PASS ({len(cases)} cases)")
    return 1 if failed else 0


def main() -> int:
    parser = argparse.ArgumentParser(description="reads that hang on an empty view")
    parser.add_argument("--root", default=str(pathlib.Path(__file__).resolve().parents[1]))
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    root = pathlib.Path(args.root)
    files = {
        str(path.relative_to(root)): path.read_text(encoding="utf-8")
        for source in SOURCES
        for path in sorted((root / source).rglob("*.swift"))
    }
    if len(files) < 500:
        print(f"check-empty-view-reads: only {len(files)} files under {root}, the scan proves nothing", file=sys.stderr)
        return 2
    found = scan(files)
    problems = [
        problem for place, problem in found if place not in ALLOWED and place.split("#", 1)[0] not in PENDING
    ]
    seen = {place for place, _ in found}
    problems += [f"{place}: no longer matches, take it out of ALLOWED" for place in ALLOWED if place not in seen]
    seen = {place.split("#", 1)[0] for place in seen}
    problems += [f"{path}: repaired, take it out of PENDING" for path in PENDING if path not in seen]
    for problem in problems:
        print(f"check-empty-view-reads: {problem}")
    print(f"check-empty-view-reads: {len(files)} files, {len(problems)} problem(s), {len(ALLOWED)} allowed, {len(PENDING)} pending")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
