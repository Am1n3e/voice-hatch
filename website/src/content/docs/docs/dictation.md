---
title: Dictation
description: Record, pause, format, and paste your voice.
---

## Record

1. Focus the text field you want to dictate into, or use any app if you only want a clipboard result.
2. Press **Control + Option + Space** or choose **Start Dictation** in the menu bar.
3. Speak normally. The compact widget at the top center shows the original app, selected profile, microphone activity, and recent recognized words.
4. Press the shortcut again or click the upward arrow to submit.

The complete transcript is accumulated in memory even though the widget only shows the most recent words.

## Controls

| Control | Action |
| --- | --- |
| App and profile selector | Show the applicable cleanup profiles and descriptions |
| Microphone | Pause or resume microphone capture |
| Upward arrow | Submit the current recording |
| Text-plus icon | Finalize dictation and record an additional cleanup instruction |
| Close icon | Cancel the current session |

Pausing stops microphone capture without discarding the speech already recorded. Paused speech is neither recorded nor transcribed.

## Cleanup

**Dictation** is the default profile. It uses local Ollama to fix punctuation, grammar and filler words while preserving your meaning. Select **No cleanup** to keep the raw transcript.

To provide a one-off instruction, click the text-plus icon after speaking your text. VoiceHatch begins a second recording; say how you want the text transformed and submit. Your instruction augments the selected profile and overrides conflicting formatting instructions. With No cleanup selected, the instruction alone is used.

See [Profiles](/docs/profiles/) for persistent prompts.

## Output

VoiceHatch copies the complete result to your clipboard before trying to paste. Automatic paste is attempted only when the original editable field is still focused and Accessibility permission is available. The app waits for shortcut modifiers to be released and rechecks focus before sending Command-V.

If paste is unavailable, fails, or the target changes, the clipboard contains your result. **Copy Last Result** in the menu restores the last successful output. If recognition fails after producing partial text, the recognized portion is copied and the widget shows **Partial copied**. If nothing was recognized, the clipboard stays unchanged.

Cancel discards the current session without changing the clipboard.
