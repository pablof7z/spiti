"""Read test identifiers and outcomes from xcresulttool's test tree."""

from collections.abc import Iterable, Iterator
from typing import Any


def test_cases(nodes: list[dict[str, Any]], bundle: str = "") -> Iterator[tuple[str, dict[str, Any]]]:
    for node in nodes:
        kind = node.get("nodeType", "")
        bundle_name = node["name"] if kind.lower().endswith("test bundle") else bundle
        identifier = node.get("nodeIdentifier")
        if kind == "Test Case" and bundle_name and identifier:
            yield node["result"], {
                "name": f"{bundle_name}/{identifier.removesuffix('()')}",
                "seconds": node.get("durationInSeconds", 0.0),
            }
        yield from test_cases(node.get("children", []), bundle_name)


def missing_test_selectors(selectors: Iterable[str], passed: Iterable[str]) -> list[str]:
    passed_prefixes: set[str] = set()
    for identifier in passed:
        parts = identifier.split("/")
        passed_prefixes.update("/".join(parts[:end]) for end in range(1, len(parts) + 1))
    return [selector for selector in selectors if selector.removesuffix("()") not in passed_prefixes]
