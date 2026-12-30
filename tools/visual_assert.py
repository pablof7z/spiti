#!/usr/bin/env python3
"""AI-powered visual assertions for Spiti+ BDD / XCUITest evidence.

Evaluates plain-English visual statements against screenshots (PNG/JPEG/WEBP)
or short video recordings (MP4/MOV on Gemini), either directly on files or by
exporting attachments from an Xcode `.xcresult` bundle using a JSON spec.

Zero external Python dependencies (stdlib only).
"""

from __future__ import annotations

import argparse
import base64
import json
import mimetypes
import os
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable

IMAGE_MIME_TYPES = {
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".webp": "image/webp",
}

VIDEO_MIME_TYPES = {
    ".mp4": "video/mp4",
    ".mov": "video/quicktime",
}

RESPONSE_SCHEMA: dict[str, Any] = {
    "type": "object",
    "additionalProperties": False,
    "required": ["pass", "statements"],
    "properties": {
        "pass": {"type": "boolean"},
        "statements": {
            "type": "array",
            "items": {
                "type": "object",
                "additionalProperties": False,
                "required": ["statement", "pass", "reasoning"],
                "properties": {
                    "statement": {"type": "string"},
                    "pass": {"type": "boolean"},
                    "reasoning": {"type": "string"},
                },
            },
        },
    },
}

SYSTEM_PROMPT = (
    "You are a strict visual QA judge for a native macOS and iOS app (Spiti+). "
    "Evaluate each assertion against ONLY what is visibly rendered in the provided media. "
    "Be strict about clipped or truncated text, overlapping elements, wrong labels, raw file paths, "
    "unwanted badges or checkmarks, and layout shifts between before/after images. "
    "Return JSON matching the required schema with one entry per assertion in the exact input order. "
    "Keep each reasoning to one concise sentence citing what you visually observe."
)


class VisualAssertConfigError(RuntimeError):
    """Raised on invalid CLI arguments, missing files, or missing provider configuration."""


@dataclass(frozen=True)
class StatementResult:
    statement: str
    passed: bool
    reasoning: str

    def to_dict(self) -> dict[str, Any]:
        return {
            "statement": self.statement,
            "pass": self.passed,
            "reasoning": self.reasoning,
        }


@dataclass(frozen=True)
class CheckResult:
    name: str
    media_paths: list[str]
    provider: str
    model: str
    passed: bool
    statements: list[StatementResult]
    error: str | None = None

    def to_dict(self) -> dict[str, Any]:
        out: dict[str, Any] = {
            "name": self.name,
            "media": self.media_paths,
            "provider": self.provider,
            "model": self.model,
            "pass": self.passed,
            "statements": [s.to_dict() for s in self.statements],
        }
        if self.error:
            out["error"] = self.error
        return out


def detect_mime_type(path: Path) -> str:
    ext = path.suffix.lower()
    if ext in IMAGE_MIME_TYPES:
        return IMAGE_MIME_TYPES[ext]
    if ext in VIDEO_MIME_TYPES:
        return VIDEO_MIME_TYPES[ext]
    guessed, _ = mimetypes.guess_type(str(path))
    if guessed and (guessed.startswith("image/") or guessed.startswith("video/")):
        return guessed
    raise VisualAssertConfigError(f"Unsupported media file type: {path}")


def is_video_mime(mime: str) -> bool:
    return mime.startswith("video/")


def detect_provider(
    requested: str,
    env: dict[str, str] | None = None,
    which: Callable[[str], str | None] = shutil.which,
) -> str:
    env_map = os.environ if env is None else env
    if requested != "auto":
        return requested
    if env_map.get("GEMINI_API_KEY") or env_map.get("GOOGLE_API_KEY"):
        return "gemini"
    if env_map.get("ANTHROPIC_API_KEY"):
        return "anthropic"
    if env_map.get("OPENAI_API_KEY"):
        return "openai"
    if env_map.get("OPENROUTER_API_KEY"):
        return "openrouter"
    if which("codex"):
        return "codex"
    raise VisualAssertConfigError(
        "No visual assertion provider available. Set GEMINI_API_KEY, ANTHROPIC_API_KEY, "
        "OPENAI_API_KEY, or OPENROUTER_API_KEY, or install the `codex` CLI."
    )


def default_model_for(provider: str) -> str:
    defaults = {
        "gemini": "gemini-2.5-flash",
        "anthropic": "claude-sonnet-4-20250514",
        "openai": "gpt-4o-mini",
        "openrouter": "google/gemini-2.5-flash",
        "codex": "codex-default",
    }
    if provider not in defaults:
        raise VisualAssertConfigError(f"Unknown provider: {provider}")
    return defaults[provider]


def build_user_prompt(
    assertions: list[str],
    context: str | None = None,
    is_comparison: bool = False,
) -> str:
    lines: list[str] = []
    if is_comparison:
        lines.append(
            "You are given two screenshots in order: Image 1 is BEFORE, Image 2 is AFTER."
        )
    if context:
        lines.append(f"Context: {context}")
    lines.append("Evaluate each visual assertion below:")
    for idx, statement in enumerate(assertions, start=1):
        lines.append(f"{idx}. {statement}")
    return "\n".join(lines)


def parse_structured_response(raw_text: str, expected_statements: list[str]) -> tuple[bool, list[StatementResult]]:
    cleaned = raw_text.strip()
    if cleaned.startswith("```"):
        lines = cleaned.splitlines()
        if lines and lines[0].startswith("```"):
            lines = lines[1:]
        if lines and lines[-1].strip() == "```":
            lines = lines[:-1]
        cleaned = "\n".join(lines).strip()
    try:
        payload = json.loads(cleaned)
    except json.JSONDecodeError as exc:
        raise VisualAssertConfigError(f"Provider returned invalid JSON: {exc}\nRaw output: {raw_text[:400]}") from exc

    raw_statements = payload.get("statements")
    if not isinstance(raw_statements, list) or len(raw_statements) != len(expected_statements):
        raise VisualAssertConfigError(
            f"Expected {len(expected_statements)} statement results, got "
            f"{len(raw_statements) if isinstance(raw_statements, list) else type(raw_statements).__name__}."
        )

    results: list[StatementResult] = []
    for expected, item in zip(expected_statements, raw_statements):
        if not isinstance(item, dict):
            raise VisualAssertConfigError(f"Invalid statement result entry: {item!r}")
        passed = bool(item.get("pass"))
        reasoning = str(item.get("reasoning", "")).strip()
        statement = str(item.get("statement", expected)).strip() or expected
        results.append(StatementResult(statement=statement, passed=passed, reasoning=reasoning))

    all_passed = all(r.passed for r in results)
    return all_passed, results


def _http_post_json(url: str, headers: dict[str, str], body: dict[str, Any], timeout: int = 90) -> dict[str, Any]:
    data = json.dumps(body).encode("utf-8")
    req = urllib.request.Request(url, data=data, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")[:500]
        raise VisualAssertConfigError(f"HTTP {exc.code} from {url}: {detail}") from exc
    except urllib.error.URLError as exc:
        raise VisualAssertConfigError(f"Network error calling {url}: {exc.reason}") from exc


def _encode_media(path: Path) -> tuple[str, str]:
    mime = detect_mime_type(path)
    encoded = base64.b64encode(path.read_bytes()).decode("ascii")
    return mime, encoded


def call_gemini(media: list[Path], prompt: str, model: str, env: dict[str, str]) -> str:
    api_key = env.get("GEMINI_API_KEY") or env.get("GOOGLE_API_KEY")
    if not api_key:
        raise VisualAssertConfigError("GEMINI_API_KEY (or GOOGLE_API_KEY) is not set.")
    parts: list[dict[str, Any]] = []
    for path in media:
        mime, b64 = _encode_media(path)
        parts.append({"inline_data": {"mime_type": mime, "data": b64}})
    parts.append({"text": prompt})
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key={api_key}"
    body = {
        "system_instruction": {"parts": [{"text": SYSTEM_PROMPT}]},
        "contents": [{"role": "user", "parts": parts}],
        "generationConfig": {
            "temperature": 0,
            "responseMimeType": "application/json",
            "responseSchema": RESPONSE_SCHEMA,
        },
    }
    resp = _http_post_json(url, {"Content-Type": "application/json"}, body)
    candidates = resp.get("candidates") or []
    if not candidates:
        raise VisualAssertConfigError(f"Gemini returned no candidates: {resp}")
    out_parts = candidates[0].get("content", {}).get("parts", [])
    return "".join(p.get("text", "") for p in out_parts)


def call_anthropic(media: list[Path], prompt: str, model: str, env: dict[str, str]) -> str:
    api_key = env.get("ANTHROPIC_API_KEY")
    if not api_key:
        raise VisualAssertConfigError("ANTHROPIC_API_KEY is not set.")
    content: list[dict[str, Any]] = []
    for path in media:
        mime, b64 = _encode_media(path)
        if is_video_mime(mime):
            raise VisualAssertConfigError("Video assertions require --provider gemini.")
        content.append(
            {
                "type": "image",
                "source": {"type": "base64", "media_type": mime, "data": b64},
            }
        )
    content.append({"type": "text", "text": prompt + "\n\nRespond with JSON matching the schema only."})
    body = {
        "model": model,
        "max_tokens": 1024,
        "temperature": 0,
        "system": SYSTEM_PROMPT,
        "messages": [{"role": "user", "content": content}],
    }
    headers = {
        "Content-Type": "application/json",
        "x-api-key": api_key,
        "anthropic-version": "2023-06-01",
    }
    resp = _http_post_json("https://api.anthropic.com/v1/messages", headers, body)
    blocks = resp.get("content") or []
    return "".join(b.get("text", "") for b in blocks if b.get("type") == "text")


def call_openai_compatible(
    media: list[Path],
    prompt: str,
    model: str,
    env: dict[str, str],
    openrouter: bool = False,
) -> str:
    key_name = "OPENROUTER_API_KEY" if openrouter else "OPENAI_API_KEY"
    api_key = env.get(key_name)
    if not api_key:
        raise VisualAssertConfigError(f"{key_name} is not set.")
    content: list[dict[str, Any]] = []
    for path in media:
        mime, b64 = _encode_media(path)
        if is_video_mime(mime):
            raise VisualAssertConfigError("Video assertions require --provider gemini.")
        content.append({"type": "image_url", "image_url": {"url": f"data:{mime};base64,{b64}"}})
    content.append({"type": "text", "text": prompt})
    url = (
        "https://openrouter.ai/api/v1/chat/completions"
        if openrouter
        else "https://api.openai.com/v1/chat/completions"
    )
    body = {
        "model": model,
        "temperature": 0,
        "messages": [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": content},
        ],
        "response_format": {
            "type": "json_schema",
            "json_schema": {
                "name": "visual_assertion_result",
                "strict": True,
                "schema": RESPONSE_SCHEMA,
            },
        },
    }
    headers = {
        "Content-Type": "application/json",
        "Authorization": f"Bearer {api_key}",
    }
    resp = _http_post_json(url, headers, body)
    choices = resp.get("choices") or []
    if not choices:
        raise VisualAssertConfigError(f"Provider returned no choices: {resp}")
    return str(choices[0].get("message", {}).get("content", ""))


def call_codex(media: list[Path], prompt: str, model: str, _env: dict[str, str]) -> str:
    for path in media:
        if is_video_mime(detect_mime_type(path)):
            raise VisualAssertConfigError("Video assertions require --provider gemini.")
    with tempfile.TemporaryDirectory(prefix="spiti-visual-assert-") as tmpdir:
        tmp = Path(tmpdir)
        schema_path = tmp / "schema.json"
        out_path = tmp / "response.json"
        schema_path.write_text(json.dumps(RESPONSE_SCHEMA), encoding="utf-8")
        cmd = [
            "codex",
            "exec",
            "--ephemeral",
            "--sandbox",
            "read-only",
            "--output-schema",
            str(schema_path),
            "-o",
            str(out_path),
        ]
        if model and model != "codex-default":
            cmd.extend(["-m", model])
        for path in media:
            cmd.extend(["-i", str(path.resolve())])
        cmd.append("-")
        full_prompt = f"{SYSTEM_PROMPT}\n\n{prompt}"
        proc = subprocess.run(
            cmd,
            input=full_prompt,
            capture_output=True,
            text=True,
            check=False,
            timeout=180,
        )
        if proc.returncode != 0:
            raise VisualAssertConfigError(
                f"`codex exec` failed (exit {proc.returncode}): {(proc.stderr or proc.stdout).strip()[:400]}"
            )
        if out_path.exists():
            return out_path.read_text(encoding="utf-8")
        return proc.stdout


ProviderFn = Callable[[list[Path], str, str, dict[str, str]], str]


def evaluate_media(
    *,
    name: str,
    media: list[Path],
    assertions: list[str],
    provider: str,
    model: str,
    context: str | None = None,
    is_comparison: bool = False,
    env: dict[str, str] | None = None,
    provider_override: ProviderFn | None = None,
) -> CheckResult:
    if not assertions:
        raise VisualAssertConfigError(f"Check '{name}' has no assertions.")
    for path in media:
        if not path.is_file():
            raise VisualAssertConfigError(f"Media file not found: {path}")
        detect_mime_type(path)

    env_map = dict(os.environ) if env is None else env
    prompt = build_user_prompt(assertions, context=context, is_comparison=is_comparison)

    if provider_override is not None:
        raw = provider_override(media, prompt, model, env_map)
    elif provider == "gemini":
        raw = call_gemini(media, prompt, model, env_map)
    elif provider == "anthropic":
        raw = call_anthropic(media, prompt, model, env_map)
    elif provider == "openai":
        raw = call_openai_compatible(media, prompt, model, env_map, openrouter=False)
    elif provider == "openrouter":
        raw = call_openai_compatible(media, prompt, model, env_map, openrouter=True)
    elif provider == "codex":
        raw = call_codex(media, prompt, model, env_map)
    else:
        raise VisualAssertConfigError(f"Unknown provider: {provider}")

    passed, statements = parse_structured_response(raw, assertions)
    return CheckResult(
        name=name,
        media_paths=[str(p) for p in media],
        provider=provider,
        model=model,
        passed=passed,
        statements=statements,
    )


def export_xcresult_attachments(xcresult_path: Path, dest_dir: Path) -> Path:
    if not xcresult_path.exists():
        raise VisualAssertConfigError(f"xcresult bundle not found: {xcresult_path}")
    dest_dir.mkdir(parents=True, exist_ok=True)
    cmd = [
        "xcrun",
        "xcresulttool",
        "export",
        "attachments",
        "--path",
        str(xcresult_path),
        "--output-path",
        str(dest_dir),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        raise VisualAssertConfigError(
            f"xcresulttool export failed (exit {proc.returncode}): {(proc.stderr or proc.stdout).strip()[:400]}"
        )
    return dest_dir


def load_attachment_index(attachments_dir: Path) -> list[tuple[str, Path]]:
    """Returns `(human_readable_name, file_path)` pairs from manifest.json or directory listing."""
    manifest_path = attachments_dir / "manifest.json"
    entries: list[tuple[str, Path]] = []
    if manifest_path.is_file():
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        for test_entry in manifest if isinstance(manifest, list) else []:
            for att in test_entry.get("attachments", []) if isinstance(test_entry, dict) else []:
                exported = att.get("exportedFileName")
                suggested = att.get("suggestedHumanReadableName") or exported or ""
                if not exported:
                    continue
                candidate = attachments_dir / exported
                if candidate.is_file():
                    entries.append((str(suggested), candidate))
    if entries:
        return entries
    for candidate in sorted(attachments_dir.iterdir()):
        if candidate.is_file() and candidate.suffix.lower() in (*IMAGE_MIME_TYPES, *VIDEO_MIME_TYPES):
            entries.append((candidate.name, candidate))
    return entries


def match_attachment(index: list[tuple[str, Path]], pattern: str) -> Path | None:
    needle = pattern.lower()
    for label, path in index:
        if needle in label.lower() or needle in path.name.lower():
            return path
    return None


def run_spec(
    *,
    spec_path: Path,
    attachments_dir: Path,
    provider: str,
    model: str,
    provider_override: ProviderFn | None = None,
) -> list[CheckResult]:
    if not spec_path.is_file():
        raise VisualAssertConfigError(f"Spec file not found: {spec_path}")
    spec = json.loads(spec_path.read_text(encoding="utf-8"))
    checks = spec.get("checks")
    if not isinstance(checks, list) or not checks:
        raise VisualAssertConfigError(f"Spec file {spec_path} must contain a non-empty 'checks' array.")

    index = load_attachment_index(attachments_dir)
    results: list[CheckResult] = []
    for idx, check in enumerate(checks, start=1):
        name = str(check.get("name") or f"check-{idx}")
        assertions = [str(a) for a in (check.get("assertions") or [])]
        context = check.get("context")
        if "before" in check and "after" in check:
            before_path = match_attachment(index, str(check["before"]))
            after_path = match_attachment(index, str(check["after"]))
            missing = [
                label
                for label, p in ((check["before"], before_path), (check["after"], after_path))
                if p is None
            ]
            if missing:
                results.append(
                    CheckResult(
                        name=name,
                        media_paths=[],
                        provider=provider,
                        model=model,
                        passed=False,
                        statements=[],
                        error=f"Missing attachment matching: {', '.join(str(m) for m in missing)}",
                    )
                )
                continue
            assert before_path is not None and after_path is not None
            results.append(
                evaluate_media(
                    name=name,
                    media=[before_path, after_path],
                    assertions=assertions,
                    provider=provider,
                    model=model,
                    context=str(context) if context else None,
                    is_comparison=True,
                    provider_override=provider_override,
                )
            )
        else:
            pattern = str(check.get("match") or "")
            if not pattern:
                raise VisualAssertConfigError(f"Check '{name}' must define 'match' or ('before' + 'after').")
            matched = match_attachment(index, pattern)
            if matched is None:
                results.append(
                    CheckResult(
                        name=name,
                        media_paths=[],
                        provider=provider,
                        model=model,
                        passed=False,
                        statements=[],
                        error=f"No attachment matching '{pattern}' in {attachments_dir}",
                    )
                )
                continue
            results.append(
                evaluate_media(
                    name=name,
                    media=[matched],
                    assertions=assertions,
                    provider=provider,
                    model=model,
                    context=str(context) if context else None,
                    is_comparison=False,
                    provider_override=provider_override,
                )
            )
    return results


def publish_results_to_spiti(
    results: list[CheckResult],
    note_path: str,
    group: str = "personal",
    runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
) -> list[str]:
    """Attach verified screenshots from passing checks to a Spiti+ note via `spiti attach`."""
    attached: list[str] = []
    seen: set[str] = set()
    for res in results:
        if not res.passed:
            continue
        for media_str in res.media_paths:
            if media_str in seen:
                continue
            path = Path(media_str)
            if not path.is_file() or path.suffix.lower() not in IMAGE_MIME_TYPES:
                continue
            seen.add(media_str)
            cmd = [
                "spiti",
                "attach",
                note_path,
                str(path),
                "--alt",
                res.name,
                "-g",
                group,
            ]
            proc = runner(cmd, capture_output=True, text=True, check=False)
            if proc.returncode != 0:
                raise VisualAssertConfigError(
                    f"`spiti attach` failed for {path.name} (exit {proc.returncode}): "
                    f"{(proc.stderr or proc.stdout).strip()[:400]}"
                )
            attached.append(str(path))
    return attached


def format_human_report(results: list[CheckResult]) -> str:
    lines: list[str] = []
    for res in results:
        status = "PASS" if res.passed else "FAIL"
        lines.append(f"[{status}] {res.name} ({res.provider}/{res.model})")
        if res.error:
            lines.append(f"  error: {res.error}")
        for stmt in res.statements:
            mark = "ok" if stmt.passed else "FAIL"
            lines.append(f"  - [{mark}] {stmt.statement}")
            if stmt.reasoning:
                lines.append(f"      {stmt.reasoning}")
    passed_count = sum(1 for r in results if r.passed)
    lines.append(f"Summary: {passed_count}/{len(results)} visual check(s) passed.")
    return "\n".join(lines)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Run AI-powered visual assertions on Spiti+ screenshots, videos, or .xcresult bundles."
    )
    parser.add_argument(
        "media",
        nargs="*",
        type=Path,
        help="Image (PNG/JPEG/WEBP) or video (MP4/MOV on Gemini) file(s) to evaluate.",
    )
    parser.add_argument(
        "-a",
        "--assert",
        dest="assertions",
        action="append",
        default=[],
        help="Plain-English visual assertion to check (repeatable).",
    )
    parser.add_argument("--before", type=Path, help="Before screenshot for comparison mode.")
    parser.add_argument("--after", type=Path, help="After screenshot for comparison mode.")
    parser.add_argument("--context", help="Optional short context note about the screen under test.")
    parser.add_argument("--spec", type=Path, help="JSON spec file defining visual checks for a suite.")
    parser.add_argument("--xcresult", type=Path, help="Xcode .xcresult bundle to export attachments from.")
    parser.add_argument(
        "--attachments-dir",
        type=Path,
        help="Directory of already-exported .xcresult attachments (with optional manifest.json).",
    )
    parser.add_argument(
        "--provider",
        choices=("auto", "gemini", "anthropic", "openai", "openrouter", "codex"),
        default="auto",
        help="Vision provider (default: auto-detect from API keys, falling back to `codex`).",
    )
    parser.add_argument("--model", help="Override default model for the chosen provider.")
    parser.add_argument(
        "--publish-spiti",
        metavar="NOTE_PATH",
        help="When all visual checks pass, attach verified PNGs to this Spiti+ note (opt-in for UI deliveries).",
    )
    parser.add_argument(
        "--spiti-group",
        default="personal",
        help="Spiti+ group for --publish-spiti (default: personal).",
    )
    parser.add_argument("--json", dest="json_output", action="store_true", help="Print structured JSON output.")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        provider = detect_provider(args.provider)
        model = args.model or default_model_for(provider)

        results: list[CheckResult]
        published_files: list[str] = []
        if args.spec:
            if args.xcresult:
                with tempfile.TemporaryDirectory(prefix="spiti-xcresult-attachments-") as tmpdir:
                    exported = export_xcresult_attachments(args.xcresult, Path(tmpdir))
                    results = run_spec(
                        spec_path=args.spec,
                        attachments_dir=exported,
                        provider=provider,
                        model=model,
                    )
                    if args.publish_spiti and all(r.passed for r in results):
                        published_files = publish_results_to_spiti(
                            results,
                            note_path=args.publish_spiti,
                            group=args.spiti_group,
                        )
            elif args.attachments_dir:
                results = run_spec(
                    spec_path=args.spec,
                    attachments_dir=args.attachments_dir,
                    provider=provider,
                    model=model,
                )
                if args.publish_spiti and all(r.passed for r in results):
                    published_files = publish_results_to_spiti(
                        results,
                        note_path=args.publish_spiti,
                        group=args.spiti_group,
                    )
            else:
                raise VisualAssertConfigError("--spec requires --xcresult or --attachments-dir.")
        else:
            if args.before or args.after:
                if not (args.before and args.after):
                    raise VisualAssertConfigError("Comparison mode requires both --before and --after.")
                media = [args.before, args.after]
                is_comparison = True
                name = f"{args.before.name} -> {args.after.name}"
            else:
                if not args.media:
                    raise VisualAssertConfigError("Provide media file(s), --before/--after, or --spec.")
                media = list(args.media)
                is_comparison = False
                name = ", ".join(p.name for p in media)

            if not args.assertions:
                raise VisualAssertConfigError("Provide at least one -a/--assert statement.")

            results = [
                evaluate_media(
                    name=name,
                    media=media,
                    assertions=list(args.assertions),
                    provider=provider,
                    model=model,
                    context=args.context,
                    is_comparison=is_comparison,
                )
            ]
            if args.publish_spiti and all(r.passed for r in results):
                published_files = publish_results_to_spiti(
                    results,
                    note_path=args.publish_spiti,
                    group=args.spiti_group,
                )

        all_passed = all(r.passed for r in results)
        if args.json_output:
            payload: dict[str, Any] = {
                "pass": all_passed,
                "provider": provider,
                "model": model,
                "checks": [r.to_dict() for r in results],
            }
            if args.publish_spiti:
                payload["published_spiti_note"] = args.publish_spiti
                payload["published_attachments"] = published_files
            print(json.dumps(payload, indent=2))
        else:
            print(format_human_report(results))
            if published_files:
                print(f"Published {len(published_files)} screenshot(s) to Spiti+ note: {args.publish_spiti}")
        return 0 if all_passed else 1
    except VisualAssertConfigError as exc:
        print(f"visual_assert.py: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
