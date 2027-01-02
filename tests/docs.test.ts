import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, extname, join, relative, resolve } from "node:path";
import { test } from "node:test";
import {
  CATALOG_PATH,
  MENU_SETTINGS_END,
  MENU_SETTINGS_START,
  PATCHES_DIR,
  renderCatalog,
  renderPatchMenuSettings,
  renderPatchReadme,
  ROOT,
  syncAllDocs,
} from "../tools/gen-catalog.ts";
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
  const sync = syncAllDocs({ check: true });
  assert.deepEqual(sync.stale, [], "Run mise exec -- node tools/gen-catalog.ts");
  assert.ok(sync.menuPatchCount >= 19, `expected >= 19 menu-declaring patches, got ${sync.menuPatchCount}`);
});

test("renderPatchReadme enforces menu-settings markers and syncs generated blocks", () => {
  const specWithMenus = {
    menuItems: [
      {
        menu: "19-01",
        descriptor: "demo_desc",
        title: "DEMO OPT",
        kind: "enum" as const,
        default: 0,
        min: 0,
        max: 1,
        step: 1,
        summary: "Demo enum setting.",
        options: [
          { value: 0, label: "OFF", description: "Disabled." },
          { value: 1, label: "ON", description: "Enabled." },
        ],
        unit: null,
        readOnly: false,
        vfoRefresh: false,
        subscreen: false,
      },
    ],
    stockMenuItems: [
      {
        menu: "14-01",
        title: "QUICK DIAL",
        cat: "EX1401",
        kind: "enum" as const,
        default: "AUTO",
        range: null,
        summary: "Adds AUTO.",
        options: [
          { value: 6, label: "AUTO", description: "Auto step." },
          { value: 0, label: "1kHz", description: "1 kHz step." },
        ],
      },
    ],
  };

  const rendered = renderPatchMenuSettings(specWithMenus);
  assert.ok(rendered.includes("### Menu `19-01` — `DEMO OPT` (CAT `EX1901`)"));
  assert.ok(rendered.includes("### Stock Menu `14-01` — `QUICK DIAL` (CAT `EX1401`)"));
  assert.ok(rendered.includes("| `6` | `AUTO` | Auto step. |"));

  const readme = `# Demo\n\n${MENU_SETTINGS_START}\nstale\n${MENU_SETTINGS_END}\n`;
  const updated = renderPatchReadme(readme, specWithMenus, "demo");
  assert.ok(updated.includes("## Menu Settings"));
  assert.equal(renderPatchReadme(updated, specWithMenus, "demo"), updated);

  assert.throws(
    () => renderPatchReadme("# Missing markers\n", specWithMenus, "demo"),
    /expected exactly one <!-- menu-settings:start -->/,
  );

  const emptySpec = { menuItems: [], stockMenuItems: [] };
  assert.throws(
    () => renderPatchReadme(readme, emptySpec, "plain"),
    /unexpected menu-settings marker/,
  );

  const tmp = mkdtempSync(join(tmpdir(), "ft891-docs-test-"));
  try {
    const patchesDir = join(tmp, "patches");
    mkdirSync(join(patchesDir, "key-bus"), { recursive: true });
    mkdirSync(join(patchesDir, "demo"), { recursive: true });
    writeFileSync(
      join(patchesDir, "key-bus", "patch.toml"),
      `name = "Key Bus"
version = "1.0.0"
note = "Key bus."
[allocations]
[[allocations.main_slots]]
start = 0x40000
end = 0x40040
note = "slots"
[target.main]
release = "01-10"
[target.main.symbols]
key_bus_press_table = 0x40000
`,
      "utf8",
    );
    writeFileSync(join(patchesDir, "key-bus", "README.md"), "# Key Bus\n", "utf8");
    writeFileSync(
      join(patchesDir, "demo", "patch.toml"),
      `name = "Demo"
version = "0.1.0"
note = "Demo."
[[stock_menu_items]]
menu = "18-01"
title = "MAIN"
cat = ""
kind = "display"
summary = "Read-only demo."
[target.main]
release = "01-10"
`,
      "utf8",
    );
    writeFileSync(
      join(patchesDir, "demo", "README.md"),
      `# Demo\n\n${MENU_SETTINGS_START}\n${MENU_SETTINGS_END}\n`,
      "utf8",
    );
    writeFileSync(
      join(patchesDir, "README.md"),
      "# Patches\n\n<!-- catalog:start -->\n<!-- catalog:end -->\n",
      "utf8",
    );

    const before = syncAllDocs({ patchesDir, check: true });
    assert.equal(before.stale.length, 2);
    syncAllDocs({ patchesDir, check: false });
    const after = syncAllDocs({ patchesDir, check: true });
    assert.deepEqual(after.stale, []);
    const catalogOut = readFileSync(join(patchesDir, "README.md"), "utf8");
    assert.ok(catalogOut.includes("### Modified stock menu items"));
    assert.ok(catalogOut.includes("| `18-01` | — | [`demo`](demo/patch.toml) | `MAIN` | — | Read-only demo. |"));
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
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
