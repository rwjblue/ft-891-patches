import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { join, resolve } from "node:path";
import { parseToml } from "./toml.ts";

const REPO_ROOT = resolve(import.meta.dirname, "..");
const PATCHES_ROOT = join(REPO_ROOT, "patches");

const ACCEPTANCE_EXEMPT_PATTERNS: readonly RegExp[] = [
  /^docs\//,
  /^changelog\//,
  /^(?:(?:CHANGELOG(?:\.development)?|README|CONTRIBUTING|AGENTS)\.md|LICENSE(?:\.md)?)$/,
];

const FULL_CONTRACT_TRIGGER_PATHS = new Set<string>([
  "tools/acceptance.ts",
  "tools/acceptance-contracts.ts",
  "tools/radiosim.ts",
  "tools/sim-contracts.ts",
]);

const CONTRACT_BUS_PROVIDERS = new Set<string>([
  "lifecycle-bus",
  "scratch-bus",
  "key-bus",
]);

// Representative cross-patch contract consumers to check when a shared bus/provider changes.
const PROVIDER_CONTRACT_CONSUMERS: Readonly<Record<string, readonly string[]>> = {
  "key-bus": ["function-pages", "menu-favorites", "shift-multi"],
  "lifecycle-bus": ["function-pages", "swr-sweep"],
  "scratch-bus": ["swr-plot", "swr-sweep"],
  "function-pages": ["quick-tune", "eco-dim", "voice-memory-repeat"],
  "menu-bus": ["menu-favorites", "shift-multi", "softkey-pages"],
  "tx-bus": ["quick-tune", "voice-memory-repeat"],
  "display-bus": ["menu-favorites", "quick-tune"],
  "badge-bus": ["swr-hold", "voice-memory-repeat"],
};

const PATCH_SLUG_RE = /^[a-z0-9][a-z0-9-]*$/;

const CONTRACT_BUS_HELPER_NAMES = new Set<string>([
  "DistributionPresetStack",
  "DistributionPresetTestCase",
  "EmbeddedMainStack",
  "EmbeddedMainTestCase",
  "RECOMMENDED_PATCHES",
  "RecommendedDistStack",
  "RecommendedDistTestCase",
  "RecommendedLayeredStack",
  "RecommendedLayeredTestCase",
  "RecommendedModeKeysStack",
  "RecommendedModeKeysTestCase",
  "ReportedMainStack",
  "ReportedMainTestCase",
  "bench_kit",
]);

const TS_RADIO_BASE_NAMES = new Set<string>([
  "RadioTestCase",
  "DistributionPresetTestCase",
  "RecommendedDistTestCase",
  "RecommendedModeKeysTestCase",
  "RecommendedLayeredTestCase",
  "ReportedMainTestCase",
  "EmbeddedMainTestCase",
]);

// Above this threshold, spread --assert-contracts across all 4 shards in parallel
// instead of overloading one shard.
export const MAX_PR_CONTRACT_FILTERS = 6;

function cmpAscii(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function isSafeRepoPath(path: string): boolean {
  if (!path || path.startsWith("/") || path.includes("\\") || path.includes("\0")) {
    return false;
  }
  return !path.split("/").some(seg => seg === "" || seg === "." || seg === "..");
}

export function classifyAcceptanceScope(changedPaths: readonly string[]): [boolean, string | null] {
  if (changedPaths.length === 0) {
    return [true, "<empty changed-file list>"];
  }
  for (const path of changedPaths) {
    if (!isSafeRepoPath(path)) {
      return [true, path || "<invalid path>"];
    }
    if (!ACCEPTANCE_EXEMPT_PATTERNS.some(pat => pat.test(path))) {
      return [true, path];
    }
  }
  return [false, null];
}

function loadPatchRequires(patchesRoot: string): Map<string, string[]> {
  const reqs = new Map<string, string[]>();
  if (!existsSync(patchesRoot) || !statSync(patchesRoot).isDirectory()) {
    return reqs;
  }
  const slugs = readdirSync(patchesRoot, { withFileTypes: true })
    .filter(entry => entry.isDirectory())
    .map(entry => entry.name)
    .sort(cmpAscii);

  for (const slug of slugs) {
    const tomlPath = join(patchesRoot, slug, "patch.toml");
    if (!existsSync(tomlPath)) continue;
    let data: Record<string, unknown>;
    try {
      data = parseToml(readFileSync(tomlPath, "utf8"));
    } catch {
      continue;
    }
    const raw = data.requires;
    if (Array.isArray(raw)) {
      reqs.set(
        slug,
        raw.filter((item): item is string => typeof item === "string"),
      );
    }
  }
  return reqs;
}

function requiresContractBus(slug: string, reqsByPatch: ReadonlyMap<string, readonly string[]>): boolean {
  if (CONTRACT_BUS_PROVIDERS.has(slug)) return true;
  const seen = new Set<string>([slug]);
  const stack = [slug];
  while (stack.length > 0) {
    const cur = stack.pop()!;
    for (const dep of reqsByPatch.get(cur) ?? []) {
      if (CONTRACT_BUS_PROVIDERS.has(dep)) return true;
      if (!seen.has(dep)) {
        seen.add(dep);
        stack.push(dep);
      }
    }
  }
  return false;
}

function tsSuiteHasRadioTestCase(src: string): boolean {
  if (/\bdefineSuite\s*\(/.test(src)) return true;
  const classBases = new Map<string, string>();
  for (const m of src.matchAll(/\bclass\s+([A-Za-z_$][A-Za-z0-9_$]*)\s+extends\s+([A-Za-z_$][A-Za-z0-9_$]*)/g)) {
    classBases.set(m[1], m[2]);
  }
  const inheritsRadio = (name: string, seen: Set<string>): boolean => {
    if (seen.has(name)) return false;
    seen.add(name);
    const base = classBases.get(name);
    if (!base) return false;
    if (TS_RADIO_BASE_NAMES.has(base)) return true;
    return inheritsRadio(base, seen);
  };
  for (const name of classBases.keys()) {
    if (inheritsRadio(name, new Set())) return true;
  }
  return false;
}

function tsSuiteReferencesContractBus(src: string): boolean {
  const withoutImports = src.replace(/^\s*import\b[\s\S]*?;\s*$/gm, "");
  for (const provider of CONTRACT_BUS_PROVIDERS) {
    if (withoutImports.includes(`"${provider}"`) || withoutImports.includes(`'${provider}'`)) {
      return true;
    }
  }
  for (const helper of CONTRACT_BUS_HELPER_NAMES) {
    if (new RegExp(`\\b${helper}\\b`).test(withoutImports)) {
      return true;
    }
  }
  return false;
}

export function patchExercisesContracts(
  slug: string,
  options: { patchesRoot: string; reqsByPatch: ReadonlyMap<string, readonly string[]> },
): boolean {
  if (!PATCH_SLUG_RE.test(slug)) return false;
  const tsPath = join(options.patchesRoot, slug, "test-acceptance.ts");
  if (!existsSync(tsPath) || !statSync(tsPath).isFile()) return false;
  let src: string;
  try {
    src = readFileSync(tsPath, "utf8");
  } catch {
    return false;
  }
  if (!tsSuiteHasRadioTestCase(src)) return false;
  if (requiresContractBus(slug, options.reqsByPatch)) return true;
  return tsSuiteReferencesContractBus(src);
}

export function classifyContractScope(
  changedPaths: readonly string[],
  options: { patchesRoot?: string } = {},
): [boolean, string[], string | null] {
  const patchesRoot = options.patchesRoot ?? PATCHES_ROOT;
  if (changedPaths.length === 0) {
    return [false, [], null];
  }

  for (const path of changedPaths) {
    if (!isSafeRepoPath(path)) {
      return [false, [], null];
    }
    if (FULL_CONTRACT_TRIGGER_PATHS.has(path)) {
      return [true, [], `harness:${path}`];
    }
  }

  const modifiedPatches = new Set<string>();
  for (const path of changedPaths) {
    const parts = path.split("/");
    if (parts.length >= 2 && parts[0] === "patches" && PATCH_SLUG_RE.test(parts[1])) {
      modifiedPatches.add(parts[1]);
    }
  }

  if (modifiedPatches.size === 0) {
    return [false, [], null];
  }

  const reqsByPatch = loadPatchRequires(patchesRoot);
  const candidates = new Set<string>();
  for (const slug of [...modifiedPatches].sort(cmpAscii)) {
    if (patchExercisesContracts(slug, { patchesRoot, reqsByPatch })) {
      candidates.add(slug);
    }
    for (const consumer of PROVIDER_CONTRACT_CONSUMERS[slug] ?? []) {
      if (patchExercisesContracts(consumer, { patchesRoot, reqsByPatch })) {
        candidates.add(consumer);
      }
    }
  }

  // Shard 3/4 already runs the three contract-bus providers as a baseline.
  for (const provider of CONTRACT_BUS_PROVIDERS) {
    candidates.delete(provider);
  }
  const ordered = [...candidates].sort(cmpAscii);
  if (ordered.length === 0) {
    return [false, [], null];
  }
  if (ordered.length > MAX_PR_CONTRACT_FILTERS) {
    return [true, [], `patches:${ordered.length}>${MAX_PR_CONTRACT_FILTERS}`];
  }
  return [false, ordered, `patches:${ordered.join(",")}`];
}

export function parseNulPaths(raw: string): string[] {
  if (!raw) return [];
  return raw.split("\0").filter(entry => entry.length > 0);
}

export function main(): number {
  const paths = parseNulPaths(readFileSync(0, "utf8"));
  const [runAcceptance, trigger] = classifyAcceptanceScope(paths);
  const [fullContracts, contractFilters, contractReason] = runAcceptance
    ? classifyContractScope(paths)
    : ([false, [], null] as [boolean, string[], string | null]);
  const runVal = runAcceptance ? "true" : "false";
  const fullVal = fullContracts ? "true" : "false";
  const filtersVal = contractFilters.join(" ");
  process.stdout.write(`run_acceptance=${runVal}\n`);
  process.stdout.write(`full_contracts=${fullVal}\n`);
  process.stdout.write(`contract_filters=${filtersVal}\n`);
  process.stderr.write(
    `acceptance-scope: ${paths.length} changed file(s) -> ` +
      `run_acceptance=${runVal} (${trigger ?? "exempt"}), ` +
      `full_contracts=${fullVal}, ` +
      `contract_filters=${filtersVal || "<none>"} ` +
      `(${contractReason ?? "baseline-only"})\n`,
  );
  return 0;
}

if (import.meta.main) {
  process.exitCode = main();
}
