#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["pyyaml>=6.0"]
# ///
"""Mini benchmark / eval suite for VoiceHatch local transformation models."""

from __future__ import annotations

import argparse
import json
import math
import re
import statistics
import subprocess
import sys
import time
import urllib.error
import urllib.request
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

try:
    import yaml
except ImportError:
    sys.stderr.write(
        "PyYAML is required. Run via `uv run evals/run_eval.py` or `pip install pyyaml`.\n"
    )
    sys.exit(2)


REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CONFIG_DIR = REPO_ROOT / "Sources" / "VoiceHatchCore" / "Defaults"
DEFAULT_CASES_PATH = REPO_ROOT / "evals" / "cases.yaml"

PREAMBLE_PATTERNS = [
    re.compile(r"^\s*(here('s| is) (the )?(cleaned|transformed|updated|revised|translated|formatted) )", re.I),
    re.compile(r"^\s*(cleaned|transformed|revised) (text|version|output|message)\s*:", re.I),
    re.compile(r"^\s*(sure|certainly|of course)[,!\.]?\s+(here|i )", re.I),
]

EMOJI_PATTERN = re.compile(
    "["
    "\U0001F300-\U0001F64F"
    "\U0001F680-\U0001F6FF"
    "\U0001F900-\U0001F9FF"
    "\U0001FA70-\U0001FAFF"
    "\U00002600-\U000026FF"
    "\U00002700-\U000027BF"
    "]"
)

PLACEHOLDER_PATTERN = re.compile(r"(\\?)\$\{([^{}/\s]+/[^{}/\s]+)\}")


@dataclass
class CheckResult:
    name: str
    passed: bool
    detail: str = ""


@dataclass
class JudgeResult:
    score: int
    reason: str


@dataclass
class CaseRun:
    case_id: str
    category: str
    model: str
    output: str
    error: str | None
    passed: bool
    hygiene_passed: bool
    checks: list[CheckResult]
    latency_ms: float
    prompt_tokens: int
    eval_tokens: int
    tokens_per_sec: float | None
    judge: JudgeResult | None = None


@dataclass
class ModelStats:
    ram_bytes: int | None = None
    vram_bytes: int | None = None
    parameter_size: str | None = None
    quantization: str | None = None
    context_length: int | None = None

    @property
    def ram_gb(self) -> float | None:
        if self.ram_bytes is None:
            return None
        return self.ram_bytes / (1024 ** 3)


def list_local_models(base_url: str) -> set[str]:
    url = base_url.rstrip("/") + "/api/tags"
    try:
        with urllib.request.urlopen(url, timeout=10) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        return {m["name"] for m in data.get("models", [])}
    except Exception:
        return set()


def get_running_model_stats(base_url: str, model: str) -> ModelStats:
    url = base_url.rstrip("/") + "/api/ps"
    try:
        with urllib.request.urlopen(url, timeout=10) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        target_base = model if ":" in model else f"{model}:latest"
        for entry in data.get("models", []):
            name = entry.get("name", "")
            if name == model or name == target_base or entry.get("model") == model:
                details = entry.get("details") or {}
                return ModelStats(
                    ram_bytes=entry.get("size"),
                    vram_bytes=entry.get("size_vram"),
                    parameter_size=details.get("parameter_size"),
                    quantization=details.get("quantization_level"),
                    context_length=entry.get("context_length"),
                )
    except Exception:
        pass
    return ModelStats()


def unload_model(base_url: str, model: str) -> None:
    url = base_url.rstrip("/") + "/api/chat"
    payload = {"model": model, "messages": [], "keep_alive": 0}
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=15):
            pass
    except Exception:
        pass


def ensure_model(model: str, base_url: str, preexisting: set[str], allow_pull: bool) -> bool:
    """Returns True if the model was freshly pulled during this run."""
    normalized = model if ":" in model else f"{model}:latest"
    if model in preexisting or normalized in preexisting:
        return False
    if not allow_pull:
        return False
    print(f"  [pull] ollama pull {model} ...", flush=True)
    subprocess.run(["ollama", "pull", model], check=True)
    return True


def remove_model(model: str) -> None:
    print(f"  [prune] ollama rm {model}", flush=True)
    subprocess.run(["ollama", "rm", model], check=False)


def load_defaults(config_dir: Path) -> tuple[dict[str, Any], dict[str, dict[str, Any]]]:
    config_path = config_dir / "config.yaml"
    config = yaml.safe_load(config_path.read_text(encoding="utf-8"))
    profiles: dict[str, dict[str, Any]] = {}
    profiles_dir = config_dir / "profiles"
    for path in sorted(profiles_dir.iterdir()):
        if path.suffix.lower() in {".yaml", ".yml"} and path.is_file():
            profiles[path.stem] = yaml.safe_load(path.read_text(encoding="utf-8"))
    return config, profiles


def resolve_prompt(
    prompt_id: str,
    profiles: dict[str, dict[str, Any]],
    visiting: tuple[str, ...] = (),
) -> str:
    if prompt_id in visiting:
        cycle = " -> ".join([*visiting, prompt_id])
        raise ValueError(f"Circular prompt reference: {cycle}")
    parts = prompt_id.split("/")
    if len(parts) != 2:
        raise ValueError(f"Invalid prompt ID: {prompt_id}")
    profile_name, prompt_name = parts
    raw = profiles[profile_name]["prompts"][prompt_name]["instructions"]

    def replace(match: re.Match[str]) -> str:
        escaped, target = match.group(1), match.group(2)
        if escaped:
            return f"${{{target}}}"
        expanded = resolve_prompt(target, profiles, (*visiting, prompt_id))
        return expanded.rstrip("\r\n")

    return PLACEHOLDER_PATTERN.sub(replace, raw)


def fenced(content: str, language: str) -> str:
    runs = [len(m.group(0)) for m in re.finditer(r"`+", content)]
    fence = "`" * max(3, (max(runs) + 1) if runs else 3)
    return f"{fence}{language}\n{content}\n{fence}"


def build_messages(
    case: dict[str, Any],
    system_prompt: str,
    profiles: dict[str, dict[str, Any]],
) -> list[dict[str, str]]:
    profile_id = case.get("profile", "general/default")
    spoken = case.get("spoken_instruction")

    if profile_id == "normal":
        if not spoken:
            raise ValueError(f"Case {case['id']} uses profile=normal without spoken_instruction")
        instructions = spoken.strip()
    else:
        base = resolve_prompt(profile_id, profiles).strip()
        if spoken:
            instructions = (
                f"{base}\n\n"
                f"Additional spoken instruction (takes precedence if rules conflict):\n"
                f"{spoken.strip()}"
            )
        else:
            instructions = base

    sections: list[str] = [
        "**Transformation instructions:**\n" + fenced(instructions, "text")
    ]

    vocabulary = case.get("vocabulary") or {}
    if vocabulary:
        normalized = {str(k): ("" if v is None else str(v)) for k, v in vocabulary.items()}
        vocab_json = json.dumps(normalized, indent=2, sort_keys=True, ensure_ascii=False)
        sections.append("**Vocabulary:**\n" + fenced(vocab_json, "json"))

    context_parts: list[str] = []
    ctx = case.get("context")
    if ctx and ctx.get("messages"):
        lines = []
        for msg in ctx["messages"]:
            author = (msg.get("author") or "").strip()
            text = str(msg["text"])
            lines.append(f"{author}: {text}" if author else text)
        source = ctx.get("source", "context")
        label = "Slack thread" if source == "slack_thread" else source
        context_parts.append(f"[{label}]\n" + "\n".join(lines))

    selected_text = (case.get("selected_text") or "").strip()
    if selected_text:
        context_parts.append(f"[Selected text]\n{selected_text}")

    if context_parts:
        sections.append("**Context:**\n" + fenced("\n\n".join(context_parts), "text"))

    sections.append("**Original transcribed text:**\n" + fenced(case["transcript"], "text"))

    return [
        {"role": "system", "content": system_prompt.strip()},
        {"role": "user", "content": "\n\n".join(sections)},
    ]


def call_ollama(
    base_url: str,
    model: str,
    messages: list[dict[str, str]],
    temperature: float,
    timeout: float,
    json_format: bool = False,
) -> tuple[str, dict[str, Any], float]:
    url = base_url.rstrip("/") + "/api/chat"
    payload: dict[str, Any] = {
        "model": model,
        "messages": messages,
        "stream": False,
        "think": False,
        "options": {"temperature": temperature},
    }
    if json_format:
        payload["format"] = "json"
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url, data=data, headers={"Content-Type": "application/json"}, method="POST"
    )
    start = time.perf_counter()
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = json.loads(resp.read().decode("utf-8"))
    elapsed_ms = (time.perf_counter() - start) * 1000.0
    content = raw.get("message", {}).get("content", "").strip()
    return content, raw, elapsed_ms


def run_deterministic_checks(
    output: str, transcript: str, spec: dict[str, Any]
) -> tuple[list[CheckResult], bool]:
    results: list[CheckResult] = []
    hygiene_ok = True

    def add(name: str, ok: bool, detail: str = "", hygiene: bool = False) -> None:
        nonlocal hygiene_ok
        results.append(CheckResult(name=name, passed=ok, detail=detail))
        if hygiene and not ok:
            hygiene_ok = False

    # Universal hygiene checks matching cleanup.system_prompt rules.
    add("non_empty", bool(output.strip()), "empty output", hygiene=True)

    stripped = output.strip()
    wrapped_quotes = (
        len(stripped) >= 2
        and stripped[0] == stripped[-1]
        and stripped[0] in {'"', "'"}
    )
    add("no_wrapping_quotes", not wrapped_quotes, "wrapped in quotes", hygiene=True)

    has_fences = stripped.startswith("```") or stripped.endswith("```")
    add("no_code_fences", not has_fences, "wrapped in code fences", hygiene=True)

    preamble_hit = next((p.pattern for p in PREAMBLE_PATTERNS if p.search(stripped)), None)
    add("no_preamble", preamble_hit is None, "contains chatbot preamble", hygiene=True)

    # Case-specific checks.
    for needle in spec.get("must_contain", []):
        add(f"contains:{needle}", needle in output, f"missing exact '{needle}'")

    lower_out = output.lower()
    for needle in spec.get("must_contain_ci", []):
        add(f"contains_ci:{needle}", needle.lower() in lower_out, f"missing '{needle}'")

    if "must_contain_any" in spec:
        options = spec["must_contain_any"]
        add(
            "contains_any",
            any(n in output for n in options),
            f"missing any of {options}",
        )

    if "must_contain_any_ci" in spec:
        options = spec["must_contain_any_ci"]
        add(
            "contains_any_ci",
            any(n.lower() in lower_out for n in options),
            f"missing any of {options}",
        )

    for needle in spec.get("must_not_contain", []):
        add(f"not_contains:{needle}", needle not in output, f"unexpected '{needle}'")

    for needle in spec.get("must_not_contain_ci", []):
        add(
            f"not_contains_ci:{needle}",
            needle.lower() not in lower_out,
            f"unexpected '{needle}'",
        )

    if "regex_match" in spec:
        pat = spec["regex_match"]
        add("regex_match", re.search(pat, output) is not None, f"did not match /{pat}/")

    if "regex_not_match" in spec:
        pat = spec["regex_not_match"]
        add("regex_not_match", re.search(pat, output) is None, f"matched forbidden /{pat}/")

    if spec.get("no_emoji"):
        add("no_emoji", EMOJI_PATTERN.search(output) is None, "contains emoji")

    ratio = len(output) / max(1, len(transcript))
    if "min_length_ratio" in spec:
        lo = float(spec["min_length_ratio"])
        add("min_length_ratio", ratio >= lo, f"ratio {ratio:.2f} < {lo:.2f}")
    if "max_length_ratio" in spec:
        hi = float(spec["max_length_ratio"])
        add("max_length_ratio", ratio <= hi, f"ratio {ratio:.2f} > {hi:.2f}")

    non_empty_lines = [line for line in output.splitlines() if line.strip()]
    if "min_lines" in spec:
        lo_lines = int(spec["min_lines"])
        add("min_lines", len(non_empty_lines) >= lo_lines, f"{len(non_empty_lines)} lines < {lo_lines}")
    if "max_lines" in spec:
        hi_lines = int(spec["max_lines"])
        add("max_lines", len(non_empty_lines) <= hi_lines, f"{len(non_empty_lines)} lines > {hi_lines}")

    return results, hygiene_ok


def judge_output(
    base_url: str,
    judge_model: str,
    case: dict[str, Any],
    actual_output: str,
    timeout: float,
) -> JudgeResult:
    judge_system = (
        "You are a strict evaluator for a voice dictation cleanup app. "
        "Score the model output from 1 to 5 based on: "
        "(1) faithfulness to the original meaning without hallucinations or omissions, "
        "(2) adherence to the profile/spoken instruction and vocabulary/context, "
        "(3) clean formatting (no preamble, quotes, or code fences). "
        'Respond ONLY with JSON: {"score": <int 1-5>, "reason": "<brief 1-sentence reason>"}.'
    )
    judge_user = json.dumps(
        {
            "case_id": case["id"],
            "profile": case.get("profile", "general/default"),
            "spoken_instruction": case.get("spoken_instruction"),
            "vocabulary": case.get("vocabulary"),
            "context": case.get("context"),
            "selected_text": case.get("selected_text"),
            "transcript": case["transcript"],
            "reference_output": case.get("reference_output"),
            "actual_output": actual_output,
        },
        indent=2,
        ensure_ascii=False,
    )
    content, _, _ = call_ollama(
        base_url=base_url,
        model=judge_model,
        messages=[
            {"role": "system", "content": judge_system},
            {"role": "user", "content": judge_user},
        ],
        temperature=0.0,
        timeout=timeout,
        json_format=True,
    )
    parsed = json.loads(content)
    score = max(1, min(5, int(parsed["score"])))
    reason = str(parsed.get("reason", "")).strip()
    return JudgeResult(score=score, reason=reason)


def percentile(values: list[float], p: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, math.ceil((p / 100.0) * len(ordered)) - 1))
    return ordered[idx]


def format_markdown_report(
    models: list[str],
    runs_by_model: dict[str, list[CaseRun]],
    stats_by_model: dict[str, ModelStats],
    cases: list[dict[str, Any]],
    judge_model: str | None,
) -> str:
    lines: list[str] = ["# VoiceHatch Transformation Eval Report", ""]

    # Summary table
    header = ["Model", "Pass", "Hygiene", "RAM (GiB)", "Avg (ms)", "p50 (ms)", "p95 (ms)", "Avg tok/s"]
    if judge_model:
        header.insert(3, f"Judge ({judge_model})")
    lines.append("| " + " | ".join(header) + " |")
    lines.append("| " + " | ".join(["---"] * len(header)) + " |")

    for model in models:
        runs = runs_by_model[model]
        mstats = stats_by_model.get(model) or ModelStats()
        total = len(runs)
        passed = sum(1 for r in runs if r.passed)
        hygiene = sum(1 for r in runs if r.hygiene_passed)
        latencies = [r.latency_ms for r in runs if r.error is None]
        tps_vals = [r.tokens_per_sec for r in runs if r.tokens_per_sec is not None]
        ram_str = f"{mstats.ram_gb:.2f}" if mstats.ram_gb is not None else "—"
        avg_lat = f"{statistics.mean(latencies):.0f}" if latencies else "—"
        p50 = f"{statistics.median(latencies):.0f}" if latencies else "—"
        p95 = f"{percentile(latencies, 95):.0f}" if latencies else "—"
        tps = f"{statistics.mean(tps_vals):.1f}" if tps_vals else "—"
        row = [
            f"`{model}`",
            f"{passed}/{total} ({(passed / total * 100) if total else 0:.0f}%)",
            f"{hygiene}/{total}",
            ram_str,
            avg_lat,
            p50,
            p95,
            tps,
        ]
        if judge_model:
            scores = [r.judge.score for r in runs if r.judge is not None and r.judge.score > 0]
            avg_score = f"{statistics.mean(scores):.2f}/5" if scores else "—"
            row.insert(3, avg_score)
        lines.append("| " + " | ".join(row) + " |")

    lines.append("")
    lines.append("## Per-case breakdown")
    lines.append("")
    case_header = ["Case", "Category", *[f"`{m}`" for m in models]]
    lines.append("| " + " | ".join(case_header) + " |")
    lines.append("| " + " | ".join(["---"] * len(case_header)) + " |")

    for case in cases:
        cid = case["id"]
        row = [f"`{cid}`", case.get("category", "")]
        for model in models:
            run = next(r for r in runs_by_model[model] if r.case_id == cid)
            if run.error:
                cell = f"ERR ({run.error[:32]})"
            else:
                status = "PASS" if run.passed else "FAIL"
                parts = [f"{status} ({run.latency_ms:.0f}ms)"]
                if run.judge:
                    parts.append(f"{run.judge.score}/5")
                if not run.passed:
                    failed = [c.name for c in run.checks if not c.passed]
                    parts.append("[" + ", ".join(failed[:3]) + "]")
                cell = " ".join(parts)
            row.append(cell)
        lines.append("| " + " | ".join(row) + " |")

    # Failures section
    failures = [
        r for m in models for r in runs_by_model[m] if not r.passed or (r.judge and r.judge.score <= 3)
    ]
    if failures:
        lines.append("")
        lines.append("## Notable failures / low judge scores")
        lines.append("")
        for run in failures:
            failed_details = [f"{c.name} ({c.detail})" for c in run.checks if not c.passed]
            lines.append(f"### `{run.model}` · `{run.case_id}`")
            if run.error:
                lines.append(f"- **Error:** {run.error}")
            else:
                lines.append(f"- **Output:** `{run.output}`")
            if failed_details:
                lines.append(f"- **Failed checks:** {', '.join(failed_details)}")
            if run.judge:
                lines.append(f"- **Judge ({run.judge.score}/5):** {run.judge.reason}")
            lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Benchmark local Ollama models on VoiceHatch transformation eval cases."
    )
    parser.add_argument(
        "--models",
        nargs="+",
        help="One or more Ollama model names to evaluate (defaults to cleanup.model in config.yaml).",
    )
    parser.add_argument(
        "--cases",
        type=Path,
        default=DEFAULT_CASES_PATH,
        help=f"Path to eval cases YAML (default: {DEFAULT_CASES_PATH.relative_to(REPO_ROOT)}).",
    )
    parser.add_argument(
        "--config-dir",
        type=Path,
        default=DEFAULT_CONFIG_DIR,
        help="Directory containing config.yaml and profiles/ (default: repo Defaults/).",
    )
    parser.add_argument(
        "--filter",
        help="Only run cases whose id or category contains this substring.",
    )
    parser.add_argument(
        "--base-url",
        help="Ollama base URL (defaults to cleanup.base_url in config.yaml).",
    )
    parser.add_argument(
        "--temperature",
        type=float,
        help="Sampling temperature (defaults to cleanup.temperature in config.yaml).",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        help="HTTP request timeout in seconds (defaults to cleanup.timeout_seconds in config.yaml).",
    )
    parser.add_argument(
        "--no-warmup",
        action="store_true",
        help="Skip the warmup request before timing each model.",
    )
    parser.add_argument(
        "--judge",
        help="Optional Ollama model to score semantic fidelity (1-5) on every output.",
    )
    parser.add_argument(
        "--output",
        type=Path,
        help="Optional path to write a Markdown report.",
    )
    parser.add_argument(
        "--json",
        dest="json_output",
        type=Path,
        help="Optional path to write full JSON results.",
    )
    parser.add_argument(
        "--show-outputs",
        action="store_true",
        help="Print every model output as cases run.",
    )
    parser.add_argument(
        "--pull",
        action="store_true",
        help="Automatically run `ollama pull` for models not already installed locally.",
    )
    parser.add_argument(
        "--prune-pulled",
        action="store_true",
        help="After benchmarking, remove models that were pulled during this run (keeps preexisting models).",
    )
    parser.add_argument(
        "--strict",
        action="store_true",
        help="Exit with code 1 if any eval case fails.",
    )
    args = parser.parse_args()

    config, profiles = load_defaults(args.config_dir)
    cleanup_cfg = config["cleanup"]
    system_prompt = cleanup_cfg["system_prompt"]
    base_url = args.base_url or cleanup_cfg["base_url"]
    temperature = cleanup_cfg["temperature"] if args.temperature is None else args.temperature
    timeout = float(cleanup_cfg["timeout_seconds"] if args.timeout is None else args.timeout)
    models = args.models or [cleanup_cfg["model"]]

    cases_doc = yaml.safe_load(args.cases.read_text(encoding="utf-8"))
    cases: list[dict[str, Any]] = cases_doc["cases"]
    if args.filter:
        needle = args.filter.lower()
        cases = [
            c
            for c in cases
            if needle in c["id"].lower() or needle in c.get("category", "").lower()
        ]
    if not cases:
        sys.stderr.write("No matching eval cases.\n")
        return 2

    preexisting = list_local_models(base_url)
    runs_by_model: dict[str, list[CaseRun]] = {}
    stats_by_model: dict[str, ModelStats] = {}
    for model in models:
        print(f"==> Evaluating model: {model} ({len(cases)} cases)", flush=True)
        pulled_here = False
        try:
            pulled_here = ensure_model(model, base_url, preexisting, allow_pull=args.pull)
        except Exception as exc:
            print(f"  [pull error] {exc}", flush=True)
            runs_by_model[model] = [
                CaseRun(
                    case_id=c["id"],
                    category=c.get("category", ""),
                    model=model,
                    output="",
                    error=f"pull failed: {exc}",
                    passed=False,
                    hygiene_passed=False,
                    checks=[],
                    latency_ms=0.0,
                    prompt_tokens=0,
                    eval_tokens=0,
                    tokens_per_sec=None,
                    judge=None,
                )
                for c in cases
            ]
            stats_by_model[model] = ModelStats()
            continue

        if not args.no_warmup:
            try:
                call_ollama(
                    base_url=base_url,
                    model=model,
                    messages=[
                        {"role": "system", "content": system_prompt.strip()},
                        {"role": "user", "content": "Warmup"},
                    ],
                    temperature=temperature,
                    timeout=timeout,
                )
            except Exception as exc:
                print(f"  [warmup warning] {exc}", flush=True)

        model_runs: list[CaseRun] = []
        for case in cases:
            cid = case["id"]
            messages = build_messages(case, system_prompt, profiles)
            try:
                output, raw, latency_ms = call_ollama(
                    base_url=base_url,
                    model=model,
                    messages=messages,
                    temperature=temperature,
                    timeout=timeout,
                )
                prompt_tokens = int(raw.get("prompt_eval_count") or 0)
                eval_tokens = int(raw.get("eval_count") or 0)
                eval_ns = int(raw.get("eval_duration") or 0)
                tps = (eval_tokens / (eval_ns / 1e9)) if eval_tokens > 0 and eval_ns > 0 else None
                checks, hygiene_ok = run_deterministic_checks(
                    output, case["transcript"], case.get("checks") or {}
                )
                passed = all(c.passed for c in checks)
                run = CaseRun(
                    case_id=cid,
                    category=case.get("category", ""),
                    model=model,
                    output=output,
                    error=None,
                    passed=passed,
                    hygiene_passed=hygiene_ok,
                    checks=checks,
                    latency_ms=latency_ms,
                    prompt_tokens=prompt_tokens,
                    eval_tokens=eval_tokens,
                    tokens_per_sec=tps,
                    judge=None,
                )
            except (urllib.error.URLError, TimeoutError, Exception) as exc:
                run = CaseRun(
                    case_id=cid,
                    category=case.get("category", ""),
                    model=model,
                    output="",
                    error=str(exc),
                    passed=False,
                    hygiene_passed=False,
                    checks=[],
                    latency_ms=0.0,
                    prompt_tokens=0,
                    eval_tokens=0,
                    tokens_per_sec=None,
                    judge=None,
                )

            model_runs.append(run)
            status = "PASS" if run.passed else ("ERR " if run.error else "FAIL")
            tps_str = f" | {run.tokens_per_sec:.1f} tok/s" if run.tokens_per_sec else ""
            print(f"  [{status}] {cid:<38} {run.latency_ms:6.0f}ms{tps_str}", flush=True)
            if args.show_outputs or not run.passed:
                if run.error:
                    print(f"         error: {run.error}", flush=True)
                else:
                    print(f"         out:   {run.output!r}", flush=True)
                    failed = [f"{c.name} ({c.detail})" for c in run.checks if not c.passed]
                    if failed:
                        print(f"         fail:  {', '.join(failed)}", flush=True)

        mstats = get_running_model_stats(base_url, model)
        stats_by_model[model] = mstats
        if mstats.ram_gb is not None:
            print(
                f"  [ram]  {mstats.ram_gb:.2f} GiB resident"
                + (f" ({mstats.quantization}, ctx={mstats.context_length})" if mstats.quantization else ""),
                flush=True,
            )
        unload_model(base_url, model)
        if pulled_here and args.prune_pulled:
            remove_model(model)

        runs_by_model[model] = model_runs

    # Run LLM-as-judge in a dedicated second pass so Ollama only loads the judge model once
    # and never thrashes candidate models / KV caches between cases.
    if args.judge:
        cases_by_id = {c["id"]: c for c in cases}
        print(f"\n==> Judging outputs with: {args.judge}", flush=True)
        for model in models:
            for run in runs_by_model[model]:
                if run.error is not None:
                    continue
                try:
                    run.judge = judge_output(
                        base_url=base_url,
                        judge_model=args.judge,
                        case=cases_by_id[run.case_id],
                        actual_output=run.output,
                        timeout=max(timeout, 120.0),
                    )
                    print(
                        f"  [{run.judge.score}/5] {model} · {run.case_id}: {run.judge.reason}",
                        flush=True,
                    )
                except Exception as jexc:
                    run.judge = JudgeResult(score=0, reason=f"judge error: {jexc}")
                    print(
                        f"  [ERR] {model} · {run.case_id}: {jexc}",
                        flush=True,
                    )

    report = format_markdown_report(models, runs_by_model, stats_by_model, cases, args.judge)
    print("\n" + report, end="")

    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(report, encoding="utf-8")
        print(f"Wrote Markdown report to {args.output}")

    if args.json_output:
        args.json_output.parent.mkdir(parents=True, exist_ok=True)
        payload = {
            "models": models,
            "judge": args.judge,
            "model_stats": {m: asdict(s) for m, s in stats_by_model.items()},
            "results": {
                m: [asdict(r) for r in rs] for m, rs in runs_by_model.items()
            },
        }
        args.json_output.write_text(
            json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
        )
        print(f"Wrote JSON results to {args.json_output}")

    if args.strict and any(not r.passed for rs in runs_by_model.values() for r in rs):
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
