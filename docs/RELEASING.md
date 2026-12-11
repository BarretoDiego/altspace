# Releasing AltSpace

A release is one workflow run: **Actions › Release › Run workflow**. It builds a universal app,
signs it, makes the illustrated DMG and the Sparkle update archive, tags the version, publishes the
GitHub Release and redeploys the site with a fresh `appcast.xml`, so installed copies offer the
update on their next check.

```
Actions › Release › Run workflow
  bump:  patch | minor | major        (or `version`: 1.2.3)
  prerelease: false                   (true = beta channel, not offered by default)
```

The version comes from the latest `v*` tag; with no tag the first release is `0.1.0`.
`CFBundleVersion` is the commit count and never goes down, because Sparkle compares it.

## What each run produces

| File | Where it goes |
| --- | --- |
| `AltSpace-<version>.dmg` | Release asset; the download page links to it |
| `AltSpace.dmg` | Stable name, so `releases/latest/download/AltSpace.dmg` always resolves |
| `AltSpace-<version>.zip` | Release asset, the Sparkle update archive |
| `update.json` | Release asset; Pages turns it into `appcast.xml` and `releases.json` |
| `SHA256SUMS.txt` | Release asset |

The DMG is illustrated (`resources/dmg/background*.png`). The app inside is always signed; the
image itself is signed only for a `Developer ID Application` identity, because a signed but
un-notarized image is rejected by Gatekeeper and macOS then refuses to mount it at all. Without
notarization the first launch of the app needs approval in System Settings › Privacy & Security,
or the `install.sh` one-liner from the site, which downloads over `curl` and so never carries the
quarantine flag.

## Secrets

One-time setup in **Settings › Secrets and variables › Actions**:

| Secret | Required | What it is |
| --- | --- | --- |
| `SPARKLE_PRIVATE_KEY` | yes | EdDSA update-signing key (base64). Installed copies refuse an archive signed with anything else. |
| `MACOS_CERT_P12_BASE64` | recommended | `base64` of a `.p12` with a code-signing identity. Without it the app is ad-hoc signed and macOS asks for Accessibility and Screen Recording again after every update. |
| `MACOS_CERT_PASSWORD` | with the `.p12` | Password of that `.p12`. |
| `SIGN_IDENTITY` | optional | Common name of the identity. Default: the only one in the `.p12`. |
| `APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_PASSWORD` | optional | Notarization. Only used when the identity is a `Developer ID Application` certificate. |

### Update key

The public half lives in `resources/sparkle-public-key.txt` and is compiled into the app as
`SUPublicEDKey`. `build.sh` leaves updates off when the file is missing, and the workflow refuses to
publish an archive it cannot sign or that an installed copy could not verify.

Generate a new pair only if the private key is lost; rotating it means every installed copy must be
replaced by hand once, because the old key can no longer verify the update:

```sh
.build/artifacts/sparkle/Sparkle/bin/generate_keys          # writes both halves
.build/artifacts/sparkle/Sparkle/bin/generate_keys -p       # prints the public key
security find-generic-password -s "https://sparkle-project.org" -w   # prints the private key
```

The public key goes to `resources/sparkle-public-key.txt`; the private key becomes the
`SPARKLE_PRIVATE_KEY` secret and nowhere else.

### Signing certificate

Any code-signing identity keeps the bundle identifier stable, which is what makes macOS remember the
Accessibility and Screen Recording grants across updates. A self-signed certificate is enough; a
`Developer ID Application` certificate adds notarization (no Gatekeeper prompt on first open).

```sh
# Self-signed, ten years, ready for the workflow:
openssl req -x509 -newkey rsa:2048 -keyout key.pem -out cert.pem -days 3650 -nodes \
  -subj "/CN=AltSpace Release" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" \
  -addext "basicConstraints=critical,CA:false"
openssl pkcs12 -export -legacy -out cert.p12 -inkey key.pem -in cert.pem -passout pass:CHOOSE_ONE
base64 -i cert.p12 | pbcopy     # MACOS_CERT_P12_BASE64
```

Keep `cert.p12` and `key.pem` out of the repository (`.gitignore` already covers `.release/`,
`*.p12`, `*.pem`).

## One-time repository setup

1. **Settings › Pages › Source: GitHub Actions.** Without it the Pages deploy fails; the site is
   published at `https://<owner>.github.io/altspace/`.
2. **Settings › Actions › General › Workflow permissions:** read and write, and allow GitHub Actions
   to create pull requests only if you use the sync workflow.
3. Secrets above.
4. Confirm the app name and URLs in `site/index.html`, `resources/AppIcon.icns` and
   `Package.swift` match the repository you publish from.

## After a release

The Homebrew cask in <https://github.com/BarretoDiego/homebrew-tap> follows the latest release on its
own: a daily workflow reads the release, takes the SHA-256 of the DMG, checks its signature and
commits `version`/`sha256`. To make it pick a release up immediately, run its *Update cask* workflow
(`gh workflow run update-cask.yml -R BarretoDiego/homebrew-tap`). If the tap ever lags, `brew
upgrade --cask altspace` keeps working from the previous version; it never points at a checksum it
does not know.

## Checking a release before publishing it

```sh
./build.sh release                       # build/AltSpace.app
BIN=build/AltSpace.app/Contents/MacOS/AltSpace
$BIN --doctor                            # permissions, Spaces API, signing
$BIN --selftest                          # headless checks of every surface
./scripts/render-screenshots.sh          # site and README images, invented data only
./tools/make-dmg.sh build/AltSpace.app /tmp/AltSpace-test.dmg && open /tmp/AltSpace-test.dmg
tools/make-appcast-test.py               # appcast fixtures (tools/make-appcast.py)
```

Then run the workflow with `prerelease: true` first if the DMG layout or the signing identity
changed; a prerelease is published but not offered to installed copies.

## Rollback

A release is not edited in place. To withdraw one:

```sh
gh release edit v1.2.3 --draft                 # hide it from the page
gh release edit v1.2.2 --latest                # point "latest" back
gh workflow run pages.yml                      # rebuild appcast.xml from the remaining releases
```

Installed copies that already updated have to be reinstalled from an older DMG. If the update key
itself is compromised, see *Update key* above: a normal release cannot fix that.
