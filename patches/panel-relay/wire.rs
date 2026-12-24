//! Test-only MAIN wire clock for `patches/panel-relay/test_acceptance.py`.
//!
//! Reuses the study's boot checkpoint, SCI register semantics, timer, and
//! watchdog internals without the board's queued RX / instant TX pump.

use std::ffi::{c_int, c_uint};
use std::slice;
use std::sync::Mutex;

use ft891_sim_core::board::{Board, FLASH_SIZE, IO_BASE, KeyId, RAM_BASE, Sci};
use ft891_sim_core::h8sx::H8sxStatus;

const TDRE: u8 = 0x80;
const RDRF: u8 = 0x40;
const ORER: u8 = 0x20;
const TEND: u8 = 0x04;
const BIT: u32 = 16;

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Metrics {
    pub power: u32,
    pub scheduler: u32,
    pub interrupts: u32,
    pub min_sp: u32,
    pub host_queue: u32,
    pub panel_queue: u32,
    pub errors: u32,
    pub error_sp: u32,
    pub overruns: u32,
    pub poll_gap: u32,
    pub release_wait: u32,
    pub kicks: u32,
    pub wdt_gap: u32,
    pub wdt_faults: u32,
    pub ms: u32,
    pub pc: u32,
    pub loops: u32,
    pub to_host: u32,
    pub to_panel: u32,
    pub p17_seen: u32,
    pub p16: u32,
    pub p16_changed: u32,
    pub pending_at_tail: u32,
}

struct WireState {
    board: Box<Board>,
    ready: Box<Board>,
    tick: u32,
    phase: u32,
    budget: u32,
    seed: u32,
    last_poll: u32,
    patched: bool,
    p17_override: Option<bool>,
    stats: Metrics,
}

static STATE: Mutex<Option<WireState>> = Mutex::new(None);

fn polled(s: &Sci) -> bool {
    s.smr == 8 && s.brr == 0x23 && s.scr == 0x30 && s.scmr == 0xf2 && (s.ssr & 0xf8) == TDRE
}

fn p16_state(board: &Board) -> u32 {
    let direction = u32::from(board.main_mcu.io[(0x00ff_fb80 - IO_BASE) as usize]);
    let latch = u32::from(board.main_mcu.io[(0x00ff_ff50 - IO_BASE) as usize]);
    ((direction & 0x40) >> 5) | ((latch & 0x40) >> 6)
}

impl WireState {
    fn noise_sample(&mut self) -> u32 {
        self.seed = self.seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        self.seed >> 8
    }

    fn advance(&mut self, steps: u32) -> c_int {
        // One tick = 1/16 bit at 19200 baud = 360 fifths of a P-clock.
        self.phase = self.phase.wrapping_add(360);
        let ms = self.phase >= 110_592;
        self.board
            .wdt_begin_main_slice(if steps != 0 { steps } else { 1 }, 360);
        if ms {
            self.phase -= 110_592;
            self.board.sim_ms = self.board.sim_ms.wrapping_add(1);
            self.board.latch_main_tpu0_1ms();
            self.board.panel_tpu3_pending = false;
        }
        if self.board.try_main_tpu0_irq() {
            self.stats.interrupts = self.stats.interrupts.wrapping_add(1);
        }
        let loop_pc = if self.patched { 0x4800au32 } else { 0x26330u32 };
        let expected_sp = if self.patched { 0xff_bdf8u32 } else { 0xff_bffcu32 };
        for _ in 0..steps {
            let pc = self.board.main_cpu.pc;
            let sp = self.board.main_cpu.er[7];
            if sp < self.stats.min_sp {
                self.stats.min_sp = sp;
            }
            if pc == 0xfc2 {
                self.stats.power = self.stats.power.wrapping_add(1);
                let gap = self.tick.wrapping_sub(self.last_poll);
                if gap > self.stats.poll_gap {
                    self.stats.poll_gap = gap;
                }
                self.last_poll = self.tick;
            } else if pc == 0x2c7bc {
                self.stats.scheduler = self.stats.scheduler.wrapping_add(1);
            } else if pc == 0x263e8 {
                self.stats.errors = self.stats.errors.wrapping_add(1);
                self.stats.error_sp = sp;
            } else if pc == 0x1300 {
                self.stats.release_wait = self.stats.release_wait.wrapping_add(1);
            } else if pc == loop_pc {
                self.stats.loops = self.stats.loops.wrapping_add(1);
                if sp != expected_sp {
                    return -1;
                }
                if self.patched {
                    let off = (sp - RAM_BASE) as usize;
                    let p = &self.board.main_mcu.ram[off..off + 4];
                    let host = u32::from(p[0].wrapping_sub(p[1]));
                    let panel = u32::from(p[2].wrapping_sub(p[3]));
                    if host > self.stats.host_queue {
                        self.stats.host_queue = host;
                    }
                    if panel > self.stats.panel_queue {
                        self.stats.panel_queue = panel;
                    }
                }
            }
            let (st, port1_read) = self.board.step_main_insn_with_p17(self.p17_override);
            if port1_read && let Some(high) = self.p17_override {
                self.stats.p17_seen |= if high { 2 } else { 1 };
            }
            if st != H8sxStatus::Ok {
                return -2;
            }
            if self.p17_override.is_some() && p16_state(&self.board) != self.stats.p16 {
                self.stats.p16_changed = 1;
            }
        }
        if self.board.wdt_end_main_slice(ms) {
            return -3;
        }
        self.tick = self.tick.wrapping_add(1);
        0
    }
}

/// # Safety
/// `main_image` must point to `FLASH_SIZE` readable bytes and `peer` must point
/// to `peer_len` readable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bridge_boot(
    main_image: *const u8,
    peer: *const u8,
    peer_len: usize,
) -> c_int {
    if main_image.is_null() || (peer.is_null() && peer_len > 0) {
        return -1;
    }
    let main_slice = unsafe { slice::from_raw_parts(main_image, FLASH_SIZE) };
    let peer_slice = if peer_len == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(peer, peer_len) }
    };

    let mut board = Board::new_boxed();
    board.load_main_flash(main_slice);
    board.load_panel_flash(peer_slice);
    board.reset();
    if board.step_ms(7000).is_err() {
        return -1;
    }
    if (board.main_mcu.ram[(0x00ff_204c - RAM_BASE) as usize] & 2) == 0 {
        return -2;
    }
    if !polled(&board.main_sci4) {
        return -3;
    }
    if !polled(&board.main_sci5) {
        return -4;
    }
    let ready = Box::new((*board).clone());
    let mut guard = STATE.lock().unwrap_or_else(|e| e.into_inner());
    *guard = Some(WireState {
        board,
        ready,
        tick: 0,
        phase: 0,
        budget: 0,
        seed: 0,
        last_poll: 0,
        patched: false,
        p17_override: None,
        stats: Metrics::default(),
    });
    0
}

#[unsafe(no_mangle)]
pub extern "C" fn set_p17(high: c_int) {
    let mut guard = STATE.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(state) = guard.as_mut() {
        state.p17_override = Some(high != 0);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn restart(relay: c_int, speed: c_uint, noise: c_uint) {
    let mut guard = STATE.lock().unwrap_or_else(|e| e.into_inner());
    let Some(state) = guard.as_mut() else {
        return;
    };
    (*state.board).clone_from(&state.ready);
    state.patched = relay != 0;
    state.budget = speed;
    state.seed = noise;
    state.tick = 0;
    state.phase = 0;
    state.last_poll = 0;
    state.p17_override = None;
    state.stats = Metrics {
        min_sp: 0x00ff_ffff,
        p16: p16_state(&state.board),
        ..Metrics::default()
    };
    state.board.main_mcu.wdt.kick_count = 0;
    state.board.main_mcu.wdt.max_gap_ms = 0;
}

#[unsafe(no_mangle)]
pub extern "C" fn summary() -> Metrics {
    let mut guard = STATE.lock().unwrap_or_else(|e| e.into_inner());
    let Some(state) = guard.as_mut() else {
        return Metrics::default();
    };
    state.stats.kicks = state.board.main_mcu.wdt.kick_count;
    state.stats.wdt_gap = state.board.main_mcu.wdt.max_gap_ms;
    state.stats.wdt_faults = state.board.main_mcu.wdt.overflow_count;
    state.stats.ms = state.board.sim_ms.wrapping_sub(state.ready.sim_ms) as u32;
    state.stats.pc = state.board.main_cpu.pc;
    state.stats.to_host = state.board.main_sci4.tx_total as u32;
    state.stats.to_panel = state.board.main_sci5.tx_total as u32;
    state.stats
}

#[unsafe(no_mangle)]
pub extern "C" fn hold(mut ticks: c_uint, pressed: c_int) -> c_int {
    let mut guard = STATE.lock().unwrap_or_else(|e| e.into_inner());
    let Some(state) = guard.as_mut() else {
        return -1;
    };
    state.board.set_key(KeyId::Power as u32, pressed != 0);
    while ticks > 0 {
        ticks -= 1;
        let rc = state.advance(state.budget);
        if rc != 0 {
            return rc;
        }
    }
    0
}

/// One half-duplex burst. Keeps CPU, UART, RAM, and clock state across calls.
///
/// # Safety
/// `src` must point to `n` readable bytes and `dst` must point to `n` writable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn wire(
    src: *const u8,
    n: c_uint,
    dst: *mut u8,
    from_host: c_int,
    spacing: c_uint,
    jitter: c_uint,
    lead: c_uint,
    fault: c_uint,
) -> c_int {
    if n > 0 && (src.is_null() || dst.is_null()) {
        return -1;
    }
    let src_slice = if n == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(src, n as usize) }
    };
    let dst_slice = if n == 0 {
        &mut []
    } else {
        unsafe { slice::from_raw_parts_mut(dst, n as usize) }
    };

    let mut guard = STATE.lock().unwrap_or_else(|e| e.into_inner());
    let Some(state) = guard.as_mut() else {
        return -1;
    };

    let host_to_panel = from_host != 0;
    let mut due = spacing;
    let mut arrived: u32 = 0;
    let mut sent: u32 = 0;
    let mut end: u32 = 0;
    let mut blackout: u32 = 0;

    if fault == 1 {
        let out = if host_to_panel {
            &mut state.board.main_sci5
        } else {
            &mut state.board.main_sci4
        };
        out.ssr &= !TDRE;
    }

    let limit = (n + 12) * (spacing + jitter + 176);
    for t in 0..limit {
        if arrived < n && t == due {
            {
                let inp = if host_to_panel {
                    &mut state.board.main_sci4
                } else {
                    &mut state.board.main_sci5
                };
                if arrived == 4 {
                    inp.ssr |= (fault & 0x38) as u8;
                    if fault == 2 {
                        blackout = spacing + 10;
                    }
                }
                if (inp.ssr & RDRF) != 0 {
                    inp.ssr |= ORER;
                    if state.stats.errors == 0 {
                        state.stats.overruns = state.stats.overruns.wrapping_add(1);
                    }
                } else {
                    inp.rdr = src_slice[arrived as usize];
                    inp.ssr |= RDRF;
                }
            }
            arrived += 1;
            if arrived == n {
                state.stats.pending_at_tail = arrived.wrapping_sub(sent);
            }
            due = if jitter != 0 {
                let delta = spacing - jitter + state.noise_sample() % (2 * jitter + 1);
                due.wrapping_add(delta)
            } else {
                due.wrapping_add(spacing)
            };
        }
        {
            let out = if host_to_panel {
                &mut state.board.main_sci5
            } else {
                &mut state.board.main_sci4
            };
            if out.tx_busy && t + lead >= end {
                if out.tx_count != 1 || sent >= n {
                    return -4;
                }
                dst_slice[sent as usize] = out.tdr;
                sent += 1;
                out.tx_head = out.tx_tail;
                out.tx_count = 0;
                out.tx_busy = false;
                out.ssr |= TDRE;
                end = t.max(end) + 11 * BIT;
            }
            if t >= end && !out.tx_busy {
                out.ssr |= TEND;
            }
        }
        {
            let inp = if host_to_panel {
                &state.board.main_sci4
            } else {
                &state.board.main_sci5
            };
            if inp.tx_busy || inp.tx_count != 0 {
                return -5;
            }
        }
        let run = if jitter != 0 {
            state.budget - state.noise_sample() % (state.budget / 2 + 1)
        } else {
            state.budget
        };
        let rc = state.advance(if blackout != 0 { 0 } else { run });
        if rc != 0 {
            return rc;
        }
        if blackout != 0 {
            blackout -= 1;
        }
        let out_busy = if host_to_panel {
            state.board.main_sci5.tx_busy
        } else {
            state.board.main_sci4.tx_busy
        };
        if sent == n && t >= end && !out_busy {
            return sent as c_int;
        }
        if state.stats.errors != 0 && t >= end + 1024 && !out_busy {
            return sent as c_int;
        }
    }
    -6
}
