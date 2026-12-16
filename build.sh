#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
configuration="${1:-release}"
if [[ "$configuration" != "debug" && "$configuration" != "release" ]]; then
  echo "Usage: ./build.sh [debug|release]" >&2
  exit 2
fi
# Keep caches in the project so the CLI also works in restricted workspaces.
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
swift build --disable-sandbox --build-system native --cache-path "$PWD/.build/spm-cache" --manifest-cache local -c "$configuration"
binary_directory="$(swift build --disable-sandbox --build-system native --cache-path "$PWD/.build/spm-cache" --manifest-cache local -c "$configuration" --show-bin-path)"
app="$PWD/dist/Brim.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary_directory/Brim" "$app/Contents/MacOS/.Brim.build"
mv -f "$app/Contents/MacOS/.Brim.build" "$app/Contents/MacOS/Brim"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp THIRD_PARTY_NOTICES.md "$app/Contents/Resources/THIRD_PARTY_NOTICES.md"
cp scripts/brim "$app/Contents/Resources/brim"
if [[ -f Resources/Brim.icns ]]; then cp Resources/Brim.icns "$app/Contents/Resources/Brim.icns"; fi
# Translations: one folder per language (English is the development language, Danish is translated).
for lproj in Resources/*.lproj; do rm -rf "$app/Contents/Resources/$(basename "$lproj")"; cp -R "$lproj" "$app/Contents/Resources/"; done
printf 'APPL????' > "$app/Contents/PkgInfo"
# Finder and iCloud Drive (a project on the Desktop, say) leave extended attributes on files, which codesign refuses
# as "detritus". Nothing in the bundle needs one.
xattr -cr "$app" 2>/dev/null || true
# Developer ID / Apple Development can be supplied explicitly for distribution.
# Default local builds reuse one project-only certificate so the designated
# requirement stays stable across source changes and clean builds.
if [[ -n "${BRIM_SIGN_IDENTITY:-}" ]]; then
  sign_flags=(--force --sign "$BRIM_SIGN_IDENTITY")
  # BRIM_HARDENED=1 enables the hardened runtime and entitlements that notarization requires.
  if [[ "${BRIM_HARDENED:-0}" == "1" ]]; then
    sign_flags+=(--options runtime --timestamp --entitlements Resources/Brim.entitlements)
  fi
  codesign "${sign_flags[@]}" "$app"
else
  ./scripts/sign-local.sh "$app"
fi
codesign --verify --strict "$app"
echo "Built $app"
