# Changelog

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
