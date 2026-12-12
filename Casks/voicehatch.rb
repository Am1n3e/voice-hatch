# Generated from release.json by scripts/sync-cask.sh. Do not edit manually.
cask "voicehatch" do
  version "0.7.0"
  sha256 "41aa34f0a2e856a09409a416f13e79333acf26a8b113891c3d64ca47480f600e"

  url "https://github.com/Am1n3e/voice-hatch/releases/download/v#{version}/VoiceHatch-#{version}-arm64-preview.dmg"
  name "VoiceHatch"
  desc "Local on-device English dictation and optional AI cleanup"
  homepage "https://am1n3e.github.io/voice-hatch/"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "VoiceHatch.app"
  binary "#{appdir}/VoiceHatch.app/Contents/Helpers/voicehatch"

  uninstall quit: "local.voicehatch"

  zap trash: [
    "~/.config/voicehatch",
    "~/.local/state/voicehatch",
  ]

  caveats <<~EOS
    VoiceHatch is ad-hoc signed and not notarized by Apple.
    If macOS blocks it on first launch, open it via System Settings -> Privacy & Security
    or clear the quarantine attribute once:
      xattr -rd com.apple.quarantine /Applications/VoiceHatch.app

    After upgrading with Homebrew, toggle VoiceHatch off and back on under
    System Settings -> Privacy & Security -> Accessibility if auto-paste stops working.

    The voicehatch CLI is linked into your PATH automatically.
  EOS
end
