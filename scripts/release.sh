#!/bin/bash
# Developer ID distribution. No upload to GitHub. --check only validates the local setup.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in ""|--check) ;; *) echo "Usage: scripts/release.sh [--check]" >&2; exit 2 ;; esac
for tool in notarytool stapler; do
  xcrun --find "$tool" >/dev/null || { echo "Install the Apple developer tools for $tool." >&2; exit 1; }
done
identities="$(security find-identity -v -p codesigning | awk -F '"' '$2 ~ /^Developer ID Application: / {print $2}')"
if [[ -z "$identities" ]]; then
  echo "No valid Developer ID Application certificate with a private key was found. Install one before distributing Brim." >&2
  exit 1
fi
if [[ -z "${BRIM_SIGN_IDENTITY:-}" && "$identities" != *$'\n'* ]]; then BRIM_SIGN_IDENTITY="$identities"; fi
if [[ -z "${BRIM_SIGN_IDENTITY:-}" ]] || ! grep -Fxq -- "$BRIM_SIGN_IDENTITY" <<< "$identities"; then
  echo "Set BRIM_SIGN_IDENTITY to the exact Developer ID Application name from security find-identity -v -p codesigning." >&2
  exit 1
fi
export BRIM_SIGN_IDENTITY
export NOTARY_PROFILE="${NOTARY_PROFILE:-brim-notary}"
if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null; then
  echo "Could not verify the notary profile. Check the network and xcrun notarytool store-credentials." >&2
  exit 1
fi
echo "Developer ID and Apple notary service are available."
if [[ "${1:-}" == --check ]]; then exit 0; fi
exec ./scripts/package.sh --notarize
