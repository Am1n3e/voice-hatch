---
title: Agent questions
description: Queue an agent's question and return a spoken answer through an atomic Markdown file.
---

An agent can ask you a question without interrupting your current dictation. VoiceHatch stores questions locally and shows the pending count in the menu bar.

## Question format

Write a UTF-8 Markdown file with YAML front matter:

```markdown
---
version: 1
question: Which authentication approach should we use?
---

We're implementing authentication for a new internal API.

## Options

- OAuth, consistent with the existing service
- API keys, simpler for internal clients
```

`version` must be 1, and `question` must be a nonempty string. The Markdown body is optional read-only context. The file must be at most 1 MiB. VoiceHatch displays the supplied text without executing links, images or embedded HTML.

## Queue a question

```sh
voicehatch ask question.md
```

The CLI validates and snapshots the question, queues it atomically, and immediately prints the absolute expected answer path to stdout. It does not wait for an answer or launch the app. The answer path does not exist yet.

Specify an explicit output path if you want the answer in your workspace:

```sh
voicehatch ask question.md --output ./answer.md
```

Relative paths are resolved against the caller's working directory. The parent directory must already exist and be writable. VoiceHatch rejects an existing file, directory, symlink, or a path already reserved by a pending question. Explicit outputs must be outside the queue directory.

Validation errors go to stderr with a nonzero exit code. The input Markdown file is never changed.

## Answer a question

1. Click the VoiceHatch menu bar icon and select a pending question.
2. Read the question and its context in the panel at the top of the screen. The destination file is shown at the bottom.
3. Click the microphone or use the dictation shortcut to start recording your answer.
4. Speak your answer and then click the upward arrow or press the shortcut again to submit.

The answer is the finalized English transcript, without AI cleanup, clipboard output or automatic paste. Closing the panel or canceling the recording leaves the question pending. Silence, model failure, a recording limit, or a write conflict never publishes an incomplete answer.

## Filesystem protocol

By default, the returned path is within:

```text
~/.local/state/voicehatch/questions/<request-id>/answer.md
```

The queue remains available if VoiceHatch or the agent is restarted. For separate test or runtime environments, set `VOICEHATCH_STATE_DIR` for both the CLI and running application; this is the parent of the `questions/` directory.

Wait for the returned file to appear, then read it as Markdown. VoiceHatch writes a temporary file in the same destination directory, flushes it, and publishes it using an exclusive atomic rename. A reader can never observe a partially written answer at the returned path. Even if another process creates a file after the question is queued, VoiceHatch never overwrites it.
