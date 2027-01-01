/**
 * End-to-end 1920x1080 @ 30fps YouTube demo video generator for patches/sotamat.
 *
 * Drives the real dual-MCU FT-891 RadioSim (MAIN + PANEL) through a complete
 * first-time standalone SOTAmāt FT8 self-spotting walkthrough, then composites
 * studio title/section/end cards, an FT-891 matte front-panel bezel, crisp 9x
 * real monochrome LCD pixels, targeted LCD highlight callouts, a live UTC
 * phone/watch sync widget, active keycaps, a real-time 8-tone AD9834 DDS2 FT8
 * waterfall (Costas sync + data tones), and gentle UI clicks + continuous-phase
 * 8-FSK FT8 audio via ImageMagick and ffmpeg.
 *
 * Requirements:
 *   - H8SX toolchain (`mise -E h8 exec -- node patches/sotamat/demo-video.ts ...`)
 *   - Stock FT-891 firmware zip (`--zip <path>` or `FT891_STOCK_ZIP`)
 *   - `magick` (ImageMagick 7+) and `ffmpeg` on PATH
 *
 * Example:
 *   FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip \
 *     mise -E h8 exec -- node patches/sotamat/demo-video.ts \
 *     --out ~/Movies/ft891-sotamat-demo.mp4
 */

import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { parseArgs } from "node:util";
import {
  AcceptanceSession,
  LCD_FB_SIZE,
  loadStockImages,
  RadioTestCase,
} from "../../tools/acceptance.ts";
import { createRadioSimModule } from "../../tools/radiosim.ts";

const MAIN_DDS2_FREQ0 = 0xff2348;
const MAIN_DDS2_FREQ1 = 0xff234c;
const MAIN_SMAT_STATE = 0xff98c2;
const MAIN_SMAT_SYNCED = 0xff98c3;
const MAIN_SMAT_SYM_IDX = 0xff98cc;
const MAIN_SMAT_DDS2_BASE = 0xff98d0;
const MAIN_SMAT_UI_MODE = 0xff9950;
const MAIN_SMAT_EDIT_BUF = 0xff9954;
const MAIN_IO_PHDR = 0xfffba4;

const SMAT_TONE_DELTAS = [0, 49, 97, 146, 195, 243, 292, 340] as const;

// Bit-exact 79 FT8 tones for "SM N1RWJ/1FDG" (verified via WSJT-X ft8code & jt9 -8).
const VEC_N1RWJ =
  "3140652201037113163347715665623003603140652005160627073154745270232660323140652";

const W = 1920;
const H = 1080;
const FPS = 30;
const LCD_W = 160;
const LCD_H = 48;
const LCD_SCALE = 9; // 1440 x 432
const LCD_X = 240;
const LCD_Y = 290;

type ActiveKey = "F" | "MULTI" | "MULTI_CW" | "MULTI_CCW" | "A" | "B" | "C" | "CLAR" | null;
type SpeedBadge = "LIVE" | "FF6" | "TX_LIVE" | "TX_FF";
type TxLed = "RX" | "TUN" | "TX";

export interface ClipEvent {
  fbIdx: number; // -1 for full-screen section/title/end cards
  durationMs: number;
  cardId?: string | null;
  chapterId: string;
  activeKey: ActiveKey;
  actionHint: string;
  speedBadge: SpeedBadge;
  txLed: TxLed;
  calloutId?: string | null;
  watchTime?: string | null;
  watchSlot?: boolean;
  beep?: "click" | "confirm" | null;
  symIdx?: number;
  tone?: number;
  ddsDelta?: number;
}

interface CardMeta {
  eyebrow: string;
  accent: string;
  title: string;
  subtitle: string;
  footer?: string;
}

interface ChapterMeta {
  pill: string;
  pillBg: string;
  pillFg: string;
  title: string;
  subtitle: string;
}

const CARDS: Readonly<Record<string, CardMeta>> = {
  card_title: {
    eyebrow: "YAESU FT-891 CUSTOM FIRMWARE  ·  MAIN-ONLY (0 B DSP)",
    accent: "#38bdf8",
    title: "Standalone SOTAmāt FT8 Self-Spotter",
    subtitle: "Spot SOTA & POTA off-grid over FT8 — no phone audio cable, Digirig, or PC",
    footer: "Direct 8-FSK via stock AD9834 DDS2 · Coexists with wspr-beacon · Works on every FT-891",
  },
  card_bands: {
    eyebrow: "PART 2  ·  BAND STEPPING, FAVORITES & SETTINGS",
    accent: "#60a5fa",
    title: "Switch FT8 Bands & Tuner Right on the Radio",
    subtitle: "Step 80m–6m with MULTI, save 4 favorite codes in FRAM, and configure FC-50 / ATU tuning",
  },
  card_sync: {
    eyebrow: "PART 3  ·  ONE-TAP 15-SECOND UTC SYNC & LIVE FT8 TX",
    accent: "#34d399",
    title: "Sync on Any :15 UTC Slot & Fire Direct 8-FSK",
    subtitle: "Glance at your watch — tap [:15] on :00 / :15 / :30 / :45 to transmit immediately",
  },
  card_end: {
    eyebrow: "SIMULATOR-VERIFIED  ·  WSJT-X JT9 -8 DECODED AT +40 dB SNR / 0.0 s DT",
    accent: "#38bdf8",
    title: "Standalone SOTAmāt FT8 Self-Spotter",
    subtitle: "100% MAIN-only (0 B DSP) · Auto-restores QSO VFO · Hardware bench check next",
    footer: "github.com/rwjblue/ft-891-patches  ·  patches/sotamat",
  },
};

const CHAPTERS: Readonly<Record<string, ChapterMeta>> = {
  start_qso: {
    pill: "PART 1  ·  ON A SUMMIT OR IN A PARK",
    pillBg: "#0c4a6e",
    pillFg: "#7dd3fc",
    title: "Start Right on Your QSO Frequency",
    subtitle: "Sitting on 14.285.000 USB ready to activate — launch SMAT from the MODS grid",
  },
  callsign: {
    pill: "PART 1  ·  FIRST-TIME SETUP (1 OF 2)",
    pillBg: "#064e3b",
    pillFg: "#6ee7b7",
    title: "Enter Your Callsign Once (Saved to FRAM)",
    subtitle: "First launch opens CALL automatically — dial with MULTI and step with [B] >",
  },
  code: {
    pill: "PART 1  ·  FIRST-TIME SETUP (2 OF 2)",
    pillBg: "#064e3b",
    pillFg: "#6ee7b7",
    title: "Enter Your 4-Char SOTAmāt Suffix Code",
    subtitle: "Type the 4-char code from the offline SOTAmāt app (or recall 4 saved [FAV] presets)",
  },
  tour_msg: {
    pill: "LIVE FT8 COCKPIT  ·  AUTO-FORMATTED MESSAGE",
    pillBg: "#064e3b",
    pillFg: "#6ee7b7",
    title: "Builds Standard 13-Char FT8 Free Text Automatically",
    subtitle: "Formats STM / SM / S <CALL>/<CODE> and parks on 14.074.000 USB so you hear the band",
  },
  tour_keys: {
    pill: "LIVE FT8 COCKPIT  ·  FOUR SOFTKEYS",
    pillBg: "#0c4a6e",
    pillFg: "#7dd3fc",
    title: "Every Field Action One Tap Away",
    subtitle: "Sync & Spot, swap SOTAmāt Code/Favorites, open 7-item Settings, or abort instantly",
  },
  band_step: {
    pill: "PART 2  ·  INSTANT BAND SELECTION",
    pillBg: "#1e3a8a",
    pillFg: "#93c5fd",
    title: "Turn MULTI to Pick Any FT8 Band (80m–6m)",
    subtitle: "60m (5.357 MHz) guards stock US TX limits with [OOB] and unlocks with us-60m-vfo",
  },
  set_menu: {
    pill: "PART 2  ·  ON-RADIO [SET] MENU",
    pillBg: "#1e3a8a",
    pillFg: "#93c5fd",
    title: "Configure Bursts, Power, Offset & Pre-Spot Tuning",
    subtitle: "Save favorite suffixes, pick 1–4 bursts, 5W/10W, random/fixed Hz, FC-50 or ATU",
  },
  sync_watch: {
    pill: "PART 3  ·  ONE-TAP 15-SECOND UTC SYNC",
    pillBg: "#064e3b",
    pillFg: "#6ee7b7",
    title: "Tap [:15] When Your Watch Hits Any 15s Boundary",
    subtitle: "No GPS or phone cable needed — locks 1 ms TPU0 clock & keys FT8 on the exact slot",
  },
  tx_live: {
    pill: "PART 3  ·  LIVE 5 W 8-FSK FT8 TRANSMIT",
    pillBg: "#7f1d1d",
    pillFg: "#fca5a5",
    title: "Direct AD9834 DDS2 8-FSK (6.25 Hz · 160 ms Exact)",
    subtitle: "Real-time Costas sync + data tones — listen to the crisp phase-continuous FT8 shifts",
  },
  tx_ff: {
    pill: "PART 3  ·  COMPLETING 12.64-SECOND FT8 BURST",
    pillBg: "#7f1d1d",
    pillFg: "#fca5a5",
    title: "Finishing 79-Symbol Burst (6× Speed)",
    subtitle: "Live 5 W PO meter, 3.0:1 calibrated SWR guard, and instant [OFF] stay active",
  },
  restored: {
    pill: "AUTOMATIC RETURN  ·  SPOT SENT!",
    pillBg: "#064e3b",
    pillFg: "#6ee7b7",
    title: "Spot Sent — Automatically Restored to 14.285.000 USB",
    subtitle: "Exact QSO frequency, mode, 11-07 BFO & clarifier restored — zero FRAM wear",
  },
  outro: {
    pill: "READY FOR CHASERS",
    pillBg: "#0c4a6e",
    pillFg: "#7dd3fc",
    title: "Back on 14.285.000 USB — Call CQ SOTA / POTA!",
    subtitle: "Spot is live on SOTAwatch & POTA.app while your radio is already back on frequency",
  },
};

interface ResolvedFonts {
  bold: string;
  mono: string;
}

function resolveFonts(): ResolvedFonts {
  const pick = (candidates: readonly string[], fallback: string): string => {
    for (const c of candidates) {
      if (existsSync(c)) return c;
    }
    return fallback;
  };
  return {
    bold: pick(
      [
        "/System/Library/Fonts/Avenir Next.ttc",
        "/System/Library/Fonts/Helvetica.ttc",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
      ],
      "DejaVu-Sans-Bold",
    ),
    mono: pick(
      [
        "/System/Library/Fonts/Menlo.ttc",
        "/System/Library/Fonts/Monaco.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
      ],
      "DejaVu-Sans-Mono",
    ),
  };
}

class SotamatDemoCase extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "menu-bus",
    "tx-bus",
    "display-bus",
    "swr-meter",
    "sotamat",
  ] as const;

  readonly fbs: Uint8Array[] = [];
  readonly clips: ClipEvent[] = [];

  #u8(addr: number): number {
    return this.sim.readMainRamBytes(addr, 1)[0];
  }

  #u32(addr: number): number {
    const b = this.sim.readMainRamBytes(addr, 4);
    return ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) >>> 0;
  }

  #liveDds2Info(): { symIdx: number; tone: number; ddsDelta: number } {
    const state = this.#u8(MAIN_SMAT_STATE);
    if (state !== 3) return { symIdx: -1, tone: -1, ddsDelta: 0 };
    const symIdx = this.#u8(MAIN_SMAT_SYM_IDX);
    const base = this.#u32(MAIN_SMAT_DDS2_BASE);
    // Hardware inverter between PH3 (FSK) and AD9834 FSELECT: PH3=1 -> FREQ0, PH3=0 -> FREQ1.
    const ph3 = (this.sim.mainIoShadow(MAIN_IO_PHDR) >> 3) & 1;
    const activeWord = ph3 ? this.#u32(MAIN_DDS2_FREQ0) : this.#u32(MAIN_DDS2_FREQ1);
    const ddsDelta = (base - activeWord) >>> 0;
    let tone = SMAT_TONE_DELTAS.indexOf(ddsDelta as (typeof SMAT_TONE_DELTAS)[number]);
    if (tone < 0 && symIdx < 79) tone = Number(VEC_N1RWJ[symIdx]);
    return { symIdx, tone, ddsDelta };
  }

  card(cardId: string, durationMs: number): void {
    this.clips.push({
      fbIdx: -1,
      durationMs,
      cardId,
      chapterId: cardId,
      activeKey: null,
      actionHint: "",
      speedBadge: "LIVE",
      txLed: "RX",
      symIdx: -1,
      tone: -1,
      ddsDelta: 0,
    });
  }

  snap(
    durationMs: number,
    chapterId: string,
    opts: {
      activeKey?: ActiveKey;
      actionHint?: string;
      speedBadge?: SpeedBadge;
      txLed?: TxLed;
      calloutId?: string | null;
      watchTime?: string | null;
      watchSlot?: boolean;
      beep?: "click" | "confirm" | null;
    } = {},
  ): void {
    const fb = Uint8Array.from(this.lcd());
    assert.equal(fb.length, LCD_FB_SIZE);
    const fbIdx = this.fbs.length;
    this.fbs.push(fb);
    const dds = this.#liveDds2Info();
    this.clips.push({
      fbIdx,
      durationMs,
      cardId: null,
      chapterId,
      activeKey: opts.activeKey ?? null,
      actionHint: opts.actionHint ?? "",
      speedBadge: opts.speedBadge ?? "LIVE",
      txLed: opts.txLed ?? "RX",
      calloutId: opts.calloutId ?? null,
      watchTime: opts.watchTime ?? null,
      watchSlot: opts.watchSlot ?? false,
      beep: opts.beep ?? null,
      symIdx: dds.symIdx,
      tone: dds.tone,
      ddsDelta: dds.ddsDelta,
    });
  }

  #dialEditChar(pos: number, wantChar: string, chapterId: string, hint: string): void {
    const chars = " ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    const wantIdx = chars.indexOf(wantChar);
    const curChar = String.fromCharCode(this.#u8(MAIN_SMAT_EDIT_BUF + pos));
    const curIdx = Math.max(0, chars.indexOf(curChar));
    const cw = (wantIdx - curIdx + 37) % 37;
    const ccw = (curIdx - wantIdx + 37) % 37;
    const dir = cw <= ccw ? 1 : -1;
    const steps = Math.min(cw, ccw);
    for (let s = 1; s <= steps; s++) {
      this.turnMulti(dir, { stepMs: 25, settleMs: 75 });
      if (s === steps || s % 4 === 0) {
        this.snap(s === steps ? 220 : 80, chapterId, {
          activeKey: dir > 0 ? "MULTI_CW" : "MULTI_CCW",
          actionHint: hint,
          beep: s === steps ? "click" : null,
        });
      }
    }
  }

  recordWalkthrough(): void {
    this.pokeMainRam(0xff8c77, new Uint8Array(12).fill(0x80));
    this.setMeters({ smeter: 0x3a, fwdPower: 0x80, revPower: 0x10 });

    // Start on 20m SSB SOTA/POTA frequency (14.285.000 USB)
    assert.equal(this.cat("MD02;", { waitMs: 140 }), "");
    assert.equal(this.cat("FA014285000;", { waitMs: 140 }), "");
    this.advance(200);

    // =========================================================================
    // TITLE CARD
    // =========================================================================
    this.card("card_title", 3200);
    this.snap(1500, "start_qso", {
      actionHint: "Starting on your 20m SSB QSO frequency (14.285.000 USB)",
    });

    // =========================================================================
    // PART 1: Launch from MODS -> First-time CALL -> 4-char CODE
    // =========================================================================
    const modsTag = Uint8Array.from(Buffer.from("MODS", "ascii"));
    for (let i = 0; i < 7; i++) {
      this.tap("F", { settleMs: 170 });
      const onMods = this.panelRam(0xff2a1c, 4).every((v, idx) => v === modsTag[idx]);
      this.snap(i === 0 ? 400 : onMods ? 850 : 160, "start_qso", {
        activeKey: "F",
        actionHint: onMods ? "MODS page reached — highlight SMAT" : "Press [F] to open the MODS page",
        beep: "click",
      });
      if (onMods) break;
    }

    const target = Buffer.from("SMAT ", "ascii");
    const slots = [0, 1, 2, 5, 6, 7];
    for (let i = 0; i < 14; i++) {
      const cursor = this.panelRam(0xff2a19, 1)[0];
      const slot = slots[cursor];
      const curLabel = Buffer.from(this.panelRam(0xff2a19 + 20 + 6 * slot, 5));
      if (curLabel.equals(target)) break;
      this.turnMulti(1, { settleMs: 130 });
      this.snap(180, "start_qso", {
        activeKey: "MULTI_CW",
        actionHint: "Turn MULTI to highlight SMAT (also assignable to A/B/C or F+A/B/C)",
        beep: "click",
      });
    }
    this.snap(900, "start_qso", {
      activeKey: "MULTI",
      actionHint: "Press MULTI to launch SOTAmāt FT8 Self-Spotter",
    });

    // First-time launch opens CALL editor
    this.tap("MULTI", { settleMs: 250 });
    assert.equal(this.#u8(MAIN_SMAT_STATE), 1);
    assert.equal(this.#u8(MAIN_SMAT_UI_MODE), 2);
    this.snap(1600, "callsign", {
      actionHint: "First launch opens Callsign Editor — turn MULTI & step with [B] >",
      beep: "confirm",
    });

    const callTarget = "N1RWJ";
    for (let i = 0; i < callTarget.length; i++) {
      this.#dialEditChar(
        i,
        callTarget[i],
        "callsign",
        "Turn MULTI to pick each character · [B] > advances cursor",
      );
      if (i < callTarget.length - 1) {
        this.tap("B", { settleMs: 110 });
        this.snap(160, "callsign", {
          activeKey: "B",
          actionHint: "Turn MULTI to pick each character · [B] > advances cursor",
          beep: "click",
        });
      }
    }
    this.snap(1000, "callsign", {
      activeKey: "C",
      actionHint: "Callsign N1RWJ saved to FRAM — tap [C] SAV to enter SOTAmāt code",
    });

    // Save CALL -> auto-chains to CODE editor!
    this.tap("C", { settleMs: 200 });
    assert.equal(this.#u8(MAIN_SMAT_UI_MODE), 3);
    this.snap(1600, "code", {
      actionHint: "Enter the 4-char code from the offline SOTAmāt app (or tap [A] FAV)",
      beep: "confirm",
    });

    const codeTarget = "1FDG";
    for (let i = 0; i < codeTarget.length; i++) {
      this.#dialEditChar(
        i,
        codeTarget[i],
        "code",
        "Dialing 4-char SOTAmāt suffix 1FDG — [A] FAV cycles 4 saved presets",
      );
      if (i < codeTarget.length - 1) {
        this.tap("B", { settleMs: 110 });
        this.snap(160, "code", {
          activeKey: "B",
          actionHint: "Dialing 4-char SOTAmāt suffix 1FDG — [A] FAV cycles 4 saved presets",
          beep: "click",
        });
      }
    }
    this.snap(1000, "code", {
      activeKey: "C",
      actionHint: "Suffix 1FDG ready — tap [C] SAV to encode 79-tone FT8 message",
    });

    // Save CODE -> live 20m FT8 cockpit!
    this.tap("C", { settleMs: 260 });
    assert.equal(this.#u8(MAIN_SMAT_UI_MODE), 0);
    assert.equal(this.cat("FA;", { waitMs: 120 }), "FA014074000;");

    this.snap(3100, "tour_msg", {
      calloutId: "callout_msg",
      actionHint: "Auto-formatted 13-char FT8 message: SM N1RWJ/1FDG on 14.074 USB",
      beep: "confirm",
    });
    this.snap(2900, "tour_keys", {
      calloutId: "callout_keys",
      actionHint: "[:15] Sync & Spot  ·  [MSG] Change Code  ·  [SET] Config  ·  [OFF] Restore",
    });

    // =========================================================================
    // PART 2: Band Stepping (incl. 60m OOB) & [SET] Menu Tour
    // =========================================================================
    this.card("card_bands", 2000);

    // Step CCW: 20m -> 30m -> 40m -> 60m OOB
    this.turnMulti(-1, { settleMs: 160 });
    this.snap(900, "band_step", {
      activeKey: "MULTI_CCW",
      actionHint: "30m FT8 (10.136.000 USB) — turn MULTI anytime on RX to switch bands",
      beep: "click",
    });
    this.turnMulti(-1, { settleMs: 160 });
    this.snap(900, "band_step", {
      activeKey: "MULTI_CCW",
      actionHint: "40m FT8 (7.074.000 USB) — great for regional NVIS SOTA/POTA spotting",
      beep: "click",
    });
    this.turnMulti(-1, { settleMs: 180 });
    this.snap(2300, "band_step", {
      activeKey: "MULTI_CCW",
      calloutId: "callout_60m_oob",
      actionHint: "60m (5.357 USB) shows [OOB] on stock US TX limits — unlocks with us-60m-vfo",
      beep: "click",
    });

    // Step CW back to 20m (60m -> 40m -> 30m -> 20m)
    this.turnMulti(1, { settleMs: 100 });
    this.turnMulti(1, { settleMs: 100 });
    this.turnMulti(1, { settleMs: 160 });
    this.snap(950, "band_step", {
      activeKey: "MULTI_CW",
      actionHint: "Back on 20m FT8 (14.074.000 USB) — primary SOTAmāt spotting band",
      beep: "click",
    });

    // Open [SET] menu and step through Bursts, Power, Offset, Tune
    this.tap("C", { settleMs: 180 });
    this.snap(850, "set_menu", {
      activeKey: "C",
      actionHint: "SET 1/7: CALL — edit callsign or press [B] NXT to browse settings",
      beep: "click",
    });
    this.tap("B", { settleMs: 140 });
    this.snap(850, "set_menu", {
      activeKey: "B",
      actionHint: "SET 2/7: SV FAV — save active suffix 1FDG to FRAM Favorite Slot 1",
      beep: "click",
    });
    this.tap("B", { settleMs: 140 });
    this.snap(950, "set_menu", {
      activeKey: "B",
      actionHint: "SET 3/7: BURSTS — default 3x bursts (~45s); cycling to 1x for quick demo",
      beep: "click",
    });
    // Cycle 3 BURSTS -> 2 -> 4 -> 1 BURST (Menu 19-28 = 3)
    this.tap("C", { settleMs: 110 });
    this.tap("C", { settleMs: 110 });
    this.tap("C", { settleMs: 160 });
    this.snap(900, "set_menu", {
      activeKey: "C",
      actionHint: "Set to 1 BURST (12.64 s) — saved automatically to FRAM",
      beep: "confirm",
    });
    this.tap("B", { settleMs: 120 });
    this.tap("B", { settleMs: 120 });
    this.tap("B", { settleMs: 160 });
    this.snap(1150, "set_menu", {
      activeKey: "B",
      actionHint: "SET 6/7: TUNE — choose OFF, FC-50 auto-tune, or ATU 5W/8W/10W carrier",
      beep: "click",
    });
    this.tap("CLAR", { settleMs: 180 });
    // Fix audio offset to +1500 Hz for clean deterministic 14.075.500 CW-U demo
    assert.equal(this.cat("EX19292;", { waitMs: 120 }), "");

    // =========================================================================
    // PART 3: Phone/Watch UTC :15 Sync -> Instant Direct 8-FSK FT8 TX
    // =========================================================================
    this.card("card_sync", 2000);

    // Seed internal clock right before :15 so tapping [A] :15 snaps cleanly to 14:30:15
    assert.equal(this.cat("SFT143015;", { waitMs: 100 }), "");
    // Reset SYNCED=0 briefly so the viewer sees the unsynced [:15] prompt!
    this.pokeMainRam(MAIN_SMAT_SYNCED, new Uint8Array([0]));
    this.advance(140);

    this.snap(1000, "sync_watch", {
      watchTime: "14:30:12",
      watchSlot: false,
      actionHint: "Watch your phone or watch for any 15-second UTC mark (:00 / :15 / :30 / :45)...",
    });
    this.snap(1000, "sync_watch", {
      watchTime: "14:30:13",
      watchSlot: false,
      actionHint: "Watch your phone or watch for any 15-second UTC mark (:00 / :15 / :30 / :45)...",
    });
    this.snap(1000, "sync_watch", {
      watchTime: "14:30:14",
      watchSlot: false,
      actionHint: "Get ready to tap [A] :15 right on 14:30:15...",
    });

    // Tap [A] :15 on 14:30:15 -> snaps slot & IMMEDIATELY starts 5 W CW-U FT8 TX!
    this.pokeMainRam(0xff98c6, new Uint8Array([15])); // UTC_S = 15
    this.tap("A", { settleMs: 120 });
    for (let w = 0; w < 30 && this.#u8(MAIN_SMAT_STATE) !== 3; w++) {
      this.advance(40);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 3, "Expected immediate TX_MOD on :15 slot");
    assert.equal(this.cat("FA;", { waitMs: 80 }), "FA014075500;");

    this.snap(1100, "sync_watch", {
      activeKey: "A",
      watchTime: "14:30:15",
      watchSlot: true,
      txLed: "TX",
      speedBadge: "TX_LIVE",
      actionHint: "Tapped [A] :15! Locked to 14:30:15 and keyed 5 W FT8 on 14.075.500 CW-U",
      beep: "confirm",
    });

    // Real-time 1x 8-FSK FT8 segment: ~4.0 seconds (25 symbols @ 160 ms each!)
    // Covers opening 7-symbol Costas sync + 18 payload symbols with real 8-FSK audio!
    for (let s = 0; s < 25; s++) {
      if (this.#u8(MAIN_SMAT_STATE) !== 3) break;
      this.snap(160, "tx_live", {
        actionHint: "Real-time 8-FSK on AD9834 DDS2 — Costas sync [3,1,4,0,6,5,2] + FT8 payload",
        speedBadge: "TX_LIVE",
        txLed: "TX",
      });
      this.advance(160);
    }

    // Fast-forward remaining symbols (6x speed: 320 ms radio time per 53 ms video frame)
    for (let step = 0; step < 36; step++) {
      if (this.#u8(MAIN_SMAT_STATE) !== 3) break;
      this.advance(320);
      if (this.#u8(MAIN_SMAT_STATE) !== 3) break;
      this.snap(53, "tx_ff", {
        actionHint: "Fast-forwarding remaining 12.64 s FT8 burst (3.0:1 SWR guard active)",
        speedBadge: "TX_FF",
        txLed: "TX",
      });
    }

    // Wait for clean RX drain -> auto-restores 14.285.000 USB + SPOT SENT! toast!
    for (let w = 0; w < 40 && this.#u8(MAIN_SMAT_STATE) !== 0; w++) {
      this.advance(100);
    }
    assert.equal(this.#u8(MAIN_SMAT_STATE), 0, "Expected auto-return to IDLE");
    assert.equal(this.cat("FA;", { waitMs: 120 }), "FA014285000;");
    assert.equal(this.cat("MD0;", { waitMs: 120 }), "MD02;");
    this.advance(250);

    this.snap(3300, "restored", {
      calloutId: "callout_restored",
      actionHint: "SPOT SENT! SM N1RWJ/1FDG — radio automatically jumped back to 14.285.000 USB",
      speedBadge: "LIVE",
      txLed: "RX",
      beep: "confirm",
    });

    // Let toast expire -> clean stock 14.285.000 USB ready for QSOs!
    this.advance(2400);
    this.snap(2200, "outro", {
      actionHint: "Back on 14.285.000 USB with stock controls — ready for SOTA/POTA chasers",
      speedBadge: "LIVE",
      txLed: "RX",
    });

    this.card("card_end", 3200);
  }
}

function runMagick(args: readonly string[]): void {
  execFileSync("magick", [...args], { stdio: "pipe" });
}

function readRawRgba(pngPath: string, expectedW: number, expectedH: number): Buffer {
  const raw = execFileSync("magick", [pngPath, "-depth", "8", "rgba:-"], {
    maxBuffer: expectedW * expectedH * 4 + 1024,
  });
  if (raw.length !== expectedW * expectedH * 4) {
    throw new Error(
      `RGBA size mismatch for ${pngPath}: got ${raw.length}, expected ${expectedW * expectedH * 4}`,
    );
  }
  return raw;
}

function rgbaToRgb(rgba: Buffer): Buffer {
  const rgb = Buffer.alloc((rgba.length / 4) * 3);
  for (let i = 0, j = 0; i < rgba.length; i += 4, j += 3) {
    rgb[j] = rgba[i];
    rgb[j + 1] = rgba[i + 1];
    rgb[j + 2] = rgba[i + 2];
  }
  return rgb;
}

function alphaBlend(
  dstRgb: Buffer,
  srcRgba: Buffer,
  srcW: number,
  srcH: number,
  dstX: number,
  dstY: number,
): void {
  for (let y = 0; y < srcH; y++) {
    const dy = dstY + y;
    if (dy < 0 || dy >= H) continue;
    const sRow = y * srcW * 4;
    const dRow = dy * W * 3;
    for (let x = 0; x < srcW; x++) {
      const dx = dstX + x;
      if (dx < 0 || dx >= W) continue;
      const si = sRow + x * 4;
      const a = srcRgba[si + 3];
      if (a === 0) continue;
      const di = dRow + dx * 3;
      if (a === 255) {
        dstRgb[di] = srcRgba[si];
        dstRgb[di + 1] = srcRgba[si + 1];
        dstRgb[di + 2] = srcRgba[si + 2];
      } else {
        const inv = 255 - a;
        dstRgb[di] = (srcRgba[si] * a + dstRgb[di] * inv + 127) >> 8;
        dstRgb[di + 1] = (srcRgba[si + 1] * a + dstRgb[di + 1] * inv + 127) >> 8;
        dstRgb[di + 2] = (srcRgba[si + 2] * a + dstRgb[di + 2] * inv + 127) >> 8;
      }
    }
  }
}

function fillRectRgb(
  dst: Buffer,
  x: number,
  y: number,
  w: number,
  h: number,
  r: number,
  g: number,
  b: number,
  alpha = 255,
): void {
  const x0 = Math.max(0, x | 0);
  const y0 = Math.max(0, y | 0);
  const x1 = Math.min(W, (x + w) | 0);
  const y1 = Math.min(H, (y + h) | 0);
  if (alpha >= 255) {
    for (let py = y0; py < y1; py++) {
      let di = (py * W + x0) * 3;
      for (let px = x0; px < x1; px++) {
        dst[di] = r;
        dst[di + 1] = g;
        dst[di + 2] = b;
        di += 3;
      }
    }
  } else {
    const inv = 255 - alpha;
    for (let py = y0; py < y1; py++) {
      let di = (py * W + x0) * 3;
      for (let px = x0; px < x1; px++) {
        dst[di] = (r * alpha + dst[di] * inv + 127) >> 8;
        dst[di + 1] = (g * alpha + dst[di + 1] * inv + 127) >> 8;
        dst[di + 2] = (b * alpha + dst[di + 2] * inv + 127) >> 8;
        di += 3;
      }
    }
  }
}

function blitLcd(dst: Buffer, fb: Uint8Array): void {
  for (let ly = 0; ly < LCD_H; ly++) {
    const page = ly >> 3;
    const bitMask = 1 << (ly & 7);
    const pageOff = page * LCD_W;
    for (let py = 0; py < LCD_SCALE; py++) {
      const sy = LCD_Y + ly * LCD_SCALE + py;
      const isRowGap = py === LCD_SCALE - 1;
      let di = (sy * W + LCD_X) * 3;
      for (let lx = 0; lx < LCD_W; lx++) {
        const lit = (fb[pageOff + lx] & bitMask) !== 0;
        for (let px = 0; px < LCD_SCALE; px++) {
          const isGap = isRowGap || px === LCD_SCALE - 1;
          if (lit) {
            dst[di] = isGap ? 28 : 14;
            dst[di + 1] = isGap ? 39 : 21;
            dst[di + 2] = isGap ? 52 : 31;
          } else {
            dst[di] = isGap ? 207 : 224;
            dst[di + 1] = isGap ? 218 : 233;
            dst[di + 2] = isGap ? 229 : 242;
          }
          di += 3;
        }
      }
    }
  }
}

interface StaticAssets {
  cardFrames: Map<string, Buffer>;
  baseBg: Buffer;
  chapterOverlays: Map<string, Buffer>;
  speedBadges: Map<string, Buffer>;
  ledOverlays: Map<string, Buffer>;
  calloutOverlays: Map<string, Buffer>;
  keyOverlays: Map<string, Buffer>;
  txPanelBase: Buffer;
  hintOverlays: Map<string, Buffer>;
  watchOverlays: Map<string, Buffer>;
}

function generateStaticAssets(assetsDir: string, fonts: ResolvedFonts): StaticAssets {
  mkdirSync(assetsDir, { recursive: true });

  const cardFrames = new Map<string, Buffer>();
  for (const [id, meta] of Object.entries(CARDS)) {
    const p = join(assetsDir, `${id}.png`);
    const args: string[] = [
      "-size",
      `${W}x${H}`,
      "gradient:#0d1424-#070a11",
      "-fill",
      "rgba(15,23,42,0.72)",
      "-stroke",
      "#233046",
      "-strokewidth",
      "2",
      "-draw",
      "roundrectangle 120,250 1800,830 28,28",
      "-fill",
      meta.accent,
      "-stroke",
      "none",
      "-draw",
      "roundrectangle 840,315 1080,322 3,3",
      "-gravity",
      "Center",
      "-font",
      fonts.mono,
      "-pointsize",
      "18",
      "-fill",
      meta.accent,
      "-annotate",
      "+0-145",
      meta.eyebrow,
      "-font",
      fonts.bold,
      "-pointsize",
      "50",
      "-fill",
      "#f8fafc",
      "-annotate",
      "+0-50",
      meta.title,
      "-font",
      fonts.bold,
      "-pointsize",
      "23",
      "-fill",
      "#cbd5e1",
      "-annotate",
      "+0+45",
      meta.subtitle,
    ];
    if (meta.footer) {
      args.push(
        "-font",
        fonts.mono,
        "-pointsize",
        "18",
        "-fill",
        "#64748b",
        "-annotate",
        "+0+165",
        meta.footer,
      );
    }
    args.push(p);
    runMagick(args);
    cardFrames.set(id, rgbaToRgb(readRawRgba(p, W, H)));
  }

  const bgPath = join(assetsDir, "base_bg.png");
  runMagick([
    "-size",
    `${W}x${H}`,
    "gradient:#0d1320-#080b12",
    "-fill",
    "rgba(56,189,248,0.06)",
    "-draw",
    "roundrectangle 110,210 1810,760 28,28",
    "-fill",
    "#151a22",
    "-stroke",
    "#2c3647",
    "-strokewidth",
    "2",
    "-draw",
    "roundrectangle 140,225 1780,748 22,22",
    "-stroke",
    "rgba(255,255,255,0.10)",
    "-strokewidth",
    "1",
    "-draw",
    "line 162,227 1758,227",
    "-fill",
    "#0a0e14",
    "-stroke",
    "#242d3b",
    "-strokewidth",
    "2",
    "-draw",
    "roundrectangle 224,274 1696,738 10,10",
    "-fill",
    "#d4dfe9",
    "-stroke",
    "#8ea3b8",
    "-strokewidth",
    "2",
    "-draw",
    "roundrectangle 232,282 1688,730 4,4",
    "-stroke",
    "none",
    "-font",
    fonts.bold,
    "-pointsize",
    "22",
    "-fill",
    "#cbd5e1",
    "-annotate",
    "+240+260",
    "YAESU",
    "-pointsize",
    "22",
    "-fill",
    "#7dd3fc",
    "-annotate",
    "+332+260",
    "FT-891",
    "-font",
    fonts.mono,
    "-pointsize",
    "15",
    "-fill",
    "#64748b",
    "-annotate",
    "+1180+259",
    "HF / 50MHz ALL MODE  ·  MAIN-ONLY SOTAMĀT FT8",
    bgPath,
  ]);
  const baseBg = rgbaToRgb(readRawRgba(bgPath, W, H));

  const chapterOverlays = new Map<string, Buffer>();
  for (const [id, meta] of Object.entries(CHAPTERS)) {
    const p = join(assetsDir, `chap_${id}.png`);
    const pillW = Math.min(820, Math.max(320, meta.pill.length * 11 + 64));
    runMagick([
      "-size",
      "1400x215",
      "xc:none",
      "-fill",
      meta.pillBg,
      "-stroke",
      meta.pillFg,
      "-strokewidth",
      "1.5",
      "-draw",
      `roundrectangle 140,36 ${140 + pillW},72 18,18`,
      "-stroke",
      "none",
      "-font",
      fonts.mono,
      "-pointsize",
      "15",
      "-fill",
      meta.pillFg,
      "-annotate",
      "+162+59",
      meta.pill,
      "-font",
      fonts.bold,
      "-pointsize",
      "40",
      "-fill",
      "#f8fafc",
      "-annotate",
      "+140+132",
      meta.title,
      "-font",
      fonts.bold,
      "-pointsize",
      "21",
      "-fill",
      "#94a3b8",
      "-annotate",
      "+140+174",
      meta.subtitle,
      p,
    ]);
    chapterOverlays.set(id, readRawRgba(p, 1400, 215));
  }

  const speedDefs: Readonly<Record<SpeedBadge, { bg: string; border: string; fg: string; text: string }>> = {
    LIVE: { bg: "#0f172a", border: "#334155", fg: "#94a3b8", text: "●  1× REAL-TIME" },
    FF6: { bg: "#78350f", border: "#f59e0b", fg: "#fde68a", text: "»  6× FAST-FORWARD" },
    TX_LIVE: { bg: "#7f1d1d", border: "#ef4444", fg: "#fecaca", text: "●  TX 5W · 1× LIVE" },
    TX_FF: { bg: "#991b1b", border: "#f59e0b", fg: "#fef08a", text: "»  TX 5W · 6× FF" },
  };
  const speedBadges = new Map<string, Buffer>();
  for (const [id, d] of Object.entries(speedDefs)) {
    const p = join(assetsDir, `speed_${id}.png`);
    runMagick([
      "-size",
      "380x76",
      "xc:none",
      "-fill",
      d.bg,
      "-stroke",
      d.border,
      "-strokewidth",
      "2",
      "-draw",
      "roundrectangle 10,8 360,64 28,28",
      "-stroke",
      "none",
      "-font",
      fonts.mono,
      "-pointsize",
      "19",
      "-fill",
      d.fg,
      "-gravity",
      "Center",
      "-annotate",
      "-5-2",
      d.text,
      p,
    ]);
    speedBadges.set(id, readRawRgba(p, 380, 76));
  }

  const ledDefs: Readonly<Record<TxLed, { glow: string; core: string }>> = {
    RX: { glow: "rgba(52,211,153,0.38)", core: "#34d399" },
    TUN: { glow: "rgba(245,158,11,0.48)", core: "#fbbf24" },
    TX: { glow: "rgba(239,68,68,0.58)", core: "#ef4444" },
  };
  const ledOverlays = new Map<string, Buffer>();
  for (const [id, d] of Object.entries(ledDefs)) {
    const p = join(assetsDir, `led_${id}.png`);
    runMagick([
      "-size",
      "44x44",
      "xc:none",
      "-fill",
      d.glow,
      "-draw",
      "circle 22,22 22,6",
      "-fill",
      d.core,
      "-draw",
      "circle 22,22 22,14",
      p,
    ]);
    ledOverlays.set(id, readRawRgba(p, 44, 44));
  }

  const calloutOverlays = new Map<string, Buffer>();
  const makeCallout = (
    id: string,
    box: readonly [number, number, number, number],
    color: string,
    tagText: string,
    tagPos: readonly [number, number],
    linePts?: readonly [number, number, number, number],
  ): void => {
    const p = join(assetsDir, `${id}.png`);
    const tagW = Math.max(240, tagText.length * 11 + 40);
    const [tx, ty] = tagPos;
    const args: string[] = [
      "-size",
      `${W}x${H}`,
      "xc:none",
      "-fill",
      "none",
      "-stroke",
      color,
      "-strokewidth",
      "4",
      "-draw",
      `roundrectangle ${box[0]},${box[1]} ${box[2]},${box[3]} 10,10`,
    ];
    if (linePts) {
      args.push(
        "-stroke",
        color,
        "-strokewidth",
        "3",
        "-draw",
        `line ${linePts[0]},${linePts[1]} ${linePts[2]},${linePts[3]}`,
      );
    }
    args.push(
      "-fill",
      "#0b1220",
      "-stroke",
      color,
      "-strokewidth",
      "2",
      "-draw",
      `roundrectangle ${tx},${ty} ${tx + tagW},${ty + 44} 10,10`,
      "-stroke",
      "none",
      "-font",
      fonts.mono,
      "-pointsize",
      "17",
      "-fill",
      color,
      "-annotate",
      `+${tx + 18}+${ty + 28}`,
      tagText,
      p,
    );
    runMagick(args);
    calloutOverlays.set(id, readRawRgba(p, W, H));
  };

  makeCallout(
    "callout_msg",
    [432, 578, 1380, 648],
    "#34d399",
    "AUTO 13-CHAR FT8 FREE TEXT",
    [1310, 734],
    [1200, 648, 1340, 734],
  );
  makeCallout(
    "callout_keys",
    [546, 646, 1674, 720],
    "#38bdf8",
    "4 SOFTKEYS MATCH [A] [B] [C] [CLAR]",
    [1255, 734],
    [1340, 720, 1360, 734],
  );
  makeCallout(
    "callout_60m_oob",
    [244, 582, 412, 646],
    "#f59e0b",
    "60M OOB (UNLOCKS W/ us-60m-vfo)",
    [140, 734],
    [290, 646, 260, 734],
  );
  makeCallout(
    "callout_restored",
    [555, 296, 1458, 444],
    "#34d399",
    "AUTO-RESTORED QSO VFO!",
    [1365, 224],
    [1320, 296, 1390, 268],
  );

  const keys = [
    { id: "F", label: "F  LIST", x0: 20, x1: 155 },
    { id: "MULTI", label: "MULTI", x0: 180, x1: 375 },
    { id: "A", label: "A", x0: 470, x1: 685 },
    { id: "B", label: "B", x0: 710, x1: 925 },
    { id: "C", label: "C", x0: 950, x1: 1165 },
    { id: "CLAR", label: "CLAR / OFF", x0: 1190, x1: 1455 },
  ] as const;
  const keyStates = ["NONE", "F", "MULTI", "MULTI_CW", "MULTI_CCW", "A", "B", "C", "CLAR"] as const;
  const keyOverlays = new Map<string, Buffer>();
  for (const active of keyStates) {
    const p = join(assetsDir, `keys_${active}.png`);
    const drawArgs: string[] = ["-size", "1480x110", "xc:none"];
    for (const k of keys) {
      const isActive =
        active === k.id ||
        (k.id === "MULTI" && (active === "MULTI_CW" || active === "MULTI_CCW"));
      const fill = isActive ? (k.id === "CLAR" ? "#7f1d1d" : "#0369a1") : "#151c27";
      const stroke = isActive ? (k.id === "CLAR" ? "#f87171" : "#38bdf8") : "#2c3748";
      const fg = isActive ? "#ffffff" : "#94a3b8";
      let text: string = k.label;
      if (k.id === "MULTI" && active === "MULTI_CW") text = "MULTI  CW >";
      if (k.id === "MULTI" && active === "MULTI_CCW") text = "< CCW  MULTI";
      drawArgs.push(
        "-fill",
        fill,
        "-stroke",
        stroke,
        "-strokewidth",
        isActive ? "3" : "1.5",
        "-draw",
        `roundrectangle ${k.x0},16 ${k.x1},86 12,12`,
        "-stroke",
        "none",
        "-font",
        fonts.mono,
        "-pointsize",
        "20",
        "-fill",
        fg,
        "-annotate",
        `+${Math.round((k.x0 + k.x1) / 2 - text.length * 6.2)}+59`,
        text,
      );
    }
    drawArgs.push(p);
    runMagick(drawArgs);
    keyOverlays.set(active, readRawRgba(p, 1480, 110));
  }

  // 8-tone AD9834 DDS2 FT8 Waterfall panel (T0..T7 @ 6.25 Hz, 79 symbols)
  const txBasePath = join(assetsDir, "tx_panel_base.png");
  runMagick([
    "-size",
    "1480x215",
    "xc:none",
    "-fill",
    "#111824",
    "-stroke",
    "#2c3748",
    "-strokewidth",
    "1.5",
    "-draw",
    "roundrectangle 20,8 1460,204 14,14",
    "-stroke",
    "#1e293b",
    "-draw",
    "line 395,22 395,190",
    "-stroke",
    "none",
    "-font",
    fonts.mono,
    "-pointsize",
    "15",
    "-fill",
    "#f87171",
    "-annotate",
    "+42+36",
    "AD9834 DDS2 · LIVE 8-FSK FT8",
    "-fill",
    "#94a3b8",
    "-annotate",
    "+42+66",
    "CARRIER : 14.075.500 MHz",
    "-annotate",
    "+42+94",
    "MSG     : SM N1RWJ/1FDG",
    "-annotate",
    "+42+122",
    "SPACING : 6.25 Hz · 160 ms",
    "-annotate",
    "+42+150",
    "POWER   : 5 W (+37 dBm)",
    "-fill",
    "#fbbf24",
    "-annotate",
    "+42+182",
    "■ COSTAS SYNC   ",
    "-fill",
    "#38bdf8",
    "-annotate",
    "+198+182",
    "■ DATA TONES",
    // Tone grid lines (T7 top -> T0 bottom, y = 32..172 step 20)
    "-font",
    fonts.mono,
    "-pointsize",
    "12",
    "-fill",
    "#38bdf8",
    "-annotate",
    "+414+36",
    "T7 +43.8Hz",
    "-fill",
    "#22d3ee",
    "-annotate",
    "+414+76",
    "T5 +31.3Hz",
    "-fill",
    "#34d399",
    "-annotate",
    "+414+116",
    "T3 +18.8Hz",
    "-fill",
    "#a78bfa",
    "-annotate",
    "+414+156",
    "T1  +6.3Hz",
    "-fill",
    "#94a3b8",
    "-annotate",
    "+414+176",
    "T0  +0.0Hz",
    "-stroke",
    "#1e293b",
    "-strokewidth",
    "1",
    "-draw",
    "line 500,32 1435,32",
    "-draw",
    "line 500,52 1435,52",
    "-draw",
    "line 500,72 1435,72",
    "-draw",
    "line 500,92 1435,92",
    "-draw",
    "line 500,112 1435,112",
    "-draw",
    "line 500,132 1435,132",
    "-draw",
    "line 500,152 1435,152",
    "-draw",
    "line 500,172 1435,172",
    "-stroke",
    "none",
    "-font",
    fonts.mono,
    "-pointsize",
    "12",
    "-fill",
    "#64748b",
    "-annotate",
    "+500+195",
    "COSTAS 0..6                   DATA 7..35             COSTAS 36..42              DATA 43..71          COSTAS 72..78",
    txBasePath,
  ]);
  const txPanelBase = readRawRgba(txBasePath, 1480, 215);

  return {
    cardFrames,
    baseBg,
    chapterOverlays,
    speedBadges,
    ledOverlays,
    calloutOverlays,
    keyOverlays,
    txPanelBase,
    hintOverlays: new Map<string, Buffer>(),
    watchOverlays: new Map<string, Buffer>(),
  };
}

function getWatchOverlay(
  assetsDir: string,
  fonts: ResolvedFonts,
  cache: Map<string, Buffer>,
  timeStr: string,
  isSlot: boolean,
): Buffer {
  const key = `${timeStr}_${isSlot ? "1" : "0"}`;
  let buf = cache.get(key);
  if (buf) return buf;
  const p = join(assetsDir, `watch_${key.replace(/:/g, "-")}.png`);
  const bg = isSlot ? "#064e3b" : "#0f172a";
  const border = isSlot ? "#34d399" : "#38bdf8";
  const label = isSlot ? "15s SLOT — TAP [A] :15!" : "YOUR PHONE / WATCH UTC";
  const labelFg = isSlot ? "#6ee7b7" : "#7dd3fc";
  const timeFg = isSlot ? "#ffffff" : "#f8fafc";
  runMagick([
    "-size",
    "420x154",
    "xc:none",
    "-fill",
    bg,
    "-stroke",
    border,
    "-strokewidth",
    isSlot ? "3" : "2",
    "-draw",
    "roundrectangle 8,8 412,146 18,18",
    "-stroke",
    "none",
    "-gravity",
    "North",
    "-font",
    fonts.mono,
    "-pointsize",
    "15",
    "-fill",
    labelFg,
    "-annotate",
    "+0+24",
    label,
    "-font",
    fonts.mono,
    "-pointsize",
    "54",
    "-fill",
    timeFg,
    "-annotate",
    "+0+56",
    timeStr,
    p,
  ]);
  buf = readRawRgba(p, 420, 154);
  cache.set(key, buf);
  return buf;
}

function getHintOverlay(
  assetsDir: string,
  fonts: ResolvedFonts,
  cache: Map<string, Buffer>,
  hint: string,
): Buffer | null {
  if (!hint) return null;
  let buf = cache.get(hint);
  if (buf) return buf;
  const idx = cache.size;
  const p = join(assetsDir, `hint_${idx}.png`);
  const pillW = Math.min(1440, Math.max(480, hint.length * 13 + 76));
  const x0 = Math.round((1480 - pillW) / 2);
  const x1 = x0 + pillW;
  runMagick([
    "-size",
    "1480x68",
    "xc:none",
    "-fill",
    "rgba(15,23,42,0.92)",
    "-stroke",
    "#334155",
    "-strokewidth",
    "1.5",
    "-draw",
    `roundrectangle ${x0},8 ${x1},60 26,26`,
    "-stroke",
    "none",
    "-font",
    fonts.bold,
    "-pointsize",
    "22",
    "-fill",
    "#e2e8f0",
    "-gravity",
    "Center",
    "-annotate",
    "+0+0",
    hint,
    p,
  ]);
  buf = readRawRgba(p, 1480, 68);
  cache.set(hint, buf);
  return buf;
}

function generateWavAudio(clips: readonly ClipEvent[], totalSamples: number, wavPath: string): void {
  const sampleRate = 48000;
  const pcm = new Float32Array(totalSamples);
  let cursorMs = 0;

  let ft8Phase = 0;

  let txLiveStart = -1;
  let txLiveEnd = -1;
  {
    let t = 0;
    for (const clip of clips) {
      if (clip.chapterId === "tx_live") {
        if (txLiveStart < 0) txLiveStart = Math.round((t / 1000) * sampleRate);
        txLiveEnd = Math.round(((t + clip.durationMs) / 1000) * sampleRate);
      }
      t += clip.durationMs;
    }
  }
  const fadeSamples = Math.round(0.14 * sampleRate);

  for (const clip of clips) {
    const startSample = Math.round((cursorMs / 1000) * sampleRate);
    const durSamples = Math.round((clip.durationMs / 1000) * sampleRate);

    if (clip.beep === "click") {
      const len = Math.min(Math.round(0.022 * sampleRate), totalSamples - startSample);
      for (let i = 0; i < len; i++) {
        const t = i / sampleRate;
        const env = Math.sin((Math.PI * i) / len);
        pcm[startSample + i] += Math.sin(2 * Math.PI * 1180 * t) * env * 0.11;
      }
    } else if (clip.beep === "confirm") {
      const len = Math.min(Math.round(0.072 * sampleRate), totalSamples - startSample);
      const half = len >> 1;
      for (let i = 0; i < len; i++) {
        const t = i / sampleRate;
        const freq = i < half ? 1046.5 : 1318.5;
        const localI = i < half ? i : i - half;
        const localLen = i < half ? half : len - half;
        const env = Math.sin((Math.PI * localI) / localLen);
        pcm[startSample + i] += Math.sin(2 * Math.PI * freq * t) * env * 0.13;
      }
    }

    if (clip.chapterId === "tx_live" && clip.tone !== undefined && clip.tone >= 0) {
      const freq = 1500.0 + (clip.tone & 7) * 6.25;
      const inc = (2 * Math.PI * freq) / sampleRate;
      const end = Math.min(totalSamples, startSample + durSamples);
      for (let s = startSample; s < end; s++) {
        ft8Phase += inc;
        if (ft8Phase > 2 * Math.PI) ft8Phase -= 2 * Math.PI;
        let env = 1.0;
        if (txLiveStart >= 0 && s - txLiveStart < fadeSamples) {
          env = (s - txLiveStart) / fadeSamples;
        } else if (txLiveEnd >= 0 && txLiveEnd - s < fadeSamples) {
          env = Math.max(0, (txLiveEnd - s) / fadeSamples);
        }
        pcm[s] += Math.sin(ft8Phase) * 0.08 * env;
      }
    }

    cursorMs += clip.durationMs;
  }

  const dataBytes = totalSamples * 4;
  const wav = Buffer.alloc(44 + dataBytes);
  wav.write("RIFF", 0);
  wav.writeUInt32LE(36 + dataBytes, 4);
  wav.write("WAVE", 8);
  wav.write("fmt ", 12);
  wav.writeUInt32LE(16, 16);
  wav.writeUInt16LE(1, 20);
  wav.writeUInt16LE(2, 22);
  wav.writeUInt32LE(sampleRate, 24);
  wav.writeUInt32LE(sampleRate * 4, 28);
  wav.writeUInt16LE(4, 32);
  wav.writeUInt16LE(16, 34);
  wav.write("data", 36);
  wav.writeUInt32LE(dataBytes, 40);

  let off = 44;
  for (let i = 0; i < totalSamples; i++) {
    const v = Math.max(-1, Math.min(1, pcm[i]));
    const s16 = Math.round(v * 32767);
    wav.writeInt16LE(s16, off);
    wav.writeInt16LE(s16, off + 2);
    off += 4;
  }
  writeFileSync(wavPath, wav);
}

async function captureWalkthrough(zipPath: string): Promise<{
  fbs: Uint8Array[];
  clips: ClipEvent[];
}> {
  const [stockMain, stockPanel] = loadStockImages({ zipPath });
  const radiosimMod = await createRadioSimModule();
  const session = new AcceptanceSession({
    stockMain,
    stockPanel,
    stockDsp: null,
    radiosimMod,
  });

  try {
    const cls = SotamatDemoCase as unknown as {
      _session: AcceptanceSession;
      _bootSnapshot: Uint8Array | null;
      _stackImages: unknown;
      _prepareStack(s: AcceptanceSession): unknown;
      stackSnapshot(s: AcceptanceSession): Uint8Array;
    };
    cls._prepareStack(session);
    cls._session = session;
    cls._stackImages = null;
    cls._bootSnapshot = cls.stackSnapshot(session);
    const tc = new SotamatDemoCase();
    tc.setUp();
    try {
      tc.recordWalkthrough();
    } finally {
      tc.tearDown();
    }
    return { fbs: tc.fbs, clips: tc.clips };
  } finally {
    session.close();
  }
}

function isCostasSym(s: number): boolean {
  return s < 7 || (s >= 36 && s < 43) || s >= 72;
}

async function composeVideo(
  fbs: readonly Uint8Array[],
  clips: readonly ClipEvent[],
  workDir: string,
  outMp4: string,
): Promise<void> {
  const assetsDir = join(workDir, "assets");
  const fonts = resolveFonts();

  console.log("Generating studio cards, callouts, watch widget & FT-891 bezel assets...");
  const assets = generateStaticAssets(assetsDir, fonts);

  for (const clip of clips) {
    getHintOverlay(assetsDir, fonts, assets.hintOverlays, clip.actionHint);
    if (clip.watchTime) {
      getWatchOverlay(assetsDir, fonts, assets.watchOverlays, clip.watchTime, !!clip.watchSlot);
    }
  }

  const clipRanges: { startF: number; endF: number; clip: ClipEvent }[] = [];
  let accMs = 0;
  for (const clip of clips) {
    const startF = Math.round((accMs / 1000) * FPS);
    accMs += clip.durationMs;
    const endF = Math.max(startF + 1, Math.round((accMs / 1000) * FPS));
    clipRanges.push({ startF, endF, clip });
  }
  const actualTotalFrames = clipRanges[clipRanges.length - 1].endF;

  const wavPath = join(workDir, "audio.wav");
  const totalAudioSamples = Math.round((actualTotalFrames / FPS) * 48000);
  generateWavAudio(clips, totalAudioSamples, wavPath);

  console.log(
    `Encoding ${actualTotalFrames} frames (${(actualTotalFrames / FPS).toFixed(1)}s @ ${FPS}fps, 1920x1080 H.264 + AAC)...`,
  );

  const symTones = new Int8Array(79);
  for (let s = 0; s < 79; s++) {
    symTones[s] = Number(VEC_N1RWJ[s]);
  }

  mkdirSync(dirname(outMp4), { recursive: true });
  const ffmpeg = spawn(
    "ffmpeg",
    [
      "-y",
      "-f",
      "rawvideo",
      "-pix_fmt",
      "rgb24",
      "-s",
      `${W}x${H}`,
      "-r",
      String(FPS),
      "-i",
      "pipe:0",
      "-i",
      wavPath,
      "-c:v",
      "libx264",
      "-preset",
      "medium",
      "-crf",
      "18",
      "-pix_fmt",
      "yuv420p",
      "-c:a",
      "aac",
      "-b:a",
      "192k",
      "-movflags",
      "+faststart",
      "-shortest",
      outMp4,
    ],
    { stdio: ["pipe", "inherit", "inherit"] },
  );

  const frameBuf = Buffer.alloc(W * H * 3);

  for (const { startF, endF, clip } of clipRanges) {
    if (clip.cardId) {
      const cardRgb = assets.cardFrames.get(clip.cardId);
      assert.ok(cardRgb, `Missing card asset: ${clip.cardId}`);
      cardRgb.copy(frameBuf);
    } else {
      const fb = fbs[clip.fbIdx];
      assets.baseBg.copy(frameBuf);

      const chap = assets.chapterOverlays.get(clip.chapterId);
      if (chap) alphaBlend(frameBuf, chap, 1400, 215, 0, 0);

      if (clip.watchTime) {
        const wOv = getWatchOverlay(
          assetsDir,
          fonts,
          assets.watchOverlays,
          clip.watchTime,
          !!clip.watchSlot,
        );
        alphaBlend(frameBuf, wOv, 420, 154, 1365, 34);
      } else {
        const spd = assets.speedBadges.get(clip.speedBadge);
        if (spd) alphaBlend(frameBuf, spd, 380, 76, 1420, 32);
      }

      const led = assets.ledOverlays.get(clip.txLed);
      if (led) alphaBlend(frameBuf, led, 44, 44, 174, 230);

      blitLcd(frameBuf, fb);

      if (clip.calloutId) {
        const cOv = assets.calloutOverlays.get(clip.calloutId);
        if (cOv) alphaBlend(frameBuf, cOv, W, H, 0, 0);
      }

      if (clip.symIdx !== undefined && clip.symIdx >= 0 && !clip.watchTime) {
        alphaBlend(frameBuf, assets.txPanelBase, 1480, 215, 220, 775);
        const plotX0 = 220 + 500;
        const plotW = 932;
        const curSym = Math.min(78, clip.symIdx);
        for (let s = 0; s <= curSym; s++) {
          const t = symTones[s];
          const x = plotX0 + Math.round((s / 79) * plotW);
          const y = 775 + (172 - t * 20);
          const costas = isCostasSym(s);
          const r = costas ? 251 : 56;
          const g = costas ? 191 : 189;
          const b = costas ? 36 : 248;
          if (s === curSym) {
            fillRectRgb(frameBuf, x - 2, y - 9, 13, 18, 255, 255, 255, 255);
            fillRectRgb(frameBuf, x - 1, y - 7, 11, 14, r, g, b, 255);
          } else {
            fillRectRgb(frameBuf, x, y - 6, 9, 12, r, g, b, 235);
          }
        }
        const headX = plotX0 + Math.round((curSym / 79) * plotW) + 4;
        fillRectRgb(frameBuf, headX, 775 + 22, 2, 158, 248, 113, 113, 140);
      } else {
        const keyKey = clip.activeKey ?? "NONE";
        const kOv = assets.keyOverlays.get(keyKey) ?? assets.keyOverlays.get("NONE");
        if (kOv) alphaBlend(frameBuf, kOv, 1480, 110, 220, 775);
        const hintOv = getHintOverlay(assetsDir, fonts, assets.hintOverlays, clip.actionHint);
        if (hintOv) alphaBlend(frameBuf, hintOv, 1480, 68, 220, 908);
      }
    }

    for (let f = startF; f < endF; f++) {
      if (!clip.cardId) {
        fillRectRgb(frameBuf, 140, 1048, 1640, 8, 30, 41, 59, 255);
        const progW = Math.max(2, Math.round(((f + 1) / actualTotalFrames) * 1640));
        const isTx = clip.txLed === "TX";
        const isFf = clip.speedBadge === "FF6" || clip.speedBadge === "TX_FF";
        if (isTx) {
          fillRectRgb(frameBuf, 140, 1048, progW, 8, 239, 68, 68, 255);
        } else if (isFf) {
          fillRectRgb(frameBuf, 140, 1048, progW, 8, 245, 158, 11, 255);
        } else {
          fillRectRgb(frameBuf, 140, 1048, progW, 8, 56, 189, 248, 255);
        }
      }
      if (!ffmpeg.stdin.write(frameBuf)) {
        await new Promise<void>(resolveDrain => ffmpeg.stdin.once("drain", resolveDrain));
      }
    }
  }

  ffmpeg.stdin.end();
  const exitCode: number = await new Promise((resolveClose, rejectClose) => {
    ffmpeg.on("error", rejectClose);
    ffmpeg.on("close", code => resolveClose(code ?? 1));
  });
  if (exitCode !== 0) {
    throw new Error(`ffmpeg exited with code ${exitCode}`);
  }
}

const USAGE = `Usage: node patches/sotamat/demo-video.ts [options]

Options:
  --out <path>       Output MP4 path (default: <tmpdir>/ft891-sotamat-demo.mp4)
  --zip <path>       Stock FT-891 firmware zip (default: $FT891_STOCK_ZIP)
  --work-dir <path>  Intermediate working directory (default: fresh temp directory)
  --keep-work        Keep intermediate PNG/WAV/timeline artifacts after encoding
  -h, --help         Show this help message
`;

export async function main(argv: readonly string[] = process.argv.slice(2)): Promise<number> {
  const { values } = parseArgs({
    args: [...argv],
    options: {
      out: { type: "string" },
      zip: { type: "string" },
      "work-dir": { type: "string" },
      "keep-work": { type: "boolean", default: false },
      help: { type: "boolean", short: "h", default: false },
    },
    strict: true,
    allowPositionals: false,
  });

  if (values.help) {
    process.stdout.write(USAGE);
    return 0;
  }

  const zipPath = values.zip ?? process.env.FT891_STOCK_ZIP;
  if (!zipPath) {
    throw new Error("Stock FT-891 firmware zip is required (--zip <path> or FT891_STOCK_ZIP).");
  }

  const outMp4 = resolve(values.out ?? join(tmpdir(), "ft891-sotamat-demo.mp4"));
  const ownWorkDir = !values["work-dir"];
  const workDir = values["work-dir"]
    ? resolve(values["work-dir"])
    : mkdtempSync(join(tmpdir(), "ft891-sotamat-demo-"));

  try {
    mkdirSync(workDir, { recursive: true });
    console.log("Capturing real dual-MCU RadioSim walkthrough...");
    const { fbs, clips } = await captureWalkthrough(resolve(zipPath));
    const totalMs = clips.reduce((acc, c) => acc + c.durationMs, 0);
    console.log(
      `Captured ${fbs.length} real RadioSim LCD frames covering ${(totalMs / 1000).toFixed(1)}s.`,
    );

    if (values["keep-work"]) {
      const bin = Buffer.alloc(fbs.length * LCD_FB_SIZE);
      for (let i = 0; i < fbs.length; i++) {
        bin.set(fbs[i], i * LCD_FB_SIZE);
      }
      writeFileSync(join(workDir, "frames.bin"), bin);
      writeFileSync(
        join(workDir, "timeline.json"),
        JSON.stringify({ totalFrames: fbs.length, totalMs, clips }, null, 2),
        "utf8",
      );
    }

    await composeVideo(fbs, clips, workDir, outMp4);
    console.log(`Done! Wrote YouTube demo video: ${outMp4}`);
    return 0;
  } finally {
    if (ownWorkDir && !values["keep-work"]) {
      rmSync(workDir, { recursive: true, force: true });
    }
  }
}

if (import.meta.main) {
  try {
    process.exitCode = await main();
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
