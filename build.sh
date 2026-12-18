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
# The bundle is put together and signed in a folder of its own, then copied into dist/. A project on the Desktop or in
# Documents may be synced by iCloud Drive, which tags files with extended attributes codesign refuses as "detritus",
# and tags them again after they're cleared. Nothing is copied with its attributes, so none reach the bundle.
stage="$(mktemp -d "${TMPDIR:-/tmp}/brim-build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/Brim.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp -X "$binary_directory/Brim" "$bundle/Contents/MacOS/Brim"
cp -X Resources/Info.plist "$bundle/Contents/Info.plist"
cp -X THIRD_PARTY_NOTICES.md "$bundle/Contents/Resources/THIRD_PARTY_NOTICES.md"
cp -X scripts/brim "$bundle/Contents/Resources/brim"
if [[ -f Resources/Brim.icns ]]; then cp -X Resources/Brim.icns "$bundle/Contents/Resources/Brim.icns"; fi
# Translations: one folder per language (English is the development language, Danish is translated).
for lproj in Resources/*.lproj; do cp -R -X "$lproj" "$bundle/Contents/Resources/"; done
printf 'APPL????' > "$bundle/Contents/PkgInfo"
xattr -cr "$bundle" 2>/dev/null || true
# Developer ID / Apple Development can be supplied explicitly for distribution.
# Default local builds reuse one project-only certificate so the designated
# requirement stays stable across source changes and clean builds.
if [[ -n "${BRIM_SIGN_IDENTITY:-}" ]]; then
  sign_flags=(--force --sign "$BRIM_SIGN_IDENTITY")
  # BRIM_HARDENED=1 enables the hardened runtime and entitlements that notarization requires.
  if [[ "${BRIM_HARDENED:-0}" == "1" ]]; then
    sign_flags+=(--options runtime --timestamp --entitlements Resources/Brim.entitlements)
  fi
  codesign "${sign_flags[@]}" "$bundle"
else
  ./scripts/sign-local.sh "$bundle"
fi
codesign --verify --strict "$bundle"
# A Brim running from dist/ keeps its own files: the old ones are unlinked, not written over.
mkdir -p dist
rm -rf "$app"
/usr/bin/ditto "$bundle" "$app"
echo "Built $app"

# One-time measurement on an ephemeral GitHub-hosted Mac. Start and stop only this build.
if [[ "${GITHUB_ACTIONS:-}" == "true" && "$configuration" == "release" ]]; then
  python3 - "$app/Contents/MacOS/Brim" <<'PY'
import subprocess, sys, time
brim = subprocess.Popen([sys.argv[1], "-hasLaunched", "YES", "-showOnExternal", "YES"],
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    time.sleep(6)
    if brim.poll() is None:
        subprocess.run(["python3", "scripts/profile-brim.py", "--pid", str(brim.pid), "--seconds", "24"], check=True)
    else:
        raise SystemExit("Brim exited before sampling")
finally:
    if brim.poll() is None:
        brim.terminate()
        brim.wait(timeout=10)
PY
fi
