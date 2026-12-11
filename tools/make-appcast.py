#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Builds the Sparkle appcast and the site's release data from the GitHub releases.

    python3 tools/make-appcast.py --repo BarretoDiego/altspace --out site-build
    python3 tools/make-appcast.py --releases tools/make-appcast-fixtures/releases.json \
        --metadata-dir tools/make-appcast-fixtures/metadata --out /tmp/appcast-test

Writes into --out:
    appcast.xml          every published release that has an `update.json` asset, newest first;
                         prereleases go to Sparkle's "beta" channel, which nobody gets by default
    releases.json        latest release (DMG link, size, requirements) and the changelog, for the site
    notes/<version>.html release notes page Sparkle shows in its update window

Each release carries `update.json`, written by .github/workflows/release.yml:
    {"version": "0.2.0", "build": "57", "minimumSystemVersion": "14.0",
     "archive": "AltSpace-0.2.0.zip", "length": 9000000, "edSignature": "base64…",
     "dmg": "AltSpace-0.2.0.dmg", ...}

Python 3 standard library only. Online it reads the GitHub API (GITHUB_TOKEN raises the rate limit);
offline it reads a releases JSON file and per-tag metadata files instead (used by the test fixture).
"""
from __future__ import annotations

import argparse
import datetime as dt
import email.utils
import html
import json
import os
import re
import sys
import urllib.request
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DC_NS = "http://purl.org/dc/elements/1.1/"
METADATA_ASSET = "update.json"
API = "https://api.github.com"


def log(message: str) -> None:
    print(f"make-appcast: {message}", file=sys.stderr)


def http_get(url: str, accept: str) -> bytes:
    request = urllib.request.Request(url, headers={"Accept": accept, "User-Agent": "altspace-appcast",
                                                   "X-GitHub-Api-Version": "2022-11-28"})
    token = os.environ.get("GITHUB_TOKEN")
    if token and url.startswith(API):
        request.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def fetch_releases(repo: str) -> list[dict]:
    """All releases, with `body_html` (GitHub renders and sanitizes the Markdown)."""
    releases: list[dict] = []
    page = 1
    while True:
        data = json.loads(http_get(f"{API}/repos/{repo}/releases?per_page=100&page={page}",
                                   "application/vnd.github.full+json"))
        releases += data
        if len(data) < 100:
            return releases
        page += 1


def load_metadata(release: dict, metadata_dir: Path | None) -> dict | None:
    tag = release["tag_name"]
    if metadata_dir is not None:
        path = metadata_dir / tag / METADATA_ASSET
        return json.loads(path.read_text()) if path.exists() else None
    asset = next((a for a in release.get("assets", []) if a["name"] == METADATA_ASSET), None)
    if asset is None:
        return None
    return json.loads(http_get(asset["browser_download_url"], "application/octet-stream"))


def numeric_build(value) -> int:
    try:
        return int(str(value))
    except ValueError:
        return -1


SCRIPT_RE = re.compile(r"<\s*(script|style|iframe|object|embed)\b.*?<\s*/\s*\1\s*>", re.I | re.S)


def notes_html(release: dict) -> str:
    """GitHub's rendered notes (already sanitized there); plain text as a fallback."""
    body_html = release.get("body_html")
    if body_html:
        return SCRIPT_RE.sub("", body_html)
    body = (release.get("body") or "").strip()
    return f"<pre>{html.escape(body)}</pre>" if body else "<p>No release notes.</p>"


def rfc822(iso: str) -> str:
    when = dt.datetime.fromisoformat(iso.replace("Z", "+00:00"))
    return email.utils.format_datetime(when)


NOTES_PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>AltSpace {version}</title>
<style>
:root {{ color-scheme: light dark; --fg:#1d2233; --muted:#5b6478; --bg:#ffffff; --link:#2f5fd0; }}
@media (prefers-color-scheme: dark) {{ :root {{ --fg:#e8ebf4; --muted:#9aa3b8; --bg:#16192a; --link:#8fb2ff; }} }}
body {{ font: 13px/1.5 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; color: var(--fg);
       background: var(--bg); margin: 0; padding: 14px 18px; }}
h1 {{ font-size: 15px; margin: 0 0 2px; }} .date {{ color: var(--muted); margin: 0 0 12px; }}
h2, h3 {{ font-size: 13px; margin: 14px 0 4px; }} ul {{ padding-left: 20px; margin: 4px 0; }}
a {{ color: var(--link); }} code {{ font: 12px ui-monospace, Menlo, monospace; }}
pre {{ white-space: pre-wrap; font: 12px ui-monospace, Menlo, monospace; }}
</style></head>
<body><h1>AltSpace {version}</h1><p class="date">{date}</p>
{notes}
</body></html>
"""


def build(releases: list[dict], metadata_dir: Path | None, repo: str, site_url: str, out: Path) -> dict:
    site_url = site_url.rstrip("/")
    published = [r for r in releases if not r.get("draft")]
    items: list[tuple[int, str]] = []
    changelog: list[dict] = []
    latest: dict | None = None
    problems = 0
    (out / "notes").mkdir(parents=True, exist_ok=True)

    for release in published:
        tag = release["tag_name"]
        version = tag[1:] if tag.startswith("v") else tag
        date = release.get("published_at") or release.get("created_at")
        assets = {a["name"]: a for a in release.get("assets", [])}
        notes = notes_html(release)
        note_file = f"notes/{version}.html"
        (out / note_file).write_text(NOTES_PAGE.format(version=html.escape(version), date=html.escape(date[:10]),
                                                       notes=notes))
        entry = {
            "version": version, "tag": tag, "date": date, "url": release["html_url"],
            "prerelease": bool(release.get("prerelease")), "notes_html": notes,
            "notes_url": f"{site_url}/{note_file}",
        }

        meta = load_metadata(release, metadata_dir)
        if meta is None:
            log(f"{tag}: no {METADATA_ASSET}; listed on the site, left out of the appcast")
            changelog.append(entry)
            continue
        archive = assets.get(meta.get("archive", ""))
        signature = (meta.get("edSignature") or "").strip()
        if archive is None or not signature:
            log(f"{tag}: update archive {meta.get('archive')!r} or its signature is missing; skipped")
            problems += 1
            changelog.append(entry)
            continue
        if int(meta.get("length", -1)) != int(archive["size"]):
            log(f"{tag}: {archive['name']} is {archive['size']} bytes, update.json says {meta.get('length')}; skipped")
            problems += 1
            changelog.append(entry)
            continue

        build_number = str(meta.get("build") or "")
        minimum = str(meta.get("minimumSystemVersion") or "14.0")
        dmg = assets.get(meta.get("dmg", ""))
        entry.update({"build": build_number, "minimumSystemVersion": minimum})
        if dmg is not None:
            entry["dmg"] = {"name": dmg["name"], "url": dmg["browser_download_url"], "size": dmg["size"]}
        changelog.append(entry)

        channel = "\n      <sparkle:channel>beta</sparkle:channel>" if entry["prerelease"] else ""
        item = f"""    <item>
      <title>Version {escape(version)}</title>
      <pubDate>{rfc822(date)}</pubDate>{channel}
      <sparkle:version>{escape(build_number)}</sparkle:version>
      <sparkle:shortVersionString>{escape(version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(minimum)}</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>{escape(entry["notes_url"])}</sparkle:releaseNotesLink>
      <sparkle:fullReleaseNotesLink>{escape(site_url)}/#changelog</sparkle:fullReleaseNotesLink>
      <link>{escape(release["html_url"])}</link>
      <enclosure url={quoteattr(archive["browser_download_url"])} length="{int(archive["size"])}" type="application/octet-stream" sparkle:edSignature={quoteattr(signature)}/>
    </item>"""
        items.append((numeric_build(build_number), item))
        if latest is None and not entry["prerelease"]:
            latest = entry

    items.sort(key=lambda pair: pair[0], reverse=True)
    appcast = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="{SPARKLE_NS}" xmlns:dc="{DC_NS}">
  <channel>
    <title>AltSpace</title>
    <link>{escape(site_url)}/appcast.xml</link>
    <description>AltSpace updates</description>
    <language>en</language>
{chr(10).join(item for _, item in items)}
  </channel>
</rss>
"""
    (out / "appcast.xml").write_text(appcast)

    changelog.sort(key=lambda e: e["date"] or "", reverse=True)
    if latest is None:
        latest = next((e for e in changelog if not e["prerelease"]), None)
    data = {
        "generated": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "repository": f"https://github.com/{repo}",
        "download_url": f"https://github.com/{repo}/releases/latest/download/AltSpace.dmg",
        "latest": latest,
        "releases": changelog,
    }
    (out / "releases.json").write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    log(f"appcast: {len(items)} item(s); releases.json: {len(changelog)} release(s); problems: {problems}")
    return {"items": len(items), "releases": len(changelog), "problems": problems}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY", "BarretoDiego/altspace"))
    parser.add_argument("--site-url", default=None, help="default: https://<owner>.github.io/<repo>")
    parser.add_argument("--releases", type=Path, help="releases JSON (offline); default: GitHub API")
    parser.add_argument("--metadata-dir", type=Path, help="offline update.json files: <dir>/<tag>/update.json")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--strict", action="store_true", help="exit 1 if a release with update.json is broken")
    args = parser.parse_args()

    owner, name = args.repo.split("/", 1)
    site_url = args.site_url or f"https://{owner.lower()}.github.io/{name}"
    releases = json.loads(args.releases.read_text()) if args.releases else fetch_releases(args.repo)
    args.out.mkdir(parents=True, exist_ok=True)
    result = build(releases, args.metadata_dir, args.repo, site_url, args.out)
    return 1 if args.strict and result["problems"] else 0


if __name__ == "__main__":
    sys.exit(main())
