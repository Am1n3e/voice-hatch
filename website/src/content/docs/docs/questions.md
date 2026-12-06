---
title: Agent questions
description: Queue questions and receive spoken answers as Markdown files.
---

Any agent that can run the VoiceHatch CLI on your Mac and read local files can ask you a question. No harness-specific integration is required. Multiple agents can queue questions concurrently and continue working independently while you decide when to answer.

## Question format

The agent writes a UTF-8 Markdown file, for example `question.md`:

```markdown
---
question: What should we prioritize next?
---

We have two options for the next release:

- Improve transcription accuracy
- Simplify profile management
```

The only required front matter field is `question`, a nonempty string. The optional Markdown body provides context. Files must be at most 1 MiB. VoiceHatch shows the supplied content without executing links, images or embedded HTML.

## Submit a question

```sh
voicehatch ask question.md
```

The CLI validates and snapshots the file, adds it to the persistent local queue, and prints the absolute expected answer path to stdout. It returns immediately without creating the answer file, waiting for a response or starting the microphone.

To specify the output file, use `--output`. For example, from `/Users/alex/project`:

```console
$ voicehatch ask question.md --output ./answer.md
/Users/alex/project/answer.md
```

The destination must not exist yet. Relative paths are resolved against the caller's working directory. The parent directory must exist and be writable. Explicit destinations must be outside the queue directory and are reserved for the pending request to prevent collisions. By default, each question receives a unique path.

## Answer a question

1. Click the VoiceHatch menu bar icon to see the pending questions and select one.
2. Read the question and its context in the panel at the top of your screen. The destination path is shown at the bottom.
3. Click the microphone or press the dictation shortcut to record your answer.
4. Once recognized text appears, click the upward arrow or press the shortcut again to submit.

The answer is the final English transcript, without AI cleanup, clipboard output or automatic paste. Opening a question never starts the microphone. Closing the panel or canceling a recording leaves the question pending.

## Read the answer

Once the user submits, VoiceHatch creates the answer file. The agent reads that file:

```console
$ cat ./answer.md
Let's prioritize transcription accuracy.
```

The CLI does not wait. An agent can save the returned path, continue working and check it later, or wait in its own process:

```sh
answer_path=$(voicehatch ask question.md) || exit 1
while [ ! -f "$answer_path" ]; do
  sleep 1
done
cat "$answer_path"
```

Long-running agents can implement their own polling interval or timeout. No file appears until an answer is successfully submitted. A canceled recording does not cancel the queued question.

## Filesystem guarantees

Default answer paths use a unique request ID:

```text
~/.local/state/voicehatch/questions/<request-id>/answer.md
```

- The queued question is an immutable snapshot of the input file. The source file is unchanged.
- The queue persists across app and agent restarts. Questions can be answered in any order.
- VoiceHatch publishes answers atomically, using a temporary file in the destination directory and an exclusive rename. Readers never observe a partially written answer.
- Existing destinations are never overwritten. If an answer cannot be saved because of a conflict or another failure, the question remains pending. Silence, a failed transcription or a recording limit does not publish an incomplete answer.

Set `VOICEHATCH_STATE_DIR` to use a separate queue for development or testing. Both the CLI and running app must use the same value; the `questions/` directory is created inside it.
