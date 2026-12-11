#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Checks the site before it is published: every translatable string has a Portuguese version,
every local asset the page points at exists, the structured data parses, and the canonical and
Open Graph URLs speak HTTPS on the custom domain.

    ./tools/check-site.py

No dependencies; runs in CI in a couple of seconds.
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SITE = os.path.join(ROOT, "site")
ASSETS = os.path.join(ROOT, "docs", "assets")
BASE = "https://altspace.diegobarreto.dev/"

html = open(os.path.join(SITE, "index.html"), encoding="utf-8").read()
js = open(os.path.join(SITE, "main.js"), encoding="utf-8").read()

problems = []

# 1. Portuguese coverage.
keys = set(re.findall(r'data-i18n(?:-alt|-aria)?="([^"]+)"', html))
pt_block = js[js.index("var PT = {"):js.index("var EN_DYN")]
translated = set(re.findall(r'"([A-Za-z0-9._]+)":', pt_block))
for key in sorted(keys - translated):
    problems.append(f"missing pt-BR translation: {key}")

# 2. Local assets and links exist.
for match in re.finditer(r'(?:src|href)="([^"]+)"', html):
    link = match.group(1)
    if link.startswith(("http", "#", "mailto:", "data:", "appcast.xml")) or link.startswith("#"):
        continue
    path = link.split("?")[0]
    if path.startswith("assets/"):
        target = os.path.join(ASSETS, path[len("assets/"):])
    else:
        target = os.path.join(SITE, path)
    if not os.path.exists(target):
        problems.append(f"missing file for {link}")

# 3. Structured data parses.
for block in re.findall(r'<script type="application/ld\+json">(.*?)</script>', html, re.S):
    try:
        data = json.loads(block)
    except ValueError as error:
        problems.append(f"invalid JSON-LD: {error}")
        continue
    types = [node.get("@type") for node in data.get("@graph", [])]
    for required in ("SoftwareApplication", "WebSite", "FAQPage"):
        if required not in types:
            problems.append(f"JSON-LD is missing {required}")

# 4. Canonical, Open Graph and hreflang agree on the custom domain.
for pattern, label in [
    (r'<link rel="canonical" href="([^"]+)"', "canonical"),
    (r'<meta property="og:url" content="([^"]+)"', "og:url"),
    (r'<meta property="og:image" content="([^"]+)"', "og:image"),
    (r'<link rel="alternate" hreflang="en" href="([^"]+)"', "hreflang en"),
]:
    match = re.search(pattern, html)
    if not match:
        problems.append(f"{label} is missing")
    elif not match.group(1).startswith(BASE):
        problems.append(f"{label} should start with {BASE} (found {match.group(1)})")

# 5. The social card is the size social networks crop.
try:
    import struct

    with open(os.path.join(ASSETS, "og.png"), "rb") as handle:
        header = handle.read(24)
    width, height = struct.unpack(">II", header[16:24])
    if (width, height) != (1200, 630):
        problems.append(f"og.png is {width}×{height}, expected 1200×630")
except OSError:
    problems.append("og.png is missing")

for line in problems:
    print(f"site: {line}")
if problems:
    print(f"check-site FAIL ({len(problems)})")
    sys.exit(1)
print(f"check-site PASS keys={len(keys)} assets ok json-ld ok")
