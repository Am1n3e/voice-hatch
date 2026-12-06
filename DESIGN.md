# Local macOS Dictation and Meeting Assistant

## Overview

Build a native macOS application with two distinct recording modes: fast, context-aware dictation and a meeting assistant that produces transcripts, summaries, decisions, and action items. Both modes share the same on-device transcription infrastructure and local Ollama processing service.

The goal is a fully local alternative to AI dictation tools and meeting assistants, without meeting bots, cloud transcription, or uploading recordings to a third-party service. The initial target is an Apple M3 Pro with 18 GB of unified memory.

## 1. Recording modes

| | Dictation | Meeting assistant |
| --- | --- | --- |
| Global shortcut | `⌃ ⌥ Space` | `⌃ ⌥ M` |
| Audio sources | Microphone only | Microphone and system audio |
| Recording length | Short recordings | Full meetings |
| Processing | Context-aware text formatting | Timestamped transcription and speaker identification |
| Output | Automatically insert formatted text into the active application | Meeting summary, decisions, and personal and other participants' tasks |

## 2. Audio capture

Record the two sides of an online meeting as separate, synchronized audio tracks rather than mixing them immediately:

- `microphone.wav` — the local user's microphone.
- `system_audio.wav` — audio from the meeting application or system output.

Separate tracks help distinguish the user from other participants without relying entirely on speaker recognition. Headphones are recommended to reduce acoustic echo and leakage between tracks.

### Proposed native macOS APIs

- **Core Audio Taps:** Capture audio from selected applications on macOS 14.2 and later.
- **AVAudioEngine:** Capture microphone input.
- **ScreenCaptureKit:** An alternative capture implementation with separate microphone and system audio outputs on macOS 15 and later.

These native APIs avoid making a virtual audio driver such as BlackHole a requirement. Confirm API and OS compatibility during implementation.

Recording must be explicitly started by the user, visibly indicated, and performed with the appropriate macOS permissions and participant consent.

## 3. Processing pipelines

### Dictation

1. Start and stop microphone recording with the dictation shortcut.
2. Transcribe English speech locally while recording and finalize the accumulated transcript on stop. The widget displays the latest words that fit its width.
3. Format the text using Ollama, taking the active application's context into account.
4. Copy the resulting text to the clipboard and paste only if the same editable field focused at the start is still focused; otherwise keep the result on the clipboard.

### Meeting assistant

```mermaid
flowchart TD
    A[Meeting recording] --> B[Microphone track]
    A --> C[System audio track]
    B --> D[Transcription: Me]
    C --> E[Transcription and speaker diarization]
    D --> F[Merge by timestamp]
    E --> F
    F --> G[Ollama meeting analysis]
    G --> H[Meeting summary]
    G --> I[Decisions]
    G --> J[My action items]
    G --> K[Other action items]
```

FluidAudio is the proposed foundation for transcription and speaker diarization. Transcribe the microphone track as the local user and diarize the system audio to distinguish remote speakers. Merge the two transcripts in chronological order using their timestamps.

Speaker diarization separates voices but does not necessarily establish their real-world identities. Use speaker labels until identities can be established or confirmed by the user.

For long meetings, process transcript sections individually with Ollama, then consolidate their summaries, decisions, and action items into a single meeting result. Keep transcription and LLM processing stages separate to limit peak memory usage.

### Meeting analysis requirements

Use JSON Schema for structured Ollama responses. Every extracted task must include a timestamped evidence excerpt from the transcript. The analysis must:

- Distinguish confirmed assignments from suggested tasks.
- Separate the user's action items from other participants' action items.
- Preserve the speaker or owner when supported by the transcript.
- Never invent deadlines; use **Not specified** when none was stated.

## 4. Example meeting output

### Product weekly sync

*Example meeting · 42 minutes · 3 speakers · Processed locally*

#### Summary

The team reviewed the upcoming release, identified an API integration issue, and agreed to prioritize the dashboard improvements.

#### Decisions

- Move the release to Friday.
- Prioritize API integration.
- Defer reporting improvements.

#### My action items

| Task | Due | Transcript timestamp |
| --- | --- | --- |
| Review the API integration | Thursday | 12:34 |
| Send updated architecture diagram | Friday | 23:18 |
| Schedule follow-up with Alex | Not specified | 38:42 |

#### Other people's tasks

| Owner | Task |
| --- | --- |
| Alex | Update API documentation |
| Sarah | Validate release checklist |

The example illustrates the presentation of a meeting result. Actual extracted tasks must additionally retain their evidence excerpts and assignment status.

## 5. Proposed technology stack

| Component | Technology |
| --- | --- |
| Native macOS application | Swift + SwiftUI |
| Menu bar | `MenuBarExtra` |
| Global shortcuts | Carbon hotkeys or KeyboardShortcuts |
| Microphone recording | AVAudioEngine |
| System audio recording | Core Audio Taps |
| English streaming transcription | FluidAudio / Parakeet EOU 120M |
| Speaker diarization | FluidAudio |
| Silence detection | Silero VAD |
| Text formatting | Ollama |
| Meeting analysis | Ollama |
| Structured responses | JSON Schema |
| Local storage | SQLite / SwiftData |
| Text insertion | Accessibility API / pasteboard |

## 6. Ollama model candidates

Start with smaller models on the M3 Pro (18 GB). Benchmark model quality, latency, and memory usage before choosing defaults.

| Model | Recommended use |
| --- | --- |
| `qwen2.5:3b` | Fast dictation cleanup |
| `qwen2.5:7b` | More sophisticated formatting and meeting analysis |
| `gemma3:4b` | Alternative general-purpose model |
| `llama3.1:8b` | Meeting summaries and task extraction |

Ollama remains a separate local inference service. Integrate FluidAudio directly as a Swift package and avoid loading transcription and summarization models concurrently where possible to reduce peak memory usage.

## 7. Development roadmap

| Phase | Features |
| --- | --- |
| 1 | [Local dictation](PHASE_1.md): menu bar, recording widget, YAML configuration, global shortcut, microphone recording, transcription, Ollama cleanup, and text output |
| 2 | Application-specific profiles and context-aware formatting |
| 3 | Dual-track meeting recording, timestamps, and speaker labels |
| 4 | Summaries, decisions, and personal action items |
| 5 | Searchable meeting history, task review, and export |
| 6 | Integrations with Notion, Obsidian, Todoist, or Apple Reminders |

## 8. Architectural direction

Move from a standalone Python script to a native Swift macOS application. Share the audio transcription and local inference infrastructure between the two recording modes while retaining their separate capture and post-processing workflows.

Prioritize a reliable, fast dictation experience first. Then build the meeting assistant on top of the same local foundation, with independent audio tracks, timestamped speaker-attributed transcripts, and evidence-backed analysis.
