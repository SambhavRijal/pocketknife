#!/bin/sh
# Creates the self-signed code-signing certificate that every Pocketknife release is signed with,
# and (if the GitHub CLI is set up) stores it as the two secrets the release workflow reads.
#
# Why: macOS remembers privacy permissions (Screen Recording, Accessibility, Camera…) by the app's
# code signature. Ad-hoc builds get a new signature every release, so users had to grant them
# again after each update. A stable certificate keeps the signature's identity the same.
#
# Run once:  sh Packaging/signing/make-signing-cert.sh
# Keep the folder it creates (~/.pocketknife-signing) backed up and out of git. Losing it means
# a new certificate, and users re-granting permissions one more time.
set -eu

NAME="Pocketknife Release Signing"
REPO="${POCKETKNIFE_REPO:-SambhavRijal/pocketknife}"
DIR="${1:-$HOME/.pocketknife-signing}"
OPENSSL=/usr/bin/openssl   # macOS's LibreSSL: writes a .p12 that `security import` accepts

mkdir -p "$DIR"
chmod 700 "$DIR"
cd "$DIR"

if [ -e signing.p12 ]; then
    echo "A certificate already exists in $DIR (signing.p12)."
    echo "Reuse it: making a new one would reset permissions for every user again."
    echo "To upload it to GitHub again:"
    echo "  base64 -i \"$DIR/signing.p12\" | gh secret set MACOS_SIGNING_P12 --repo $REPO"
    echo "  gh secret set MACOS_SIGNING_PASSWORD --repo $REPO < \"$DIR/signing-password.txt\""
    exit 1
fi

cat > cert.cnf <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF

# 20-year certificate: the identity has to outlive every release.
"$OPENSSL" req -x509 -newkey rsa:2048 -sha256 -nodes -days 7300 \
    -keyout signing.key -out signing.crt -config cert.cnf 2>/dev/null

PASSWORD="$("$OPENSSL" rand -base64 24)"
"$OPENSSL" pkcs12 -export -inkey signing.key -in signing.crt -name "$NAME" \
    -out signing.p12 -passout "pass:$PASSWORD"
printf '%s' "$PASSWORD" > signing-password.txt
chmod 600 signing.key signing.p12 signing-password.txt

echo "Created $DIR/signing.p12 (\"$NAME\")."
echo "SHA-256 fingerprint:"
"$OPENSSL" x509 -in signing.crt -noout -fingerprint -sha256

if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    base64 -i signing.p12 | gh secret set MACOS_SIGNING_P12 --repo "$REPO"
    printf '%s' "$PASSWORD" | gh secret set MACOS_SIGNING_PASSWORD --repo "$REPO"
    echo "Stored MACOS_SIGNING_P12 and MACOS_SIGNING_PASSWORD in $REPO's Actions secrets."
else
    echo
    echo "GitHub CLI isn't set up, so add the two secrets by hand:"
    echo "  github.com/$REPO ▸ Settings ▸ Secrets and variables ▸ Actions ▸ New repository secret"
    echo "  MACOS_SIGNING_P12      = output of: base64 -i \"$DIR/signing.p12\" | pbcopy"
    echo "  MACOS_SIGNING_PASSWORD = output of: pbcopy < \"$DIR/signing-password.txt\""
fi
