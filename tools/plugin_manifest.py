"""Read the repository plugin manifest without build-time dependencies."""

from pathlib import Path


def parse_manifest(path: Path) -> list[dict]:
    """Minimal dependency-free YAML parser for plugins.yaml."""
    plugins: list[dict] = []
    current: dict | None = None
    in_entitlements = False

    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.split("#", 1)[0].rstrip()
        if not line.strip():
            continue
        if line.strip() == "plugins:":
            continue
        if line.startswith("  - "):
            current = {}
            plugins.append(current)
            in_entitlements = False
            rest = line[4:].strip()
            if ":" in rest:
                k, v = rest.split(":", 1)
                current[k.strip()] = parse_scalar(v.strip())
            continue
        if current is None:
            continue
        if line.startswith("    macos_entitlements:"):
            in_entitlements = True
            current["macos_entitlements"] = {}
            continue
        if in_entitlements and line.startswith("      "):
            k, v = line.strip().split(":", 1)
            current["macos_entitlements"][k.strip()] = parse_scalar(v.strip())
            continue
        if line.startswith("    "):
            in_entitlements = False
            k, v = line.strip().split(":", 1)
            current[k.strip()] = parse_scalar(v.strip())

    return plugins


def parse_scalar(raw: str):
    if raw.startswith("[") and raw.endswith("]"):
        inner = raw[1:-1].strip()
        if not inner:
            return []
        return [part.strip().strip('"').strip("'") for part in inner.split(",")]
    if raw in ("true", "True"):
        return True
    if raw in ("false", "False"):
        return False
    return raw.strip('"').strip("'")


def android_ui_plugins(plugins: list[dict]) -> list[dict]:
    return [
        p
        for p in plugins
        if not p.get("test_only", False)
        and "android" in p.get("platforms", [])
        and p.get("android_project")
        and p.get("android_gradle_dir")
        and p.get("android_class")
    ]
