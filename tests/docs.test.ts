import assert from "node:assert/strict";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { dirname, extname, join, relative, resolve } from "node:path";
import { test } from "node:test";
import { CATALOG_PATH, PATCHES_DIR, renderCatalog, ROOT } from "../tools/gen-catalog.ts";
import { parseToml } from "../tools/toml.ts";

function walkMarkdownFiles(dir: string): string[] {
  const results: string[] = [];
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) {
      results.push(...walkMarkdownFiles(full));
    } else if (entry.isFile() && entry.name.endsWith(".md")) {
      results.push(full);
    }
  }
  return results;
}

function topLevelMarkdown(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true })
    .filter(entry => entry.isFile() && entry.name.endsWith(".md"))
    .map(entry => join(dir, entry.name));
}

test("catalog matches patch specs", () => {
  const current = readFileSync(CATALOG_PATH, "utf8");
  assert.equal(current, renderCatalog(current), "Run mise exec -- node tools/gen-catalog.ts");
});

test("paired radio report and changelog note remain consistent", () => {
  const report = join(ROOT, "docs/bench-2026-12-12.md");
  const parts = readFileSync(report, "utf8").split("## Paired MAIN and PANEL\n");
  assert.equal(parts.length, 2);
  const [earlier, paired] = parts;
  assert.ok(earlier.includes("0CC-000QW3"));
  assert.match(earlier, /[0-9a-f]{64}/);
  assert.ok(paired.includes("0CC-000QC7"));
  assert.doesNotMatch(paired, /0CC-000QC7[+]|[0-9a-f]{64}/);

  const notePath = join(ROOT, "changelog/2026-12-12/paired-radio-observations.toml");
  const data = parseToml(readFileSync(notePath, "utf8"));
  assert.equal(data.audience, "developer");
  assert.equal(typeof data.summary, "string");
  assert.ok((data.summary as string).includes("0CC-000QC7"));
  assert.deepEqual(
    [...(data.mods as string[])].sort(),
    [
      "voltmeter",
      "bandupdown",
      "quickdial_fine",
      "key-bus",
      "menu-favorites",
      "dual-tx-meter",
      "band-filters",
      "softkey-pages",
    ].sort(),
  );
});

test("quick-tune radio note remains consistent", () => {
  const notePath = join(ROOT, "changelog/2026-12-13/quick-tune-radio-use.toml");
  const data = parseToml(readFileSync(notePath, "utf8"));
  assert.equal(data.audience, "operator");
  assert.deepEqual(data.mods, ["quick-tune"]);
  assert.ok((data.summary as string).includes("1.0.0"));
  assert.ok((data.summary as string).includes("5 W"));
  assert.ok(
    (data.links as string[]).includes(
      "https://github.com/rwjblue/ft-891-patches/blob/main/docs/bench-2026-12-13.md",
    ),
  );
});

test("markdown fences and relative links/anchors are valid across all docs and patches", () => {
  const pages = [
    ...topLevelMarkdown(ROOT),
    ...topLevelMarkdown(join(ROOT, "docs")),
    ...walkMarkdownFiles(PATCHES_DIR),
  ];

  for (const page of pages) {
    const text = readFileSync(page, "utf8");
    const relPage = relative(ROOT, page);
    const fences = text.match(/^ *```/gm) ?? [];
    assert.equal(fences.length % 2, 0, `${relPage}: Unclosed code block`);

    for (const match of text.matchAll(/\]\(([^)\s]+)\)/g)) {
      const href = match[1];
      if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(href) || href.startsWith("//")) continue;
      const hashIdx = href.indexOf("#");
      const rawPath = hashIdx >= 0 ? href.slice(0, hashIdx) : href;
      const rawFragment = hashIdx >= 0 ? href.slice(hashIdx + 1) : "";
      const target = rawPath ? resolve(dirname(page), decodeURIComponent(rawPath)) : page;
      assert.ok(existsSync(target), `${relPage}: broken link ${href}`);
      if (rawFragment && extname(target) === ".md") {
        const targetText = readFileSync(target, "utf8");
        const anchors = new Set<string>();
        for (const headingMatch of targetText.matchAll(/^#+ (.+)$/gm)) {
          const anchor = headingMatch[1]
            .toLowerCase()
            .replace(/[^\p{L}\p{N}_ -]/gu, "")
            .replaceAll(" ", "-");
          anchors.add(anchor);
        }
        assert.ok(
          anchors.has(decodeURIComponent(rawFragment)),
          `${relPage}: missing anchor #${rawFragment} in ${href}`,
        );
      }
    }
  }
});
