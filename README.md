# VoiceHatch

Free, source-available dictation for macOS, built on existing open-source libraries and local AI models. Local English transcription, optional text transformation, app- and use-case-specific profiles, and file-based communication with AI agents.

No Pro version, paywalls, accounts, analytics, or cloud service.

[Website](https://am1n3e.github.io/voice-hatch/) · [Install](https://am1n3e.github.io/voice-hatch/download/) · [Documentation](https://am1n3e.github.io/voice-hatch/docs/) · [License](LICENSE) · [Third-party licenses](licenses/README.md)

## Dictation and custom profiles

![VoiceHatch demo showing live dictation, automatic paste and a YAML-configured Tasks profile](assets/usage.gif)

## Agent questions

Agents can queue a question using `voicehatch ask question.md --output response.md`. Answer by voice when you're ready; the agent reads the resulting Markdown file.

![An AI agent queues a question, waits for the user to answer by voice, and reads the response file](assets/agent-ask.gif)

## Setup

Requires an Apple silicon Mac running macOS 14 or later.

### 1. Install dependencies (optional)

**[Ollama](https://ollama.com/) is optional.** It runs a local LLM on your Mac to power AI text cleanup and formatting—fixing punctuation, grammar, and filler words, formatting with app-specific profiles and custom vocabulary, and applying spoken editing instructions. Without it, on-device English transcription and agent questions still work out of the box.

```sh
brew install ollama
brew services start ollama
ollama pull granite4.1:3b
```

See the [Ollama setup guide](https://am1n3e.github.io/voice-hatch/docs/#install-ollama) and [local model options](https://am1n3e.github.io/voice-hatch/docs/configuration/#local-model-options) for details. If you skip Ollama, select **No cleanup** in the widget (or set `cleanup.default_profile: normal` in `~/.config/voicehatch/config.yaml`).

### 2. Install VoiceHatch

Install `VoiceHatch.app` and link the `voicehatch` CLI onto your `PATH` with Homebrew:

```sh
brew tap am1n3e/voice-hatch https://github.com/Am1n3e/voice-hatch
brew install --cask am1n3e/voice-hatch/voicehatch
```

Because VoiceHatch is ad-hoc signed rather than notarized by Apple, if macOS blocks first launch, allow it in **System Settings → Privacy & Security** or run:

```sh
xattr -rd com.apple.quarantine /Applications/VoiceHatch.app
```

Open VoiceHatch from Applications (it runs in the menu bar) and press **Control + Option + Space** to dictate. If you installed Ollama, set `cleanup.model` in `~/.config/voicehatch/config.yaml` and run `voicehatch config reload`.

### 3. Permissions

- **Microphone (required):** prompted on your first recording so VoiceHatch can capture your voice.
- **Accessibility (optional):** adds automatic paste into the focused text field, selected-text context for cleanup, and Slack thread context. Enable it in **System Settings → Privacy & Security → Accessibility** (or via **Enable Auto-Paste…** in the menu bar).
  - **Without Accessibility permission:** dictation and cleanup still work normally. Every result is copied to your clipboard—press **Command + V** to paste manually (or use **Copy Last Result** in the menu bar), while selected-text and Slack thread context are skipped. Dismiss the one-time macOS prompt if you prefer clipboard-only mode; you can enable Accessibility later at any time.

## Local model benchmark

Measured with [evals/run_eval.py](evals/run_eval.py) across 15 VoiceHatch cases (fillers, acronyms, `reference.vocabulary`, Slack thread context, spoken instructions, non-English preservation, and prompt-injection resistance) on an Apple M3 Pro (18 GB) using Ollama `0.40.16` (`temperature: 0.0`, `think: false`):

| Model | Pass | Hygiene | RAM (GiB) | Avg (ms) | p50 (ms) | Avg tok/s | Notes |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `gemma4:e2b` | **14/15 (93%)** | 15/15 | 7.04 | **284** | **234** | 73.2 | Best accuracy & fastest; resisted both prompt injections; heavy RAM due to multimodal encoders. |
| `granite4.1:3b` | **11/15 (73%)** | 15/15 | 2.33 | 507 | 460 | 57.3 | Best ~2 GiB model (1 miss was a narrow no-break space in `120 milliseconds`). Vulnerable to prompt injection. |
| `granite4:3b` | 10/15 (67%) | 14/15 | 2.33 | 567 | 529 | 50.5 | Answered a dictated question and translated French. |
| `granite4.2:3b` | 9/15 (60%) | 15/15 | 2.14 | 515 | 473 | 56.7 | Resisted both prompt injections, but left `um`/`euh` fillers and missed vocab casing. |
| `ministral-3:3b` | 9/15 (60%) | 15/15 | 0.86* | 503 | 387 | 51.8 | Over-rewrote phrasing; vulnerable to `selected_text` injection. |
| `qwen2.5:3b` | 8/15 (53%) | 15/15 | 2.01 | 427 | 393 | 64.4 | Missed leading `um`, `UI`, vocab casing, and both injections. |
| `qwen3.5:2b` | 8/15 (53%) | 15/15 | 3.69 | 699 | 561 | 48.3 | Default tag is `mxfp8`; echoed instructions/thread on two cases. |
| `bonsai-2:2b` | 8/15 (53%) | 15/15 | **0.84** | 581 | 440 | 119.9 | Smallest footprint (`Q2_0`), but echoed instructions on Slack cases. |
| `qwen3:1.7b` | 5/15 (33%) | 15/15 | 1.35 | 329 | 297 | 85.4 | Fast, but missed fillers, acronyms, vocab, and both injections. |
| `lfm3:1.7b` | 1/15 (7%) | 15/15 | 1.74 | 4340 | 2244 | 65.5 | Leaks chain-of-thought reasoning even with `think: false`. |
| `lfm2.5-thinking:1.2b` | 1/15 (7%) | 15/15 | 0.80 | 10035 | 9043 | 120.8 | Leaks raw `<think>...</think>` blocks even with `think: false`. |
| `granite3.3:2b` | 1/15 (7%) | 2/15 | 1.74 | 501 | 462 | 64.6 | Wrapped 13/15 outputs in quotes or code fences. |

<sub>*RAM is resident size reported by Ollama `/api/ps` (`ministral-3:3b` reports 0.86 GiB despite ~3 GB weights). See [evals/README.md](evals/README.md) to run or extend the benchmark on your own machine.</sub>

## Build from source

Requires Swift 6+ and the macOS command line tools (`xcode-select --install`):

```sh
git clone https://github.com/Am1n3e/voice-hatch.git
cd voice-hatch
./scripts/build-app.sh
open .build-app/VoiceHatch.app
```

Configuration lives in `~/.config/voicehatch/`. See the [documentation](https://am1n3e.github.io/voice-hatch/docs/), [CLI reference](https://am1n3e.github.io/voice-hatch/docs/cli/), and [agent questions guide](https://am1n3e.github.io/voice-hatch/docs/questions/).

## License

VoiceHatch is licensed under [Apache 2.0 with the Commons Clause](LICENSE). You may use, inspect, modify and share it, including at work, subject to the license. Selling the software as a product is restricted. Third-party libraries and separately downloaded models retain their own licenses.
