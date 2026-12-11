#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Offline test of tools/make-appcast.py against tools/make-appcast-fixtures/.

    python3 tools/make-appcast-test.py

The fixture covers: a draft (ignored), a beta (appcast "beta" channel), a release whose archive size
disagrees with its update.json (skipped), two good releases, a release without update.json
(changelog only) and one without rendered HTML notes (plain-text fallback).
"""
import json
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FIXTURES = ROOT / "tools" / "make-appcast-fixtures"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
failures = 0


def check(condition: bool, message: str) -> None:
    global failures
    print(("PASS " if condition else "FAIL ") + message)
    failures += 0 if condition else 1


with tempfile.TemporaryDirectory() as tmp:
    out = Path(tmp)
    run = subprocess.run([sys.executable, str(ROOT / "tools" / "make-appcast.py"),
                          "--releases", str(FIXTURES / "releases.json"),
                          "--metadata-dir", str(FIXTURES / "metadata"),
                          "--repo", "BarretoDiego/altspace", "--out", str(out)],
                         capture_output=True, text=True)
    print(run.stderr.strip())
    check(run.returncode == 0, "generator exits 0")

    channel = ET.parse(out / "appcast.xml").getroot().find("channel")
    items = channel.findall("item")
    versions = [i.findtext(f"{SPARKLE}shortVersionString") for i in items]
    check(versions == ["0.3.0-beta.1", "0.2.0", "0.1.0"], f"items newest build first, broken/draft/no-metadata left out: {versions}")
    beta = items[0]
    check(beta.findtext(f"{SPARKLE}channel") == "beta", "prerelease is on the beta channel")
    check(all(i.find(f"{SPARKLE}channel") is None for i in items[1:]), "stable releases have no channel")
    stable = items[1]
    check(stable.findtext(f"{SPARKLE}version") == "14", "sparkle:version is the build number")
    check(stable.findtext(f"{SPARKLE}minimumSystemVersion") == "14.0", "minimumSystemVersion")
    check(stable.findtext(f"{SPARKLE}releaseNotesLink") == "https://barretodiego.github.io/altspace/notes/0.2.0.html",
          "release notes link points at the site")
    enclosure = stable.find("enclosure")
    check(enclosure.get("url") == "https://github.com/BarretoDiego/altspace/releases/download/v0.2.0/AltSpace-0.2.0.zip",
          "enclosure url is the release asset")
    check(enclosure.get("length") == "8700000", "enclosure length is the asset size")
    check(enclosure.get(f"{SPARKLE}edSignature", "").startswith("FAKE"), "enclosure carries the EdDSA signature")
    check(stable.findtext("pubDate", "").endswith("+0000"), "pubDate is RFC 822")

    data = json.loads((out / "releases.json").read_text())
    check(data["latest"]["version"] == "0.2.0", "latest skips the prerelease")
    check(data["latest"]["dmg"]["size"] == 9000000, "latest carries the DMG size")
    check(data["download_url"] == "https://github.com/BarretoDiego/altspace/releases/latest/download/AltSpace.dmg",
          "stable download URL")
    tags = [r["tag"] for r in data["releases"]]
    check(tags == ["v0.3.0-beta.1", "v0.2.1", "v0.2.0", "v0.1.0", "v0.0.9"], f"changelog lists every published release: {tags}")
    check(all("<script" not in r["notes_html"] for r in data["releases"]), "notes are stripped of scripts")
    first = next(r for r in data["releases"] if r["tag"] == "v0.1.0")
    check(first["notes_html"].startswith("<pre>"), "plain-text notes fallback")
    check((out / "notes" / "0.2.0.html").exists(), "notes page written")

    strict = subprocess.run([sys.executable, str(ROOT / "tools" / "make-appcast.py"),
                             "--releases", str(FIXTURES / "releases.json"),
                             "--metadata-dir", str(FIXTURES / "metadata"), "--out", str(out), "--strict"],
                            capture_output=True, text=True)
    check(strict.returncode == 1, "--strict fails on the broken release")

print(f"make-appcast test: {'all passed' if failures == 0 else f'{failures} failure(s)'}")
sys.exit(1 if failures else 0)
