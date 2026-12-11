# The download site

`site/` is the page at <https://altspace.diegobarreto.dev> (the old
<https://barretodiego.github.io/altspace/> redirects to it). It is plain HTML, CSS and
JavaScript with no build step and no dependencies: GitHub Pages serves it as it is, and the `_site`
folder is assembled by `.github/workflows/pages.yml`.

| File | What it is |
|---|---|
| `site/index.html` | The page: hero, features, shortcuts, install, FAQ, changelog |
| `site/style.css` | All styling, including the dark/light system palette |
| `site/main.js` | English/Portuguese toggle, release data from `releases.json`, copy button, screenshot fallback |
| `site/install.sh` | Installer used by the Terminal one-liner on the page |

The install section offers three paths to the same signed app: the Homebrew cask from
[`BarretoDiego/homebrew-tap`](https://github.com/BarretoDiego/homebrew-tap), the `curl` installer
above, and the DMG. The cask is refreshed by the tap's own workflow, daily and on demand, so a
release does not need a second manual step.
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

`altspace.diegobarreto.dev` is a Cloudflare `CNAME` to `barretodiego.github.io` with the proxy
**off** (GitHub has to terminate TLS itself to issue the certificate), kept by `site/CNAME` and by
the repository's Pages settings, with **Enforce HTTPS** on. Canonical, Open Graph, `hreflang`,
sitemap, robots and the update feed (`SUFeedURL`, from `build.sh`) all use the custom domain. The
`barretodiego.github.io/altspace/` address keeps working through the redirect GitHub Pages sets up,
which is what keeps copies installed before the change able to check for updates.

If the domain ever has to move again, the order is the opposite of intuition: DNS first, then the
custom domain in Settings › Pages, then Enforce HTTPS. Setting a domain that does not resolve makes
the `github.io` address redirect to nowhere.
