#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# This script creates an ad-hoc-signed development preview, not a notarized release.
[[ ${1:-} == --preview && $# == 1 ]] || { echo "Usage: $0 --preview" >&2; exit 2; }
[[ $(uname -m) == arm64 ]] || { echo "VoiceHatch requires Apple silicon." >&2; exit 1; }

version="$(plutil -extract version raw -o - release.json)"
output_dir="$PWD/.build-app/releases"
app_dir="$PWD/.build-app/release/VoiceHatch.app"
dmg="$output_dir/VoiceHatch-$version-arm64-preview.dmg"
mkdir -p "$output_dir"
[[ ! -e "$dmg" ]] || { echo "DMG already exists: $dmg" >&2; exit 1; }

VOICEHATCH_APP_DIR="$app_dir" ./scripts/build-app.sh release
codesign --verify --deep --strict "$app_dir"
[[ $(lipo -archs "$app_dir/Contents/MacOS/VoiceHatch") == arm64 ]]
[[ $(lipo -archs "$app_dir/Contents/Helpers/voicehatch") == arm64 ]]

staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
ditto "$app_dir" "$staging/VoiceHatch.app"
ln -s /Applications "$staging/Applications"
hdiutil create -volname VoiceHatch -srcfolder "$staging" -format UDZO -imagekey zlib-level=9 "$dmg"
hdiutil verify "$dmg"
(cd "$output_dir" && shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256")
printf '\nDevelopment preview (ad-hoc signed, not notarized):\n%s\n' "$dmg"
cat "$dmg.sha256"
