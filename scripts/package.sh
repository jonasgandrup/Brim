#!/bin/bash
# Local builds have a distinct filename. Only scripts/release.sh creates a public download.
set -euo pipefail
cd "$(dirname "$0")/.."
notarize=false
case "${1:-}" in
  --notarize)
    : "${BRIM_SIGN_IDENTITY:?Run scripts/release.sh with Developer ID configured}"
    : "${NOTARY_PROFILE:?Set a notarytool keychain profile}"
    notarize=true
    BRIM_HARDENED=1 ./build.sh release ;;
  "")
    if [[ -n "${BRIM_SIGN_IDENTITY:-}" && "$BRIM_SIGN_IDENTITY" != "-" ]]; then
      echo "Use scripts/release.sh for Developer ID distribution." >&2; exit 2
    fi
    ./build.sh release ;;
  *) echo "Usage: scripts/package.sh" >&2; exit 2 ;;
esac
app="$PWD/dist/Brim.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
image="$PWD/dist/Brim-$version.dmg"
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
notarize_and_staple() {
  local submission="$1" target="$2" result
  result="$(xcrun notarytool submit "$submission" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
  if [[ "$(printf '%s' "$result" | plutil -extract status raw -o - -)" != "Accepted" ]]; then
    echo "$result" >&2; exit 1
  fi
  xcrun stapler staple "$target"
  xcrun stapler validate "$target"
}
# The installed app must also pass an offline assessment after the image is ejected.
if "$notarize"; then
  ditto -c -k --keepParent "$app" "$staging/Brim.zip"
  notarize_and_staple "$staging/Brim.zip" "$app"
  rm "$staging/Brim.zip"
  codesign --verify --strict --deep "$app"
  spctl --assess --type execute --verbose "$app"
fi
/usr/bin/ditto "$app" "$staging/Brim.app"
ln -s /Applications "$staging/Applications"
out="$(mktemp -d "$PWD/dist/.package.XXXXXX")"
trap 'rm -rf "$staging" "$out"' EXIT
candidate="$out/Brim-$version.dmg"
/usr/bin/hdiutil create -volname "Brim $version" -srcfolder "$staging" -format UDZO -quiet "$candidate"
/usr/bin/hdiutil verify -quiet "$candidate"
if "$notarize"; then
  codesign --force --sign "$BRIM_SIGN_IDENTITY" --timestamp "$candidate"
  notarize_and_staple "$candidate" "$candidate"
  spctl --assess --type open --context context:primary-signature --verbose "$candidate"
  label="Ready to distribute"
else
  image="$PWD/dist/Brim-$version-local.dmg"
  label="Local test build only, not notarized"
fi
mv -f "$candidate" "$image"
echo "$label: $image"
/usr/bin/shasum -a 256 "$image"
