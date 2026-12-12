---
title: Troubleshooting
description: Resolve issues with recording, output, models, configuration and agent questions.
---

## Recording

### The widget doesn't appear

Check that VoiceHatch is running in the menu bar and try **Start Dictation**. If the shortcut conflicts with another app, change `shortcut` in [config.yaml](/docs/configuration/) and reload.

### The first recording takes time

The speech model is downloaded and loaded on first use. An internet connection is needed for the initial download; later recognition runs locally.

### The submit buttons are disabled

Wait until text appears in the widget. If there is no speech, pressing the shortcut again cancels the session. Check microphone permission in **System Settings → Privacy & Security → Microphone**, and make sure the recording is not paused.

## Text is copied instead of pasted

Clipboard output is the fallback when the original editable field is unavailable, focus or selection has changed, or macOS rejects automatic paste.

- Enable VoiceHatch in **System Settings → Privacy & Security → Accessibility**, or choose **Enable Auto-Paste…** from its menu.
- Focus the intended field before starting dictation and keep it focused until submission completes.
- Press Command-V to paste manually, or use **Copy Last Result**.

For a local rebuild or an ad-hoc signed Homebrew upgrade (`brew upgrade --cask voicehatch`), macOS may retain an outdated Accessibility entry. Toggle VoiceHatch off and back on—or remove the stale entry and re-add the application bundle—in **System Settings → Privacy & Security → Accessibility**.

## Text transformation fails

Check that Ollama is running on the configured loopback endpoint, that the selected local model is installed, and that generation finishes within the configured timeout. Select **No cleanup** to bypass Ollama and test speech recognition alone. If transformation fails, the raw transcript is copied to the clipboard.

## Profiles don't appear or reload fails

Check the file extension (`.yaml` or `.yml`), YAML syntax, and named prompts. Only one profile file may declare a given app. Shared prompts appear in all apps; app-specific prompts appear for the matching source app.

Run `voicehatch config validate` to check the files, then `voicehatch config reload` to apply valid changes. If validation fails, VoiceHatch retains its previous settings. See [Profiles](/docs/profiles/) for the format.

## No Slack context badge

The selected prompt must request Slack thread context. Focus the reply field in an open Slack thread and ensure Accessibility permission is enabled. Not every Slack view exposes its messages; without context, the text can still be transformed.

## Agent questions

### A queued question doesn't appear

Check that the CLI command succeeded and VoiceHatch is running. If using `VOICEHATCH_STATE_DIR`, ensure the app and CLI use the same value. Open the menu bar item to refresh the pending list.

### The answer file hasn't appeared

The `ask` command only queues the question. The file is created when the user successfully submits a spoken answer. If recording is canceled or writing fails, the question remains pending. Make sure any explicit output path has a writable parent directory and isn't occupied by another file. See [Agent questions](/docs/questions/#filesystem-guarantees).
