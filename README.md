# VoiceHatch

Free, source-available dictation for macOS, built on existing open-source libraries and local AI models. Local English transcription, optional text transformation, app- and use-case-specific profiles, and file-based communication with AI agents.

No Pro version, paywalls, accounts, analytics, or cloud service.

[Website](https://am1n3e.github.io/voice-hatch/) · [Download](https://am1n3e.github.io/voice-hatch/download/) · [Documentation](https://am1n3e.github.io/voice-hatch/docs/) · [License](LICENSE) · [Third-party licenses](licenses/README.md)

## Dictation and custom profiles

![VoiceHatch demo showing live dictation, automatic paste and a YAML-configured Tasks profile](assets/usage.gif)

## Agent questions

Agents can queue a question using `voicehatch ask question.md --output response.md`. Answer by voice when you're ready; the agent reads the resulting Markdown file.

![An AI agent queues a question, waits for the user to answer by voice, and reads the response file](assets/agent-ask.gif)

## Install with Homebrew

Requires an Apple silicon Mac running macOS 14 or later.

```sh
brew tap am1n3e/voice-hatch https://github.com/Am1n3e/voice-hatch
brew install --cask am1n3e/voice-hatch/voicehatch
```

Homebrew installs `VoiceHatch.app` and links the `voicehatch` CLI onto your `PATH`. Because VoiceHatch is ad-hoc signed rather than notarized by Apple, if macOS blocks first launch, allow it in **System Settings → Privacy & Security** or run:

```sh
xattr -rd com.apple.quarantine /Applications/VoiceHatch.app
```

## Build and run locally

Requires an Apple silicon Mac running macOS 14 or later, Swift 6+, and the macOS command line tools (`xcode-select --install`).

```sh
git clone https://github.com/Am1n3e/voice-hatch.git
cd voice-hatch
./scripts/build-app.sh
open .build-app/VoiceHatch.app
```

VoiceHatch appears in the menu bar. Press **Control + Option + Space** to dictate. For text transformation, [install and configure Ollama](https://am1n3e.github.io/voice-hatch/docs/getting-started/#install-ollama); select **No cleanup** to dictate without it. See the [installation guide](https://am1n3e.github.io/voice-hatch/docs/getting-started/) for permissions.

Configuration lives in `~/.config/voicehatch/`. See the [CLI reference](https://am1n3e.github.io/voice-hatch/docs/cli/) and [agent questions guide](https://am1n3e.github.io/voice-hatch/docs/questions/).

## License

VoiceHatch is licensed under [Apache 2.0 with the Commons Clause](LICENSE). You may use, inspect, modify and share it, including at work, subject to the license. Selling the software as a product is restricted. Third-party libraries and separately downloaded models retain their own licenses.
