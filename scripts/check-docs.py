#!/usr/bin/env python3
"""Checks the documentation of the repository, without a network.

Every Markdown file at the root, under docs/ and under .github/ is read:

* a relative link or image (Markdown or HTML, `srcset` included) points at a
  file that is tracked by git, and an `#anchor` at a heading that exists;
* no path of somebody's own machine and no leftover conflict marker.

Every image and video under docs/ is what its extension says and stays within
the size limit; an empty or damaged file fails.

The `build-test` check runs this on every pull request; for a change that
touches documentation only it is the part that decides.

    python3 scripts/check-docs.py              # check this repository
    python3 scripts/check-docs.py DIR          # check another git checkout
    python3 scripts/check-docs.py --self-test  # prove each rule bites
"""

import os
import re
import subprocess
import sys
import tempfile
from urllib.parse import unquote

# GitHub refuses files over 100 MB. The intro video is about 25 MB.
MAX_BYTES = {".mp4": 40_000_000}
MAX_IMAGE_BYTES = 5_000_000
MAGIC = {
    ".png": lambda head: head.startswith(b"\x89PNG\r\n\x1a\n"),
    ".jpg": lambda head: head.startswith(b"\xff\xd8\xff"),
    ".jpeg": lambda head: head.startswith(b"\xff\xd8\xff"),
    ".gif": lambda head: head.startswith((b"GIF87a", b"GIF89a")),
    ".webp": lambda head: head[:4] == b"RIFF" and head[8:12] == b"WEBP",
    ".svg": lambda head: b"<svg" in head or head.lstrip().startswith(b"<?xml"),
    ".mp4": lambda head: head[4:8] == b"ftyp",
}
INLINE = re.compile(r"!?\[(?:[^\[\]]|\[[^\]]*\]|!\[[^\]]*\]\([^)]*\))*\]\(\s*<?([^)\s>]+)>?(?:\s+[\"'(][^)]*)?\)")
REFERENCE = re.compile(r"^\s{0,3}\[[^\]^][^\]]*\]:\s*<?([^\s>]+)>?", re.M)
ATTRIBUTE = re.compile(r"\b(?:href|src|srcset)\s*=\s*\"([^\"]+)\"", re.I)
HEADING = re.compile(r"^\s{0,3}#{1,6}\s+(.*?)\s*#*\s*$")
HTML_HEADING = re.compile(r"<h[1-6][^>]*>(.*?)</h[1-6]>", re.I | re.S)
HTML_ID = re.compile(r"\b(?:id|name)\s*=\s*\"([^\"]+)\"", re.I)
FENCE = re.compile(r"^\s*(`{3,}|~{3,})")
LOCAL_PATH = re.compile(r"(?<![\w.])/(?:Users|home)/(?!runner/)[A-Za-z0-9._-]+/|(?<![\w.])/Volumes/[A-Za-z0-9]")
CONFLICT = re.compile(r"^(?:<{7} |>{7} |={7}$)")


def tracked(root):
    out = subprocess.run(["git", "-C", root, "ls-files", "-z"], check=True, capture_output=True).stdout
    return [name for name in out.decode("utf-8").split("\0") if name]


def is_page(name):
    if not name.endswith(".md"):
        return False
    return "/" not in name or name.startswith(("docs/", ".github/"))


def without_code(text):
    """The text with fenced blocks and code spans blanked, line count kept."""
    lines, fence = [], None
    for line in text.split("\n"):
        mark = FENCE.match(line)
        if fence is None and mark:
            fence = mark.group(1)[0] * 3
            lines.append("")
        elif fence is not None:
            if mark and line.strip().startswith(fence):
                fence = None
            lines.append("")
        else:
            lines.append(re.sub(r"(`+)(?!`).*?(?<!`)\1(?!`)", "", line))
    return "\n".join(lines)


def slug(heading):
    heading = re.sub(r"<[^>]+>", "", heading)
    heading = re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", heading)
    heading = heading.replace("`", "").replace("*", "").strip().lower()
    return re.sub(r"[^\w\- ]", "", heading).replace(" ", "-")


def anchors(text):
    found, counts, fence = set(HTML_ID.findall(text)), {}, None
    headings = []
    for line in text.split("\n"):
        mark = FENCE.match(line)
        if mark:
            if fence is None:
                fence = mark.group(1)[0] * 3
            elif line.strip().startswith(fence):
                fence = None
            continue
        if fence is None and HEADING.match(line):
            headings.append(HEADING.match(line).group(1))
    headings += HTML_HEADING.findall(text)
    for heading in headings:
        name = slug(heading)
        number = counts.get(name, 0)
        counts[name] = number + 1
        found.add(name if number == 0 else f"{name}-{number}")
    return found


def targets(text):
    for pattern in (INLINE, REFERENCE, ATTRIBUTE):
        for match in pattern.finditer(text):
            line = text.count("\n", 0, match.start()) + 1
            value = match.group(1)
            if pattern is ATTRIBUTE and match.group(0).lower().startswith("srcset"):
                for part in value.split(","):
                    if part.split():
                        yield line, part.split()[0]
            else:
                yield line, value
    # An image inside a link: the outer match swallows it.
    for match in re.finditer(r"!\[[^\]]*\]\(\s*<?([^)\s>]+)", text):
        yield text.count("\n", 0, match.start()) + 1, match.group(1)


def check(root):
    names = tracked(root)
    files = set(names)
    folders = {os.path.dirname(name) for name in names}
    for folder in list(folders):
        while folder:
            folder = os.path.dirname(folder)
            folders.add(folder)
    findings, links, pages = set(), 0, [name for name in names if is_page(name)]
    texts = {}
    for page in pages:
        with open(os.path.join(root, page), encoding="utf-8") as handle:
            texts[page] = handle.read()
    for page in pages:
        for number, line in enumerate(texts[page].split("\n"), 1):
            if CONFLICT.match(line):
                findings.add(f"{page}:{number}: leftover conflict marker")
            if LOCAL_PATH.search(line):
                findings.add(f"{page}:{number}: path of a local machine")
        for number, target in targets(without_code(texts[page])):
            if re.match(r"[a-z][a-z0-9+.-]*:", target, re.I) or target.startswith("//"):
                continue
            links += 1
            path, _, anchor = target.partition("#")
            path = unquote(path.split("?")[0])
            if path.startswith("/"):
                wanted = path.lstrip("/")
            elif path:
                wanted = os.path.normpath(os.path.join(os.path.dirname(page), path))
            else:
                wanted = page
            wanted = "" if wanted == "." else wanted.rstrip("/")
            if wanted.startswith(".."):
                # ../../issues and the like: pages of the repository on GitHub.
                continue
            if wanted not in files and wanted not in folders:
                findings.add(f"{page}:{number}: {target} does not exist")
            elif anchor and wanted in texts and unquote(anchor).lower() not in anchors(texts[wanted]):
                findings.add(f"{page}:{number}: {target} has no such heading")
    media = 0
    for name in names:
        extension = os.path.splitext(name)[1].lower()
        if not name.startswith("docs/") or extension not in MAGIC:
            continue
        media += 1
        path = os.path.join(root, name)
        if os.path.islink(path):
            findings.add(f"{name}: a link, not a file")
            continue
        size, limit = os.path.getsize(path), MAX_BYTES.get(extension, MAX_IMAGE_BYTES)
        if size > limit:
            findings.add(f"{name}: {size} bytes, the limit is {limit}")
        with open(path, "rb") as handle:
            if not MAGIC[extension](handle.read(512)):
                findings.add(f"{name}: not a {extension[1:]} file")
    return sorted(findings), len(pages), links, media


def self_test():
    png = b"\x89PNG\r\n\x1a\n" + b"0" * 32
    good = {
        "README.md": b"# Title\n\n<a href=\"docs/a.png\"><img src=\"docs/a.png\" /></a>\n"
        b"[guide](docs/guide.md#two-words) [self](#title) [web](https://example.org/x)\n"
        b"`[code](gone.md)`\n\n```\n[fenced](gone.md)\n```\n",
        "docs/guide.md": b"# Guide\n\n## Two words\n\n[back](../README.md) [folder](../docs)\n",
        "docs/a.png": png,
    }
    cases = [
        ("the clean fixture", {}, None),
        ("a missing page", {"docs/guide.md": b"## Two words\n[x](gone.md)\n"}, "gone.md does not exist"),
        ("a missing image in HTML", {"README.md": b"<img src=\"docs/b.png\" />\n"}, "docs/b.png does not exist"),
        ("a missing srcset image", {"README.md": b"<source srcset=\"docs/b.png 2x\" />\n"}, "docs/b.png does not exist"),
        ("a missing image inside a link", {"README.md": b"[![x](docs/b.png)](https://example.org)\n"}, "docs/b.png does not exist"),
        ("a missing heading", {"docs/guide.md": b"# Guide\n"}, "no such heading"),
        ("a local path", {"docs/guide.md": b"## Two words\nsee /Users/someone/notes\n"}, "path of a local machine"),
        ("a conflict marker", {"docs/guide.md": b"## Two words\n<<<<<<< HEAD\n"}, "conflict marker"),
        ("a text file named .png", {"docs/a.png": b"<html>"}, "not a png file"),
        ("an empty video", {"docs/v.mp4": b""}, "not a mp4 file"),
        ("an oversized image", {"docs/a.png": png + b"0" * MAX_IMAGE_BYTES}, "the limit is"),
    ]
    failures = 0
    for label, change, wanted in cases:
        with tempfile.TemporaryDirectory(prefix="check-docs-") as root:
            for name, data in {**good, **change}.items():
                path = os.path.join(root, name)
                os.makedirs(os.path.dirname(path), exist_ok=True)
                with open(path, "wb") as handle:
                    handle.write(data)
            subprocess.run(["git", "-C", root, "init", "-q"], check=True)
            subprocess.run(["git", "-C", root, "add", "-A"], check=True)
            findings = check(root)[0]
        passed = not findings if wanted is None else any(wanted in finding for finding in findings)
        if passed:
            print(f"  ok   {label}")
        else:
            failures += 1
            print(f"  FAIL {label}: {findings}", file=sys.stderr)
    if failures:
        sys.exit(f"check-docs self-test: FAIL ({failures})")
    print("check-docs self-test: PASS")


def main():
    arguments = sys.argv[1:]
    if arguments == ["--self-test"]:
        self_test()
        return
    if len(arguments) > 1 or (arguments and arguments[0].startswith("-")):
        sys.exit("usage: check-docs.py [DIR|--self-test]")
    root = arguments[0] if arguments else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    findings, pages, links, media = check(root)
    for finding in findings:
        print(f"check-docs: FAIL: {finding}", file=sys.stderr)
    if findings:
        sys.exit(1)
    print(f"check-docs: PASS ({pages} pages, {links} internal links, {media} media files)")


if __name__ == "__main__":
    main()
