#!/usr/bin/env python3
"""Give every gap of a `pending` language its English placeholder.

A language ships in CFBundleLocalizations while it is still `pending`
(scripts/l10n/languages.json). A key without a value in it would show the raw
key on screen (`settings.foo.title`): the bundle looks the key up in that
language's table and does not fall back to English. This fills each such gap
in all five catalogs with the source-language block, every leaf in state
`needs_review`, so the screen reads English until the translation pass
replaces it. check-catalog-format.py counts the placeholders and fails on any
left in a `required` language. Keys under a prefix in
placeholder-exemptions.json are left alone.

Idempotent: a second run changes nothing. Run it after merging a branch that
added keys without the pending languages (scripts/xcstrings-add.py fills them
itself).

Usage:
  python3 scripts/l10n/fill-placeholders.py
  python3 scripts/l10n/fill-placeholders.py --self-test
"""
from __future__ import annotations

import argparse
import os
import sys
import tempfile

sys.dont_write_bytecode = True  # no __pycache__ in the checkout
import l10n_common as common  # noqa: E402


def fill(root: str, langs: common.Languages, exemptions: list[str], catalogs: list[str]) -> dict[str, int]:
    totals = {lang: 0 for lang in langs.pending}
    for relative in catalogs:
        path = os.path.join(root, relative)
        catalog, separator = common.read_catalog(path)
        filled = common.fill_placeholders(catalog, langs, exemptions)
        if any(filled.values()):
            common.write_catalog(path, catalog, separator)
        for lang, keys in filled.items():
            totals[lang] += len(keys)
    return totals


def self_test() -> int:
    langs = common.Languages("en", {"de": "required", "en": "required", "nl": "pending", "zh-Hans": "pending"})
    catalog = {
        "sourceLanguage": "en",
        "strings": {
            "a.title": {"localizations": {"de": {"stringUnit": {"state": "translated", "value": "Titel"}},
                                          "en": {"stringUnit": {"state": "translated", "value": "Title"}}}},
            "%lld days": {"localizations": {"en": {"variations": {"plural": {
                "one": {"stringUnit": {"state": "translated", "value": "%lld day"}},
                "other": {"stringUnit": {"state": "translated", "value": "%lld days"}}}}}}},
            "entries, %2$lld": {"localizations": {"en": {
                "variations": {"plural": {"one": {"stringUnit": {"state": "translated", "value": "%1$@, %2$lld entry"}},
                                          "other": {"stringUnit": {"state": "translated", "value": "%1$@, %2$lld entries"}}}},
                "substitutions": {"entries": {"variations": {"plural": {
                    "one": {"stringUnit": {"state": "translated", "value": "%2$lld entry"}},
                    "other": {"stringUnit": {"state": "translated", "value": "%2$lld entries"}}}}}}}}},
            "done.title": {"localizations": {"en": {"stringUnit": {"state": "translated", "value": "Done"}},
                                             "nl": {"stringUnit": {"state": "translated", "value": "Klaar"}}}},
            "skip.me": {"localizations": {"en": {"stringUnit": {"state": "translated", "value": "Skip"}}}},
        },
    }
    failures = []
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "Localizable.xcstrings")
        common.write_catalog(path, catalog, ": ")
        first = fill(tmp, langs, ["skip."], ["Localizable.xcstrings"])
        after_first = open(path, encoding="utf-8").read()
        second = fill(tmp, langs, ["skip."], ["Localizable.xcstrings"])
        result, _ = common.read_catalog(path)
        strings = result["strings"]
        if first != {"nl": 3, "zh-Hans": 4}:
            failures.append(f"first run filled {first}, expected 3 nl and 4 zh-Hans")
        if second != {"nl": 0, "zh-Hans": 0} or open(path, encoding="utf-8").read() != after_first:
            failures.append("second run was not a no-op")
        nl = strings["a.title"]["localizations"].get("nl", {})
        if nl.get("stringUnit") != {"state": "needs_review", "value": "Title"}:
            failures.append(f"a.title nl is {nl}")
        if not common.is_placeholder(strings["%lld days"]["localizations"]["nl"], strings["%lld days"]["localizations"]["en"], "nl"):
            failures.append("plural placeholder not recognised")
        if strings["done.title"]["localizations"]["nl"]["stringUnit"]["value"] != "Klaar":
            failures.append("an existing nl value was touched")
        if "nl" in strings["skip.me"]["localizations"]:
            failures.append("an exempt key was filled")
        if "de" in strings["%lld days"]["localizations"]:
            failures.append("a required language was filled")

        # Dutch carries `one` and `other`, so its placeholder is the English
        # block unchanged; Chinese carries `other` alone, so the placeholder
        # must arrive in that shape or the format gate rejects the language it
        # was just filled for.
        dutch_plural = strings["%lld days"]["localizations"]["nl"]["variations"]["plural"]
        if set(dutch_plural) != {"one", "other"}:
            failures.append(f"nl plural categories are {sorted(dutch_plural)}")
        chinese = strings["%lld days"]["localizations"]["zh-Hans"]["variations"]["plural"]
        if set(chinese) != {"other"}:
            failures.append(f"zh-Hans plural categories are {sorted(chinese)}")
        chinese_other = chinese["other"]["stringUnit"]
        if chinese_other.get("value") != "%lld days" or chinese_other.get("state") != "needs_review":
            failures.append(f"zh-Hans plural value is {chinese_other}")
        if not common.is_placeholder(strings["%lld days"]["localizations"]["zh-Hans"],
                                     strings["%lld days"]["localizations"]["en"], "zh-Hans"):
            failures.append("collapsed plural placeholder not recognised")
        if common.is_placeholder(strings["%lld days"]["localizations"]["zh-Hans"],
                                 strings["%lld days"]["localizations"]["en"]):
            failures.append("a collapsed placeholder passed without its language")
        # A plural nested under `substitutions` is a plural axis too.
        nested = strings["entries, %2$lld"]["localizations"]["zh-Hans"]["substitutions"]["entries"]
        if set(nested["variations"]["plural"]) != {"other"}:
            failures.append(f"zh-Hans substituted plural categories are {sorted(nested['variations']['plural'])}")
        if set(strings["entries, %2$lld"]["localizations"]["zh-Hans"]["variations"]["plural"]) != {"other"}:
            failures.append("zh-Hans outer plural kept an English-only category")
    for failure in failures:
        print(f"  FAIL {failure}")
    print(f"fill-placeholders self-test: {'PASS' if not failures else 'FAIL'}")
    return 1 if failures else 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    langs = common.load_languages()
    totals = fill(common.REPO_ROOT, langs, common.load_placeholder_exemptions(), common.CATALOGS)
    print("fill-placeholders: " + ", ".join(f"{count} `{lang}` placeholder(s) added" for lang, count in totals.items()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
