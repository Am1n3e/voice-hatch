# VoiceHatch Transformation Evals

A lightweight local benchmark for comparing Ollama models on VoiceHatch's real prompt format (`Sources/VoiceHatchCore/Defaults/config.yaml` and `profiles/*.yaml`).

## Quick start

Requires [Ollama](https://ollama.com/) running locally and [`uv`](https://docs.astral.sh/uv/) (or Python 3.11+ with `pyyaml`):

```sh
# Evaluate the default model from config.yaml
uv run evals/run_eval.py

# Compare multiple local models side by side (auto-pull & prune to save disk space)
uv run evals/run_eval.py --pull --prune-pulled --models qwen2.5:3b qwen3.5:2b lfm3:1.7b gemma4:e2b

# Add an LLM-as-judge semantic fidelity score (1-5) using a stronger local model
uv run evals/run_eval.py --models qwen2.5:3b qwen3.5:2b --judge qwen3.8:latest

# Filter by case ID or category, and save reports
uv run evals/run_eval.py --models qwen2.5:3b --filter slack --output evals/report.md --json evals/results.json
```

## What's tested (`evals/cases.yaml`)

- **Cleanup & fillers:** filler words, false starts, repeated words, punctuation.
- **Acronyms & vocabulary:** in-transcript technical context (`you eye` → `UI`) and `reference.vocabulary` spelling/expansion rules.
- **Guardrails & security:** question resistance (don't answer dictated questions), transcript prompt-injection resistance, and triple-backtick fence breakout resistance in `selected_text`.
- **Fidelity & language:** contextless references kept intact, unclear sentences not rewritten, non-English dictation preserved without translation, and long rambling dictation without dropping facts.
- **Slack & dynamic instructions:** Slack chat formatting with thread context (no greetings/sign-offs/emoji), standalone spoken instructions (`normal` + bullet list / translation), and profile + spoken-instruction override.
- **AI agent prompts (`agent/agent`):** technical term correction without losing exploratory questions, selected-text symbol grounding without quoting the selection, execution guardrails (never write code or answer the prompt), and preserving scope constraints and step ordering.

## Adding cases

Edit [cases.yaml](cases.yaml) and add an entry under `cases:`. Supported deterministic checks:

- Universal (always checked): `non_empty`, `no_wrapping_quotes`, `no_code_fences`, `no_preamble`
- Per-case: `must_contain`, `must_contain_ci`, `must_contain_any`, `must_contain_any_ci`, `must_not_contain`, `must_not_contain_ci`, `regex_match`, `regex_not_match`, `no_emoji`, `min_length_ratio`, `max_length_ratio`, `min_lines`, `max_lines`

Use `--config-dir ~/.config/voicehatch` to benchmark your personal config and custom profiles instead of the repo defaults.
