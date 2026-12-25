/**
 * FK handler fixtures from rwjblue/ft-891-firmware-study/data/configuration/v1
 * at 0f6151ddead0fea2de11650362de6c0d0751f483. No network or study checkout.
 */

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, test } from "node:test";
import { ROOT, discoverPatchSpecPaths } from "../tools/patchbuild.ts";
import { parseToml } from "../tools/toml.ts";

const FIXTURES = join(import.meta.dirname, "fixtures", "fk-v1");
const PATCHES = join(ROOT, "patches");
const FAVORITES = join(PATCHES, "menu-favorites");

interface RawBytesEntry {
  readonly address: number;
  readonly hex: string;
  readonly expect?: string;
}

interface RawSlotEntry {
  readonly address: number;
  readonly symbol: string;
}

interface RawPlaceEntry {
  readonly address: number;
  readonly sources: readonly string[];
}

interface RawMainTarget {
  readonly bytes: readonly RawBytesEntry[];
  readonly ptr?: readonly RawSlotEntry[];
  readonly hook?: readonly RawSlotEntry[];
  readonly place: readonly RawPlaceEntry[];
  readonly symbols: Readonly<Record<string, number>>;
}

interface RawPatchToml {
  readonly target: { readonly main: RawMainTarget };
  readonly allocations?: {
    readonly fram?: readonly { readonly start: number; readonly end: number }[];
  };
  readonly actions?: readonly {
    readonly code: number;
    readonly type: string;
    readonly id: string;
  }[];
}

function readPatchToml(patchName: string): RawPatchToml {
  return parseToml(readFileSync(join(PATCHES, patchName, "patch.toml"), "utf8")) as unknown as RawPatchToml;
}

function asciiHex(text: string): string {
  return Buffer.from(text, "ascii").toString("hex");
}

function hasBytesEntry(entries: readonly RawBytesEntry[], expected: RawBytesEntry): boolean {
  return entries.some(
    e =>
      e.address === expected.address &&
      e.hex === expected.hex &&
      e.expect === expected.expect,
  );
}

function buildOwners(main: RawMainTarget): Map<number, string> {
  const owners = new Map<number, string>();
  for (const entry of [...(main.ptr ?? []), ...(main.hook ?? [])]) {
    owners.set(entry.address, entry.symbol);
  }
  return owners;
}

function isPythonUpper(text: string): boolean {
  return /[A-Z]/.test(text) && text === text.toUpperCase();
}

describe("FK handler ABI, permanent identities, and fixtures", () => {
  test("multi optional ABI and shared allocations", () => {
    const dial = readPatchToml("shift-multi");
    const main = dial.target.main;
    const handler = readPatchToml("menu-favorites").target.main;
    const symbols = handler.symbols;
    const marker = symbols.fk_multi_marker;

    assert.ok(
      hasBytesEntry(main.bytes, {
        address: marker,
        hex: asciiHex("FKM2"),
        expect: "ffffffff",
      }),
    );

    const owners = buildOwners(main);
    // No press, release, hold or simultaneous-key slot for bare MULTI.
    for (const forbidden of [0x40000, 0x40080, 0x40100, 0x40180]) {
      assert.equal(owners.has(forbidden), false);
    }
    for (const [offset, slot] of [
      [8, "key_bus_f_multi"],
      [4, "multi_turn_call"],
    ] as const) {
      assert.equal(owners.get(marker - offset), owners.get(symbols[slot]));
    }

    const api = main.place.find(p => p.sources.includes("fk-multi.s"));
    assert.ok(api);
    assert.equal(api.address, symbols.fk_multi_valid);
    assert.equal(api.address + 4, symbols.fk_multi_owner);

    const grid = readPatchToml("function-pages").target.main.symbols;
    assert.equal(grid.fk_multi_marker, marker);
    assert.equal(grid.fk_multi_valid, api.address);
    assert.equal(grid.fk_multi_bind, api.address + 8);

    const fbmMarker = grid.fav_bind_marker;
    assert.ok(
      hasBytesEntry(handler.bytes, {
        address: fbmMarker,
        hex: asciiHex("FBM1"),
        expect: "ffffffff",
      }),
    );
    const fbmApi = handler.place.find(p => p.sources.includes("api.s"));
    assert.ok(fbmApi);
    assert.equal(fbmApi.address, fbmMarker + 4);
    assert.equal(grid.fav_bind_mods, fbmApi.address);

    const fkKeysPlace = handler.place.find(p => p.sources.includes("fk-keys.s"));
    assert.ok(fkKeysPlace);
    assert.equal(main.symbols.fk_idle, fkKeysPlace.address);
    assert.equal(main.symbols.cat_cmd_buffer, symbols.cat_cmd_buffer);
    assert.equal(symbols.cat_cmd_param_len - symbols.cat_cmd_buffer, 60);

    assert.deepEqual(
      (dial.allocations?.fram ?? []).map(a => [a.start, a.end]),
      [[0x5804, 0x5807]],
    );
  });

  test("dynamic extension matches installed page and grid ABIs", () => {
    const handler = readPatchToml("menu-favorites").target.main.symbols;
    const pages = readPatchToml("softkey-pages").target.main;
    const grid = readPatchToml("function-pages").target.main;
    const marker = handler.fk_actions_marker;

    assert.ok(
      hasBytesEntry(pages.bytes, {
        address: marker,
        hex: asciiHex("FKA1"),
        expect: "ffffffff",
      }),
    );
    assert.ok(
      hasBytesEntry(pages.bytes, {
        address: handler.fk_pages_marker,
        hex: asciiHex("FKH1"),
        expect: "ffffffff",
      }),
    );

    const owners = buildOwners(pages);
    for (const address of [marker, handler.fk_pages_marker]) {
      assert.equal(owners.get(address - 4), owners.get(handler.key_bus_f_clar));
    }
    assert.equal(
      owners.get(handler.fk_pages_marker - 8),
      owners.get(handler.mode_task_call),
    );

    const pagesEntry = pages.place.find(p => p.sources.includes("fk-entry.s"));
    assert.ok(pagesEntry);
    assert.equal(handler.fk_pages_binding, pagesEntry.address);
    assert.equal(handler.fk_hybrid_stable, pagesEntry.address + 4);

    const entry = pages.place.find(p => p.sources.includes("fk-actions.s"));
    assert.ok(entry);
    assert.equal(handler.fk_page_actions, entry.address);
    assert.equal(handler.fk_action_binding, entry.address + 4);

    for (const name of [
      "fp_count",
      "fp_tools",
      "fp_tools_ext",
      "fp_descriptors",
      "fp_descriptors_ext",
    ]) {
      assert.equal(pages.symbols[name], grid.symbols[name]);
      assert.equal(handler[name], grid.symbols[name]);
    }
    assert.equal(pages.symbols.fp_action, grid.place[0].address);
    assert.equal(pages.symbols.cat_cmd_buffer, handler.cat_cmd_buffer);
  });

  test("pages permanent read IDs match action owners", () => {
    // An unavailable action must retain its public identity. This table
    // decodes old records, not picker availability or assignment policy.
    const inc = readFileSync(join(ROOT, "include", "mods_identities.inc"), "utf8");
    assert.ok(
      readFileSync(join(PATCHES, "softkey-pages", "fk-pages.s"), "utf8").includes(
        "MODS_IDENTITIES_TABLE fk_identities",
      ),
    );
    assert.ok(
      readFileSync(join(FAVORITES, "menubus.s"), "utf8").includes(
        "MODS_IDENTITIES_TABLE fav_mods_identities",
      ),
    );

    const identities = Array.from(
      inc.matchAll(/\.byte (0x[0-9a-f]+)\s+\.asciz ",([A-Z]+:[A-Z0-9]+);"/g),
      m => [Number.parseInt(m[1], 16), m[2]] as const,
    );

    const retiredIdentities: readonly (readonly [number, string])[] = [[0xa6, "TOOL:ECO"]];
    const fromSpecs: Array<readonly [number, string]> = [];
    for (const specPath of discoverPatchSpecPaths(PATCHES)) {
      const raw = parseToml(readFileSync(specPath, "utf8")) as unknown as RawPatchToml;
      for (const entry of raw.actions ?? []) {
        fromSpecs.push([entry.code, `${entry.type.toUpperCase()}:${entry.id}`]);
      }
    }

    const sortKey = (pair: readonly [number, string]) =>
      `${pair[0].toString(16).padStart(4, "0")}:${pair[1]}`;
    const actualSorted = [...identities].sort((a, b) => sortKey(a).localeCompare(sortKey(b)));
    const expectedSorted = [...fromSpecs, ...retiredIdentities].sort((a, b) =>
      sortKey(a).localeCompare(sortKey(b)),
    );
    assert.deepEqual(actualSorted, expectedSorted);
  });

  test("pinned inputs match SHA-256 digests", () => {
    const expectedDigests: Readonly<Record<string, string>> = {
      "actions.toml": "844a514e37bfb378994129d30906ce547b45240275450f26657b508cc50f5cbb",
      "cw-power.json": "0f4875962eb383af55464c9ce0ec7e206e508c9e154fe11b7d4671f8f25855b3",
      "vectors.json": "da588e435571a36e9171cb1dc84f6d92a9406f6046de8c016ab7ee717f8e8c0a",
    };
    for (const [name, expected] of Object.entries(expectedDigests)) {
      const digest = createHash("sha256").update(readFileSync(join(FIXTURES, name))).digest("hex");
      assert.equal(digest, expected, name);
    }
  });

  test("wire positions match panel order", () => {
    const stock = (
      parseToml(readFileSync(join(FIXTURES, "actions.toml"), "utf8")) as unknown as {
        stock: { menu_counts: number[]; functions: Record<string, number> };
      }
    ).stock;
    const panel = parseToml(
      readFileSync(join(FAVORITES, "shift-labels.toml"), "utf8"),
    ) as unknown as {
      menu: { id: string }[];
      flist: { id: number }[];
    };

    const counts = stock.menu_counts;
    const fkSource = readFileSync(join(FAVORITES, "fk.s"), "utf8");
    const tableLine = fkSource.split(".Lcounts:\n")[1].split(/\r?\n/)[0];
    const parsedCounts = tableLine
      .split(".byte")[1]
      .split(",")
      .map(n => Number.parseInt(n.trim(), 10));
    assert.deepEqual(parsedCounts, counts);

    const expectedMenuIds: string[] = [];
    for (let sectionIdx = 0; sectionIdx < counts.length; sectionIdx++) {
      const section = sectionIdx + 1;
      for (let row = 1; row <= counts[sectionIdx]; row++) {
        expectedMenuIds.push(
          `${String(section).padStart(2, "0")}-${String(row).padStart(2, "0")}`,
        );
      }
    }
    assert.deepEqual(
      panel.menu.map(row => row.id),
      expectedMenuIds,
    );

    const stockFuncIds = Object.values(stock.functions).sort((a, b) => a - b);
    const panelFuncIds = panel.flist
      .map(row => row.id)
      .filter(id => id !== 43)
      .sort((a, b) => a - b);
    assert.deepEqual(stockFuncIds, panelFuncIds);
  });

  test("CPU harness exercises shared handler cases", () => {
    const vectors = JSON.parse(readFileSync(join(FIXTURES, "vectors.json"), "utf8")) as {
      exchange: {
        preset: string;
        resources: string[];
        probe: [string, string];
        before: [string, string];
        change: [string, string];
        verify: [string, string];
      };
      bindings: string[][];
      blocked: {
        probes: string[];
        request: string;
        error: string;
      };
      limits: {
        write: string;
        request: string;
      };
      reject: [string, string, string][];
      transport: [string, string][];
    };

    const example = vectors.exchange;
    const preset = JSON.parse(readFileSync(join(FIXTURES, example.preset), "utf8")) as {
      configuration: { favorites: { B: { id: string } } };
    };
    const menu = preset.configuration.favorites.B.id.replace("-", "");
    assert.equal(example.change[0], `FK01W,FAV,B,MENU:${menu};`);

    const testFkSource = readFileSync(join(FAVORITES, "test_fk.s"), "utf8");
    const pairs = Array.from(
      testFkSource.matchAll(/\.asciz "(FK[^";]+;)", "(FK[^";]+;)"/g),
      m => [m[1], m[2]] as const,
    );
    const hasPair = (req: string, rep: string) => pairs.some(([a, b]) => a === req && b === rep);

    assert.deepEqual(
      pairs.slice(0, 2),
      example.resources.map((reply, i) => [`FK01C,${String(i).padStart(2, "0")};`, reply]),
    );
    assert.deepEqual(
      pairs.slice(3, 7),
      (["probe", "before", "change", "verify"] as const).map(key => example[key]),
    );

    for (const row of vectors.bindings) {
      const request = row[row.length - 2];
      const reply = row[row.length - 1];
      assert.ok(hasPair(request, reply), `missing binding pair (${request}, ${reply})`);
    }

    const blocked = vectors.blocked;
    for (const reply of blocked.probes) {
      const probeReq = `${reply.slice(0, -3)};`;
      assert.ok(hasPair(probeReq, reply), `missing blocked probe (${probeReq}, ${reply})`);
    }
    assert.ok(hasPair(blocked.request, blocked.error));

    for (const kind of ["write", "request"] as const) {
      assert.ok(hasPair(vectors.limits[kind], "FK01E,RESOURCE;"));
    }

    // Case folding, framing and the 55-byte rejection happen before dispatch.
    for (const [direction, request, code] of vectors.reject) {
      const semicolonCount = request.split(";").length - 1;
      if (
        direction === "request" &&
        isPythonUpper(request) &&
        request.endsWith(";") &&
        semicolonCount === 1
      ) {
        assert.ok(
          hasPair(request, `FK01E,${code};`),
          `missing reject pair (${request}, FK01E,${code};)`,
        );
      }
    }

    for (const [request, reply] of vectors.transport) {
      if (request.length <= 54) {
        assert.ok(
          hasPair(request.toUpperCase(), reply),
          `missing transport pair (${request.toUpperCase()}, ${reply})`,
        );
      }
    }
  });
});
