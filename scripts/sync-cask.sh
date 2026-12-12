#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

python3 - "$@" <<'PY'
import json
import re
import sys
from pathlib import Path

check_only = False
if sys.argv[1:] == ["--check"]:
    check_only = True
elif sys.argv[1:]:
    sys.exit("Usage: scripts/sync-cask.sh [--check]")

root = Path.cwd()
release = json.loads((root / "release.json").read_text(encoding="utf-8"))

version = release["version"]
minimum_macos = release["minimumMacOS"]
architecture = release["architecture"]
repository = release["repository"].rstrip("/")
dmg = release["dmg"]
url = dmg["url"]
sha256 = dmg["sha256"]
notarized = dmg["notarized"]

if not url or not url.startswith("https://"):
    sys.exit("release.json dmg.url must be an HTTPS URL")
if not sha256 or not re.fullmatch(r"[0-9a-fA-F]{64}", sha256):
    sys.exit("release.json dmg.sha256 must be a 64-character SHA-256 hex digest")
if not isinstance(notarized, bool):
    sys.exit("release.json dmg.notarized must be a boolean")

macos_names = {
    "14": ":sonoma",
    "14.0": ":sonoma",
    "15": ":sequoia",
    "15.0": ":sequoia",
    "26": ":tahoe",
    "26.0": ":tahoe",
}
macos_symbol = macos_names.get(minimum_macos)
if not macos_symbol:
    sys.exit(f"Unsupported minimumMacOS in release.json: {minimum_macos}")

if architecture != "arm64":
    sys.exit(f"Unsupported architecture in release.json: {architecture}")

cask_url = url.replace(version, "#{version}")

lines = [
    "# Generated from release.json by scripts/sync-cask.sh. Do not edit manually.",
    'cask "voicehatch" do',
    f'  version "{version}"',
    f'  sha256 "{sha256.lower()}"',
    "",
    f'  url "{cask_url}"',
    '  name "VoiceHatch"',
    '  desc "Local on-device English dictation and optional AI cleanup"',
    '  homepage "https://am1n3e.github.io/voice-hatch/"',
    "",
    "  depends_on arch: :arm64",
    f"  depends_on macos: {macos_symbol}",
    "",
    '  app "VoiceHatch.app"',
    '  binary "#{appdir}/VoiceHatch.app/Contents/Helpers/voicehatch"',
    "",
    '  uninstall quit: "local.voicehatch"',
    "",
    "  zap trash: [",
    '    "~/.config/voicehatch",',
    '    "~/.local/state/voicehatch",',
    "  ]",
]

if not notarized:
    lines += [
        "",
        "  caveats <<~EOS",
        "    VoiceHatch is ad-hoc signed and not notarized by Apple.",
        "    If macOS blocks it on first launch, open it via System Settings -> Privacy & Security",
        "    or clear the quarantine attribute once:",
        "      xattr -rd com.apple.quarantine /Applications/VoiceHatch.app",
        "",
        "    After upgrading with Homebrew, toggle VoiceHatch off and back on under",
        "    System Settings -> Privacy & Security -> Accessibility if auto-paste stops working.",
        "",
        "    The voicehatch CLI is linked into your PATH automatically.",
        "  EOS",
    ]

lines.append("end")
content = "\n".join(lines) + "\n"

cask_path = root / "Casks" / "voicehatch.rb"
if check_only:
    current = cask_path.read_text(encoding="utf-8") if cask_path.exists() else ""
    if current != content:
        sys.exit("Casks/voicehatch.rb is out of sync with release.json. Run ./scripts/sync-cask.sh")
    print("Casks/voicehatch.rb is up to date.")
else:
    cask_path.parent.mkdir(parents=True, exist_ok=True)
    cask_path.write_text(content, encoding="utf-8")
    print(f"Wrote {cask_path.relative_to(root)}")
PY
