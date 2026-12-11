# The download site

`site/` is the page at <https://altspace.diegobarreto.dev> (and
<https://barretodiego.github.io/altspace/>, which redirects to it). It is plain HTML, CSS and
JavaScript with no build step and no dependencies: GitHub Pages serves it as it is, and the `_site`
folder is assembled by `.github/workflows/pages.yml`.

| File | What it is |
|---|---|
| `site/index.html` | The page: hero, features, shortcuts, install, FAQ, changelog |
| `site/style.css` | All styling, including the dark/light system palette |
| `site/main.js` | English/Portuguese toggle, release data from `releases.json`, copy button, screenshot fallback |
| `site/install.sh` | Installer used by the Terminal one-liner on the page |
| `site/robots.txt`, `site/sitemap.xml`, `site/manifest.webmanifest` | Search engines and the home-screen icon |

## Artwork

Images live once, in `docs/assets/` (the README uses the PNG sources). The page never loads those:
`tools/optimize-site-images.py` writes the small siblings next to them —

- `hero-900.webp` / `hero-1800.webp` (25 KB and 55 KB, from a 2.4 MB PNG),
- `screenshots/*.webp` for the eleven feature shots,
- `banner-*-1440.webp` for the README banner,
- `og.png` (1200×630, the social card), `favicon-32.png`, `apple-touch-icon.png`, `icon-192/512.png`.

After changing any source PNG, run:

```sh
python3 tools/optimize-site-images.py          # needs Pillow
python3 tools/optimize-site-images.py --check  # what CI runs
```

`--check` reads `docs/assets/artwork.json`, which records the SHA-256 of every source, so it works
in a checkout without Pillow and without trusting file times.

## Search and sharing

`index.html` carries the canonical URL, `hreflang` for English and Brazilian Portuguese
(`?lang=pt-BR`), Open Graph and Twitter cards pointing at `og.png`, and JSON-LD for
`SoftwareApplication`, `WebSite` and `FAQPage`. `tools/check-site.py` verifies that the structured
data parses, that the canonical/OG URLs use the custom domain, that every referenced file exists and
that every `data-i18n` key has a Portuguese string.

The page is deliberately analytics-free, like the app: nothing is collected. The release section is
built at deploy time from `releases.json`, which `tools/make-appcast.py` also writes for Sparkle.

## Custom domain

The page is written for `https://altspace.diegobarreto.dev` — canonical, Open Graph, `hreflang`,
sitemap and robots all use it — and is served today from `barretodiego.github.io/altspace/`.

To light the domain up:

1. Cloudflare › DNS: `CNAME` `altspace` → `barretodiego.github.io`, proxy **DNS only**.
2. Add `altspace.diegobarreto.dev` to `site/CNAME` so every deploy keeps it, then push.
3. Settings › Pages: set the custom domain and wait for the certificate, then **Enforce HTTPS**.
4. Change the update feed default in `build.sh` to
   `https://altspace.diegobarreto.dev/appcast.xml` and cut a release, so new builds check the
   domain; installed copies keep working because GitHub redirects the old URL.

Until step 1 exists, leave `site/CNAME` out: a Pages deploy with a domain that does not resolve
would make the `github.io` address redirect to nowhere.
