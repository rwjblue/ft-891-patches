/** Verify patches/<slug>/patch.toml never collide with fventuri/891flash or each other. */

import { readFileSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import {
  DSP_TWO_SECTOR_CEILING,
  FT891_SCOPE_DAT_SIZE,
  STOCK_DSP_DAT_SIZE,
  hexAddr,
} from "./c674x/index.ts";
import {
  HOOK_SIZE,
  LIFECYCLE_TABLE_START,
  PTR_SIZE,
  discoverPatchSpecPaths,
  inLifecycleTable,
  inMenuBusTable,
  menuItemPtrAddress,
  readSpec,
  validateActions,
  validateMenuItems,
  type Spec,
} from "./patchbuild.ts";
import { parseToml } from "./toml.ts";

export const ROOT = resolve(import.meta.dirname, "..");
export const UPSTREAM_PATH = join(ROOT, "data", "upstream-allocations.toml");
export const PATCHES_DIR = join(ROOT, "patches");

export interface UpstreamRow {
  readonly start: number;
  readonly end: number;
  readonly patch: string;
  readonly conflict?: string;
}

export type OverlapSpanEntry =
  | readonly [number, number, string]
  | readonly [number, number, string, string | undefined];

export interface UpstreamAllocations {
  readonly arenas: Readonly<Record<string, readonly [number, number]>>;
  readonly main_cave?: readonly UpstreamRow[];
  readonly panel_cave?: readonly UpstreamRow[];
  readonly main_ram?: readonly UpstreamRow[];
  readonly fram?: readonly UpstreamRow[];
  readonly dsp_l2_cave?: readonly UpstreamRow[];
  readonly dsp_l2_ram?: readonly UpstreamRow[];
  readonly main_hooks?: readonly UpstreamRow[];
  readonly panel_hooks?: readonly UpstreamRow[];
  readonly dsp_hooks?: readonly UpstreamRow[];
  readonly [key: string]: unknown;
}

export function loadUpstream(path: string = UPSTREAM_PATH): UpstreamAllocations {
  return parseToml(readFileSync(path, "utf8")) as unknown as UpstreamAllocations;
}

function cmpAscii(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function ownerSlug(
  owner: string,
  includeUpstream = false,
  explicitSlug?: string,
  explicitUpstreamOnly = false,
): string | null {
  for (const prefix of ["patch:", "slots:"]) {
    if (owner.startsWith(prefix)) {
      return owner.slice(prefix.length);
    }
  }
  if (includeUpstream && owner.startsWith("upstream:")) {
    if (explicitSlug !== undefined) {
      return explicitSlug;
    }
    return explicitUpstreamOnly ? null : owner.slice("upstream:".length);
  }
  return null;
}

function conflictKey(a: string, b: string): string {
  return `${a}\0${b}`;
}

export function checkNoOverlaps(
  entries: Iterable<OverlapSpanEntry>,
  kind: string,
  options?: {
    readonly allowedConflicts?: ReadonlySet<string>;
    readonly includeUpstream?: boolean;
    readonly explicitUpstreamOnly?: boolean;
  },
): void {
  const allowedConflicts = options?.allowedConflicts ?? new Set<string>();
  const includeUpstream = options?.includeUpstream ?? false;
  const explicitUpstreamOnly = options?.explicitUpstreamOnly ?? false;
  const ordered = [...entries].sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  let active: Array<[number, string, string | undefined]> = [];
  for (const entry of ordered) {
    const [start, end, owner] = entry;
    const explicitSlug = entry[3];
    if (end <= start) {
      throw new Error(
        `${kind}: invalid empty span [${hexAddr(start)}, ${hexAddr(end)}) in ${owner}`,
      );
    }
    active = active.filter(([aEnd]) => aEnd > start);
    const slug = ownerSlug(owner, includeUpstream, explicitSlug, explicitUpstreamOnly);
    for (const [aEnd, aOwner, aExplicitSlug] of active) {
      const aSlug = ownerSlug(aOwner, includeUpstream, aExplicitSlug, explicitUpstreamOnly);
      if (
        slug !== null &&
        aSlug !== null &&
        slug !== aSlug &&
        allowedConflicts.has(conflictKey(slug, aSlug))
      ) {
        continue;
      }
      throw new Error(
        `${kind}: overlap [${hexAddr(start)}, ${hexAddr(end)}) (${owner}) ` +
          `collides with prior span ending ${hexAddr(aEnd)} (${aOwner})`,
      );
    }
    active.push([end, owner, explicitSlug]);
  }
}

function validateDependencies(specsBySlug: ReadonlyMap<string, Spec>): Set<string> {
  for (const [slug, spec] of specsBySlug.entries()) {
    for (const dep of spec.requires) {
      if (!specsBySlug.has(dep)) {
        throw new Error(`requires: patch:${slug} requires unknown patch ${JSON.stringify(dep)}`);
      }
    }
  }

  const state = new Map<string, number>();
  const visit = (slug: string, stack: string[]): void => {
    const mark = state.get(slug) ?? 0;
    if (mark === 2) return;
    if (mark === 1) {
      const cycle = [...stack.slice(stack.indexOf(slug)), slug].join(" -> ");
      throw new Error(`requires: dependency cycle detected: ${cycle}`);
    }
    state.set(slug, 1);
    stack.push(slug);
    for (const dep of specsBySlug.get(slug)!.requires) {
      visit(dep, stack);
    }
    stack.pop();
    state.set(slug, 2);
  };

  for (const slug of specsBySlug.keys()) {
    visit(slug, []);
  }

  const allowedConflicts = new Set<string>();
  for (const [slug, spec] of specsBySlug.entries()) {
    for (const other of spec.conflicts) {
      const otherSpec = specsBySlug.get(other);
      if (otherSpec && !otherSpec.conflicts.includes(slug)) {
        throw new Error(
          `conflicts: patch:${slug} declares conflict with patch:${other}, ` +
            `but patch:${other} does not declare conflict with patch:${slug}`,
        );
      }
      allowedConflicts.add(conflictKey(slug, other));
      allowedConflicts.add(conflictKey(other, slug));
    }
  }
  return allowedConflicts;
}

const BUS_PROVIDERS = new Set([
  "badge-bus",
  "display-bus",
  "lifecycle-bus",
  "menu-bus",
  "scratch-bus",
  "tx-bus",
]);

function validateBusClients(specs: ReadonlyMap<string, Spec>): void {
  // ABI 1: one ordered table. Client claims are logical, not additional
  // physical RAM allocations. Only the providers own those ranges.
  const owners = new Map<number, string>();
  const slots = new Map<number, string>();
  for (const [slug, spec] of specs.entries()) {
    if (BUS_PROVIDERS.has(slug)) {
      if (spec.busAbi !== 1) {
        throw new Error(`${slug}: unsupported provider ABI`);
      }
    } else if (spec.busAbi !== null) {
      throw new Error(`${slug}: unexpected bus provider`);
    }

    const main = spec.targets.main;
    const callbacks = main
      ? main.ptrs
          .filter(p => p.over === "erased" && inLifecycleTable(p.address))
          .map(p => p.address)
      : [];

    const client = spec.lifecycle;
    if (client) {
      if (client.abi !== 1 || client.slot < 0 || client.slot >= 8) {
        throw new Error(`${slug}: invalid lifecycle ABI or slot`);
      }
      if (slots.has(client.slot)) {
        throw new Error(
          `${slug}: lifecycle slot ${client.slot} already assigned to ${slots.get(client.slot)}`,
        );
      }
      slots.set(client.slot, slug);
      if ((client.slot === 0) !== (slug === "scratch-bus")) {
        throw new Error(`${slug}: lifecycle slot 0 reserved for scratch-bus`);
      }
      const expectedCallback = LIFECYCLE_TABLE_START + PTR_SIZE * client.slot;
      if (
        !spec.requires.includes("lifecycle-bus") ||
        callbacks.length !== 1 ||
        callbacks[0] !== expectedCallback
      ) {
        throw new Error(`${slug}: lifecycle requires provider and matching callback pointer`);
      }
    } else if (
      callbacks.length > 0 ||
      spec.requires.includes("lifecycle-bus") ||
      slug === "scratch-bus"
    ) {
      throw new Error(`${slug}: missing lifecycle declaration`);
    }

    const lease = spec.workspace;
    if (lease) {
      if (!client || !spec.requires.includes("scratch-bus")) {
        throw new Error(`${slug}: workspace requires both providers and a lifecycle callback`);
      }
      if (
        lease.abi !== 1 ||
        lease.size < 1 ||
        lease.size > 96 ||
        lease.owner_id < 1 ||
        lease.owner_id > 254
      ) {
        throw new Error(`${slug}: invalid workspace ABI, size or owner ID`);
      }
      if (owners.has(lease.owner_id)) {
        throw new Error(
          `${slug}: workspace owner ID already assigned to ${owners.get(lease.owner_id)}`,
        );
      }
      owners.set(lease.owner_id, slug);
    } else if (spec.requires.includes("scratch-bus")) {
      throw new Error(`${slug}: missing workspace declaration`);
    }

    const menuPtrs = new Map<number, string>();
    if (main) {
      for (const p of main.ptrs) {
        if (p.over === "erased" && inMenuBusTable(p.address)) {
          menuPtrs.set(p.address, p.symbol);
        }
      }
    }
    if (spec.menuItems.length > 0) {
      if (!spec.requires.includes("menu-bus")) {
        throw new Error(`${slug}: menu_items require 'menu-bus' in requires`);
      }
      const declared = new Map<number, string>(
        spec.menuItems.map(m => [menuItemPtrAddress(m), m.descriptor]),
      );
      let same = menuPtrs.size === declared.size;
      if (same) {
        for (const [addr, sym] of declared.entries()) {
          if (menuPtrs.get(addr) !== sym) {
            same = false;
            break;
          }
        }
      }
      if (!same) {
        throw new Error(
          `${slug}: [[menu_items]] entries must match erased [[target.main.ptr]] ` +
            `registrations in menu-bus slots (0x51000..0x51180)`,
        );
      }
    } else if (menuPtrs.size > 0) {
      throw new Error(
        `${slug}: erased ptr in menu-bus slots requires matching [[menu_items]] declaration`,
      );
    }
  }
}

// Explicitly shared words, by consumer and exporting dependency. Never
// treat every byte of a required provider's scratch space as public.
export const SHARED_MAIN_SYMBOLS: Readonly<Record<string, Readonly<Record<string, string>>>> = {
  "swr-sweep": {
    txb_active: "tx-bus",
    fp_active: "function-pages",
    fp_cursor: "function-pages",
  },
};

// Menu Favorites accesses these fields only after matching the optional
// community modekeys implementation. They remain upstream allocations.
export const MODEKEYS_INPUTS: Readonly<Record<string, readonly [number, number]>> = {
  modekeys_class: [0xff8f08, 1],
  modekeys_magic: [0xff8f0a, 2],
  modekeys_current: [0xff8f0d, 1],
  modekeys_shadow: [0xff8f10, 3],
};

function maxCompatibleOverhead(
  dspOverheads: readonly (readonly [string, number])[],
  allowedConflicts: ReadonlySet<string>,
): [number, string[]] {
  let bestOverhead = 0;
  let bestSubset: string[] = [];

  const search = (idx: number, chosen: string[], total: number): void => {
    if (total > bestOverhead) {
      bestOverhead = total;
      bestSubset = [...chosen];
    }
    if (idx === dspOverheads.length) return;
    let remaining = 0;
    for (let i = idx; i < dspOverheads.length; i++) {
      if (dspOverheads[i][1] > 0) remaining += dspOverheads[i][1];
    }
    if (total + remaining <= bestOverhead) return;
    const [slug, overhead] = dspOverheads[idx];
    if (chosen.every(other => !allowedConflicts.has(conflictKey(slug, other)))) {
      chosen.push(slug);
      search(idx + 1, chosen, total + overhead);
      chosen.pop();
    }
    search(idx + 1, chosen, total);
  };

  search(0, [], 0);
  return [bestOverhead, bestSubset];
}

/** Verify co-installable DSP sections fit the 131,072 B (2-sector NOR) ceiling. */
function checkDspStackedDatBudget(
  specsBySlug: ReadonlyMap<string, Spec>,
  allowedConflicts: ReadonlySet<string>,
): void {
  const scopeCompatible: Array<[string, number]> = [];
  const allDsp: Array<[string, number]> = [];
  const trimClaims: Array<{ slug: string; start: number; end: number }> = [];

  for (const slug of [...specsBySlug.keys()].sort(cmpAscii)) {
    const spec = specsBySlug.get(slug)!;
    const dsp = spec.targets.dsp;
    if (!dsp) continue;
    let overhead = 0;
    for (const p of dsp.places) {
      if (p.over === "erased" && p.size) {
        overhead += 8 + p.size;
      }
    }
    let trimSavings = 0;
    for (const t of dsp.trims ?? []) {
      const start = t.address;
      const end = t.address + t.size;
      for (const prev of trimClaims) {
        if (
          start < prev.end &&
          prev.start < end &&
          !allowedConflicts.has(conflictKey(slug, prev.slug))
        ) {
          throw new Error(
            `dsp_trim_overlap: co-installable DSP patches ${slug} and ${prev.slug} ` +
              `declare overlapping [[target.dsp.trim]] spans`,
          );
        }
      }
      trimClaims.push({ slug, start, end });
      // Conservative lower bound (interior split adds an 8 B section header; prefix/suffix/full saves >= t.size).
      trimSavings += Math.max(0, t.size - 8);
    }
    const netOverhead = overhead - trimSavings;
    if (overhead === 0 && trimSavings === 0) continue;
    allDsp.push([slug, netOverhead]);
    if (!spec.conflicts.includes("scope")) {
      scopeCompatible.push([slug, netOverhead]);
    }
  }

  if (scopeCompatible.length > 0) {
    const [bestOverhead, bestSubset] = maxCompatibleOverhead(scopeCompatible, allowedConflicts);
    const stackedSize = FT891_SCOPE_DAT_SIZE + bestOverhead;
    if (stackedSize > DSP_TWO_SECTOR_CEILING) {
      throw new Error(
        `dsp_dat_budget: co-installable DSP patches (${bestSubset.join(", ")}) stacked with ft891_scope ` +
          `require ${stackedSize} bytes (${FT891_SCOPE_DAT_SIZE} + ${bestOverhead}), ` +
          `exceeding ${DSP_TWO_SECTOR_CEILING}-byte (2-sector NOR) ceiling`,
      );
    }
  }

  if (allDsp.length > 0) {
    const [bestOverhead, bestSubset] = maxCompatibleOverhead(allDsp, allowedConflicts);
    const soloStackedSize = STOCK_DSP_DAT_SIZE + bestOverhead;
    if (soloStackedSize > DSP_TWO_SECTOR_CEILING) {
      throw new Error(
        `dsp_dat_budget: co-installable DSP patches (${bestSubset.join(", ")}) on stock DSP image ` +
          `require ${soloStackedSize} bytes (${STOCK_DSP_DAT_SIZE} + ${bestOverhead}), ` +
          `exceeding ${DSP_TWO_SECTOR_CEILING}-byte (2-sector NOR) ceiling`,
      );
    }
  }
}

export function validateAllocations(
  patchSpecs: Iterable<string>,
  upstream?: UpstreamAllocations,
): Record<string, number> {
  const activeUpstream = upstream ?? loadUpstream();
  const arenas = activeUpstream.arenas;

  const specsBySlug = new Map<string, Spec>();
  for (const specPath of [...patchSpecs].sort(cmpAscii)) {
    const slug = basename(dirname(specPath));
    if (specsBySlug.has(slug)) {
      throw new Error(`duplicate patch directory slug ${JSON.stringify(slug)}`);
    }
    specsBySlug.set(slug, readSpec(specPath));
  }

  const allowedConflicts = validateDependencies(specsBySlug);
  validateBusClients(specsBySlug);
  validateActions([...specsBySlug.values()].flatMap(spec => [...spec.actions]));
  validateMenuItems([...specsBySlug.values()].flatMap(spec => [...spec.menuItems]));

  const stockMenuOwners = new Map<string, string[]>();
  for (const [slug, spec] of specsBySlug.entries()) {
    for (const item of spec.stockMenuItems) {
      const owners = stockMenuOwners.get(item.menu) ?? [];
      for (const prior of owners) {
        if (!allowedConflicts.has(conflictKey(slug, prior))) {
          throw new Error(
            `stock_menu_items: menu ${item.menu} is modified by both patch:${prior} and patch:${slug} without a declared conflict`,
          );
        }
      }
      owners.push(slug);
      stockMenuOwners.set(item.menu, owners);
    }
  }

  const eqReclaimDspL2 = arenas.eq_reclaim_dsp_l2;
  const inArena = (start: number, end: number, [lo, hi]: readonly [number, number]): boolean =>
    start >= lo && end <= hi;
  const dspL2ArenaAllowed = (
    start: number,
    end: number,
    baseArena: readonly [number, number],
    conflicts: readonly string[],
  ): boolean =>
    inArena(start, end, baseArena) ||
    (eqReclaimDspL2 !== undefined &&
      conflicts.includes("eq") &&
      inArena(start, end, eqReclaimDspL2));

  const upstreamSpans = (kind: string): Array<[number, number, string, string | undefined]> => {
    const rows = (activeUpstream[kind] as readonly UpstreamRow[] | undefined) ?? [];
    return rows.map(r => [
      r.start,
      r.end,
      r.conflict ? `upstream:${r.conflict} (${r.patch})` : `upstream:${r.patch}`,
      r.conflict,
    ]);
  };

  const buckets: Record<string, Array<OverlapSpanEntry>> = {
    main_cave: upstreamSpans("main_cave"),
    panel_cave: upstreamSpans("panel_cave"),
    main_ram: upstreamSpans("main_ram"),
    fram: upstreamSpans("fram"),
    dsp_l2_cave: upstreamSpans("dsp_l2_cave"),
    dsp_l2_ram: upstreamSpans("dsp_l2_ram"),
  };
  const flashHooks: Record<string, Array<OverlapSpanEntry>> = {
    main_hooks: upstreamSpans("main_hooks"),
    panel_hooks: upstreamSpans("panel_hooks"),
    dsp_hooks: upstreamSpans("dsp_hooks"),
  };
  const slotTables: Record<"main" | "panel", Array<[number, number, string]>> = {
    main: [],
    panel: [],
  };
  const erasedPtrs: Record<"main" | "panel", Array<[number, number, string, readonly string[]]>> =
    {
      main: [],
      panel: [],
    };

  for (const [slug, spec] of specsBySlug.entries()) {
    const label = `patch:${slug}`;
    for (const [board, slots] of [
      ["main", spec.allocations.main_slots],
      ["panel", spec.allocations.panel_slots],
    ] as const) {
      const key = `${board}_cave`;
      const [lo, hi] = arenas[key];
      for (const claim of slots) {
        if (claim.start < lo || claim.end > hi) {
          throw new Error(
            `${key}: slots:${slug} [${hexAddr(claim.start)}, ${hexAddr(claim.end)}) ` +
              `outside arena [${hexAddr(lo)}, ${hexAddr(hi)})`,
          );
        }
        buckets[key].push([claim.start, claim.end, `slots:${slug}`]);
        slotTables[board].push([claim.start, claim.end, slug]);
      }
    }

    for (const [board, target] of Object.entries(spec.targets)) {
      const key = board === "dsp" ? "dsp_l2_cave" : `${board}_cave`;
      const hookKey = `${board}_hooks`;
      const [lo, hi] = board === "dsp" ? arenas.experimental_dsp_l2_cave : arenas[key];

      if (board === "dsp") {
        const [expRamLo, expRamHi] = arenas.experimental_dsp_l2_ram;
        for (const [symbol, address] of Object.entries(target.symbols)) {
          if (
            address >= expRamLo &&
            address < expRamHi &&
            !spec.allocations.dsp_l2_ram.some(c => c.start <= address && address < c.end)
          ) {
            throw new Error(
              `${label}: DSP scratch symbol ${symbol} at ${hexAddr(address)} ` +
                "is not declared in allocations.dsp_l2_ram",
            );
          }
          if (
            eqReclaimDspL2 !== undefined &&
            address >= eqReclaimDspL2[0] &&
            address < eqReclaimDspL2[1] &&
            !spec.allocations.dsp_l2_ram.some(c => c.start <= address && address < c.end) &&
            !spec.allocations.dsp_l2_cave.some(c => c.start <= address && address < c.end) &&
            !target.places.some(
              p => p.over === "erased" && p.size !== null && p.address <= address && address < p.address + p.size,
            )
          ) {
            throw new Error(
              `${label}: DSP scratch symbol ${symbol} at ${hexAddr(address)} ` +
                "is not declared in allocations.dsp_l2_ram or allocations.dsp_l2_cave",
            );
          }
        }
      }

      if (board === "main") {
        for (const [symbol, address] of Object.entries(target.symbols)) {
          // FKA1 and menu-favorites FAV/MULTI FK read this byte only
          // after checking FPA1. The grid need not be selected, but
          // its ABI still owns the address.
          if ((slug === "softkey-pages" || slug === "menu-favorites") && symbol === "fp_count") {
            const grid = specsBySlug.get("function-pages");
            if (
              address !== 0xff9052 ||
              (grid && (!grid.targets.main || grid.targets.main.symbols[symbol] !== address))
            ) {
              throw new Error(`${label}: expected fp_count from FPA1`);
            }
            continue;
          }
          if (slug === "menu-favorites" && Object.hasOwn(MODEKEYS_INPUTS, symbol)) {
            const [expected, width] = MODEKEYS_INPUTS[symbol];
            const upstreamRam = activeUpstream.main_ram ?? [];
            const matched = upstreamRam.some(
              row =>
                row.patch === "FT-891 Per-Mode Soft Keys" &&
                row.start <= address &&
                address + width <= row.end,
            );
            if (address !== expected || !matched) {
              throw new Error(`${label}: expected ${symbol} from upstream modekeys`);
            }
            continue;
          }
          const provider = SHARED_MAIN_SYMBOLS[slug]?.[symbol];
          if (provider) {
            const exported = spec.requires.includes(provider)
              ? specsBySlug.get(provider)?.targets.main
              : undefined;
            if (!exported || exported.symbols[symbol] !== address) {
              throw new Error(`${label}: expected ${symbol} from required ${provider}`);
            }
            continue;
          }
          if (
            address >= 0xff8f00 &&
            address < 0xffbfe0 &&
            !spec.allocations.main_ram.some(c => c.start <= address && address < c.end)
          ) {
            throw new Error(
              `${label}: scratch symbol ${symbol} at ${hexAddr(address)} ` +
                "is not declared in allocations.main_ram",
            );
          }
        }
      }

      for (const place of target.places) {
        if (place.over === "erased") {
          if (place.size === null) {
            throw new Error(
              `${key}: ${label} cave at ${hexAddr(place.address)} must set an ` +
                `explicit size for allocation checking`,
            );
          }
          const end = place.address + place.size;
          const allowedPlace =
            board === "dsp"
              ? dspL2ArenaAllowed(place.address, end, [lo, hi], spec.conflicts)
              : inArena(place.address, end, [lo, hi]);
          if (!allowedPlace) {
            throw new Error(
              `${key}: ${label} cave [${hexAddr(place.address)}, ${hexAddr(end)}) ` +
                `outside arena [${hexAddr(lo)}, ${hexAddr(hi)})`,
            );
          }
          if (board === "dsp" && spec.allocations.dsp_l2_cave.length > 0) {
            if (
              !spec.allocations.dsp_l2_cave.some(c => c.start <= place.address && end <= c.end)
            ) {
              throw new Error(
                `${key}: ${label} cave [${hexAddr(place.address)}, ${hexAddr(end)}) ` +
                  "is not covered by declared allocations.dsp_l2_cave",
              );
            }
          } else {
            buckets[key].push([place.address, end, label]);
          }
        } else if (place.size !== null) {
          flashHooks[hookKey].push([place.address, place.address + place.size, label]);
        } else {
          throw new Error(
            `${hookKey}: ${label} stock placement at ${hexAddr(place.address)} ` +
              `must set an explicit size for allocation checking`,
          );
        }
      }

      for (const hook of target.hooks) {
        flashHooks[hookKey].push([hook.address, hook.address + HOOK_SIZE, label]);
      }

      for (const ptr of target.ptrs) {
        const end = ptr.address + PTR_SIZE;
        if (ptr.over === "erased") {
          if (ptr.address < lo || end > hi) {
            throw new Error(
              `${key}: ${label} erased ptr [${hexAddr(ptr.address)}, ${hexAddr(end)}) ` +
                `outside arena [${hexAddr(lo)}, ${hexAddr(hi)})`,
            );
          }
          if (board === "main" || board === "panel") {
            erasedPtrs[board].push([ptr.address, end, slug, spec.requires]);
          }
        } else {
          flashHooks[hookKey].push([ptr.address, end, label]);
        }
      }

      for (const edit of target.edits) {
        // Generated MODS descriptors share the registration rules.
        if (edit.erased) {
          if (board === "main" || board === "panel") {
            erasedPtrs[board].push([
              edit.address,
              edit.address + edit.data.length,
              slug,
              spec.requires,
            ]);
          }
          continue;
        }
        flashHooks[hookKey].push([edit.address, edit.address + edit.data.length, label]);
      }
    }

    for (const claim of spec.allocations.main_ram) {
      buckets.main_ram.push([claim.start, claim.end, label]);
    }
    for (const claim of spec.allocations.fram) {
      buckets.fram.push([claim.start, claim.end, label]);
    }
    for (const claim of spec.allocations.dsp_l2_cave) {
      buckets.dsp_l2_cave.push([claim.start, claim.end, label]);
    }
    for (const claim of spec.allocations.dsp_l2_ram) {
      buckets.dsp_l2_ram.push([claim.start, claim.end, label]);
    }
  }

  for (const [kind, items] of Object.entries(buckets)) {
    const isDspL2 = kind === "dsp_l2_cave" || kind === "dsp_l2_ram";
    checkNoOverlaps(items, kind, {
      allowedConflicts,
      includeUpstream: isDspL2,
      explicitUpstreamOnly: isDspL2,
    });
  }
  for (const [kind, items] of Object.entries(flashHooks)) {
    checkNoOverlaps(items, kind, { allowedConflicts, includeUpstream: true });
  }

  // DSP L2 SRAM is a single unified address space: caves, scratch RAM, and hooks must not collide.
  checkNoOverlaps([...buckets.dsp_l2_cave, ...buckets.dsp_l2_ram, ...flashHooks.dsp_hooks], "dsp_l2", {
    allowedConflicts,
    includeUpstream: true,
  });
  checkDspStackedDatBudget(specsBySlug, allowedConflicts);

  for (const kind of ["main_ram", "fram", "dsp_l2_cave", "dsp_l2_ram"] as const) {
    const [lo, hi] = arenas[`experimental_${kind}`];
    for (const [start, end, owner] of buckets[kind]) {
      if (!owner.startsWith("patch:")) continue;
      const slug = owner.slice("patch:".length);
      const spec = specsBySlug.get(slug)!;
      const allowed =
        kind === "dsp_l2_cave" || kind === "dsp_l2_ram"
          ? dspL2ArenaAllowed(start, end, [lo, hi], spec.conflicts)
          : inArena(start, end, [lo, hi]);
      if (!allowed) {
        throw new Error(
          `${kind}: ${owner} [${hexAddr(start)}, ${hexAddr(end)}) outside arena [${hexAddr(lo)}, ${hexAddr(hi)})`,
        );
      }
    }
  }

  const [framArenaLo, framArenaHi] = arenas.experimental_fram;
  for (const [slug, spec] of specsBySlug.entries()) {
    if (spec.allocations.fram_access.length === 0) continue;
    const label = `patch:${slug}`;
    const ownAccess: Array<[number, number, string]> = spec.allocations.fram_access.map(claim => [
      claim.start,
      claim.end,
      label,
    ]);
    checkNoOverlaps(ownAccess, `fram_access (${label})`);
    for (const claim of spec.allocations.fram_access) {
      for (const owned of spec.allocations.fram) {
        if (claim.start < owned.end && claim.end > owned.start) {
          throw new Error(
            `fram_access: ${label} [${hexAddr(claim.start)}, ${hexAddr(claim.end)}) ` +
              `overlaps own allocations.fram [${hexAddr(owned.start)}, ${hexAddr(owned.end)})`,
          );
        }
      }
      if (claim.access === "write" || claim.access === "rw") {
        if (claim.start < framArenaHi && claim.end > framArenaLo) {
          throw new Error(
            `fram_access: ${label} write [${hexAddr(claim.start)}, ${hexAddr(claim.end)}) ` +
              `intersects experimental_fram [${hexAddr(framArenaLo)}, ${hexAddr(framArenaHi)}); ` +
              "use allocations.fram for patch-owned FRAM writes",
          );
        }
        for (const [fStart, fEnd, fOwner] of buckets.fram) {
          if (claim.start < fEnd && claim.end > fStart) {
            throw new Error(
              `fram_access: ${label} write [${hexAddr(claim.start)}, ${hexAddr(claim.end)}) ` +
                `collides with allocated fram [${hexAddr(fStart)}, ${hexAddr(fEnd)}) (${fOwner})`,
            );
          }
        }
      }
    }
  }

  for (const board of ["main", "panel"] as const) {
    const key = `${board}_cave`;
    const hookKey = `${board}_hooks`;
    if (flashHooks[hookKey].length > 0) {
      checkNoOverlaps([...buckets[key], ...flashHooks[hookKey]], hookKey, {
        allowedConflicts,
        includeUpstream: true,
      });
    }
    const nonSlotCaves = buckets[key].filter(item => !item[2].startsWith("slots:"));
    const ptrEntries: Array<[number, number, string]> = [];
    for (const [start, end, slug, requires] of erasedPtrs[board]) {
      const label = `patch:${slug}`;
      for (const [slotStart, slotEnd, provider] of slotTables[board]) {
        if (allowedConflicts.has(conflictKey(slug, provider))) continue;
        if (start < slotEnd && end > slotStart) {
          if (start < slotStart || end > slotEnd) {
            throw new Error(
              `${key}: ${label} erased ptr [${hexAddr(start)}, ${hexAddr(end)}) ` +
                `straddles reserved slots [${hexAddr(slotStart)}, ${hexAddr(slotEnd)}) ` +
                `of patch:${provider}`,
            );
          }
          if ((start - slotStart) % PTR_SIZE !== 0) {
            throw new Error(
              `${key}: ${label} erased ptr ${hexAddr(start)} is not aligned ` +
                `to a ${PTR_SIZE}-byte slot of patch:${provider}`,
            );
          }
          if (provider !== slug && !requires.includes(provider)) {
            // Optional MODS action integration: a standalone patch that
            // declares [[actions]] may register into function-pages slots
            // without forcing a hard runtime dependency on function-pages.
            if (!(provider === "function-pages" && specsBySlug.get(slug)!.actions.length > 0)) {
              throw new Error(
                `${key}: ${label} erased ptr [${hexAddr(start)}, ${hexAddr(end)}) ` +
                  `falls inside reserved slots of patch:${provider}, ` +
                  `which is not listed in requires`,
              );
            }
          }
        }
      }
      ptrEntries.push([start, end, label]);
    }
    if (ptrEntries.length > 0) {
      checkNoOverlaps([...nonSlotCaves, ...flashHooks[hookKey], ...ptrEntries], `${board}_ptrs`, {
        allowedConflicts,
        includeUpstream: true,
      });
    }
  }

  const counts: Record<string, number> = {};
  for (const [kind, items] of Object.entries(buckets)) {
    counts[kind] = items.length;
  }
  return counts;
}

export function main(): number {
  const specs = discoverPatchSpecPaths(PATCHES_DIR);
  const counts = validateAllocations(specs);
  const summary = Object.entries(counts)
    .map(([k, v]) => `${k}=${v}`)
    .join(", ");
  process.stdout.write(`Allocation check passed (${specs.length} patch specs; ${summary})\n`);
  return 0;
}

if (import.meta.main) {
  process.exitCode = main();
}
