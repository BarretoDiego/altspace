#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# One-time: creates a stable self-signed code-signing identity so macOS keeps the
# Accessibility and Screen Recording grants across rebuilds.
# Needs your macOS password once (Keychain trust prompt).
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p .signing
cd .signing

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
