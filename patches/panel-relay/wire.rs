//! Test-only MAIN wire clock for `patches/panel-relay/test-acceptance.ts`.
//!
//! Reuses the study's boot checkpoint, SCI register semantics, timer, and
//! watchdog internals without the board's queued RX / instant TX pump.
//! Compiled as a standalone Rust CLI binary linked against `ft891_sim_core`
//! and driven over line-oriented stdin/stdout RPC.

use std::io::{self, BufRead, BufReader, BufWriter, Write};

use ft891_sim_core::board::{Board, FLASH_SIZE, IO_BASE, KeyId, RAM_BASE, Sci};
use ft891_sim_core::h8sx::H8sxStatus;

const TDRE: u8 = 0x80;
const RDRF: u8 = 0x40;
const ORER: u8 = 0x20;
const TEND: u8 = 0x04;
const BIT: u32 = 16;

#[derive(Clone, Copy, Default)]
struct Metrics {
    power: u32,
    scheduler: u32,
    interrupts: u32,
    min_sp: u32,
    host_queue: u32,
    panel_queue: u32,
    errors: u32,
    error_sp: u32,
    overruns: u32,
    poll_gap: u32,
    release_wait: u32,
    kicks: u32,
    wdt_gap: u32,
    wdt_faults: u32,
    ms: u32,
    pc: u32,
    loops: u32,
    to_host: u32,
    to_panel: u32,
    p17_seen: u32,
    p16: u32,
    p16_changed: u32,
    pending_at_tail: u32,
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

fn polled(s: &Sci) -> bool {
    s.smr == 8 && s.brr == 0x23 && s.scr == 0x30 && s.scmr == 0xf2 && (s.ssr & 0xf8) == TDRE
}

fn p16_state(board: &Board) -> u32 {
    let direction = u32::from(board.main_mcu.io[(0x00ff_fb80 - IO_BASE) as usize]);
    let latch = u32::from(board.main_mcu.io[(0x00ff_ff50 - IO_BASE) as usize]);
    ((direction & 0x40) >> 5) | ((latch & 0x40) >> 6)
}

impl WireState {
    fn boot(main_slice: &[u8], peer_slice: &[u8]) -> Result<Self, i32> {
        if main_slice.len() != FLASH_SIZE {
            return Err(-1);
        }
        let mut board = Board::new_boxed();
        board.load_main_flash(main_slice);
        board.load_panel_flash(peer_slice);
        board.reset();
        if board.step_ms(7000).is_err() {
            return Err(-1);
        }
        if (board.main_mcu.ram[(0x00ff_204c - RAM_BASE) as usize] & 2) == 0 {
            return Err(-2);
        }
        if !polled(&board.main_sci4) {
            return Err(-3);
        }
        if !polled(&board.main_sci5) {
            return Err(-4);
        }
        let ready = Box::new((*board).clone());
        Ok(Self {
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
        })
    }

    fn noise_sample(&mut self) -> u32 {
        self.seed = self.seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        self.seed >> 8
    }

    fn advance(&mut self, steps: u32) -> i32 {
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

    fn set_p17(&mut self, high: bool) {
        self.p17_override = Some(high);
    }

    fn restart(&mut self, relay: bool, speed: u32, noise: u32) {
        (*self.board).clone_from(&self.ready);
        self.patched = relay;
        self.budget = speed;
        self.seed = noise;
        self.tick = 0;
        self.phase = 0;
        self.last_poll = 0;
        self.p17_override = None;
        self.stats = Metrics {
            min_sp: 0x00ff_ffff,
            p16: p16_state(&self.board),
            ..Metrics::default()
        };
        self.board.main_mcu.wdt.kick_count = 0;
        self.board.main_mcu.wdt.max_gap_ms = 0;
    }

    fn summary(&mut self) -> Metrics {
        self.stats.kicks = self.board.main_mcu.wdt.kick_count;
        self.stats.wdt_gap = self.board.main_mcu.wdt.max_gap_ms;
        self.stats.wdt_faults = self.board.main_mcu.wdt.overflow_count;
        self.stats.ms = self.board.sim_ms.wrapping_sub(self.ready.sim_ms) as u32;
        self.stats.pc = self.board.main_cpu.pc;
        self.stats.to_host = self.board.main_sci4.tx_total as u32;
        self.stats.to_panel = self.board.main_sci5.tx_total as u32;
        self.stats
    }

    fn hold(&mut self, mut ticks: u32, pressed: bool) -> i32 {
        self.board.set_key(KeyId::Power as u32, pressed);
        while ticks > 0 {
            ticks -= 1;
            let rc = self.advance(self.budget);
            if rc != 0 {
                return rc;
            }
        }
        0
    }

    /// One half-duplex burst. Keeps CPU, UART, RAM, and clock state across calls.
    fn wire(
        &mut self,
        src_slice: &[u8],
        host_to_panel: bool,
        spacing: u32,
        jitter: u32,
        lead: u32,
        fault: u32,
    ) -> Result<Vec<u8>, i32> {
        let n = src_slice.len() as u32;
        let mut dst_slice = vec![0u8; src_slice.len()];
        let mut due = spacing;
        let mut arrived: u32 = 0;
        let mut sent: u32 = 0;
        let mut end: u32 = 0;
        let mut blackout: u32 = 0;

        if fault == 1 {
            let out = if host_to_panel {
                &mut self.board.main_sci5
            } else {
                &mut self.board.main_sci4
            };
            out.ssr &= !TDRE;
        }

        let limit = (n + 12) * (spacing + jitter + 176);
        for t in 0..limit {
            if arrived < n && t == due {
                {
                    let inp = if host_to_panel {
                        &mut self.board.main_sci4
                    } else {
                        &mut self.board.main_sci5
                    };
                    if arrived == 4 {
                        inp.ssr |= (fault & 0x38) as u8;
                        if fault == 2 {
                            blackout = spacing + 10;
                        }
                    }
                    if (inp.ssr & RDRF) != 0 {
                        inp.ssr |= ORER;
                        if self.stats.errors == 0 {
                            self.stats.overruns = self.stats.overruns.wrapping_add(1);
                        }
                    } else {
                        inp.rdr = src_slice[arrived as usize];
                        inp.ssr |= RDRF;
                    }
                }
                arrived += 1;
                if arrived == n {
                    self.stats.pending_at_tail = arrived.wrapping_sub(sent);
                }
                due = if jitter != 0 {
                    let delta = spacing - jitter + self.noise_sample() % (2 * jitter + 1);
                    due.wrapping_add(delta)
                } else {
                    due.wrapping_add(spacing)
                };
            }
            {
                let out = if host_to_panel {
                    &mut self.board.main_sci5
                } else {
                    &mut self.board.main_sci4
                };
                if out.tx_busy && t + lead >= end {
                    if out.tx_count != 1 || sent >= n {
                        return Err(-4);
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
                    &self.board.main_sci4
                } else {
                    &self.board.main_sci5
                };
                if inp.tx_busy || inp.tx_count != 0 {
                    return Err(-5);
                }
            }
            let run = if jitter != 0 {
                self.budget - self.noise_sample() % (self.budget / 2 + 1)
            } else {
                self.budget
            };
            let rc = self.advance(if blackout != 0 { 0 } else { run });
            if rc != 0 {
                return Err(rc);
            }
            if blackout != 0 {
                blackout -= 1;
            }
            let out_busy = if host_to_panel {
                self.board.main_sci5.tx_busy
            } else {
                self.board.main_sci4.tx_busy
            };
            if sent == n && t >= end && !out_busy {
                dst_slice.truncate(sent as usize);
                return Ok(dst_slice);
            }
            if self.stats.errors != 0 && t >= end + 1024 && !out_busy {
                dst_slice.truncate(sent as usize);
                return Ok(dst_slice);
            }
        }
        Err(-6)
    }
}

fn hex_val(b: u8) -> Result<u8, &'static str> {
    match b {
        b'0'..=b'9' => Ok(b - b'0'),
        b'a'..=b'f' => Ok(b - b'a' + 10),
        b'A'..=b'F' => Ok(b - b'A' + 10),
        _ => Err("invalid hex digit"),
    }
}

fn decode_hex_token(tok: &str) -> Result<Vec<u8>, &'static str> {
    if tok == "-" {
        return Ok(Vec::new());
    }
    let bytes = tok.as_bytes();
    if bytes.len() % 2 != 0 {
        return Err("odd-length hex string");
    }
    let mut out = Vec::with_capacity(bytes.len() / 2);
    for pair in bytes.chunks_exact(2) {
        let hi = hex_val(pair[0])?;
        let lo = hex_val(pair[1])?;
        out.push((hi << 4) | lo);
    }
    Ok(out)
}

fn encode_hex_token(data: &[u8]) -> String {
    if data.is_empty() {
        return "-".to_owned();
    }
    const LUT: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(data.len() * 2);
    for &b in data {
        out.push(LUT[(b >> 4) as usize] as char);
        out.push(LUT[(b & 0x0f) as usize] as char);
    }
    out
}

fn parse_u32(tok: Option<&str>) -> Result<u32, &'static str> {
    tok.ok_or("missing u32 argument")?
        .parse::<u32>()
        .map_err(|_| "invalid u32")
}

fn parse_bool(tok: Option<&str>) -> Result<bool, &'static str> {
    match tok.ok_or("missing bool argument")? {
        "0" => Ok(false),
        "1" => Ok(true),
        _ => Err("invalid bool (expected 0 or 1)"),
    }
}

fn write_metrics_json<W: Write>(out: &mut W, m: Metrics) -> io::Result<()> {
    writeln!(
        out,
        "SUMMARY {{\"power\":{},\"scheduler\":{},\"interrupts\":{},\"min_sp\":{},\"host_queue\":{},\"panel_queue\":{},\"errors\":{},\"error_sp\":{},\"overruns\":{},\"poll_gap\":{},\"release_wait\":{},\"kicks\":{},\"wdt_gap\":{},\"wdt_faults\":{},\"ms\":{},\"pc\":{},\"loops\":{},\"to_host\":{},\"to_panel\":{},\"p17_seen\":{},\"p16\":{},\"p16_changed\":{},\"pending_at_tail\":{}}}",
        m.power,
        m.scheduler,
        m.interrupts,
        m.min_sp,
        m.host_queue,
        m.panel_queue,
        m.errors,
        m.error_sp,
        m.overruns,
        m.poll_gap,
        m.release_wait,
        m.kicks,
        m.wdt_gap,
        m.wdt_faults,
        m.ms,
        m.pc,
        m.loops,
        m.to_host,
        m.to_panel,
        m.p17_seen,
        m.p16,
        m.p16_changed,
        m.pending_at_tail,
    )
}

fn main() -> io::Result<()> {
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut reader = BufReader::new(stdin.lock());
    let mut writer = BufWriter::new(stdout.lock());
    let mut state: Option<WireState> = None;
    let mut line = String::new();

    loop {
        line.clear();
        if reader.read_line(&mut line)? == 0 {
            break;
        }
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let mut parts = trimmed.split_ascii_whitespace();
        let Some(cmd) = parts.next() else {
            continue;
        };
        match cmd {
            "BOOT" => {
                let main_tok = match parts.next() {
                    Some(t) => t,
                    None => {
                        writeln!(writer, "ERR missing main_hex")?;
                        writer.flush()?;
                        continue;
                    }
                };
                let peer_tok = match parts.next() {
                    Some(t) => t,
                    None => {
                        writeln!(writer, "ERR missing peer_hex")?;
                        writer.flush()?;
                        continue;
                    }
                };
                match (decode_hex_token(main_tok), decode_hex_token(peer_tok)) {
                    (Ok(main_bytes), Ok(peer_bytes)) => match WireState::boot(&main_bytes, &peer_bytes) {
                        Ok(booted) => {
                            state = Some(booted);
                            writeln!(writer, "OK 0")?;
                        }
                        Err(rc) => {
                            writeln!(writer, "OK {rc}")?;
                        }
                    },
                    (Err(e), _) | (_, Err(e)) => {
                        writeln!(writer, "ERR {e}")?;
                    }
                }
            }
            "RESTART" => {
                match (
                    parse_bool(parts.next()),
                    parse_u32(parts.next()),
                    parse_u32(parts.next()),
                ) {
                    (Ok(relay), Ok(speed), Ok(noise)) => {
                        if let Some(s) = state.as_mut() {
                            s.restart(relay, speed, noise);
                        }
                        writeln!(writer, "OK")?;
                    }
                    (Err(e), _, _) | (_, Err(e), _) | (_, _, Err(e)) => {
                        writeln!(writer, "ERR {e}")?;
                    }
                }
            }
            "SET_P17" => match parse_bool(parts.next()) {
                Ok(high) => {
                    if let Some(s) = state.as_mut() {
                        s.set_p17(high);
                    }
                    writeln!(writer, "OK")?;
                }
                Err(e) => writeln!(writer, "ERR {e}")?,
            },
            "HOLD" => match (parse_u32(parts.next()), parse_bool(parts.next())) {
                (Ok(ticks), Ok(pressed)) => {
                    let rc = match state.as_mut() {
                        Some(s) => s.hold(ticks, pressed),
                        None => -1,
                    };
                    writeln!(writer, "OK {rc}")?;
                }
                (Err(e), _) | (_, Err(e)) => writeln!(writer, "ERR {e}")?,
            },
            "WIRE" => {
                let parsed = (
                    parse_bool(parts.next()),
                    parse_u32(parts.next()),
                    parse_u32(parts.next()),
                    parse_u32(parts.next()),
                    parse_u32(parts.next()),
                    parts.next().ok_or("missing src_hex").and_then(decode_hex_token),
                );
                match parsed {
                    (Ok(from_host), Ok(spacing), Ok(jitter), Ok(lead), Ok(fault), Ok(src)) => {
                        match state.as_mut() {
                            Some(s) => match s.wire(&src, from_host, spacing, jitter, lead, fault) {
                                Ok(dst) => {
                                    writeln!(writer, "WIRE {} {}", dst.len(), encode_hex_token(&dst))?;
                                }
                                Err(rc) => {
                                    writeln!(writer, "WIRE {rc} -")?;
                                }
                            },
                            None => {
                                writeln!(writer, "WIRE -1 -")?;
                            }
                        }
                    }
                    (Err(e), _, _, _, _, _)
                    | (_, Err(e), _, _, _, _)
                    | (_, _, Err(e), _, _, _)
                    | (_, _, _, Err(e), _, _)
                    | (_, _, _, _, Err(e), _)
                    | (_, _, _, _, _, Err(e)) => {
                        writeln!(writer, "ERR {e}")?;
                    }
                }
            }
            "SUMMARY" => {
                let m = match state.as_mut() {
                    Some(s) => s.summary(),
                    None => Metrics::default(),
                };
                write_metrics_json(&mut writer, m)?;
            }
            "QUIT" => {
                writeln!(writer, "OK")?;
                writer.flush()?;
                break;
            }
            _ => {
                writeln!(writer, "ERR unknown command {cmd}")?;
            }
        }
        writer.flush()?;
    }
    Ok(())
}
