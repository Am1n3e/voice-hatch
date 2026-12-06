# VoiceHatch

Free, open-source dictation for macOS, built on existing open-source libraries and local AI models. Local English transcription, optional text transformation, app- and use-case-specific profiles, and file-based communication with AI agents.

No Pro version, paywalls, accounts, analytics, or cloud service.

[Website](https://am1n3e.github.io/voice-hatch/) · [Download](https://am1n3e.github.io/voice-hatch/download/) · [Documentation](https://am1n3e.github.io/voice-hatch/docs/) · [Third-party licenses](licenses/README.md)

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
