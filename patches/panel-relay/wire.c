/* Test only. Reuse the study's boot checkpoint, SCI register semantics,
 * timer and watchdog internals without its queued RX / instant TX pump. */
#include "ft891_board.c"
#include "panel_bridge_timing.c"

static struct ft891_mcu *const m = &board.main_mcu;
static struct h8sx_cpu *const cpu = &board.main_mcu.cpu;
static unsigned tick, phase, budget, seed, last_poll;
static int patched;

struct metrics {
    unsigned power, scheduler, interrupts, min_sp, host_queue, panel_queue;
    unsigned errors, error_sp, overruns, poll_gap, release_wait;
    unsigned kicks, wdt_gap, wdt_faults, ms, pc, loops;
    unsigned to_host, to_panel, p17_seen, p16, p16_changed, pending_at_tail;
};
static struct metrics stats;

/* Test inputs only. The board normally holds PORT1 bit 7 low. Observe
 * bit 6 in the direction and data registers, not a USB modem signal. */
static unsigned p17;

static uint8_t read_port(void *ctx, uint32_t addr)
{
    uint8_t value = main_read8(ctx, addr);
    if (addr == IO_PORT1) {
        stats.p17_seen |= p17 ? 2u : 1u;
        return (value & 0x7fu) | p17;
    }
    return value;
}

void set_p17(int high)
{
    p17 = high ? 0x80u : 0;
    cpu->bus.read8 = read_port;
}

static unsigned p16_state(void)
{
    unsigned direction = m->io[0xfffb80u - FT891_IO_BASE];
    unsigned latch = m->io[0xffff50u - FT891_IO_BASE];
    return ((direction & 0x40u) >> 5) | ((latch & 0x40u) >> 6);
}

void restart(int relay, unsigned speed, unsigned noise)
{
    board = ready;
    patched = relay;
    budget = speed;
    seed = noise;
    tick = phase = last_poll = 0;
    stats = (struct metrics){.min_sp = 0xffffff, .p16 = p16_state()};
    m->wdt.kick_count = m->wdt.max_gap_ms = 0;
}

struct metrics summary(void)
{
    stats.kicks = m->wdt.kick_count;
    stats.wdt_gap = m->wdt.max_gap_ms;
    stats.wdt_faults = m->wdt.overflow_count;
    stats.ms = board.sim_ms - ready.sim_ms;
    stats.pc = cpu->pc;
    stats.to_host = board.main_sci4.tx_total;
    stats.to_panel = board.main_sci5.tx_total;
    return stats;
}

static unsigned noise_sample(void)
{
    seed = 1664525u * seed + 1013904223u;
    return seed >> 8;
}

static int advance(unsigned steps)
{
    /* One tick = 1/16 bit at 19200 baud = 360 fifths of a P-clock. */
    phase += 360;
    int ms = phase >= 110592;
    wdt_begin_slice(m, steps ? steps : 1, 360);
    if (ms) {
        phase -= 110592;
        board.sim_ms++;
        latch_1ms_timers(&board, 0u, 1u);
        board.panel_tpu3_pending = 0;
    }
    if (board.main_tpu0_pending &&
        h8sx_irq(cpu, VEC_TGI0A, mcu_irq_prio(m, IPR_OFF_TPU0, 4u))) {
        board.main_tpu0_pending = 0;
        stats.interrupts++;
    }
    for (unsigned i = 0; i < steps; i++) {
        unsigned pc = cpu->pc, sp = cpu->er[7];
        if (sp < stats.min_sp) stats.min_sp = sp;
        if (pc == 0xfc2) {
            stats.power++;
            if (tick - last_poll > stats.poll_gap) stats.poll_gap = tick - last_poll;
            last_poll = tick;
        } else if (pc == 0x2c7bc) {
            stats.scheduler++;
        } else if (pc == 0x263e8) {
            stats.errors++;
            stats.error_sp = sp;
        } else if (pc == 0x1300) {
            stats.release_wait++;
        } else if (pc == (patched ? 0x4800au : 0x26330u)) {
            stats.loops++;
            if (sp != (patched ? 0xffbdf8u : 0xffbffcu)) return -1;
            if (patched) {
                const uint8_t *p = m->ram + (sp - FT891_RAM_BASE);
                unsigned host = (p[0] - p[1]) & 255;
                unsigned panel = (p[2] - p[3]) & 255;
                if (host > stats.host_queue) stats.host_queue = host;
                if (panel > stats.panel_queue) stats.panel_queue = panel;
            }
        }
        if (h8sx_step(cpu) != H8SX_OK) return -2;
        if (cpu->bus.read8 == read_port && p16_state() != stats.p16)
            stats.p16_changed = 1;
    }
    if (wdt_end_slice(m, ms)) return -3;
    tick++;
    return 0;
}

int hold(unsigned ticks, int pressed)
{
    ft891_board_set_key(&board, FT891_KEY_POWER, pressed);
    while (ticks--) {
        int rc = advance(budget);
        if (rc) return rc;
    }
    return 0;
}

/* One half-duplex burst. Keep CPU, UART, RAM and clock state across calls.
 * Wait through the last stop bit before switching directions. Fault 1 keeps
 * TDRE low, 2 denies CPU service across two arrivals, 0x08/10/20 set SSR. */
int wire(const uint8_t *src, unsigned n, uint8_t *dst, int from_host,
         unsigned spacing, unsigned jitter, unsigned lead, unsigned fault)
{
    struct ft891_sci *in = from_host ? &board.main_sci4 : &board.main_sci5;
    struct ft891_sci *out = from_host ? &board.main_sci5 : &board.main_sci4;
    unsigned due = spacing, arrived = 0, sent = 0, end = 0, blackout = 0;
    if (fault == 1) out->ssr &= ~TDRE;
    for (unsigned t = 0; t < (n + 12) * (spacing + jitter + 176); t++) {
        if (arrived < n && t == due) {
            if (arrived == 4) {
                in->ssr |= fault & 0x38;
                if (fault == 2) blackout = spacing + 10;
            }
            if (in->ssr & RDRF) {
                in->ssr |= ORER;
                if (!stats.errors) stats.overruns++;
            } else {
                in->rdr = src[arrived];
                in->ssr |= RDRF;
            }
            arrived++;
            /* At zero lead, sent counts shifter starts. Sample just before
             * this tick's possible start. Interpret only on lossless runs. */
            if (arrived == n) stats.pending_at_tail = arrived - sent;
            due += jitter ? spacing - jitter + noise_sample() % (2 * jitter + 1) : spacing;
        }
        if (out->tx_busy && t + lead >= end) {
            if (out->tx_count != 1 || sent >= n) return -4;
            dst[sent++] = out->tdr;
            out->tx_head = out->tx_tail;
            out->tx_count = out->tx_busy = 0;
            out->ssr |= TDRE;
            end = (t > end ? t : end) + 11 * BIT;
        }
        if (t >= end && !out->tx_busy) out->ssr |= TEND;
        if (in->tx_busy || in->tx_count) return -5;
        unsigned run = jitter ? budget - noise_sample() % (budget / 2 + 1) : budget;
        int rc = advance(blackout ? 0 : run);
        if (rc) return rc;
        if (blackout) blackout--;
        if (sent == n && t >= end && !out->tx_busy) return (int)sent;
        if (stats.errors && t >= end + 1024 && !out->tx_busy) return (int)sent;
    }
    return -6;
}
