#!/usr/bin/env python3
"""The list of heading keys that HeadingFitTests measures (issue #204).

A heading stands on one line (HLHeadingLine). HeadingFitTests sets every
heading of the list in its face at the narrowest window (320 pt) and the
largest standard text size (xxxLarge), in every app language, and fails when
one would wrap or be cut. This script keeps the list whole: it finds every
heading key written as a literal at a heading building block in HealthLog/
(HLTabHeader, the section root title, a metric's title, HLSectionHeader,
HLColumnHeader, HLCardLabel, a bar or sheet title, a text with a heading role) and
compares it with HealthLogTests/Resources/HeadingKeys.json.

  heading-keys.py            check: a heading in the code missing from the
                             list, or a listed one no longer in the code, fails
  heading-keys.py --write    rewrite the `headings` lists from the code; the
                             `accepted` cuts are kept as they are
  heading-keys.py --self-test

A heading whose key is built at run time (a medication's name, a computed key)
cannot be listed; the building block still keeps it on one line.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys

from l10n_common import REPO_ROOT, read_catalog

LIST = os.path.join(REPO_ROOT, "HealthLogTests", "Resources", "HeadingKeys.json")
CATALOG = os.path.join(REPO_ROOT, "HealthLog", "Resources", "Localizable.xcstrings")
SOURCES = os.path.join(REPO_ROOT, "HealthLog")

LITERAL = r'"((?:[^"\\\n])+)"'
# (kind, pattern). `section` picks area or group from the rank on its line,
# `role` takes the kind from the text role.
PATTERNS = [
    ("tabTitle", re.compile(r"HLTabHeader\(\s*" + LITERAL)),
    ("tabTitle", re.compile(r"HLTabHeader\(\s*LocalizedStringResource\(\s*" + LITERAL)),
    ("tabTitle", re.compile(r"SectionRootHeader\(\s*" + LITERAL)),
    ("tabTitle", re.compile(r"hlSectionRootTitle\(\s*Text\(\s*" + LITERAL)),
    # A metric's title heads its Insights page and its detail page; where the
    # metric has a shared short form (MetricKindDescriptor+ShortTitle.swift),
    # the short form heads it instead and the title is no heading (see scan).
    ("tabTitle", re.compile(r"\btitle: LocalizedStringResource\(\s*" + LITERAL)),
    ("tabTitle", re.compile(r'\.\w+: LocalizedStringResource\(\s*"(measurements\.shortType\w+)"')),
    ("section", re.compile(r"HLSectionHeader\(\s*" + LITERAL + r"([^\n]{0,60})")),
    ("section", re.compile(r"HLSectionHeader\(\s*verbatim:\s*String\(localized:\s*" + LITERAL + r"\)([^\n]{0,60})")),
    ("areaHeader", re.compile(r"HLColumnHeader\(\s*" + LITERAL)),
    ("cardLabel", re.compile(r"HLCardLabel\(\s*" + LITERAL)),
    ("navTitle", re.compile(r"navigationTitle\(\s*(?:Text\()?\s*" + LITERAL)),
    # A settings page: the bar's title, or the head of its column.
    ("navTitle", re.compile(r"hlSubpageTitle\(\s*" + LITERAL)),
    ("navTitle", re.compile(r"HLSheetScaffold\(\s*(?:title:\s*)?" + LITERAL)),
    ("navTitle", re.compile(r"HLSheet\(\s*(?:title:\s*)?" + LITERAL)),
    ("role", re.compile(
        r"Text\(\s*(?:String\(localized:\s*)?" + LITERAL
        + r"\)?\s*\)\s*\.hlText\(\.(cardTitle|groupHeader|areaHeader|columnHeader)"
    )),
]
KINDS = ["tabTitle", "areaHeader", "groupHeader", "cardTitle", "cardLabel", "navTitle"]


def scan_text(text: str, keys: set[str]) -> dict[str, set[str]]:
    """Heading keys per kind in one Swift file; only keys of the catalog."""
    text = re.sub(r"#Preview.*", "", text, flags=re.S)
    found: dict[str, set[str]] = {}
    for kind, pattern in PATTERNS:
        for match in pattern.finditer(text):
            key = match.group(1)
            if key not in keys:
                continue
            if kind == "section":
                kind_of = "areaHeader" if "rank: .area" in match.group(2) else "groupHeader"
            elif kind == "role":
                kind_of = {"columnHeader": "areaHeader"}.get(match.group(2), match.group(2))
            else:
                kind_of = kind
            found.setdefault(kind_of, set()).add(key)
    return found


def scan(keys: set[str]) -> dict[str, list[str]]:
    found: dict[str, set[str]] = {kind: set() for kind in KINDS}
    for directory, _, files in os.walk(SOURCES):
        for name in files:
            if not name.endswith(".swift") or "Gallery" in name or "Preview" in name:
                continue
            with open(os.path.join(directory, name), encoding="utf-8") as handle:
                for kind, hits in scan_text(handle.read(), keys).items():
                    found[kind] |= hits
    found["tabTitle"] -= shortened_titles() | unused_short_forms()
    return {kind: sorted(found[kind]) for kind in KINDS}


def full_names(source: str) -> list[str]:
    """The metrics that keep their full name although they have a short form (`keepsFullName`)."""
    match = re.search(r"keepsFullName: Set<MetricKind> = \[([^\]]*)\]", source)
    if not match:
        raise SystemExit("heading-keys: keepsFullName not found in MetricKindDescriptor+ShortTitle.swift")
    return re.findall(r"\.(\w+)", match.group(1))


def unused_short_forms() -> set[str]:
    """Short form keys of the metrics that keep their full name: they head nothing."""
    path = os.path.join(SOURCES, "Models", "MetricKindDescriptor+ShortTitle.swift")
    with open(path, encoding="utf-8") as handle:
        source = handle.read()
    pairs = dict(re.findall(r'\.(\w+): LocalizedStringResource\(\s*"(measurements\.shortType\w+)"', source))
    return {pairs[kind] for kind in full_names(source)}


def shortened_titles() -> set[str]:
    """Title keys of the metrics with a shared short form: the short form heads their page."""
    models = os.path.join(SOURCES, "Models")
    with open(os.path.join(models, "MetricKindDescriptor+ShortTitle.swift"), encoding="utf-8") as handle:
        source = handle.read()
    short_kinds = set(re.findall(r"\.(\w+): LocalizedStringResource\(\s*\"measurements\.shortType", source))
    short_kinds -= set(full_names(source))
    titles = set()
    for name in os.listdir(models):
        if name.startswith("MetricKindDescriptor") and name.endswith(".swift"):
            with open(os.path.join(models, name), encoding="utf-8") as handle:
                text = handle.read()
            for match in re.finditer(r"kind: \.(\w+),(?:(?!kind: \.).)*?\btitle: LocalizedStringResource\(\s*" + LITERAL, text, re.S):
                if match.group(1) in short_kinds:
                    titles.add(match.group(2))
    return titles


def self_test() -> int:
    keys = {"a.title", "Vitals", "b.nav", "c.card", "Metric", "d.root"}
    text = '''
        HLTabHeader(
            "a.title", actions: x)
        HLSectionHeader("Vitals", rank: .area)
        .navigationTitle(Text("b.nav"))
        Text("c.card")
            .hlText(.cardTitle)
        title: LocalizedStringResource("Metric", comment: "x"),
        .hlSectionRootTitle(Text("d.root"))
        HLSectionHeader("not.in.catalog")
        #Preview { HLSectionHeader("Vitals") }
    '''
    got = scan_text(text, keys)
    want = {"tabTitle": {"a.title", "Metric", "d.root"}, "areaHeader": {"Vitals"}, "navTitle": {"b.nav"}, "cardTitle": {"c.card"}}
    if got != want:
        print(f"heading-keys self-test: FAILED, got {got}", file=sys.stderr)
        return 1
    print("heading-keys self-test: OK")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--write", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        return self_test()

    catalog, _ = read_catalog(CATALOG)
    code = scan(set(catalog["strings"]))
    with open(LIST, encoding="utf-8") as handle:
        listed = json.load(handle)

    if args.write:
        listed["headings"] = code
        with open(LIST, "w", encoding="utf-8") as handle:
            json.dump(listed, handle, indent=2, ensure_ascii=False)
            handle.write("\n")
        print(f"heading-keys: wrote {sum(len(v) for v in code.values())} headings")
        return 0

    problems = []
    for kind in KINDS:
        have = set(listed["headings"].get(kind, []))
        for key in sorted(set(code[kind]) - have):
            problems.append(f"{kind} `{key}` is a heading in the code but not in HeadingKeys.json")
        for key in sorted(have - set(code[kind])):
            problems.append(f"{kind} `{key}` is listed but no longer a heading in the code")
    for accepted in listed.get("accepted", []):
        if accepted["key"] not in listed["headings"].get(accepted["kind"], []):
            problems.append(f"accepted cut `{accepted['key']}` ({accepted['kind']}) is not a listed heading")
    for problem in problems:
        print(f"  {problem}", file=sys.stderr)
    if problems:
        print("heading-keys: list out of date; run scripts/l10n/heading-keys.py --write", file=sys.stderr)
        return 1
    print(f"heading-keys: OK, {sum(len(v) for v in code.values())} headings listed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
