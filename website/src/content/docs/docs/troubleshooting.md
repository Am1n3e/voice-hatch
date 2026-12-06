---
title: Troubleshooting
description: Resolve common model, permission, shortcut and configuration issues.
---

## The widget doesn't show

Check that VoiceHatch is open and visible in the menu bar. Try **Start Dictation** from the menu. If the global shortcut conflicts with another application, select another modifier-key combination in config.yaml and reload.

## The first recording takes time

The streaming model is downloaded and loaded on first use. FluidAudio caches models in `~/Library/Application Support/FluidAudio/Models/`. An internet connection is needed for the download; subsequent dictation runs locally.

## The text is copied instead of pasted

This is the intended fallback if no editable field was initially focused, the focus changes, or macOS rejects automatic paste.

- Enable VoiceHatch in **System Settings → Privacy & Security → Accessibility**, or choose **Enable Auto-Paste…** from the menu.
- Make sure the intended input was focused before starting and remains focused on submit.
- Press Command-V to paste manually, or use **Copy Last Result**.

For development builds, ad-hoc signing changes with a rebuild. macOS may retain a stale enabled Accessibility entry. Remove the stale VoiceHatch (or former Transcribe) entry and re-add the current app bundle.

## Cleanup fails

Check that Ollama is running at the configured loopback endpoint and that the configured model is installed. Try No cleanup to separate speech recognition from formatting. If cleanup fails, the raw transcript is copied.

## Profiles don't appear or reload fails

Check the YAML file extension and syntax. Each profile needs a valid version and named prompts. The same application cannot be declared by multiple profiles. Use:

```sh
voicehatch config validate
voicehatch config reload
```

The CLI reports the invalid field or file when possible. Reload preserves the previous settings if validation fails.

## No Slack context badge

The selected prompt needs a Slack context policy, the original Slack thread reply field must be focused, and VoiceHatch must have Accessibility access. Not every Slack view exposes the associated message list. If context cannot be captured, cleanup still runs without it.
