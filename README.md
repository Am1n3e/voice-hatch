# VoiceHatch

A local-first macOS dictation application with streaming English recognition, optional Ollama cleanup, YAML profiles, and a CLI for configuration and agent questions.

See [DESIGN.md](DESIGN.md) for the long-term design, [PHASE_1.md](PHASE_1.md) for the implementation specification, and [CHANGELOG.md](CHANGELOG.md) for release notes.

## Build and run

Requirements: Apple silicon Mac, macOS 14+, Swift 6+, macOS developer command line tools.

```sh
./scripts/build-app.sh
open .build-app/VoiceHatch.app
```

The first build fetches Yams and FluidAudio. Development bundles are ad-hoc signed and not notarized. On the development Mac, the dedicated Ollama service is at loopback port 11435 (LaunchAgent `local.transcribe.ollama`), using Qwen 2.5 3B with cloud disabled.

Install the bundled development CLI:

```sh
mkdir -p ~/.local/bin
ln -s "$PWD/.build-app/VoiceHatch.app/Contents/Helpers/voicehatch" ~/.local/bin/voicehatch
```

## Documentation and website

User documentation is maintained once, as Markdown/MDX in [website/src/content/docs/docs/](website/src/content/docs/docs/). The Astro + Starlight website renders it alongside the landing page, downloads, privacy and changelog.

The website requires Node.js 22.23.4 or later. The pinned version is in `website/.node-version`.

```sh
cd website
npm ci
npm run dev
```

If your installed Node.js is older, use `npx --yes --package=node@22.23.4 -c 'npm ci && npm run dev'` from `website/` without changing the system Node installation.

Use `npm run build` to generate a static site in `website/dist/`. Set `SITE_URL` to the canonical public URL when deploying to generate the sitemap. The website reads [release.json](release.json), the [changelog](CHANGELOG.md), and the app's actual default YAML and CLI help from source rather than maintaining independent copies.

A public download only appears when the release manifest contains its HTTPS URL and SHA-256 checksum. No download is published yet. A public DMG must be Developer ID signed and notarized before updating those fields.

## Checks

```sh
swift run VoiceHatchChecks
```

Run the separate live Ollama smoke check with `swift run VoiceHatchChecks --cleanup-test`.

Verify actual streaming recognition without opening a microphone using a local synthesized test file, supplied in small, real-time-paced buffers:

```sh
say -v Samantha -o /tmp/voicehatch-test.aiff 'Streaming transcription is working. We are testing English speech recognition.'
swift run VoiceHatchChecks --stream-test /tmp/voicehatch-test.aiff
```

The check requires partial text before the stream ends as well as a nonempty final transcript.
