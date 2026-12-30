#!/usr/bin/env python3
"""The award matrix: twelve screens on nine surfaces, checked and laid out.

    award-matrix.py list
    award-matrix.py run   --out DIR --suffix SUFFIX [--surface D4 ...] [--base]
    award-matrix.py check --out DIR
    award-matrix.py fold  --out DIR
    award-matrix.py sheet --out DIR [--before DIR]
    award-matrix.py --self-test

`run` photographs (#350): for each surface it finds the simulator, sets a
clean status bar and hands scripts/award-matrix-subset.txt to
scripts/run-sweep-subset.sh. Run `build-for-testing` through the gate with the
same suffix first. `--base` leaves out the language, dark, full and text size
runs. simctl cannot fold the Duo or put an iPad into windowed apps, so the run
says what to press in Xcode's Device Hub and waits for it; the cases fail when
the window never gets there. Pictures land in
DIR/<surface>/<screen>-<language>-<mode>.png, each with its element tree and
the fold beside it; DIR/runs.json remembers which runs were asked for. P1 is the
iPhone 17, whose screen has the size of the 17 Pro's.

`check` reads the trees and names what breaks the criteria a frame can answer:
gaps in a tile row, edges that do not line up, tiles of unequal height, buttons
over 320 pt, a swipe row cut off beside free space, a hero over 320 pt on the
folded Duo, a dash where a value should be, and a tile in the fold. Margins,
chart heights, equal blocks across pages and the menu bar are left to the eye
and to the contact sheets. It also names what it could not check: a picture that
is missing, has no tree or shows no tile where tiles belong, and a picture of
the open Duo without a measured fold.

`fold` is the probe of #351 on its own: which tiles of the open Duo lie in
the fold and how wide the gutter there is. It answers whether the design system
needs a wider gutter, from the book pose with a measured fold and tiles on
screen and from nothing else. A card alone in its row that runs across the fold
is named apart, for no gutter helps it.

`sheet` lays one contact sheet per surface, with --before each picture beside
the one of the same name in an earlier matrix. Needs ImageMagick (`magick`).

`check` and `fold` end with 1 when they found something and with 2 when they
could not look at all they need, whatever they found besides.
"""

import argparse
import contextlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
from pathlib import Path
from typing import NamedTuple

ROOT = Path(__file__).resolve().parent.parent
# The pictures of one run, as QASweepScreenshotsTest+AwardMatrix.swift names them.
SHOTS = (
    "01-home-top", "01-home-scroll1", "02-insights-top", "02-insights-scroll1",
    "03-blood-pressure-top", "03-blood-pressure-scroll1", "04-sleep-top", "04-sleep-scroll1",
    "05-medications", "05-medications-detail", "06-measurements", "06-measurements-weight",
    "07-labs-type", "07-labs-chronological", "08-visits", "08-visits-detail",
    "09-documents", "09-documents-detail", "10-settings", "10-settings-appearance",
    "11-onboarding-welcome", "11-onboarding-server", "12-capture", "12-capture-measurement",
)
# Where tiles belong: one picture of each group has to show some.
TILED = (SHOTS[0:2], SHOTS[2:4], SHOTS[8:9])
IPHONE, DUO = "iPhone 17", "iPhone Duo (Gate)"
IPAD_MINI, IPAD_13 = "iPad mini (A20 Pro)", "iPad Pro 13-inch (M5)"

# Surface: name, simulator, display tag of the sweep, thin account as the base.
# Order matters for the Duo: folded, opened, then half closed.
SURFACES = {
    "P1": ("iPhone upright", IPHONE, "iphone-portrait", False),
    "D1": ("Duo folded", DUO, "duo-outer-portrait", False),
    "D2": ("Duo open, upright", DUO, "duo-inner-portrait", False),
    "D3": ("Duo open, across", DUO, "duo-inner-landscape", False),
    "D4": ("Duo as a book", DUO, "duo-book-landscape", False),
    "I1": ("iPad mini upright", IPAD_MINI, "ipadmini-portrait", True),
    "I3": ("iPad 13 upright", IPAD_13, "ipad13-portrait", True),
    "I4": ("iPad 13 across", IPAD_13, "ipad13-landscape", True),
    "W1": ("Free window, 620 pt", IPAD_13, "ipad13-window620-landscape", True),
}
# Beside the German light base: surface to (language, dark, full account, AX3).
EXTRA = [(surface, *look) for surface in ("P1", "D2", "I3") for look in (("en", True, False, False), ("nl", False, False, False))]
EXTRA += [(surface, "de", False, False, True) for surface in ("P1", "D2", "I4")]
EXTRA += [("I4", "de", False, True, False)]

ASKS = {
    "fold": "fold the Duo (closed)",
    "open": "open the Duo flat",
    "book": "put the open Duo into the book pose",
    "width": "make the window {} pt wide",
}

# What counts as a tile or a ring, by the identifiers the app gives them. The
# adherence bar inside a medication card carries the card's prefix, but is none.
TILE = re.compile(
    r"^(tile\.[^.]+\.(withChart|noChart)|dashboard\.scores\.[A-Z_]+|dashboard\.morning\.card\..+"
    r"|insights\.scoreCard\.[A-Z_0-9]+|medications\.card\.(?!compliance\.).+)$"
)
HERO = re.compile(r"^dashboard\.(asks|todayHero|scores)$")


# --- what to run --------------------------------------------------------------


def runs(chosen=None, base=False):
    """(surface, language, display tag, file suffix) of every run."""
    looks = [(surface, "de", False, False, False) for surface in SURFACES]
    looks += [] if base else EXTRA
    order = list(SURFACES)
    for surface, language, dark, full, large in sorted(looks, key=lambda look: order.index(look[0])):
        if chosen and surface not in chosen:
            continue
        _, _, display, thin = SURFACES[surface]
        tag = display + ("-thin" if thin and not full else "") + ("-dark" if dark else "") + ("-ax3" if large else "")
        name = f"{language}-{'dark' if dark else 'light'}" + ("-full" if full else "") + ("-ax3" if large else "")
        yield surface, language, tag, name


def shots(name):
    """The pictures of the run `name`. Only Home has a full and a thin account."""
    return SHOTS[:2] if "-full" in name else SHOTS


def lost(folder, name):
    return [shot for shot in shots(name) if not (folder / f"{shot}-{name}.png").exists()]


def asked(out, more=()):
    """The runs asked for in this matrix so far, `more` among them."""
    record = out / "runs.json"
    known = [tuple(run) for run in json.loads(record.read_text())] if record.exists() else []
    if more:
        known = list(dict.fromkeys([*known, *more]))
        out.mkdir(parents=True, exist_ok=True)
        record.write_text(json.dumps(known) + "\n")
    return known


def simulator(name):
    listing = subprocess.run(["xcrun", "simctl", "list", "devices", "available", "-j"], check=True, capture_output=True)
    found = [device["udid"] for devices in json.loads(listing.stdout)["devices"].values() for device in devices if device["name"] == name]
    if len(found) != 1:
        sys.exit(f"award-matrix: {len(found)} simulators are called {name!r}, one is needed (or name it with --udid)")
    return found[0]


def operator(folder, done):
    """Says aloud what the test asks for (`WindowGeometry`)."""
    said = ""
    while not done.wait(0.5):
        try:
            line = (folder / "request").read_text().strip()
        except OSError:
            continue
        words = line.split()
        if line != said and words and words[0] in ASKS:
            print(f"\a>>> Device Hub: {ASKS[words[0]].format(words[1])}", flush=True)
        said = line


def run(options):
    out = Path(options.out).resolve()
    planned = list(runs(options.surface, options.base))
    if options.print:
        return list_runs(planned)
    if options.udid and len({SURFACES[surface][1] for surface, *_ in planned}) != 1:
        sys.exit("award-matrix: --udid needs surfaces of one simulator")
    asked(out, [(surface, name) for surface, _, _, name in planned])
    failed = []
    for surface, language, tag, name in planned:
        udid = options.udid or simulator(SURFACES[surface][1])
        subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], check=True, stdout=subprocess.DEVNULL)
        subprocess.run(
            ["xcrun", "simctl", "status_bar", udid, "override", "--time", "09:41", "--dataNetwork", "wifi", "--wifiMode",
             "active", "--wifiBars", "3", "--cellularMode", "active", "--cellularBars", "4", "--batteryState", "charged",
             "--batteryLevel", "100"],
            check=True,
        )
        raw = out / "_raw" / language
        shutil.rmtree(raw / tag, ignore_errors=True)
        print(f"{surface} {SURFACES[surface][0]}, {name}", flush=True)
        with tempfile.TemporaryDirectory(prefix="award-geometry-") as geometry:
            done = threading.Event()
            watcher = threading.Thread(target=operator, args=(Path(geometry), done))
            watcher.start()
            try:
                status = subprocess.run(
                    [str(ROOT / "scripts/run-sweep-subset.sh"), tag, udid, options.suffix]
                    + (["--limit", "1"] if shots(name) != SHOTS else []),
                    env={
                        **os.environ, "SWEEP_OUT": str(raw), "HL_SWEEP_LANG": language, "HL_SWEEP_RECORD": "1",
                        "SWEEP_SUBSET_FILE": str(ROOT / "scripts/award-matrix-subset.txt"),
                        "TEST_RUNNER_HL_GEOMETRY_DIR": geometry,
                    },
                ).returncode
            finally:
                done.set()
                watcher.join()
        # A failed run still has pictures worth a look.
        collect(raw / tag, out / surface, name)
        notes = out / surface / f"_notes-{name}.txt"
        if notes.exists():
            print(notes.read_text(), end="", flush=True)
        missing = lost(out / surface, name)
        if missing:
            print(f"missing: {', '.join(missing)}", flush=True)
        if status or missing:
            failed.append(f"{surface} {name}")
    if failed:
        sys.exit(f"award-matrix: failed: {', '.join(failed)}")


def collect(raw, target, name):
    """Moves one run's pictures and their records to their place."""
    target.mkdir(parents=True, exist_ok=True)
    for old in target.glob(f"*-{name}.*"):
        old.unlink()
    for picture in sorted(raw.glob("*.png")):
        for ending in (".png", ".tree.json", ".fold.json"):
            source = raw / (picture.stem + ending)
            if source.exists():
                source.rename(target / f"{picture.stem}-{name}{ending}")
    if (raw / "_notes.txt").exists():
        (raw / "_notes.txt").rename(target / f"_notes-{name}.txt")


def list_runs(planned):
    for surface, _, tag, name in planned:
        print(f"{surface}  {SURFACES[surface][0]:<22} {SURFACES[surface][1]:<24} {tag:<34} {name}")
    print(f"{len(planned)} runs, {sum(len(shots(name)) for *_, name in planned)} pictures")


# --- what a tree says ---------------------------------------------------------


class Node:
    def __init__(self, raw, parent=None):
        self.x, self.y, self.width, self.height = raw["frame"]
        self.id, self.type = raw.get("id", ""), raw["type"]
        self.texts = [raw[key] for key in ("label", "value") if key in raw]
        self.parent = parent
        self.children = [Node(child, self) for child in raw.get("children", [])]

    @property
    def right(self):
        return self.x + self.width

    @property
    def bottom(self):
        return self.y + self.height

    def all(self):
        yield self
        for child in self.children:
            yield from child.all()

    def ancestors(self):
        node = self.parent
        while node:
            yield node
            node = node.parent


def tiles(root):
    """The tiles on screen; what lies inside a tile is part of it."""
    found = []
    for node in root.all():
        if not TILE.match(node.id) or node.width <= 0 or node.bottom <= 0 or node.y >= root.height:
            continue
        if not any(TILE.match(other.id) for other in node.ancestors()):
            found.append(node)
    return found


def rows(some):
    """Tiles of one kind that start at one height, from top to bottom."""
    grouped = []
    for tile in sorted(some, key=lambda tile: (tile.y, tile.x)):
        if grouped and abs(grouped[-1][0].y - tile.y) <= 2:
            grouped[-1].append(tile)
        else:
            grouped.append([tile])
    return grouped


def grids(root):
    """Tiles by kind: `tile`, `dashboard.scores`, `insights.scoreCard`, ..."""
    kinds = {}
    for tile in tiles(root):
        kind = tile.id.split(".")[0] if tile.id.startswith("tile.") else ".".join(tile.id.split(".")[:2])
        kinds.setdefault(kind, []).append(tile)
    return {kind: rows(some) for kind, some in kinds.items()}


def check_tree(root):
    """What a frame can say against the criteria of the plan (5.2)."""
    regular = root.width >= 560
    for kind, grid in grids(root).items():
        columns = max(len(row) for row in grid)
        for row in grid[:-1]:
            if columns >= 3 and len(row) < columns:
                yield 1, f"{kind}: a row of {len(row)} above a grid of {columns} columns"
        lefts = {round(min(tile.x for tile in row)) for row in grid if len(row) > 1 or columns == 1}
        if len(lefts) > 1 and max(lefts) - min(lefts) > 1:
            yield 2, f"{kind}: rows start at {sorted(lefts)}"
        for row in grid:
            heights = {round(tile.height) for tile in row}
            if max(heights) - min(heights) > 1:
                yield 8, f"{kind}: heights {sorted(heights)} in one row"
    for node in root.all():
        on_screen = node.width > 0 and 0 <= node.y < root.height
        listed = node.type == "cell" or any(part in node.id.lower() for part in ("row", "card", "tile", "hub", "item"))
        if regular and on_screen and node.type == "button" and node.width > 320.5 and node.height <= 60 and not (
            listed or TILE.match(node.id) or any(up.type in ("cell", "button") for up in node.ancestors())
        ):
            yield 3, f"button {node.id or node.texts[:1]} is {node.width:.0f} pt wide"
        if on_screen and node.type == "scrollView" and node.height < 200 and node.right < root.width - 40:
            if any(child.right > node.right + 8 for child in node.all()):
                yield 4, f"swipe row {node.id or '(no name)'} is cut at {node.right:.0f} with room up to {root.width:.0f}"
        if not regular and root.height < 700 and HERO.match(node.id) and node.height > 320.5:
            yield 7, f"{node.id} is {node.height:.0f} pt high"
    for tile in tiles(root):
        if any(text.strip() in ("—", "–", "--") for node in tile.all() for text in node.texts):
            yield 9, f"{tile.id} shows a dash"


def band(record):
    """(left, right, active) of the upright fold the system reported, or `None`."""
    for region in record["regions"] if record else ():
        # A fold across the window divides rows, not columns.
        if region["height"] > region["width"]:
            return region["x"], region["x"] + region["width"], region["active"]
    return None


def check_fold(root, left, right):
    """The tiles a gutter would free of the fold, those alone in their row that
    run across it, and the gutter of each row that has one there."""
    crossing, across, gutters = [], [], []
    for grid in grids(root).values():
        for row in grid:
            if len(row) == 1 and row[0].x < left and row[0].right > right:
                across += row
                continue
            crossing += [tile for tile in row if tile.x < right - 0.5 and tile.right > left + 0.5]
            middle = (left + right) / 2
            before = [tile.right for tile in row if tile.right <= middle]
            after = [tile.x for tile in row if tile.x >= middle]
            if before and after and not any(tile.x < middle < tile.right for tile in row):
                gutters.append((max(before), min(after)))
    return crossing, across, gutters


def pictures(out, surfaces=None):
    for surface in surfaces or SURFACES:
        for picture in sorted((out / surface).glob("*.png")):
            tree = picture.with_suffix(".tree.json")
            yield surface, picture, Node(json.loads(tree.read_text())) if tree.exists() else None


def fold_record(picture):
    path = picture.with_suffix(".fold.json")
    return json.loads(path.read_text()) if path.exists() else None


class Look(NamedTuple):
    """One picture of the open Duo held against its fold."""

    surface: str
    picture: Path
    seen: str
    measured: bool = False
    judged: bool = False  # In the book pose, with tiles to judge.
    crossing: tuple = ()
    across: tuple = ()


def fold_looks(out):
    for surface, picture, root in pictures(out, ("D3", "D4")):
        fold = band(fold_record(picture))
        if root is None or root.width < 900 or fold is None:
            why = "no tree" if root is None else f"the window is {root.width:.0f} pt wide" if root.width < 900 else "no upright fold reported"
            yield Look(surface, picture, f"not measured, {why}")
            continue
        left, right, active = fold
        found = len(tiles(root))
        crossing, across, gutters = check_fold(root, left, right)
        seen = f"fold {left:.0f} to {right:.0f} ({'book pose' if active else 'flat'}), {found} tiles"
        seen += "".join(f", gutter {a:.0f} to {b:.0f}" for a, b in sorted(set(gutters)))
        yield Look(
            # Flat on D4 is the wrong pose: its fold is not the one asked about.
            surface, picture, seen, surface != "D4" or active, surface == "D4" and active and found > 0,
            tuple(f"{tile.id} ({tile.x:.0f} to {tile.right:.0f})" for tile in crossing),
            tuple(f"{tile.id} ({tile.x:.0f} to {tile.right:.0f})" for tile in across),
        )


def unchecked(out, trees):
    """What the matrix lacks for a verdict. `trees` holds the tiles per picture."""
    planned = asked(out)
    if not planned:
        yield "no runs.json: nothing was photographed here"
    for surface, name in planned:
        missing = lost(out / surface, name)
        if missing:
            yield f"{surface} {name}: missing {', '.join(missing)}"
        there = {shot: trees.get(f"{surface}/{shot}-{name}.png") for shot in shots(name) if shot not in missing}
        bare = [shot for shot, count in there.items() if count is None]
        if bare:
            yield f"{surface} {name}: no tree beside {', '.join(bare)}"
        for group in TILED:
            counts = [there[shot] for shot in group if there.get(shot) is not None]
            if counts and not any(counts):
                yield f"{surface} {name}: no tile recognised on {' and '.join(group)}"
    for look in fold_looks(out):
        if not look.measured:
            yield f"{look.surface}/{look.picture.name}: criterion 6 not checked: {look.seen}"


def check(options):
    out, findings, trees = Path(options.out), {}, {}
    for surface, picture, root in pictures(out):
        if root is None:
            continue
        trees[f"{surface}/{picture.name}"] = len(tiles(root))
        for number, text in dict.fromkeys(check_tree(root)):
            findings.setdefault(f"{surface}/{picture.name}", []).append(f"criterion {number}: {text}")
    for look in fold_looks(out):
        for what, named in (("in the fold", look.crossing), ("across the fold, alone in its row", look.across)):
            if named:
                findings.setdefault(f"{look.surface}/{look.picture.name}", []).append(f"criterion 6: {what}: {', '.join(named)}")
    if trees:
        (out / "findings.json").write_text(json.dumps(findings, indent=2, ensure_ascii=False) + "\n")
    for name, lines in findings.items():
        print(name, *lines, sep="\n    ")
    gaps = list(unchecked(out, trees))
    if gaps:
        print("not checked:", *gaps, sep="\n    ")
    print(f"{len(trees)} pictures checked, {len(findings)} with findings" + (", the matrix is incomplete" if gaps else ""))
    sys.exit(2 if gaps else 1 if findings else 0)


def fold(options):
    looks = list(fold_looks(Path(options.out)))
    for look in looks:
        print(f"{look.surface}/{look.picture.name}: {look.seen}")
        if look.crossing:
            print(f"    in the fold: {', '.join(look.crossing)}")
        if look.across:
            print(f"    across the fold, alone in its row, no gutter helps: {', '.join(look.across)}")
    judged = [look for look in looks if look.judged]
    if any(look.crossing for look in judged):
        print("a wider gutter at the fold is worth planning")
        sys.exit(1)
    # An all-clear speaks for both screens of #351, so it needs both.
    open_ = [screen for screen in ("01-home", "02-insights") if not any(look.picture.name.startswith(screen) for look in judged)]
    if open_:
        print(f"not measured in the book pose with tiles on screen: {', '.join(open_)}. No verdict")
        sys.exit(2)
    print("no gutter at the fold is too narrow: nothing to plan")


# --- contact sheets -----------------------------------------------------------


def sheet(options):
    out, laid = Path(options.out), 0
    findings = json.loads((out / "findings.json").read_text()) if (out / "findings.json").exists() else {}
    for surface, (title, *_) in SURFACES.items():
        shown = []
        for picture in sorted((out / surface).glob("*.png")):
            count = len(findings.get(f"{surface}/{picture.name}", []))
            label = picture.stem + (f"  ({count} findings)" if count else "")
            old = Path(options.before) / surface / picture.name if options.before else None
            if old and not old.exists():
                continue
            shown += [(old, f"{picture.stem}  before")] if old else []
            shown.append((picture, label))
        if not shown:
            continue
        columns = 4 if SURFACES[surface][2].endswith("landscape") else 8
        labelled = []
        for picture, label in shown:
            # A picture taken across lies on its side and says so in its tag.
            labelled += ["(", str(picture), "-auto-orient", "-resize", "480x", "-set", "label", label.replace("%", "%%"), ")"]
        target = out / f"sheet-{surface}.png"
        subprocess.run(
            ["magick", "montage", "-font", "/System/Library/Fonts/Helvetica.ttc", "-pointsize", "16", "-title",
             f"{surface}  {title}", *labelled, "-tile", f"{columns}x", "-geometry", "+16+16", "-background", "#d8d8dc", "-depth", "8",
             str(target)],
            check=True,
        )
        laid += 1
        print(target)
    if not laid:
        sys.exit(f"award-matrix: no picture under {out}")


# --- self-test ----------------------------------------------------------------


def photographed():
    """The names in the Swift cases."""
    cases = (ROOT / "HealthLogUITests/QASweepScreenshotsTest+AwardMatrix.swift").read_text()
    for name in re.findall(r'(?:shotPair\(|metricPage\([^)]*as: )"([^"]+)"', cases):
        yield from (f"{name}-top", f"{name}-scroll1")
    yield from re.findall(r'\bshot\("([^"]+)"', cases)


def matrix_cases(node, tile, meds, book, across):
    """`fold` and `check` on whole folders of pictures."""
    clear = [tile("a", 16, width=439), tile("b", 495, width=440)]
    bare = [node("staticText", 16, 100, 200, 40)]

    def verdict(act, given, surface="D4", planned=("de-light",)):
        """Exit code and last line for {picture: (children, fold record)}."""
        with tempfile.TemporaryDirectory(prefix="award-matrix-") as folder:
            out = Path(folder)
            (out / surface).mkdir()
            asked(out, [(surface, name) for name in planned])
            for shot, (children, record) in given.items():
                picture = out / surface / f"{shot}-de-light.png"
                picture.touch()
                if children is not None:
                    picture.with_suffix(".tree.json").write_text(json.dumps(node("application", 0, 0, 951, 669, children=children)))
                if record is not None:
                    picture.with_suffix(".fold.json").write_text(json.dumps(record))
            said, code = io.StringIO(), 0
            with contextlib.redirect_stdout(said):
                try:
                    act(argparse.Namespace(out=folder))
                except SystemExit as end:
                    code = end.code or 0
            return code, said.getvalue()

    def folded(children, record, **more):
        both = {"01-home-top": (children, record), "02-insights-top": (children, record)}
        code, said = verdict(fold, both, **more)
        return code, "worth planning" in said, "nothing to plan" in said

    no_verdict = (2, False, False)
    flat = {"regions": [{**book["regions"][0], "active": False}]}
    full = {shot: (clear, book) for shot in SHOTS}
    one_fewer = {shot: seen for shot, seen in full.items() if shot != "08-visits-detail"}
    lone = verdict(fold, {"01-home-top": (clear, book), "02-insights-top": (clear, book), "05-medications": (meds(16, 100, 919), book)})
    return [
        ("fold: clear on Home and Insights", folded(clear, book), (0, False, True)),
        ("fold: tiles in it", folded([tile("a", 16, width=451), tile("b", 484, width=451)], book), (1, True, False)),
        ("fold: the system reports no region", folded(clear, {"regions": []}), no_verdict),
        ("fold: no fold file", folded(clear, None), no_verdict),
        ("fold: a fold across the window", folded(clear, across), no_verdict),
        ("fold: flat instead of the book pose", folded(clear, flat), no_verdict),
        ("fold: only the flat Duo", folded(clear, flat, surface="D3"), no_verdict),
        ("fold: no tile recognised", folded(bare, book), no_verdict),
        ("fold: no tree", folded(None, book), no_verdict),
        ("fold: Insights is missing", verdict(fold, {"01-home-top": (clear, book)})[0], 2),
        ("fold: a card over the full width asks for no gutter", (lone[0], "no gutter helps: medications.card.16-100 (16 to 935)" in lone[1], lone[1].count("compliance")), (0, True, 0)),
        ("check: a complete clean run", verdict(check, full)[0], 0),
        ("check: a card over the full width breaks criterion 6", verdict(check, {**full, "05-medications": (meds(16, 100, 919), book)})[0], 1),
        ("check: a picture is missing", [part in verdict(check, one_fewer)[1] for part in ("missing 08-visits-detail", "incomplete")], [True, True]),
        ("check: a missing picture ends with 2", verdict(check, one_fewer)[0], 2),
        ("check: a whole run is missing", verdict(check, full, planned=("de-light", "nl-light"))[0], 2),
        ("check: a tree is missing", verdict(check, {**full, "10-settings": (None, book)})[0], 2),
        ("check: no tile where tiles belong", verdict(check, {**full, "05-medications": (bare, book)})[0], 2),
        ("check: no tile where none belongs", verdict(check, {**full, "10-settings": (bare, book)})[0], 0),
        ("check: tiles on one picture of the pair are enough", verdict(check, {**full, "01-home-scroll1": (bare, book)})[0], 0),
        ("check: the fold was not measured", verdict(check, {**full, "01-home-top": (clear, {"regions": []})})[0], 2),
        ("check: nothing was asked for", verdict(check, {}, planned=())[0], 2),
    ]


def self_test():
    def node(kind, x, y, width, height, identifier="", children=(), **texts):
        return {"type": kind, "frame": [x, y, width, height], "id": identifier, "children": list(children), **texts}

    def window(*children, width=951, height=669):
        return Node(node("application", 0, 0, width, height, children=children))

    def tile(name, x, y=100, width=280, height=120, **texts):
        return node("button", x, y, width, height, f"tile.{name}.withChart", **texts)

    def meds(x, y, width=370):
        bars = [node("button", x + 16, y + 60, width - 32, 40, f"medications.card.compliance.{kind}{x}-{y}") for kind in ("", "skeleton.", "asneeded.")]
        return [node("other", x, y, width, 160, f"medications.card.{x}-{y}", bars)]

    def numbers(root):
        return sorted({number for number, _ in check_tree(root)})

    clean = window(tile("a", 16), tile("b", 308), tile("c", 600), tile("d", 16, 240))
    cases = [
        ("a clean grid with a short last row", numbers(clean), []),
        ("a gap in the first row", numbers(window(tile("a", 16), tile("b", 308), *(tile(n, x, 240) for n, x in (("c", 16), ("d", 308), ("e", 600))))), [1]),
        ("rows that do not line up", numbers(window(tile("a", 16), tile("b", 308), tile("c", 40, 240), tile("d", 340, 240))), [2]),
        ("tiles of unequal height", numbers(window(tile("a", 16), tile("b", 308, height=140))), [8]),
        ("a wide button", numbers(window(node("button", 16, 500, 500, 44, "save"))), [3]),
        ("the same button on a phone", numbers(window(node("button", 16, 500, 400, 44, "save"), width=440)), []),
        ("a list row is no button", numbers(window(node("cell", 16, 500, 800, 44, children=[node("button", 16, 500, 800, 44, "open")]))), []),
        ("a cut swipe row", numbers(window(node("scrollView", 16, 50, 400, 60, children=[node("button", 300, 50, 200, 60)]))), [4]),
        ("a tall hero on the folded Duo", numbers(window(node("other", 16, 80, 434, 340, "dashboard.asks"), width=466, height=678)), [7]),
        ("the same hero on the open Duo", numbers(window(node("other", 16, 80, 434, 340, "dashboard.asks"))), []),
        ("a dash for a value", numbers(window(node("button", 16, 100, 280, 120, "tile.a.noChart", [node("staticText", 20, 110, 30, 20, label="—")]))), [9]),
        ("a tile and its child count once", len(tiles(window(node("other", 16, 100, 280, 120, "tile.a.noChart", [node("button", 16, 100, 280, 120, "tile.a.noChart")])))), 1),
        ("the adherence bar in a medication card is no tile", numbers(window(*meds(16, 100), *meds(16, 300), width=402)), []),
        ("three medication cards abreast", numbers(window(*meds(16, 100, 300), *meds(332, 100, 300), *meds(648, 100, 287))), []),
        ("one tile per medication card", len(tiles(window(*meds(16, 100)))), 1),
        ("a tile inside a tile is part of it", len(tiles(window(node("other", 16, 100, 280, 120, "medications.card.a", [node("button", 32, 110, 200, 40, "tile.a.noChart")])))), 1),
        ("a tile below the window", len(tiles(window(tile("a", 16, 700)))), 0),
    ]
    book = {"regions": [{"x": 455, "y": 0, "width": 40, "height": 669, "active": True}]}
    across = {"regions": [{"x": 0, "y": 455, "width": 669, "height": 40, "active": True}]}
    left, right, _ = band(book)
    three = check_fold(clean, left, right)
    two = check_fold(window(tile("a", 16, width=451), tile("b", 484, width=451)), left, right)
    wide = check_fold(window(tile("a", 16, width=439), tile("b", 495, width=440)), left, right)
    cases += [
        ("the fold of the book pose", band(book), (455, 495, True)),
        ("a fold across the window", band(across), None),
        ("a device without a fold", band({"regions": []}), None),
        ("no record is no fold", band(None), None),
        ("three columns put the middle one in the fold", [t.id for t in three[0]], ["tile.b.withChart"]),
        ("a narrow gutter leaves both tiles in the fold", ([t.id for t in two[0]], two[2]), (["tile.a.withChart", "tile.b.withChart"], [(467, 484)])),
        ("a gutter as wide as the fold", wide, ([], [], [(455, 495)])),
        ("nine base runs", len(list(runs(base=True))), 9),
        ("the text size names the tag's end", [r[2] for r in runs(["I4"])], ["ipad13-landscape-thin", "ipad13-landscape-thin-ax3", "ipad13-landscape"]),
        ("no two runs share a file name", len({(r[0], r[3]) for r in runs()}), len(list(runs()))),
        ("the subset names every screen, Home first", re.findall(r"^QASweepScreenshotsTest/test_60_(\d\d)", (ROOT / "scripts/award-matrix-subset.txt").read_text(), re.M), sorted({shot[:2] for shot in SHOTS})),
        ("the pictures expected are the ones the cases take", sorted(SHOTS), sorted(photographed())),
        ("the full account is photographed on Home only", shots("de-light-full"), ("01-home-top", "01-home-scroll1")),
    ]
    cases += matrix_cases(node, tile, meds, book, across)
    with tempfile.TemporaryDirectory(prefix="award-matrix-") as folder:
        raw, target = Path(folder, "raw"), Path(folder, "D4")
        raw.mkdir()
        for ending in (".png", ".tree.json", ".fold.json"):
            (raw / f"01-home-top{ending}").write_text("{}")
        collect(raw, target, "de-light")
        cases.append(("pictures keep their records", sorted(p.name for p in target.iterdir()), [
            "01-home-top-de-light.fold.json", "01-home-top-de-light.png", "01-home-top-de-light.tree.json"]))
    wrong = [f"  FAIL {label}: {got!r} instead of {wanted!r}" for label, got, wanted in cases if got != wanted]
    print(*(wrong or [f"  ok   {label}" for label, *_ in cases]), sep="\n")
    if wrong:
        sys.exit(f"award-matrix self-test: FAIL ({len(wrong)})")
    print("award-matrix self-test: PASS")


def main():
    if sys.argv[1:] == ["--self-test"]:
        return self_test()
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("list").set_defaults(act=lambda options: list_runs(list(runs())))
    for name, act in (("run", run), ("check", check), ("fold", fold), ("sheet", sheet)):
        command = commands.add_parser(name)
        command.add_argument("--out", required=True)
        command.set_defaults(act=act)
        if name == "run":
            command.add_argument("--suffix", required=True, help="the gate suffix of the build")
            command.add_argument("--surface", action="append", choices=SURFACES)
            command.add_argument("--base", action="store_true", help="only the German light run of each surface")
            command.add_argument("--udid", help="this simulator instead of the one found by name")
            command.add_argument("--print", action="store_true", help="show the runs, photograph nothing")
        if name == "sheet":
            command.add_argument("--before", help="an earlier matrix; its picture stands beside each new one")
    options = parser.parse_args()
    options.act(options)


if __name__ == "__main__":
    main()
