# Changelog

## 0.6.0

Homebrew Cask distribution, selected-text context, multi-app profiles, and more reliable auto-paste.

- Homebrew Cask distribution directly from the repository (`brew tap am1n3e/voice-hatch https://github.com/Am1n3e/voice-hatch && brew install --cask am1n3e/voice-hatch/voicehatch`), including automatic `voicehatch` CLI linking.
- Capture highlighted text as untrusted reference context (`selected_text`) when starting dictation with the keyboard shortcut, excluding secure and protected fields.
- Support multiple applications per profile YAML (`app: [Slack, Microsoft Teams]`) while keeping Slack thread context scoped to Slack.
- Improve Accessibility focus reliability for Chromium/Electron apps using system-wide keyboard focus, app-activation AX pre-warming, and code-only auto-paste diagnostics in `~/Library/Logs/VoiceHatch/auto-paste.log`.
- Simplify documentation by merging installation into the overview, plus light/dark theme contrast fixes across the website and docs.

## 0.5.0

Initial VoiceHatch development release.

- Native macOS menu bar and compact top-center recording widget.
- Streaming English speech recognition using FluidAudio Parakeet EOU.
- Safe automatic text insertion with clipboard fallback.
- YAML cleanup profiles, app-specific prompts and reference vocabulary.
- Optional Slack thread context and spoken cleanup instructions.
- Microphone pause and resume.
- Submit controls enable only after text recognition; the shortcut cancels empty recordings.
- The menu bar keeps the VoiceHatch logo and shows a red dot during recording.
- Configuration CLI: initialize profiles, validate and reload.
- Queue agent questions from Markdown files and atomically save spoken answers to the requested paths.
