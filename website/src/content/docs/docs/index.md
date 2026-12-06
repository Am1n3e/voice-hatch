---
title: VoiceHatch documentation
description: Install, use, configure, and integrate VoiceHatch.
---

VoiceHatch is an always-free, source-available dictation app for macOS, built on existing open-source libraries and local AI models. Speech recognition runs locally with FluidAudio and Parakeet. An optional local Ollama model transforms the result to suit your app, use case and available conversation context.

There are no paid tiers, accounts, license keys, analytics or VoiceHatch cloud service. Configuration is file-based, and AI agents can use the same CLI and files as you do.

VoiceHatch is [licensed under Apache 2.0 with the Commons Clause](https://github.com/Am1n3e/voice-hatch/blob/main/LICENSE). You may use, inspect, modify and share the software subject to the license, which restricts selling it. Libraries and separately downloaded models have their own [third-party licenses](https://github.com/Am1n3e/voice-hatch/tree/main/licenses).

## Getting started

- [Installation](/docs/getting-started/) — install or build the app, grant permissions, and set up local models.
- [Dictation](/docs/dictation/) — record, transform and deliver text.

## Configuration

- [Configuration file](/docs/configuration/) — shortcut, recording settings and model configuration.
- [Profiles](/docs/profiles/) — app- and use-case-specific prompts, vocabulary and reference information.
- [Conversation context](/docs/context/) — use visible Slack thread messages when transforming text.

## CLI and agents

- [CLI reference](/docs/cli/) — create profiles, validate and reload configuration, and queue questions.
- [Agent questions](/docs/questions/) — submit Markdown questions and receive spoken answers in files, across agent harnesses.

See [Troubleshooting](/docs/troubleshooting/) if something isn't working.
