#!/usr/bin/env python3
"""Plain words (#358): no technical terms in texts everybody sees.

Reads the string literals of the Swift files under the areas of
`plain-words.json`, looks up those that are keys of the catalog and fails when
the German or English text holds a word of the list. Technical words may stay
in Settings and in the diagnostics; those files are not in the areas or are
listed under `technicalFiles`. A single text that needs its word stands under
`allowed` with the words and the reason.

    python3 scripts/check-plain-words.py            # check, exit 1 on a find
    python3 scripts/check-plain-words.py --list     # every find, exit 0
    python3 scripts/check-plain-words.py --self-test
"""

from __future__ import annotations

import fnmatch
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CONFIG = ROOT / "scripts" / "plain-words.json"
CATALOG = ROOT / "HealthLog" / "Resources" / "Localizable.xcstrings"
LANGUAGES = ("de", "en")

BLOCK = re.compile(r'"""(.*?)"""', re.S)
LINE = re.compile(r'"((?:\\\((?:[^()"]|\((?:[^()"]|\([^()"]*\))*\)|"[^"\n]*")*\)|\\[^(]|[^"\\\n])*)"')
INTERPOLATION = re.compile(r'\\\((?:[^()"]|\((?:[^()"]|\([^()"]*\))*\)|"[^"\n]*")*\)')
SPECIFIER = r"%(?:\d+\$)?(?:@|l*[duf]|\.\d+f)"


def literals(source: str) -> set[str]:
    """Every string literal of a file, comments left out."""
    source = "\n".join(line for line in source.split("\n") if not line.lstrip().startswith("//"))
    found: set[str] = set()

    def block(match: re.Match[str]) -> str:
        text = re.sub(r"\\\n[ \t]*", "", match.group(1).strip("\n"))
        found.add("\n".join(line.strip() for line in text.split("\n")).strip())
        return ""

    source = BLOCK.sub(block, source)
    found.update(match.group(1) for match in LINE.finditer(source))
    return {text.replace("\\n", "\n").replace('\\"', '"') for text in found if text}


def keys_of(texts: set[str], catalog: dict, by_shape: dict[str, list[str]]) -> set[str]:
    keys: set[str] = set()
    for text in texts:
        if text in catalog:
            keys.add(text)
        elif "\\(" in text:
            keys.update(by_shape.get(INTERPOLATION.sub("\0", text), []))
    return keys


def values(entry: dict, language: str, key: str) -> list[str]:
    found: list[str] = []

    def walk(node: object) -> None:
        if isinstance(node, dict):
            if isinstance(node.get("value"), str) and "state" in node:
                found.append(node["value"])
            else:
                for child in node.values():
                    walk(child)

    walk(entry.get("localizations", {}).get(language, {}))
    return found or ([key] if language == "en" else [])


def finds(config: dict, catalog: dict, files: dict[str, str]) -> list[tuple[str, str, str, str]]:
    word = re.compile("|".join(f"(?:{pattern})" for pattern in config["words"]), re.I)
    by_shape: dict[str, list[str]] = {}
    for key in catalog:
        shape = re.sub(SPECIFIER, "\0", key)
        if shape != key:
            by_shape.setdefault(shape, []).append(key)
    result: dict[str, tuple[str, str, str, str]] = {}
    for path, source in sorted(files.items()):
        for key in keys_of(literals(source), catalog, by_shape):
            allowed = {term.lower() for term in config["allowed"].get(key, {}).get("words", [])}
            for pattern, entry in config.get("allowedIn", {}).items():
                if fnmatch.fnmatch(path, pattern):
                    allowed |= {term.lower() for term in entry["words"]}
            for language in LANGUAGES:
                for text in values(catalog[key], language, key):
                    for match in word.finditer(text):
                        if not any(match.group(0).lower().startswith(term) for term in allowed):
                            result.setdefault(f"{key}|{language}", (path, key, match.group(0), text))
    return list(result.values())


def swift_files(config: dict) -> dict[str, str]:
    files: dict[str, str] = {}
    for area in config["areas"]:
        path = ROOT / area
        if not path.exists():
            sys.exit(f"check-plain-words: area {area} does not exist")
        for file in [path] if path.is_file() else sorted(path.rglob("*.swift")):
            name = file.relative_to(ROOT).as_posix()
            if not any(fnmatch.fnmatch(name, pattern) for pattern in config["technicalFiles"]):
                files[name] = file.read_text(encoding="utf-8")
    return files


def selftest() -> None:
    catalog = {
        "a.title": {"localizations": {"de": {"stringUnit": {"state": "translated", "value": "Der Server antwortet nicht"}}}},
        "b %@": {"localizations": {"de": {"stringUnit": {"state": "translated", "value": "Seit %@ ist der Sync aus"}}}},
        "c": {"localizations": {"de": {"stringUnit": {"state": "translated", "value": "Observer"}}}},
    }
    config = {"words": [r"\bserver", r"\bsync"], "allowed": {}}
    source = 'Text("a.title"); Text("b \\(date.formatted(.dateTime))"); Text("c")\n// "d"'
    assert {find[1] for find in finds(config, catalog, {"x.swift": source})} == {"a.title", "b %@"}
    config["allowed"] = {"a.title": {"words": ["Server"], "reason": "test"}}
    assert {find[1] for find in finds(config, catalog, {"x.swift": source})} == {"b %@"}
    print("check-plain-words: selftest PASS")


def main() -> int:
    if "--self-test" in sys.argv:
        selftest()
        return 0
    config = json.loads(CONFIG.read_text(encoding="utf-8"))
    catalog = json.loads(CATALOG.read_text(encoding="utf-8"))["strings"]
    files = swift_files(config)
    found = finds(config, catalog, files)
    for path, key, term, text in found:
        print(f"{path}: \"{term}\" in {key!r}: {text}")
    stale = sorted(key for key in config["allowed"] if key not in catalog)
    for key in stale:
        print(f"plain-words.json allows {key!r}, which the catalog no longer has")
    if "--list" in sys.argv:
        return 0
    if found or stale:
        print(f"check-plain-words: FAIL, {len(found)} text(s) with a technical term. Say what happened and what to do.")
        return 1
    print(f"check-plain-words: PASS ({len(files)} files)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
