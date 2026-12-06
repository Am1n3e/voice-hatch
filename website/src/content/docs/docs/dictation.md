---
title: Dictation
description: Record, transcribe, transform and deliver your text.
---

![VoiceHatch recording widget showing the source app, selected profile, microphone, live transcript and submission controls](/recording-widget.png)

## Record

1. Focus the text field you want to dictate into, or use any app if you only want the result on your clipboard.
2. Press **Control + Option + Space** (the default shortcut) or choose **Start Dictation** from the menu bar.
3. Speak normally. The widget shows the source app, selected profile, microphone activity and recent recognized words. The complete transcript is retained in memory, even when only the last few words fit in the widget.
4. Once text appears, press the shortcut again or click the upward arrow to submit.

Pressing the shortcut again before any text appears cancels the session instead of submitting it. The submit controls are disabled until text is recognized.

## Controls

| Control | Action |
| --- | --- |
| App and profile | Choose an applicable prompt manually |
| Microphone | Pause or resume capture |
| Upward arrow | Submit |
| Speech bubble with plus | Submit, then record a spoken instruction |
| X | Cancel the session |

Pausing keeps the previously recorded speech, but does not capture new audio. A red dot on the VoiceHatch menu bar icon indicates active recording; it disappears when paused or stopped.

## Transform the text

The selected profile determines what is sent to your local Ollama model.

- **Default** (`general/dictation`): fixes punctuation, grammar and filler words while preserving meaning.
- **No cleanup** (`normal`): delivers the original transcript without calling Ollama.
- **Custom prompts:** format text for an app or use case, such as a Slack reply or a to-do list in Notes.

VoiceHatch selects an app-specific default when one is configured. You can override the selection for the current recording. See [Profiles](/docs/profiles/) and [Conversation context](/docs/context/).

### Add a spoken instruction

Once your first dictation has text, click the speech bubble with a plus. VoiceHatch keeps the original transcript and starts a second recording. Say how you want the text transformed, then submit once the instruction has been recognized.

The instruction augments the selected prompt, overriding conflicting formatting instructions. With No cleanup selected, the spoken instruction alone is used. Canceling either stage discards the session.

## Output

VoiceHatch copies the complete result to the clipboard before attempting to paste into the original text field. Automatic paste requires Accessibility permission and the same focused field and selection as when dictation began. If pasting is unavailable or fails, the result stays on the clipboard.

If transformation fails, the raw transcript is copied instead. If transcription fails after recognizing some text, the partial transcript is recovered to the clipboard. Canceling or recording silence leaves the clipboard unchanged. **Copy Last Result** in the menu bar restores the most recent result.
