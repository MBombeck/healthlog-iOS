#!/usr/bin/env python3
"""The web glossary, held against the app catalogs.

The server team keeps one term per concept per locale in
`src/lib/i18n/glossary.json` of the web repository. `web-glossary.json` next
to this script is a byte-identical copy of it; the app follows it in every
language it ships (languages.json) that the glossary also covers.

Two checks:

  * Copy (`--copy`, or by default when the web checkout is present): the copy
    still equals the glossary at the web ref. The web repository is looked up
    at $HL_WEB_REPO (default ~/Projects/HealthLog), the ref at $HL_WEB_GLOSSARY_REF
    (default release 1.50.0: its branch, or its tag once the branch is gone).
    Without a checkout the check is skipped, so CI without the web repository
    stays green. A checkout without the ref fails: the branch of a finished
    release is deleted, and for weeks this check compared nothing and said so
    in one line nobody read. `--update` rewrites the copy.
  * Catalogs (always): no app value uses a retired synonym (`forbidden`, with
    `keys` read as a key prefix, as on the web), and every anchor key carries
    its concept's term. Anchors are the web's own keys where the app shares
    them plus the app keys listed under `webGlossary.anchors` in
    HealthLogTests/Resources/ParityGlossary.json. Exceptions live there too
    (`webGlossary.allow`, `webGlossary.skipKeyPrefixes`), each with a reason;
    an exception that no longer matches anything fails, so the list cannot
    outlive its cause.

The same rules run in GlossaryGuardTests (Swift) on every test pass; this
script is the quick local and pre-commit form.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys

from l10n_common import L10N_DIR, REPO_ROOT, leaves, load_languages, read_catalog

COPY = os.path.join(L10N_DIR, "web-glossary.json")
PARITY = os.path.join(REPO_ROOT, "HealthLogTests", "Resources", "ParityGlossary.json")
WEB_PATH = "src/lib/i18n/glossary.json"
WEB_RELEASE = "1.50.0"


def forbidden_pattern(entry) -> tuple[re.Pattern, dict]:
    """Start of a word, like the web guard; `wholeWord` pins the end too."""
    if isinstance(entry, str):
        entry = {"text": entry}
    body = re.escape(entry["text"]).replace(r"\ ", r"\s+")
    tail = r"(?![^\W_])" if entry.get("wholeWord") else ""
    flags = 0 if entry.get("caseSensitive") else re.IGNORECASE
    return re.compile(r"(?<![^\W_])" + body + tail, flags), entry


def same_term(have: str, want: str) -> bool:
    return have.casefold() == want.casefold()


def check_copy(update: bool) -> list[str]:
    repo = os.path.expanduser(os.environ.get("HL_WEB_REPO", "~/Projects/HealthLog"))
    wanted = os.environ.get("HL_WEB_GLOSSARY_REF")
    if not os.path.isdir(os.path.join(repo, ".git")):
        print(f"web glossary copy: skipped, no web checkout at {repo}")
        return []
    for ref in [wanted] if wanted else [f"origin/release/v{WEB_RELEASE}", f"v{WEB_RELEASE}"]:
        shown = subprocess.run(
            ["git", "-C", repo, "show", f"{ref}:{WEB_PATH}"], capture_output=True, text=True
        )
        if shown.returncode == 0:
            break
    else:
        return [f"{ref}:{WEB_PATH} not found in {repo}; fetch, or name the current ref in HL_WEB_GLOSSARY_REF"]
    with open(COPY, encoding="utf-8") as handle:
        ours = handle.read()
    if ours == shown.stdout:
        print(f"web glossary copy: equal to {ref}")
        return []
    if update:
        with open(COPY, "w", encoding="utf-8") as handle:
            handle.write(shown.stdout)
        print(f"web glossary copy: updated from {ref}, now re-run without --update")
        return []
    return [f"web-glossary.json differs from {repo} {ref}:{WEB_PATH}; run with --update and align the catalogs"]


def check_catalogs() -> list[str]:
    with open(COPY, encoding="utf-8") as handle:
        glossary = json.load(handle)
    with open(PARITY, encoding="utf-8") as handle:
        rules = json.load(handle)["webGlossary"]
    languages = [lang for lang in load_languages().all if lang in glossary["locales"]]
    concepts = {concept["id"]: concept for concept in glossary["concepts"]}
    skip_prefixes = tuple(item["prefix"] for item in rules["skipKeyPrefixes"])
    allow = [(a["locale"], a["key"], a["text"]) for a in glossary["allow"] + rules["allow"]]
    used_allow: set[tuple[str, str, str]] = set()
    used_skip: set[str] = set()

    patterns = []
    for concept in glossary["concepts"]:
        for lang in languages:
            for entry in concept["forbidden"].get(lang, []):
                patterns.append((concept["id"], lang, *forbidden_pattern(entry)))
    for lang, spelling in glossary.get("spelling", {}).items():
        if lang in languages:
            for entry in spelling["forbidden"]:
                patterns.append(("spelling", lang, *forbidden_pattern(entry)))

    errors: list[str] = []
    catalogs = {}
    for rel in rules["catalogs"]:
        catalogs[rel], _ = read_catalog(os.path.join(REPO_ROOT, rel))

    for rel, catalog in catalogs.items():
        for key, entry in catalog["strings"].items():
            locs = entry.get("localizations") or {}
            for lang in languages:
                block = locs.get(lang)
                if not block:
                    continue
                for path, unit in leaves(block):
                    value = unit.get("value") or ""
                    for concept_id, plang, pattern, spec in patterns:
                        if plang != lang or (spec.get("keys") and not key.startswith(spec["keys"])):
                            continue
                        if not pattern.search(value):
                            continue
                        prefix = next((p for p in skip_prefixes if key.startswith(p)), None)
                        if prefix:
                            used_skip.add(prefix)
                            continue
                        hit = (lang, key, spec["text"])
                        if hit in allow:
                            used_allow.add(hit)
                            continue
                        errors.append(f"{rel} {key}{path} [{lang}] uses retired '{spec['text']}' ({concept_id}): {value[:90]}")

    anchors = [dict(a, concept=c["id"]) for c in glossary["concepts"] for a in c["anchors"]]
    anchors += rules["anchors"]
    seen_app_anchor = set()
    for anchor in anchors:
        concept = concepts[anchor["concept"]]
        for rel, catalog in catalogs.items():
            entry = catalog["strings"].get(anchor["key"])
            if entry is None:
                continue
            seen_app_anchor.add(anchor["key"])
            locs = entry.get("localizations") or {}
            for lang in languages:
                terms = concept["terms"][lang]
                # A language without a short form carries the full name, as on the web.
                want = terms.get(anchor["form"]) or (terms.get("name") if anchor["form"] == "short" else None)
                # The app shows no en dash (check-visible-punctuation); a glossary
                # range like "Pain (0–10)" reads "Pain (0-10)" in the app, the
                # server's decision (#204). A no-op once the glossary says "-".
                want = want.replace("\u2013", "-") if want else want
                have = ((locs.get(lang) or {}).get("stringUnit") or {}).get("value")
                if lang == catalog.get("sourceLanguage") and have is None:
                    have = anchor["key"]
                if not want or have is None:
                    continue
                ok = same_term(have, want) if anchor["match"] == "exact" else want.casefold() in have.casefold()
                if not ok:
                    errors.append(f"{rel} {anchor['key']} [{lang}] should carry '{want}' ({concept['id']}.{anchor['form']}), has '{have}'")
    for anchor in rules["anchors"]:
        if anchor["key"] not in seen_app_anchor:
            errors.append(f"app anchor {anchor['key']} ({anchor['concept']}) is in no catalog")
    for a in rules["allow"]:
        if (a["locale"], a["key"], a["text"]) not in used_allow:
            errors.append(f"allow entry {a['locale']} {a['key']} '{a['text']}' matches nothing any more")
    for item in rules["skipKeyPrefixes"]:
        if item["prefix"] not in used_skip:
            errors.append(f"skipKeyPrefixes entry {item['prefix']} matches nothing any more")
    print(f"web glossary: {len(glossary['concepts'])} concepts, {len(anchors)} anchors, languages {', '.join(languages)}")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--update", action="store_true", help="rewrite web-glossary.json from the web ref")
    parser.add_argument("--no-copy", action="store_true", help="skip the comparison with the web checkout")
    args = parser.parse_args()
    errors = [] if args.no_copy else check_copy(args.update)
    errors += check_catalogs()
    for error in errors:
        print(f"error: {error}", file=sys.stderr)
    print("web glossary: " + ("FAIL" if errors else "OK"))
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
