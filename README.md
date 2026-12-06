# VoiceHatch

An always-free, open-source macOS dictation app built on existing open-source technology and AI models. Streaming English recognition, optional local text transformation with Ollama, YAML profiles, and a CLI for people and AI agents. No paid tiers, accounts, analytics, or VoiceHatch cloud service.

See [DESIGN.md](DESIGN.md) for the long-term design, [PHASE_1.md](PHASE_1.md) for the implementation specification, and [CHANGELOG.md](CHANGELOG.md) for release notes.

## Build and run

Requirements: Apple silicon Mac, macOS 14+, Swift 6+, macOS developer command line tools.

```sh
./scripts/build-app.sh
open .build-app/VoiceHatch.app
```

The first build fetches Yams and FluidAudio. Development bundles are ad-hoc signed and not notarized. For optional text transformation, install Ollama locally and run `ollama pull qwen2.5:3b`. The default endpoint is `http://127.0.0.1:11434`; both the model and endpoint are configurable. See the [installation guide](website/src/content/docs/docs/getting-started.mdx).

Install the bundled development CLI:

```sh
mkdir -p ~/.local/bin
ln -s "$PWD/.build-app/VoiceHatch.app/Contents/Helpers/voicehatch" ~/.local/bin/voicehatch
```

Agents can queue a question with `voicehatch ask question.md` and receive the expected answer file path immediately. See the [agent questions guide](website/src/content/docs/docs/questions.md) for the Markdown format and atomic answer protocol, or the [CLI reference](website/src/content/docs/docs/cli.mdx) for all commands.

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

GitHub Pages is deployed by [the Pages workflow](.github/workflows/pages.yml) on pushes to `main`. In the repository's **Settings → Pages**, choose **GitHub Actions** as the publishing source. The workflow passes the site's origin and base path to Astro. Local development remains at the root URL; to test a repository-path deployment locally, run `SITE_URL=https://am1n3e.github.io SITE_BASE=/voice-hatch npm run build` from `website/`.

A public download appears when the release manifest contains its HTTPS URL, SHA-256 checksum and notarization status. Build an ad-hoc-signed development preview DMG with `./scripts/build-dmg.sh --preview` (output in `.build-app/releases/`). Previews must be explicitly labeled as non-notarized. A standard public release requires Developer ID signing and Apple notarization.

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
