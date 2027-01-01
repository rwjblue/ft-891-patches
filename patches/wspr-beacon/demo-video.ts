/**
 * End-to-end 1920x1080 @ 30fps YouTube demo video generator for patches/wspr-beacon.
 *
 * Drives the real dual-MCU FT-891 RadioSim (MAIN + PANEL) through a complete
 * first-time standalone WSPR-2 beacon walkthrough, then composites studio
 * title/section/end cards, an FT-891 matte front-panel bezel, crisp 9x real
 * monochrome LCD pixels, targeted LCD highlight callouts, a live UTC phone/watch
 * sync widget, active keycaps, a real-time AD9834 DDS2 4-FSK waterfall, and
 * gentle UI clicks + continuous-phase 4-FSK audio via ImageMagick and ffmpeg.
 *
 * Requirements:
 *   - H8SX toolchain (`mise -E h8 exec -- node patches/wspr-beacon/demo-video.ts ...`)
 *   - Stock FT-891 firmware zip (`--zip <path>` or `FT891_STOCK_ZIP`)
 *   - `magick` (ImageMagick 7+) and `ffmpeg` on PATH
 *
 * Example:
 *   FT891_STOCK_ZIP=/path/to/FT-891_Firmware_Update_2022_12.zip \
 *     mise -E h8 exec -- node patches/wspr-beacon/demo-video.ts \
 *     --out ~/Movies/ft891-wspr-beacon-demo.mp4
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
const MAIN_WSPR_STATE = 0xff9802;
const MAIN_WSPR_SYM_IDX = 0xff980c;
const MAIN_WSPR_DDS2_BASE = 0xff9810;
const MAIN_IO_PHDR = 0xfffba4;
const WSPR_TONE_DELTAS = [0, 11, 23, 34] as const;

const W = 1920;
const H = 1080;
const FPS = 30;
const LCD_W = 160;
const LCD_H = 48;
const LCD_SCALE = 9; // 1440 x 432
const LCD_X = 240;
const LCD_Y = 290;

// Bit-exact 162 WSPR-2 symbols for "N1RWJ FN41 37" (verified via WSJT-X wsprd).
const REF_N1RWJ_PACKED = [
  0x2f, 0x88, 0x89, 0x9d, 0x3a, 0x4c, 0x9f, 0x20, 0xb8, 0xee,
  0x82, 0xb8, 0xad, 0x6f, 0x62, 0x91, 0x6a, 0x19, 0x9b, 0x69,
  0x1a, 0x2d, 0x94, 0x91, 0x32, 0x80, 0xe9, 0x72, 0x79, 0x58,
  0x26, 0xfc, 0x2a, 0x66, 0x5a, 0xa8, 0x4a, 0xb9, 0x85, 0xb4, 0x02,
] as const;

type ActiveKey = "F" | "MULTI" | "MULTI_CW" | "MULTI_CCW" | "A" | "B" | "C" | "CLAR" | null;
type SpeedBadge = "LIVE" | "FF15" | "FF20" | "TX_LIVE" | "TX_FF";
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
  watchEven?: boolean;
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
    title: "Standalone WSPR-2 Beacon (TX-Only)",
    subtitle: "Transmit WSPR-2 with no PC, Digirig, or audio cable — pure 4-FSK via stock AD9834 DDS2",
    footer: "Transmit-only beacon (no on-radio WSPR decoding) · Works on every FT-891 revision",
  },
  card_multiband: {
    eyebrow: "PART 2  ·  MULTI-BAND HOPPING & ANTENNA TUNING",
    accent: "#60a5fa",
    title: "Pick Your Bands & Tuner Right on the Radio",
    subtitle: "11-band checkbox editor (160m–6m) with live frequency previews, region locks & FC-50 / ATU support",
  },
  card_clock: {
    eyebrow: "PART 3  ·  CLOCK SYNC (NO GPS NEEDED)",
    accent: "#34d399",
    title: "Sync to Any Even UTC Minute in One Tap",
    subtitle: "Glance at your phone or watch — when an even minute hits :00, tap [:00] (or sync over USB CAT)",
  },
  card_tx: {
    eyebrow: "PART 4  ·  PRE-FLIGHT SWR, LIVE 4-FSK TX & AUTO-HOP",
    accent: "#f59e0b",
    title: "Verify Match, Transmit 4-FSK & Auto-Hop",
    subtitle: "Real-time AD9834 DDS2 tones (1.4648 Hz spacing), with RX & TX fast-forwarded",
  },
  card_end: {
    eyebrow: "SIMULATOR-VERIFIED  ·  WSPRD +40 dB SNR / 0.0 s DT / 0 Hz DRIFT",
    accent: "#38bdf8",
    title: "Standalone WSPR-2 Beacon for FT-891",
    subtitle: "Transmit-only beacon · 100% MAIN-only (0 B DSP) · Hardware bench testing next",
    footer: "github.com/rwjblue/ft-891-patches  ·  PR #371",
  },
};

const CHAPTERS: Readonly<Record<string, ChapterMeta>> = {
  launch: {
    pill: "PART 1  ·  LAUNCH FROM MODS",
    pillBg: "#0c4a6e",
    pillFg: "#7dd3fc",
    title: "Open WSPR from the MODS Grid",
    subtitle: "Press [F] to reach MODS, highlight WSPR with MULTI, and tap to launch",
  },
  callsign: {
    pill: "PART 1  ·  FIRST-TIME SETUP (1 OF 2)",
    pillBg: "#064e3b",
    pillFg: "#6ee7b7",
    title: "Enter Your Callsign Right on the Radio",
    subtitle: "First launch opens the callsign editor automatically — no computer required",
  },
  grid: {
    pill: "PART 1  ·  FIRST-TIME SETUP (2 OF 2)",
    pillBg: "#064e3b",
    pillFg: "#6ee7b7",
    title: "Enter Your 4-Char Maidenhead Grid",
    subtitle: "Starts neutral at AA00 — letters constrained A–R and digits 0–9 to prevent typos",
  },
  tour_usb: {
    pill: "LIVE COCKPIT  ·  TX-ONLY BEACON",
    pillBg: "#064e3b",
    pillFg: "#6ee7b7",
    title: "Transmit-Only Beacon (Parks on USB Between TX)",
    subtitle: "Does not decode WSPR — parks on 7.038.600 USB so you can hear the band between TX windows",
  },
  tour_1bd: {
    pill: "LIVE COCKPIT  ·  SAFE DEFAULT",
    pillBg: "#78350f",
    pillFg: "#fcd34d",
    title: "Starts in Single-Band Mode (1BD) by Default",
    subtitle: "Stays on your current band so a single-band resonant antenna is never keyed out of band",
  },
  tour_keys: {
    pill: "LIVE COCKPIT  ·  FOUR SOFTKEYS",
    pillBg: "#0c4a6e",
    pillFg: "#7dd3fc",
    title: "Every Field Control Mapped to the Softkeys",
    subtitle: "Sync clock, test SWR/ATU, open full Settings, or abort instantly with one tap",
  },
  set_bands: {
    pill: "PART 2  ·  11-BAND CHECKBOX EDITOR",
    pillBg: "#1e3a8a",
    pillFg: "#93c5fd",
    title: "Choose Any Combination of HF & 6m Bands",
    subtitle: "Scroll with MULTI to preview each WSPR dial, tap [B] TGL to toggle bands ON or OFF",
  },
  set_bands_saved: {
    pill: "PART 2  ·  MULTI-BAND ENABLED",
    pillBg: "#064e3b",
    pillFg: "#6ee7b7",
    title: "Multi-Band Hopping Ready (4B)",
    subtitle: "Badge flips 1BD -> 4B — will cycle cleanly across 40m, 20m, 15m, and 10m",
  },
  set_tune: {
    pill: "PART 2  ·  ANTENNA & TUNER POLICY",
    pillBg: "#1e3a8a",
    pillFg: "#93c5fd",
    title: "Optional Quiet-Gap FC-50 or Inline ATU Tuning",
    subtitle: "Pick OFF, FC-50 (once per band), or inline ATU (5W / 8W / 10W) before transmitting",
  },
  clock_sync: {
    pill: "PART 3  ·  ONE-TAP UTC SYNC",
    pillBg: "#064e3b",
    pillFg: "#6ee7b7",
    title: "Sync to Any Even UTC Minute — No GPS Needed",
    subtitle: "Watch your phone/watch reach an even :00 minute and tap [A] :00",
  },
  clock_nudge: {
    pill: "PART 3  ·  FINE CLOCK ADJUSTMENT",
    pillBg: "#1e3a8a",
    pillFg: "#93c5fd",
    title: "Verify Time or Fine-Nudge ±1s Anytime",
    subtitle: "Missed by a second? Nudge ±1s in [SET] -> CLOCK, or set exact UTC over USB CAT (DT1)",
  },
  preflight: {
    pill: "PART 4  ·  PRE-FLIGHT SWR CHECK",
    pillBg: "#78350f",
    pillFg: "#fcd34d",
    title: "One-Tap [TUN] Match Check Before Beaconing",
    subtitle: "Brief 5 W carrier on 7.040.100 verifies antenna match and early-stops at SWR <= 1.5:1",
  },
  rx_wait: {
    pill: "PART 4  ·  WAITING FOR TX WINDOW",
    pillBg: "#064e3b",
    pillFg: "#6ee7b7",
    title: "Waiting on 40m USB Until Next TX Window",
    subtitle: "TX-only beacon — monitors the band on 7.038.600 USB while counting down to :01",
  },
  rx_ff: {
    pill: "PART 4  ·  40M USB RX WAIT",
    pillBg: "#78350f",
    pillFg: "#fcd34d",
    title: "Counting Down to Even UTC Minute (:01)",
    subtitle: "Fast-forwarding the 45-second RX wait to the scheduled TX window",
  },
  tx_live: {
    pill: "PART 4  ·  LIVE 4-FSK WSPR-2 TX",
    pillBg: "#7f1d1d",
    pillFg: "#fca5a5",
    title: "Transmitting 5 W 4-FSK via AD9834 DDS2",
    subtitle: "Real-time 1.4648 Hz tone spacing (682.7 ms symbols) — listen to the subtle 4-FSK shifts",
  },
  tx_ff: {
    pill: "PART 4  ·  162-SYMBOL WSPR-2 FRAME",
    pillBg: "#7f1d1d",
    pillFg: "#fca5a5",
    title: "Completing 110.6-Second Frame (20x Speed)",
    subtitle: "Live PO meter, 3.0:1 SWR guard, and instant [OFF] abort stay active throughout",
  },
  hop: {
    pill: "PART 4  ·  AUTOMATIC BAND HOP",
    pillBg: "#0c4a6e",
    pillFg: "#7dd3fc",
    title: "Auto-Hopped to 20m USB (14.095.600)",
    subtitle: "Updates LPF/BPF relays, PLL, and per-band PA calibration in RAM — zero FRAM wear",
  },
  restore: {
    pill: "PART 4  ·  INSTANT STOP & RESTORE",
    pillBg: "#064e3b",
    pillFg: "#6ee7b7",
    title: "One-Tap [OFF] Restores Everything Cleanly",
    subtitle: "Tap [CLAR] anytime to stop and restore exact original frequency, mode, BFO, and clarifier",
  },
  outro: {
    pill: "CLEAN EXIT  ·  RADIO RESTORED",
    pillBg: "#0c4a6e",
    pillFg: "#7dd3fc",
    title: "Back on 7.074.000 LSB — Ready for QSOs",
    subtitle: "No temporary frequencies left behind in VFO or FRAM",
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
        "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
      ],
      "DejaVu-Sans-Mono",
    ),
  };
}

class WsprDemoCase extends RadioTestCase {
  static override readonly patches = [
    "key-bus",
    "lifecycle-bus",
    "function-pages",
    "menu-bus",
    "tx-bus",
    "display-bus",
    "swr-meter",
    "wspr-beacon",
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
    const state = this.#u8(MAIN_WSPR_STATE);
    if (state !== 3) return { symIdx: -1, tone: -1, ddsDelta: 0 };
    const symIdx = this.#u8(MAIN_WSPR_SYM_IDX);
    const base = this.#u32(MAIN_WSPR_DDS2_BASE);
    // Hardware inverter between PH3 (FSK) and AD9834 FSELECT: PH3=1 -> FREQ0, PH3=0 -> FREQ1.
    const ph3 = (this.sim.mainIoShadow(MAIN_IO_PHDR) >> 3) & 1;
    const activeWord = ph3 ? this.#u32(MAIN_DDS2_FREQ0) : this.#u32(MAIN_DDS2_FREQ1);
    const ddsDelta = (base - activeWord) >>> 0;
    let tone = WSPR_TONE_DELTAS.indexOf(ddsDelta as (typeof WSPR_TONE_DELTAS)[number]);
    if (tone < 0) tone = 0;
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
      watchEven?: boolean;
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
      watchEven: opts.watchEven ?? false,
      beep: opts.beep ?? null,
      symIdx: dds.symIdx,
      tone: dds.tone,
      ddsDelta: dds.ddsDelta,
    });
  }

  #seedMeters(): void {
    this.pokeMainRam(0xff8c77, new Uint8Array(12).fill(0x80));
    this.setMeters({ smeter: 0x3a, fwdPower: 0x80, revPower: 0x10 });
  }

  recordWalkthrough(): void {
    this.#seedMeters();

    // Start on familiar 40m LSB (7.074.000) so viewers see USB switch + exact restore
    assert.equal(this.cat("MD01;", { waitMs: 150 }), "");
    assert.equal(this.cat("FA007074000;", { waitMs: 150 }), "");
    this.advance(250);

    // =========================================================================
    // TITLE OPENER
    // =========================================================================
    this.card("card_title", 3200);
    this.snap(1400, "launch", {
      actionHint: "Starting on normal 40m LSB (7.074.000 MHz)",
    });

    // =========================================================================
    // PART 1: Launch from MODS & First-Time Setup (Blank CALL + Neutral AA00 GRID)
    // =========================================================================
    const modsTag = Uint8Array.from(Buffer.from("MODS", "ascii"));
    for (let i = 0; i < 7; i++) {
      this.tap("F", { settleMs: 180 });
      const onMods = this.panelRam(0xff2a1c, 4).every((v, idx) => v === modsTag[idx]);
      this.snap(i === 0 ? 450 : onMods ? 900 : 180, "launch", {
        activeKey: "F",
        actionHint: onMods ? "MODS page reached — select WSPR" : "Press [F] to reach the MODS page",
        beep: "click",
      });
      if (onMods) break;
    }

    const target = Buffer.from("WSPR ", "ascii");
    const slots = [0, 1, 2, 5, 6, 7];
    for (let i = 0; i < 12; i++) {
      const cursor = this.panelRam(0xff2a19, 1)[0];
      const slot = slots[cursor];
      const curLabel = Buffer.from(this.panelRam(0xff2a19 + 20 + 6 * slot, 5));
      if (curLabel.equals(target)) break;
      this.turnMulti(1, { settleMs: 140 });
      this.snap(200, "launch", {
        activeKey: "MULTI_CW",
        actionHint: "Turn MULTI to highlight WSPR",
        beep: "click",
      });
    }
    this.snap(900, "launch", {
      activeKey: "MULTI",
      actionHint: "Press MULTI to launch WSPR Beacon",
    });

    // First-time launch opens blank CALL editor
    this.tap("MULTI", { settleMs: 260 });
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1);
    assert.equal(this.#u8(0xff9890), 2); // UI_EDIT_CALL

    this.snap(1800, "callsign", {
      activeKey: null,
      actionHint: "First launch opens Callsign Editor — turn MULTI & step with [B] >",
      beep: "confirm",
    });

    const callChars = " ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    const dialCallChar = (pos: number, wantChar: string): void => {
      const wantIdx = callChars.indexOf(wantChar);
      const curChar = String.fromCharCode(this.#u8(0xff9894 + pos));
      const curIdx = Math.max(0, callChars.indexOf(curChar));
      const cw = (wantIdx - curIdx + 37) % 37;
      const ccw = (curIdx - wantIdx + 37) % 37;
      const dir = cw <= ccw ? 1 : -1;
      const steps = Math.min(cw, ccw);
      for (let s = 1; s <= steps; s++) {
        this.turnMulti(dir, { stepMs: 25, settleMs: 85 });
        if (s === steps || s % 4 === 0) {
          this.snap(s === steps ? 240 : 85, "callsign", {
            activeKey: dir > 0 ? "MULTI_CW" : "MULTI_CCW",
            actionHint: "Turn MULTI to choose each character · [B] > moves cursor",
            beep: s === steps ? "click" : null,
          });
        }
      }
    };

    const callTarget = "N1RWJ";
    for (let pos = 0; pos < callTarget.length; pos++) {
      dialCallChar(pos, callTarget[pos]);
      if (pos < callTarget.length - 1) {
        this.tap("B", { settleMs: 130 });
        this.snap(180, "callsign", {
          activeKey: "B",
          actionHint: "Turn MULTI to choose each character · [B] > moves cursor",
          beep: "click",
        });
      }
    }
    this.snap(1100, "callsign", {
      activeKey: "C",
      actionHint: "Callsign N1RWJ entered — tap [C] SAV to continue to Grid",
    });

    // Save callsign -> auto-advances to neutral GRID: AA00
    this.tap("C", { settleMs: 220 });
    assert.equal(this.#u8(0xff9890), 3); // UI_EDIT_GRID
    this.snap(1800, "grid", {
      activeKey: null,
      actionHint: "Starts neutral at AA00 — letters constrained A–R, digits 0–9",
      beep: "confirm",
    });

    const dialGridChar = (pos: number, wantChar: string): void => {
      const alphabet = pos < 2 ? "ABCDEFGHIJKLMNOPQR" : "0123456789";
      const n = alphabet.length;
      const wantIdx = alphabet.indexOf(wantChar);
      const curChar = String.fromCharCode(this.#u8(0xff989a + pos));
      const curIdx = Math.max(0, alphabet.indexOf(curChar));
      const cw = (wantIdx - curIdx + n) % n;
      const ccw = (curIdx - wantIdx + n) % n;
      const dir = cw <= ccw ? 1 : -1;
      const steps = Math.min(cw, ccw);
      for (let s = 1; s <= steps; s++) {
        this.turnMulti(dir, { stepMs: 25, settleMs: 85 });
        if (s === steps || s % 2 === 0) {
          this.snap(s === steps ? 240 : 90, "grid", {
            activeKey: dir > 0 ? "MULTI_CW" : "MULTI_CCW",
            actionHint: "Dialing 4-character Maidenhead grid FN41 — saved to FRAM",
            beep: s === steps ? "click" : null,
          });
        }
      }
    };

    const gridTarget = "FN41";
    for (let pos = 0; pos < 4; pos++) {
      dialGridChar(pos, gridTarget[pos]);
      if (pos < 3) {
        this.tap("B", { settleMs: 130 });
        this.snap(180, "grid", {
          activeKey: "B",
          actionHint: "Dialing 4-character Maidenhead grid FN41 — saved to FRAM",
          beep: "click",
        });
      }
    }
    this.snap(1100, "grid", {
      activeKey: "C",
      actionHint: "Grid FN41 ready — tap [C] SAV to arm (CAT & CW CH5 also supported)",
    });

    // Save Grid -> live armed cockpit
    this.tap("C", { settleMs: 260 });
    assert.equal(this.#u8(0xff9890), 0);

    // =========================================================================
    // LIVE COCKPIT TOUR
    // =========================================================================
    this.snap(3200, "tour_usb", {
      calloutId: "callout_usb",
      actionHint: "Parks on 7.038.600 USB so live WSPR audio stays audible while waiting",
      beep: "confirm",
    });
    this.snap(3500, "tour_1bd", {
      calloutId: "callout_1bd",
      actionHint: "1BD = Single-Band mode (default) — safe for resonant single-band antennas",
    });
    this.snap(2900, "tour_keys", {
      calloutId: "callout_keys",
      actionHint: "[:00] Sync Clock  ·  [TUN] Check SWR  ·  [SET] Configure  ·  [OFF] Exit",
    });

    // =========================================================================
    // PART 2: Multi-Band 11-Band Editor & Tuner Config
    // =========================================================================
    this.card("card_multiband", 2000);

    this.tap("C", { settleMs: 200 });
    this.snap(1100, "set_bands", {
      activeKey: "C",
      actionHint: "Tap [C] SET — 9-item on-radio cockpit",
      beep: "click",
    });
    this.tap("B", { settleMs: 160 });
    this.snap(850, "set_bands", {
      activeKey: "B",
      actionHint: "Step to SET 2/9: BANDS and tap [C] SEL",
      beep: "click",
    });
    this.tap("C", { settleMs: 200 });
    assert.equal(this.#u8(0xff9890), 4);

    this.snap(2600, "set_bands", {
      calloutId: "callout_band_preview",
      actionHint: "Turn MULTI to browse 160m–6m — top display previews each WSPR dial live",
      beep: "click",
    });

    // Scroll to 30M: OFF (10.138.700), toggle ON -> 5/11, then back OFF -> 4/11
    this.turnMulti(1, { settleMs: 180 });
    this.snap(1200, "set_bands", {
      activeKey: "MULTI_CW",
      actionHint: "30M is OFF (10.138.700 USB) — tap [B] TGL to enable it",
      beep: "click",
    });
    this.tap("B", { settleMs: 200 });
    this.snap(1600, "set_bands", {
      activeKey: "B",
      actionHint: "30M toggled ON — active count updates to 5/11",
      beep: "confirm",
    });
    this.tap("B", { settleMs: 200 });
    this.snap(900, "set_bands", {
      activeKey: "B",
      actionHint: "Toggled back OFF — keeping 40m / 20m / 15m / 10m (4/11)",
      beep: "click",
    });

    // Scroll to 20M: ON (14.095.600)
    this.turnMulti(1, { settleMs: 180 });
    this.snap(1300, "set_bands", {
      activeKey: "MULTI_CW",
      actionHint: "20M: ON · 14.095.600 USB",
      beep: "click",
    });

    // Scroll back CCW to 60M: OOB (3 steps CCW: 30M -> 40M -> 60M)
    this.turnMulti(-1, { settleMs: 120 });
    this.turnMulti(-1, { settleMs: 120 });
    this.turnMulti(-1, { settleMs: 180 });
    this.snap(2400, "set_bands", {
      activeKey: "MULTI_CCW",
      calloutId: "callout_60m_oob",
      actionHint: "60M shows OOB on stock US TX limits — unlocks with us-60m-vfo or EU/WRC-15",
      beep: "click",
    });

    // Save 4-band custom mask -> badge updates 1BD -> 4B
    this.tap("C", { settleMs: 260 });
    assert.equal(this.#u8(0xff9890), 0);
    this.snap(2600, "set_bands_saved", {
      activeKey: "C",
      calloutId: "callout_4b",
      actionHint: "Left badge updates 1BD -> 4B · Hopping 40m / 20m / 15m / 10m",
      beep: "confirm",
    });

    // Peek at SET 6/9: TUNE (FC-50 / ATU 5W)
    this.tap("C", { settleMs: 150 });
    for (let i = 0; i < 5; i++) this.tap("B", { settleMs: 90 });
    this.snap(950, "set_tune", {
      activeKey: "B",
      actionHint: "SET 6/9: TUNE — choose OFF, FC-50, or inline ATU (5W / 8W / 10W)",
      beep: "click",
    });
    this.tap("C", { settleMs: 160 });
    this.snap(900, "set_tune", {
      activeKey: "C",
      actionHint: "FC-50 tunes once per band in the quiet gap before TX",
      beep: "click",
    });
    this.tap("C", { settleMs: 160 });
    this.snap(1150, "set_tune", {
      activeKey: "C",
      actionHint: "ATU 5W fires a brief match carrier — early-stops at SWR <= 1.5:1",
      beep: "confirm",
    });
    this.tap("CLAR", { settleMs: 200 });

    // =========================================================================
    // PART 3: Visual UTC Clock Sync -> Tap [A] :00
    // =========================================================================
    this.card("card_clock", 2000);

    this.snap(1000, "clock_sync", {
      watchTime: "14:29:57",
      watchEven: false,
      actionHint: "Watch your phone or watch for an even UTC minute (:00)...",
    });
    this.snap(1000, "clock_sync", {
      watchTime: "14:29:58",
      watchEven: false,
      actionHint: "Watch your phone or watch for an even UTC minute (:00)...",
    });
    this.snap(1000, "clock_sync", {
      watchTime: "14:29:59",
      watchEven: false,
      actionHint: "Get ready to tap [A] :00 right on the top of the minute...",
    });

    this.tap("A", { settleMs: 220 });
    assert.equal(this.#u8(0xff9803), 1); // WSPR_OFF_SYNCED == 1
    this.snap(2300, "clock_sync", {
      activeKey: "A",
      watchTime: "14:30:00",
      watchEven: true,
      actionHint: "Tapped [A] :00! Radio locks to even UTC minute — no GPS needed",
      beep: "confirm",
    });

    assert.equal(this.cat("DT1142914;", { waitMs: 140 }), "");
    this.tap("C", { settleMs: 130 });
    for (let i = 0; i < 4; i++) this.tap("B", { settleMs: 85 });
    this.tap("C", { settleMs: 180 });
    this.snap(1700, "clock_nudge", {
      activeKey: "B",
      actionHint: "Need a tweak? Fine-nudge ±1s in [SET] -> CLOCK, or sync via USB CAT",
      beep: "click",
    });
    this.tap("B", { settleMs: 180 });
    this.snap(1100, "clock_nudge", {
      activeKey: "B",
      actionHint: "Nudged +1s — tap [CLAR] ESC to return to live RX",
      beep: "click",
    });
    this.tap("CLAR", { settleMs: 200 });

    // =========================================================================
    // PART 4: Pre-Flight [TUN], 15x FF RX Wait, Live 1x + 20x FF 4-FSK TX
    // =========================================================================
    this.card("card_tx", 2000);

    this.tap("B", { settleMs: 220 });
    this.advance(400);
    this.snap(1700, "preflight", {
      activeKey: "B",
      actionHint: "Pre-flight [TUN]: 5 W check on 7.040.100 (early-stops at SWR <= 1.5:1)",
      txLed: "TUN",
      beep: "click",
    });
    this.advance(1100);
    this.snap(1900, "preflight", {
      activeKey: null,
      actionHint: "40M SWR 1.2 OK — antenna verified before beaconing",
      txLed: "RX",
      beep: "confirm",
    });

    this.advance(2100);
    assert.equal(this.cat("DT1142916;", { waitMs: 120 }), "");
    assert.equal(this.cat("EX19260;", { waitMs: 120 }), "");
    this.advance(150);

    this.snap(2000, "rx_wait", {
      actionHint: "Live 40m USB RX (7.038.600) — hear other WSPR stations while waiting",
      speedBadge: "LIVE",
      txLed: "RX",
    });

    for (let s = 1; s <= 50; s++) {
      const sm = 0x34 + ((Math.sin(s * 0.7) * 6 + Math.cos(s * 1.9) * 4) | 0);
      this.setMeters({ smeter: sm, fwdPower: 0x80, revPower: 0x10 });
      for (let q = 0; q < 4; q++) {
        this.advance(250);
        if (this.#u8(MAIN_WSPR_STATE) !== 1) break;
      }
      if (this.#u8(MAIN_WSPR_STATE) !== 1) break;
      this.snap(67, "rx_ff", {
        actionHint: "Fast-forwarding RX wait to the even UTC minute (:01)",
        speedBadge: "FF15",
        txLed: "RX",
      });
    }

    for (let w = 0; w < 20 && this.#u8(MAIN_WSPR_STATE) !== 3; w++) {
      this.advance(50);
    }
    assert.equal(this.#u8(MAIN_WSPR_STATE), 3, "Expected TX_MOD active at :01");

    for (let i = 0; i < 25; i++) {
      this.snap(136, "tx_live", {
        actionHint: "Real-time 4-FSK on AD9834 DDS2 — listen to the 1.46 Hz tone shifts",
        speedBadge: "TX_LIVE",
        txLed: "TX",
      });
      this.advance(136);
    }

    for (let step = 0; step < 110; step++) {
      if (this.#u8(MAIN_WSPR_STATE) !== 3) break;
      this.advance(500);
      if (this.#u8(MAIN_WSPR_STATE) !== 3) break;
      this.snap(50, "tx_ff", {
        actionHint: "Fast-forwarding 110.6 s WSPR-2 frame (3.0:1 SWR guard stays active)",
        speedBadge: "TX_FF",
        txLed: "TX",
      });
      this.advance(500);
      if (this.#u8(MAIN_WSPR_STATE) !== 3) break;
      this.snap(50, "tx_ff", {
        actionHint: "Fast-forwarding 110.6 s WSPR-2 frame (3.0:1 SWR guard stays active)",
        speedBadge: "TX_FF",
        txLed: "TX",
      });
    }

    this.advance(900);
    assert.equal(this.#u8(MAIN_WSPR_STATE), 1, "Expected re-armed on 20m after TX");
    assert.equal(this.cat("FA;", { waitMs: 140 }), "FA014095600;");

    this.setMeters({ smeter: 0x42, fwdPower: 0x80, revPower: 0x10 });
    this.advance(150);
    this.snap(3400, "hop", {
      calloutId: "callout_hop20",
      actionHint: "Auto-hopped to 20m USB (14.095.600) — relays & PA cal updated in RAM",
      speedBadge: "LIVE",
      txLed: "RX",
      beep: "confirm",
    });

    this.tap("CLAR", { settleMs: 260 });
    assert.equal(this.#u8(MAIN_WSPR_STATE), 0);
    assert.equal(this.cat("FA;", { waitMs: 140 }), "FA007074000;");
    assert.equal(this.cat("MD0;", { waitMs: 140 }), "MD01;");

    this.snap(2100, "restore", {
      activeKey: "CLAR",
      actionHint: "Tap [CLAR] OFF anytime — restores exact VFO, mode, BFO & clarifier",
      txLed: "RX",
      beep: "click",
    });

    this.advance(2100);
    this.snap(2000, "outro", {
      actionHint: "Back on 7.074.000 LSB — zero settings left behind",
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
      "roundrectangle 140,250 1780,830 28,28",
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
      "19",
      "-fill",
      meta.accent,
      "-annotate",
      "+0-145",
      meta.eyebrow,
      "-font",
      fonts.bold,
      "-pointsize",
      "54",
      "-fill",
      "#f8fafc",
      "-annotate",
      "+0-50",
      meta.title,
      "-font",
      fonts.bold,
      "-pointsize",
      "24",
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
        "19",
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
    "+1220+259",
    "HF / 50MHz ALL MODE  ·  MAIN-ONLY WSPR-2",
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
      "41",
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
    FF15: { bg: "#78350f", border: "#f59e0b", fg: "#fde68a", text: "»  15× FAST-FORWARD" },
    FF20: { bg: "#78350f", border: "#f59e0b", fg: "#fde68a", text: "»  20× FAST-FORWARD" },
    TX_LIVE: { bg: "#7f1d1d", border: "#ef4444", fg: "#fecaca", text: "●  TX 5W · 1× LIVE" },
    TX_FF: { bg: "#991b1b", border: "#f59e0b", fg: "#fef08a", text: "»  TX 5W · 20× FF" },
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
    "callout_usb",
    [432, 296, 1458, 444],
    "#34d399",
    "PARKS ON USB DIAL BETWEEN TX",
    [1310, 224],
    [1250, 296, 1340, 268],
  );
  makeCallout(
    "callout_1bd",
    [244, 582, 412, 646],
    "#f59e0b",
    "1BD = SINGLE BAND (SAFE DEFAULT)",
    [140, 734],
    [275, 646, 250, 734],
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
    "callout_band_preview",
    [570, 296, 1458, 444],
    "#38bdf8",
    "LIVE WSPR DIAL PREVIEW",
    [1350, 224],
    [1320, 296, 1380, 268],
  );
  makeCallout(
    "callout_60m_oob",
    [530, 456, 1408, 618],
    "#f59e0b",
    "OOB = OUT OF BAND (UNLOCKS W/ us-60m-vfo)",
    [1185, 224],
    [1350, 456, 1420, 268],
  );
  makeCallout(
    "callout_4b",
    [244, 582, 412, 646],
    "#34d399",
    "4B = 4-BAND HOPPING ACTIVE",
    [140, 734],
    [275, 646, 250, 734],
  );
  makeCallout(
    "callout_hop20",
    [555, 296, 1458, 444],
    "#38bdf8",
    "AUTO-HOPPED TO 20M USB",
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
    "line 380,22 380,190",
    "-stroke",
    "none",
    "-font",
    fonts.mono,
    "-pointsize",
    "15",
    "-fill",
    "#f87171",
    "-annotate",
    "+44+38",
    "AD9834 DDS2 · LIVE 4-FSK",
    "-font",
    fonts.mono,
    "-pointsize",
    "15",
    "-fill",
    "#94a3b8",
    "-annotate",
    "+44+70",
    "CARRIER : 7.040.100 MHz",
    "-annotate",
    "+44+98",
    "SPACING : 1.4648 Hz / bin",
    "-annotate",
    "+44+126",
    "TIMING  : 682.7 ms / sym",
    "-annotate",
    "+44+154",
    "POWER   : 5 W (+37 dBm)",
    "-fill",
    "#64748b",
    "-annotate",
    "+44+184",
    "DELTAS  : +0/+11/+23/+34 LSB",
    "-font",
    fonts.mono,
    "-pointsize",
    "14",
    "-fill",
    "#38bdf8",
    "-annotate",
    "+402+48",
    "F3 +4.39Hz",
    "-fill",
    "#22d3ee",
    "-annotate",
    "+402+88",
    "F2 +2.93Hz",
    "-fill",
    "#34d399",
    "-annotate",
    "+402+128",
    "F1 +1.46Hz",
    "-fill",
    "#a78bfa",
    "-annotate",
    "+402+168",
    "F0 +0.00Hz",
    "-stroke",
    "#1e293b",
    "-strokewidth",
    "1",
    "-draw",
    "line 500,43 1435,43",
    "-draw",
    "line 500,83 1435,83",
    "-draw",
    "line 500,123 1435,123",
    "-draw",
    "line 500,163 1435,163",
    "-stroke",
    "none",
    "-font",
    fonts.mono,
    "-pointsize",
    "13",
    "-fill",
    "#64748b",
    "-annotate",
    "+500+192",
    "SYM 0                                     SYM 54                                    SYM 108                                  SYM 161",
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
  isEven: boolean,
): Buffer {
  const key = `${timeStr}_${isEven ? "1" : "0"}`;
  let buf = cache.get(key);
  if (buf) return buf;
  const p = join(assetsDir, `watch_${key.replace(/:/g, "-")}.png`);
  const bg = isEven ? "#064e3b" : "#0f172a";
  const border = isEven ? "#34d399" : "#38bdf8";
  const label = isEven ? "EVEN MINUTE — TAP [A] :00!" : "YOUR PHONE / WATCH UTC";
  const labelFg = isEven ? "#6ee7b7" : "#7dd3fc";
  const timeFg = isEven ? "#ffffff" : "#f8fafc";
  runMagick([
    "-size",
    "420x154",
    "xc:none",
    "-fill",
    bg,
    "-stroke",
    border,
    "-strokewidth",
    isEven ? "3" : "2",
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

  let wsprPhase = 0;
  const wsprToneHz = [1500.0, 1501.46484375, 1502.9296875, 1504.39453125] as const;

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
  const fadeSamples = Math.round(0.18 * sampleRate);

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
      const freq = wsprToneHz[clip.tone & 3];
      const inc = (2 * Math.PI * freq) / sampleRate;
      const end = Math.min(totalSamples, startSample + durSamples);
      for (let s = startSample; s < end; s++) {
        wsprPhase += inc;
        if (wsprPhase > 2 * Math.PI) wsprPhase -= 2 * Math.PI;
        let env = 1.0;
        if (txLiveStart >= 0 && s - txLiveStart < fadeSamples) {
          env = (s - txLiveStart) / fadeSamples;
        } else if (txLiveEnd >= 0 && txLiveEnd - s < fadeSamples) {
          env = Math.max(0, (txLiveEnd - s) / fadeSamples);
        }
        pcm[s] += Math.sin(wsprPhase) * 0.075 * env;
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
    const cls = WsprDemoCase as unknown as {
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
    const tc = new WsprDemoCase();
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
      getWatchOverlay(assetsDir, fonts, assets.watchOverlays, clip.watchTime, !!clip.watchEven);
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

  const symTones = new Int8Array(162);
  for (let s = 0; s < 162; s++) {
    symTones[s] = (REF_N1RWJ_PACKED[s >> 2] >> ((s & 3) * 2)) & 3;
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
  const toneColors: readonly [number, number, number][] = [
    [167, 139, 250],
    [52, 211, 153],
    [34, 211, 238],
    [56, 189, 248],
  ];
  const toneTrackY = [163, 123, 83, 43] as const;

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
          !!clip.watchEven,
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

      if (clip.symIdx !== undefined && clip.symIdx >= 0) {
        alphaBlend(frameBuf, assets.txPanelBase, 1480, 215, 220, 775);
        const plotX0 = 220 + 500;
        const plotW = 932;
        const curSym = Math.min(161, clip.symIdx);
        for (let s = 0; s <= curSym; s++) {
          const t = symTones[s];
          const x = plotX0 + Math.round((s / 162) * plotW);
          const y = 775 + toneTrackY[t];
          const [r, g, b] = toneColors[t];
          if (s === curSym) {
            fillRectRgb(frameBuf, x - 2, y - 10, 9, 20, 255, 255, 255, 255);
            fillRectRgb(frameBuf, x - 1, y - 8, 7, 16, r, g, b, 255);
          } else {
            fillRectRgb(frameBuf, x, y - 6, 5, 12, r, g, b, 235);
          }
        }
        const headX = plotX0 + Math.round((curSym / 162) * plotW) + 2;
        fillRectRgb(frameBuf, headX, 775 + 26, 2, 152, 248, 113, 113, 140);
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
        const isFf =
          clip.speedBadge === "FF15" ||
          clip.speedBadge === "FF20" ||
          clip.speedBadge === "TX_FF";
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

const USAGE = `Usage: node patches/wspr-beacon/demo-video.ts [options]

Options:
  --out <path>       Output MP4 path (default: <tmpdir>/ft891-wspr-beacon-demo.mp4)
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

  const outMp4 = resolve(values.out ?? join(tmpdir(), "ft891-wspr-beacon-demo.mp4"));
  const ownWorkDir = !values["work-dir"];
  const workDir = values["work-dir"]
    ? resolve(values["work-dir"])
    : mkdtempSync(join(tmpdir(), "ft891-wspr-demo-"));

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
