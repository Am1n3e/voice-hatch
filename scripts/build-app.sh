#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-debug}"
version="$(plutil -extract version raw -o - release.json)"
build_number="$(plutil -extract build raw -o - release.json)"
minimum_macos="$(plutil -extract minimumMacOS raw -o - release.json)"
swift build -c "$configuration"
bin_dir="$(swift build -c "$configuration" --show-bin-path)"
app_dir="${VOICEHATCH_APP_DIR:-$PWD/.build-app/VoiceHatch.app}"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$app_dir/Contents/Helpers"
cp "$bin_dir/VoiceHatch" "$app_dir/Contents/MacOS/VoiceHatch"
cp "$bin_dir/VoiceHatchCLI" "$app_dir/Contents/Helpers/voicehatch"
cat > "$app_dir/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>VoiceHatch</string>
  <key>CFBundleIdentifier</key><string>local.voicehatch</string>
  <key>CFBundleName</key><string>VoiceHatch</string>
  <key>CFBundleDisplayName</key><string>VoiceHatch</string>
  <key>CFBundleIconFile</key><string>VoiceHatch</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build_number</string>
  <key>LSMinimumSystemVersion</key><string>$minimum_macos</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>VoiceHatch records your microphone only when you start dictation and converts speech to text locally on your Mac.</string>
</dict>
</plist>
PLIST
icon_work="$(mktemp -d)"
trap 'rm -rf "$icon_work"' EXIT
mkdir -p "$icon_work/VoiceHatch.iconset"
swift scripts/generate-icon.swift "$icon_work/VoiceHatch.iconset"
iconutil -c icns "$icon_work/VoiceHatch.iconset" -o "$app_dir/Contents/Resources/VoiceHatch.icns"
# Include the license notices for the statically linked dependencies.
license_dir="$app_dir/Contents/Resources/Licenses"
mkdir -p "$license_dir"
cp .build/checkouts/Yams/LICENSE "$license_dir/Yams-LICENSE.txt"
cp licenses/LibYAML-LICENSE.txt "$license_dir/"
cp .build/checkouts/FluidAudio/LICENSE "$license_dir/FluidAudio-LICENSE.txt"
cp .build/checkouts/FluidAudio/ThirdPartyLicenses/* "$license_dir/"
# Ad-hoc signing is sufficient for a local development bundle.
codesign --force --sign - "$app_dir/Contents/Helpers/voicehatch" >/dev/null
codesign --force --sign - "$app_dir" >/dev/null
echo "$app_dir"
