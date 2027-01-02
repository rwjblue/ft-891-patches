//! Exercise the RX decoder detector through real McASP0 DMA input, AF processing,
//! and UART0 on `ft891_sim_core::DspBoard`. The host plays the role of MAIN; it
//! does not read decisions out of L2 RAM during full-board receive runs.

use std::env;
use std::fs;
use std::process::ExitCode;

use ft891_sim_core::c674x::{C674xStatus, reg_a, reg_b};
use ft891_sim_core::dsp_board::{
    DSP_AUDIO_SAMPLE_RATE, DSP_FRAME4MS_BUDGET_CYCLES, DSP_L2_BASE, DspAudioHandler, DspBoard,
    DspGuardTrip,
};

const RX_CW: u32 = 1;
const RX_RTTY: u32 = 2;

const QUIET: i32 = 0;
const MARK: i32 = 2;
const SPACE: i32 = 3;

const DETECTOR_ENTRY: u32 = 0x1183_7000;
const CONTOUR_ENTRY: u32 = 0x1181_1e8c;

unsafe extern "C" {
    fn rx_dec_reset(mode: u32, wpm: u32);
    fn rx_dec_poll(history: u8, sequence: u8);
    fn rx_dec_synced() -> u8;
    fn rx_dec_sequence() -> u8;
    fn rx_dec_line(out: *mut u8);
}

struct SignalGen {
    mode: u32,
    index: u32,
    phase: f64,
}

impl DspAudioHandler for SignalGen {
    fn has_rx(&self) -> bool {
        true
    }

    fn read_rx_frame(&mut self) -> (i32, i32) {
        let ms = self.index / 96;
        self.index += 1;
        if ms < 60 {
            return (0, 0);
        }
        let t = ms - 60;
        let hz = if self.mode == RX_CW {
            // A (.-) at 20 WPM. 23.2 kHz IF gives 700 Hz at the AF tap.
            if t >= 300 || (60..120).contains(&t) {
                return (0, 0);
            }
            23_200.0
        } else {
            // RY, LSB first, 22 ms bits and 1.5 stop bits.
            const CODES: [u32; 2] = [10, 21];
            let mut mark = true;
            if (66..396).contains(&t) {
                let frame = ((t - 66) / 165) as usize;
                let bit = ((t - 66) % 165) / 22;
                mark = bit >= 6 || (bit > 0 && (CODES[frame] & (1u32 << (bit - 1))) != 0);
            }
            if mark { 24_625.0 } else { 24_795.0 }
        };
        self.phase += 6.283_185_307_179_586 * hz / f64::from(DSP_AUDIO_SAMPLE_RATE);
        let if_in = (30_000.0 * self.phase.sin()) as i32;
        (if_in, 0)
    }
}

fn add_cmd(b: &mut DspBoard, op: u8, value: u8) {
    if op == 0xf0 {
        assert!(b.add_uart_cmd("setup", &[op], 2));
    } else {
        assert!(b.add_uart_cmd("setup", &[op, value, 0], 1));
    }
}

fn run_board(b: &mut DspBoard, mode: u32, patched: bool) -> u64 {
    unsafe { rx_dec_reset(mode, 20) };
    b.set_rx_unmuted(true);
    b.set_audio_handler(Some(Box::new(SignalGen {
        mode,
        index: 0,
        phase: 0.0,
    })));
    b.set_dvs_flash_guard(true);
    b.state.timer2_prescale = 100;
    add_cmd(b, 0xf0, 0);
    add_cmd(b, 0x31, if mode == RX_CW { 2 } else { 8 });
    add_cmd(b, 0x42, 70);
    add_cmd(b, if mode == RX_CW { 0x34 } else { 0x35 }, 14);
    b.state.max_cycles = 20_000_000;
    b.state.target_min_int5 = 96;
    assert_eq!(b.run(), C674xStatus::Ok);
    assert!(b.target_reached());
    assert_eq!(b.state.uart_cmds[0].reply[0], 5);
    assert_eq!(b.state.uart_cmds[0].reply[1], 2);
    for i in 1..4 {
        assert_eq!(b.state.uart_cmds[i].reply[0], 6);
    }
    // The 0x2e entry in the stock 16-bit command write mask is clear.
    assert_eq!(b.read_l2(0x1183_2168), 0);
    assert_eq!(b.read_l2(0x1183_2169), 0);
    while b.uart_pop_tx().is_some() {} // startup and ACKs

    for _ in 0..64 {
        b.uart_push_rx(0xae);
        assert_eq!(
            b.step_cycles(2 * DSP_FRAME4MS_BUDGET_CYCLES),
            C674xStatus::Ok
        );
        let history = b.uart_pop_tx().expect("expected history byte");
        let seq = b.uart_pop_tx().expect("expected sequence byte");
        assert!(b.uart_pop_tx().is_none(), "unexpected extra UART byte");
        assert!(history != 0x06 && history != 0x15 && history != 0xc7);
        let synced = unsafe { rx_dec_synced() } != 0;
        let prev_seq = unsafe { rx_dec_sequence() };
        if patched && synced {
            // The foreground loop can service a poll on either side of a frame.
            let advance = seq.wrapping_sub(prev_seq);
            assert!(advance > 0 && advance <= 4, "advance={advance}");
        }
        if !patched {
            assert_eq!(seq, 0);
            assert_eq!(history, 0);
        }
        unsafe { rx_dec_poll(history, seq) };
    }

    // Compare audio over the same number of DMA blocks, not a cycle slice
    // that can end on opposite sides of an INT5 interrupt.
    b.state.target_min_int5 = 1700;
    b.state.max_cycles = b.cpu.cycle + 20_000_000;
    assert_eq!(b.run(), C674xStatus::Ok);
    assert!(b.target_reached());
    b.finalize_profile();
    assert_eq!(b.state.audio_frame_overruns, 0);
    assert_eq!(b.state.profile.int5_overruns, 0);
    assert_eq!(b.state.profile.frame4ms_overruns, 0);
    assert_eq!(b.state.emifa_writes, 0);
    assert_eq!(b.state.emifa_sbl_faults, 0);
    assert_eq!(b.state.dvs_guard_trip, DspGuardTrip::None);
    assert_eq!(b.state.dvs_state_unexpected_writes, 0);

    let mut line = [0u8; 15];
    unsafe { rx_dec_line(line.as_mut_ptr()) };
    let expected: &[u8; 15] = if !patched {
        b"               "
    } else if mode == RX_CW {
        b"              A"
    } else {
        b"             RY"
    };
    assert_eq!(
        &line,
        expected,
        "decoded line {:?} != expected {:?}",
        String::from_utf8_lossy(&line),
        String::from_utf8_lossy(expected)
    );
    assert_eq!(b.state.tx_audio_blocks, 1701);
    b.state.tx_audio_checksum
}

fn run_frame(
    b: &mut DspBoard,
    mode: u8,
    pitch: u8,
    tx: u8,
    tone: u32,
    amplitude: f64,
    expected: i32,
) {
    let af: u32 = 0x1183_8000;
    let mut sample_bytes = [0u8; 48 * 4];
    for i in 0..48usize {
        let s = (amplitude * (0.7 + 6.283_185_307_179_586 * f64::from(tone) * (i as f64) / 12_000.0).sin()) as f32;
        sample_bytes[i * 4..i * 4 + 4].copy_from_slice(&s.to_le_bytes());
    }
    b.reset();
    let af_off = (af - DSP_L2_BASE) as usize;
    {
        let l2 = b.l2_ram_mut();
        l2[af_off..af_off + sample_bytes.len()].copy_from_slice(&sample_bytes);
        l2[0x3206e] = mode;
        l2[0x3206f] = 0;
        l2[0x32090] = pitch;
        l2[0x32091] = 0;
        l2[0x25c86] = tx;
        l2[0x25c87] = 0;
        l2[0x32050] = 0x5a; // Do not borrow stock zero-beat status.
        l2[0x32051] = 0xa5;
        l2[0x32068] = 0xaa;
        l2[0x32069] = 0xff;
    }
    b.cpu.gpr[usize::from(reg_a(4))] = af;
    b.cpu.gpr[usize::from(reg_b(3))] = 0x1180_92a4;
    for i in 10u32..=15 {
        b.cpu.gpr[reg_a(i) as usize] = i;
        b.cpu.gpr[reg_b(i) as usize] = i + 42;
    }
    b.cpu.pc = DETECTOR_ENTRY;
    b.state.stop_on_breakpoint = true;
    b.state.breakpoint_pc = CONTOUR_ENTRY;
    b.state.max_cycles = 1500;
    assert_eq!(b.run(), C674xStatus::Ok);
    assert_eq!(b.cpu.pc, CONTOUR_ENTRY);
    assert_eq!(b.cpu.gpr[usize::from(reg_a(4))], af);
    assert_eq!(b.cpu.gpr[usize::from(reg_b(3))], 0x1180_92a4);
    for i in 10u32..=15 {
        assert_eq!(b.cpu.gpr[reg_a(i) as usize], i);
        assert_eq!(b.cpu.gpr[reg_b(i) as usize], i + 42);
    }
    let l2 = b.l2_ram();
    assert_eq!(&l2[af_off..af_off + sample_bytes.len()], &sample_bytes);
    assert_eq!(l2[0x32050], 0x5a);
    assert_eq!(l2[0x32051], 0xa5);
    let want = if expected < 0 { 0u8 } else { (0xa8 + expected) as u8 };
    assert_eq!(l2[0x32068], want);
    assert_eq!(l2[0x32069], 0);
}

fn check_detector(b: &mut DspBoard) {
    for pitch in 30u8..=105 {
        run_frame(b, 2, pitch, 0, 10 * u32::from(pitch), 0.02, MARK);
        run_frame(b, 7, pitch, 0, 10 * u32::from(pitch), 0.2, MARK);
    }
    run_frame(b, 2, 70, 0, 700, 0.0, QUIET);
    run_frame(b, 2, 70, 0, 700, 0.0001, QUIET);
    run_frame(b, 2, 70, 0, 725, 0.1, MARK);
    run_frame(b, 2, 70, 0, 950, 0.5, QUIET);
    run_frame(b, 2, 29, 0, 290, 0.1, -1);
    run_frame(b, 7, 106, 0, 1060, 0.1, -1);
    run_frame(b, 2, 70, 1, 700, 0.1, -1);
    run_frame(b, 1, 70, 0, 700, 0.1, -1);
    for mode in [3u8, 8u8] {
        run_frame(b, mode, 70, 0, 2125, 0.1, MARK);
        run_frame(b, mode, 70, 0, 2295, 0.1, SPACE);
        run_frame(b, mode, 70, 0, 700, 0.1, QUIET);
        run_frame(b, mode, 70, 1, 2295, 0.1, -1);
    }
}

fn simulate(path: &str, mode: u32, patched: bool) -> u64 {
    let dat = fs::read(path).expect("read DSP .dat image");
    let mut b = DspBoard::new_boxed();
    let entry = b.load_dat(&dat).expect("valid DSP .dat image");
    b.cpu.pc = entry;
    let checksum = run_board(&mut b, mode, patched);
    if patched && mode == RX_CW {
        check_detector(&mut b);
    }
    checksum
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().collect();
    assert_eq!(args.len(), 3, "usage: probe <stock.dat> <probe.dat>");
    for mode in [RX_CW, RX_RTTY] {
        let stock = simulate(&args[1], mode, false);
        let patched = simulate(&args[2], mode, true);
        assert_eq!(stock, patched, "tx_audio_checksum drift for mode={mode}");
    }
    ExitCode::SUCCESS
}
