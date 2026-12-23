"""Fail-closed PR path classifier for Dual-MCU Acceptance and contract CI."""

from __future__ import annotations

import ast
import re
import sys
import tomllib
from collections.abc import Sequence
from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parent.parent
_PATCHES_ROOT = _REPO_ROOT / "patches"

_ACCEPTANCE_EXEMPT_PATTERNS: tuple[re.Pattern[str], ...] = (
    re.compile(r"^docs/"),
    re.compile(r"^changelog/"),
    re.compile(
        r"^(?:(?:CHANGELOG(?:\.development)?|README|CONTRIBUTING|AGENTS)\.md|LICENSE(?:\.md)?)$"
    ),
)

_FULL_CONTRACT_TRIGGER_PATHS: frozenset[str] = frozenset(
    {
        "tools/acceptance.py",
        "tools/acceptance_contracts.py",
        "tools/sim_contracts.py",
    }
)

_CONTRACT_BUS_PROVIDERS: frozenset[str] = frozenset(
    {
        "lifecycle-bus",
        "scratch-bus",
        "key-bus",
    }
)

# Representative cross-patch contract consumers to check when a shared bus/provider changes.
_PROVIDER_CONTRACT_CONSUMERS: dict[str, tuple[str, ...]] = {
    "key-bus": ("function-pages", "menu-favorites", "shift-multi"),
    "lifecycle-bus": ("function-pages", "swr-sweep"),
    "scratch-bus": ("swr-plot", "swr-sweep"),
    "function-pages": ("quick-tune", "eco-dim", "voice-memory-repeat"),
    "menu-bus": ("menu-favorites", "shift-multi", "softkey-pages"),
    "tx-bus": ("quick-tune", "voice-memory-repeat"),
    "display-bus": ("menu-favorites", "quick-tune"),
    "badge-bus": ("swr-hold", "voice-memory-repeat"),
}

_PATCH_SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
_CONTRACT_BUS_HELPER_NAMES: frozenset[str] = frozenset(
    {
        "DistributionPresetStack",
        "EmbeddedMainStack",
        "RECOMMENDED_PATCHES",
        "RecommendedDistStack",
        "RecommendedLayeredStack",
        "RecommendedModeKeysStack",
        "ReportedMainStack",
        "bench_kit",
    }
)

# Above this threshold, spread --assert-contracts across all 4 shards in parallel
# instead of overloading one shard.
MAX_PR_CONTRACT_FILTERS = 6


def _is_safe_repo_path(path: str) -> bool:
    if not path or path.startswith("/") or "\\" in path or "\0" in path:
        return False
    return not any(seg in ("", ".", "..") for seg in path.split("/"))


def classify_acceptance_scope(changed_paths: Sequence[str]) -> tuple[bool, str | None]:
    """Return ``(run_acceptance, trigger_path)``.

    Fails closed (returns ``True``) on an empty list, any unsafe path, or any
    file outside the explicit docs/changelog allowlist.
    """
    if not changed_paths:
        return True, "<empty changed-file list>"
    for path in changed_paths:
        if not _is_safe_repo_path(path):
            return True, path or "<invalid path>"
        if not any(pat.search(path) for pat in _ACCEPTANCE_EXEMPT_PATTERNS):
            return True, path
    return False, None


def _load_patch_requires(patches_root: Path) -> dict[str, tuple[str, ...]]:
    reqs: dict[str, tuple[str, ...]] = {}
    if not patches_root.is_dir():
        return reqs
    for toml_path in sorted(patches_root.glob("*/patch.toml")):
        slug = toml_path.parent.name
        try:
            data = tomllib.loads(toml_path.read_text(encoding="utf-8"))
        except OSError:
            continue
        except tomllib.TOMLDecodeError:
            continue
        raw = data.get("requires", ())
        if isinstance(raw, list):
            reqs[slug] = tuple(str(item) for item in raw if isinstance(item, str))
    return reqs


def _requires_contract_bus(
    slug: str, reqs_by_patch: dict[str, tuple[str, ...]]
) -> bool:
    if slug in _CONTRACT_BUS_PROVIDERS:
        return True
    seen: set[str] = {slug}
    stack: list[str] = [slug]
    while stack:
        cur = stack.pop()
        for dep in reqs_by_patch.get(cur, ()):
            if dep in _CONTRACT_BUS_PROVIDERS:
                return True
            if dep not in seen:
                seen.add(dep)
                stack.append(dep)
    return False


def _base_name(expr: ast.expr) -> str | None:
    if isinstance(expr, ast.Name):
        return expr.id
    if isinstance(expr, ast.Attribute):
        return expr.attr
    return None


def _suite_has_radio_test_case(tree: ast.Module) -> bool:
    class_bases: dict[str, tuple[str, ...]] = {}
    for node in tree.body:
        if isinstance(node, ast.ClassDef):
            names = tuple(
                name for base in node.bases if (name := _base_name(base)) is not None
            )
            class_bases[node.name] = names

    def inherits_radio_test_case(cls_name: str, seen: set[str]) -> bool:
        if cls_name in seen:
            return False
        seen.add(cls_name)
        for base in class_bases.get(cls_name, ()):
            if base == "RadioTestCase":
                return True
            if base in class_bases and inherits_radio_test_case(base, seen):
                return True
        return False

    return any(inherits_radio_test_case(name, set()) for name in class_bases)


def _suite_references_contract_bus(tree: ast.Module) -> bool:
    for node in ast.walk(tree):
        if (
            isinstance(node, ast.Constant)
            and isinstance(node.value, str)
            and node.value in _CONTRACT_BUS_PROVIDERS
        ):
            return True
        if isinstance(node, ast.Name) and node.id in _CONTRACT_BUS_HELPER_NAMES:
            return True
        if isinstance(node, ast.Attribute) and node.attr in _CONTRACT_BUS_HELPER_NAMES:
            return True
    return False


def _patch_exercises_contracts(
    slug: str,
    *,
    patches_root: Path,
    reqs_by_patch: dict[str, tuple[str, ...]],
) -> bool:
    if not _PATCH_SLUG_RE.fullmatch(slug):
        return False
    test_path = patches_root / slug / "test_acceptance.py"
    if not test_path.is_file():
        return False
    try:
        src = test_path.read_text(encoding="utf-8")
        tree = ast.parse(src)
    except OSError:
        return False
    except SyntaxError:
        return False
    if not _suite_has_radio_test_case(tree):
        return False
    if _requires_contract_bus(slug, reqs_by_patch):
        return True
    return _suite_references_contract_bus(tree)


def classify_contract_scope(
    changed_paths: Sequence[str],
    *,
    patches_root: Path = _PATCHES_ROOT,
) -> tuple[bool, tuple[str, ...], str | None]:
    """Return ``(full_contracts, contract_filters, reason)`` for PR CI.

    - ``full_contracts=True`` promotes all 4 acceptance shards to run with
      ``--assert-contracts`` (triggered when contract harness/observer files
      change, or when more than ``MAX_PR_CONTRACT_FILTERS`` contract-exercising
      patches are affected).
    - ``contract_filters`` lists non-baseline patch slugs to run with
      ``--assert-contracts`` on a dedicated PR shard step in addition to the
      existing ``lifecycle-bus scratch-bus key-bus`` baseline.
    """
    if not changed_paths:
        return False, (), None

    for path in changed_paths:
        if not _is_safe_repo_path(path):
            return False, (), None
        if path in _FULL_CONTRACT_TRIGGER_PATHS:
            return True, (), f"harness:{path}"

    modified_patches: set[str] = set()
    for path in changed_paths:
        parts = path.split("/")
        if (
            len(parts) >= 2
            and parts[0] == "patches"
            and _PATCH_SLUG_RE.fullmatch(parts[1])
        ):
            modified_patches.add(parts[1])

    if not modified_patches:
        return False, (), None

    reqs_by_patch = _load_patch_requires(patches_root)
    candidates: set[str] = set()
    for slug in sorted(modified_patches):
        if _patch_exercises_contracts(
            slug, patches_root=patches_root, reqs_by_patch=reqs_by_patch
        ):
            candidates.add(slug)
        for consumer in _PROVIDER_CONTRACT_CONSUMERS.get(slug, ()):
            if _patch_exercises_contracts(
                consumer, patches_root=patches_root, reqs_by_patch=reqs_by_patch
            ):
                candidates.add(consumer)

    # Shard 3/4 already runs the three contract-bus providers as a baseline.
    candidates -= _CONTRACT_BUS_PROVIDERS
    ordered = tuple(sorted(candidates))
    if not ordered:
        return False, (), None
    if len(ordered) > MAX_PR_CONTRACT_FILTERS:
        return True, (), f"patches:{len(ordered)}>{MAX_PR_CONTRACT_FILTERS}"
    return False, ordered, "patches:" + ",".join(ordered)


def parse_nul_paths(raw: str) -> list[str]:
    if not raw:
        return []
    return [entry for entry in raw.split("\0") if entry]


def main() -> int:
    paths = parse_nul_paths(sys.stdin.read())
    run_acceptance, trigger = classify_acceptance_scope(paths)
    full_contracts, contract_filters, contract_reason = (
        classify_contract_scope(paths) if run_acceptance else (False, (), None)
    )
    run_val = "true" if run_acceptance else "false"
    full_val = "true" if full_contracts else "false"
    filters_val = " ".join(contract_filters)
    sys.stdout.write(f"run_acceptance={run_val}\n")
    sys.stdout.write(f"full_contracts={full_val}\n")
    sys.stdout.write(f"contract_filters={filters_val}\n")
    sys.stderr.write(
        f"acceptance-scope: {len(paths)} changed file(s) -> "
        f"run_acceptance={run_val} ({trigger or 'exempt'}), "
        f"full_contracts={full_val}, "
        f"contract_filters={filters_val or '<none>'} "
        f"({contract_reason or 'baseline-only'})\n"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
