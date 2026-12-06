# Phase 1 — Local Dictation

**Status:** Phase 1 in progress — UI, microphone capture, English-only live transcription, automatic text output, and conditional Ollama cleanup implemented.

## 1. Goal

A lightweight native macOS menu bar application that turns speech into clean, ready-to-use text.

```mermaid
flowchart LR
    A[Microphone stream] --> B[Live English transcription]
    B --> C[Ollama cleanup prompt]
    C --> D[Text output]
```

Press a global shortcut, speak, press it again, and receive the cleaned text in the application where you started dictating. All audio and text processing stays on the Mac.

Phase 1 has only two user interface surfaces: a menu bar item and a small floating recording widget. All settings and prompts are configured through YAML files.

## 2. User workflow

1. Place the cursor in any application's text field.
2. Press `⌃ ⌥ Space` to start dictation.
3. A floating recording widget appears and shows that the microphone is active.
4. Speak normally; local FluidAudio transcription runs continuously and shows the most recent recognized words next to the waveform.
5. Press the same shortcut to stop recording.
6. The app drains the remaining audio and finalizes the full transcript.
7. Ollama cleans the transcript using the configured prompt.
8. The app copies the result to the clipboard, then attempts paste only if the same editable field was focused when dictation started and is still focused.
9. The widget disappears once output is delivered.

The widget must not steal keyboard focus. The original focused editable field and insertion-point metadata are captured as the first action of the recording shortcut. If no editable field was initially focused, the target or selection changes, Accessibility permission is unavailable, or a safe insertion cannot be made, the result stays on the clipboard.

## 3. User interface

### Menu bar

The menu bar icon reflects the current state: idle, recording, processing, or error.

Menu items:

- Start / Stop Dictation — displays the configured shortcut.
- Cancel — available during recording or processing.
- Copy Last Result — available when a result exists in the current app session.
- Cleanup Profile — manually select a named YAML prompt before or during dictation.
- Enable Auto-Paste — requests macOS Accessibility permission when it has not been granted.
- Open Config — opens the YAML files' directory in Finder.
- Reload Config — validates and reloads YAML files.
- Quit.

No main application window, settings screen, account, or history browser. Native macOS permission prompts are allowed.

### Recording widget

A compact, non-activating floating pill, always centered near the top of the screen, below the menu bar. The recording view is 244 points wide and 56 points high, with no title or badges. The top row places the original application icon and name at the far left, followed by the cleanup profile selector in equally sized columns, then small stop/cancel icons; long application names truncate with an ellipsis; there is no timer. The bottom row places the recording indicator and compact waveform on the left, followed by the latest whole words that fit the remaining width; all text remains in the full transcript. It is visible only during an active session or brief status feedback.

| State | Widget content |
| --- | --- |
| Preparing model | Progress indicator while the local streaming model loads |
| Recording | Red recording indicator, small microphone level visualization, selected prompt profile, small stop and cancel controls; latest recognized words below |
| Finalizing | Progress indicator while remaining audio is processed |
| Cleaning | Progress indicator and “Cleaning…” |
| Output | Brief confirmation: “Pasted” or “Copied” |
| Error | Short actionable message; dismiss without losing a recoverable result |

The waveform reflects microphone level; the recent-word line reflects live recognition. Escape while recording or processing cancels the session when the shortcut can be handled without interfering with the user's application. The widget always has an explicit cancel control.

## 4. Configuration files

All user-editable configuration lives in:

```text
~/.config/voicehatch/
├── config.yaml
└── profiles/
    ├── general.yaml
    ├── slack.yaml
    └── orca.yaml
```

**VoiceHatch** is the application name. The files below define the proposed initial configuration contract, not installed files.

### config.yaml

```yaml
version: 1

shortcut: "ctrl+alt+space"

recording:
  input_device: default
  max_duration_seconds: 300

transcription:
  engine: fluidaudio
  model: parakeet-eou

cleanup:
  provider: ollama
  base_url: "http://127.0.0.1:11434"
  model: "qwen2.5:3b"
  temperature: 0.0
  timeout_seconds: 60


```

| Setting | Meaning |
| --- | --- |
| `shortcut` | Global toggle shortcut. |
| `recording.input_device` | Default macOS microphone or a configured device identifier. |
| `recording.max_duration_seconds` | Stop and process a recording once the duration limit is reached. |
| `transcription.engine` | Local speech-to-text engine. Phase 1 implements FluidAudio only. |
| `transcription.model` | Fixed English streaming model: `parakeet-eou`. No batch or alternate model. |
| `cleanup.base_url` | Local Ollama service address; loopback connections only in Phase 1. |
| `cleanup.model` | Installed Ollama model used for cleanup. |
| `cleanup.temperature` | Model sampling temperature. |
| `cleanup.timeout_seconds` | Maximum time to wait for each cleanup request. |

Parakeet EOU is the only speech recognizer. The Ollama model is a proposed cleanup default.

### Profile files

Each file in `profiles/` defines one app profile and multiple named prompts. The filename is the profile identifier.

```yaml
version: 1
app: Orca
default_prompt: tasks
prompts:
  tasks:
    system: |
      Break task requests into concise actionable bullets.
      Return only the transformed text.
  concise:
    system: |
      Clean up text without altering meaning.
      Return only the transformed text.
```

Omit `app` for shared prompts. An app profile may specify its default prompt or leave it unset to start in Normal. Normal is always available and never calls Ollama. The recording selector shows shared and app-specific prompts; idle selection may explicitly override the next recording. Reloading validates all YAML files together and does not change an active session. Selected prompts and the transcript are sent as separate messages to the local model, with no document context.


### Loading and validation

- Create default YAML files on first launch if they do not already exist. Never overwrite user-edited files.
- Load both files on startup and on **Reload Config**.
- Validate schema versions, types, accepted values, numeric ranges, shortcut, local Ollama address, and the selected prompt reference.
- Apply a valid configuration atomically to the next dictation session. Each active session retains its starting configuration.
- If reload fails, keep the last valid configuration and display the file and setting that need correction.
- If initial configuration is invalid and no previous valid configuration is available, keep recording disabled until corrected. The menu remains usable.
- Report shortcut conflicts clearly; retain the previous shortcut if a reload cannot register the new one.

## 5. Pipeline components

| Component | Responsibility |
| --- | --- |
| Configuration | Decode, validate, and reload YAML settings and prompts. |
| Shortcut controller | Register the global shortcut and dispatch start/stop events. |
| Audio recorder | Capture microphone audio with AVAudioEngine; pass ordered chunks to the streaming recognizer; expose duration and audio level. |
| Transcriber | Consume live audio chunks through FluidAudio Parakeet EOU (English); publish partial text and finalize the accumulated transcript on stop. |
| Cleaner | Call the local Ollama service with the selected prompt; return cleaned text. |
| Output | Deliver text using macOS pasteboard and simulated paste when permitted. |
| Session controller | Coordinate state transitions, cancellation, errors, and output. |
| Menu bar / widget | Reflect session state and expose user controls. |

The native app uses Swift and SwiftUI, with AppKit where needed for a non-activating overlay and paste handling. A Swift YAML decoder such as Yams is a proposed dependency.

Keep transcription, cleanup, and output behind separate interfaces so they can be tested independently and reused or replaced in later phases.

### Session lifecycle

```text
Idle → Prepare model → Recording + Streaming → Finalizing → Cleaning → Delivering → Idle

Any active state → Cancel → Idle
No speech or transcription failure → Feedback → Idle
Cleanup failure → Recover raw text
```

When Normal is selected, skip the Cleaning state and do not call Ollama. Only one session may run at a time. The recording shortcut toggles recording; pressing it while processing does not start another session. Ignore stale asynchronous results after cancellation so canceled text is never inserted.

## 6. Output behavior

Output routing is automatic and fixed:

- At the start of dictation, capture the frontmost application and its focused editable text field, including available selection metadata. Do not read the field's text or document contents.
- Copy the completed transcript to the system clipboard before attempting paste.
- Paste only when the initial target was editable, is not protected or secure, is still the same focused field, and automatic paste permission is available. Do not activate or refocus an application.
- If there was no initial editable field, focus or selection changed, permission is unavailable, or paste fails, the transcript remains on the clipboard.
- If recognition or cleanup fails after producing usable text, copy the best available raw or partial transcript only; do not paste an incomplete result.
- For empty, silent, or canceled recordings, leave the clipboard and existing text unchanged.
- If the clipboard itself is unavailable, retain the result in memory for **Copy Last Result** and show an error.
- Successful paste intentionally leaves the transcript on the clipboard. The widget indicates “Pasted,” “Copied,” or “Partial copied.”

The user must grant macOS Accessibility permission for automatic paste; clipboard delivery works without it.

## 7. Reliability and privacy

- Record only after an explicit start action and always display a recording indicator.
- Request microphone permission and request Accessibility permission only when automatic paste is needed.
- Use local audio capture, local transcription and loopback Ollama requests. No audio or transcripts are sent to cloud services. Initial model downloads, if required, are separate from processing user audio.
- Start and stop capture reliably and release the microphone immediately upon stopping or canceling.
- Keep microphone chunks in a bounded in-memory stream; do not write recordings to disk.
- Do not persist audio, transcripts, or cleaned text as history. Keep the most recent result in memory for recovery; the system clipboard may retain delivered text.
- Keep logs useful for troubleshooting without including recording contents, raw transcripts, or cleaned text.
- Missing models, unavailable microphones, denied permissions, invalid config, and an unavailable Ollama service must produce clear, recoverable errors.
- Do not automatically launch a new recording after an error.

## 8. Acceptance criteria

Phase 1 is complete when:

1. The app can run as a menu bar application without a main window.
2. The configured global shortcut toggles recording from another application.
3. The recording overlay shows audio activity, the selected cleanup profile, and the latest live-transcribed words without stealing focus.
4. A short recording is transcribed locally, cleaned using the selected YAML prompt, and pasted into the intended application.
5. Clipboard-only output works independently of Accessibility permission.
6. Editing and reloading YAML can change the shortcut or prompt without recompiling. Speech model and output routing are fixed.
7. Invalid configuration does not corrupt the last valid configuration.
8. Canceling during capture or processing never inserts text.
9. No-speech recordings do not produce fabricated output or change the clipboard.
10. If Ollama fails after transcription, the raw transcript is copied to the clipboard.
11. Switching applications during a session does not cause text to be pasted into an unintended application.
12. Audio processing and inference work locally once the required models are installed, including offline.
13. No audio files or persistent meeting or dictation history are created.

Measure transcription time, cleanup time, and total stop-to-output latency on the target M3 Pro (18 GB) before setting a fixed performance target.

## 9. Out of scope

- System audio capture and meeting recording.
- Speaker diarization, summaries, and action-item extraction.
- Active-document context and language-specific profiles. App-name-based prompt selection is included.
- Streaming text insertion or continuous listening. Live transcription during an explicitly started dictation is required.
- Batch transcription, alternate speech models, and multilingual transcription.
- Graphical settings, history, search, and exports.
- Cloud transcription or cloud LLM providers.
- External integrations and task management.

## 10. Implementation sequence

1. Native menu bar shell, YAML configuration loader, and global shortcut.
2. Microphone recording and non-activating widget.
3. Local English streaming transcription with FluidAudio Parakeet EOU.
4. Ollama cleanup with named YAML prompts.
5. Paste and clipboard output.
6. Cancellation, validation, recoverable errors, and end-to-end tests.
7. Model and latency benchmarking on the target Mac.
