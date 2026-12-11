#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# One-time: creates a stable self-signed code-signing identity so macOS keeps the
# Accessibility and Screen Recording grants across rebuilds.
# Needs your macOS password once (Keychain trust prompt).
#
#   tools/setup-signing.sh               create + trust "AltSpace Dev" in the login keychain
#   tools/setup-signing.sh --export-ci   export that same identity for the release workflow
#                                        (.signing/ci.p12.base64 + .signing/ci.p12.password),
#                                        so CI-built releases keep the grants of local builds
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p .signing
cd .signing

if [ "${1:-}" = "--export-ci" ]; then
    if [ ! -f key.pem ] || [ ! -f cert.pem ]; then
        echo "no .signing/key.pem + cert.pem: run tools/setup-signing.sh first" >&2
        exit 1
    fi
    umask 077
    password=$(openssl rand -base64 24)
    # -legacy: the runner's `security import` cannot read OpenSSL 3's default PBES2 MAC either.
    openssl pkcs12 -export -legacy -out ci.p12 -inkey key.pem -in cert.pem \
        -name "AltSpace Dev" -passout "pass:$password" 2>/dev/null
    base64 -i ci.p12 | tr -d '\n' > ci.p12.base64
    printf '%s' "$password" > ci.p12.password
    rm -f ci.p12
    echo "wrote .signing/ci.p12.base64 and .signing/ci.p12.password (keep them private; .signing/ is git-ignored)"
    echo
    echo "Set the repository secrets (docs/RELEASING.md):"
    echo "  gh secret set MACOS_CERT_P12_BASE64 < .signing/ci.p12.base64"
    echo "  gh secret set MACOS_CERT_PASSWORD < .signing/ci.p12.password"
    echo "  gh secret set SIGN_IDENTITY --body 'AltSpace Dev'"
    exit 0
fi

if security find-identity -v -p codesigning 2>/dev/null | grep -q "AltSpace Dev"; then
    echo "identity already present"
else
    openssl req -x509 -newkey rsa:2048 -keyout key.pem -out cert.pem -days 3650 -nodes \
        -subj "/CN=AltSpace Dev" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" \
        -addext "basicConstraints=critical,CA:false" 2>/dev/null
    # -legacy: macOS' Security tool cannot read OpenSSL 3's default PBES2 MAC.
    openssl pkcs12 -export -legacy -out id.p12 -inkey key.pem -in cert.pem -passout pass:altspace 2>/dev/null
    security import id.p12 -k ~/Library/Keychains/login.keychain-db -P altspace -T /usr/bin/codesign -A
fi

echo
echo "Now trusting the certificate for code signing (macOS will ask for your password)."
security add-trusted-cert -r trustRoot -k ~/Library/Keychains/login.keychain-db cert.pem

echo
security find-identity -v -p codesigning | grep "AltSpace Dev" || {
    echo "Identity still not valid. Open Keychain Access → login → Certificates → 'AltSpace Dev' →"
    echo "Get Info → Trust → Code Signing: Always Trust. Then run tools/install.sh again."
    exit 1
}
echo "done — run tools/install.sh"
