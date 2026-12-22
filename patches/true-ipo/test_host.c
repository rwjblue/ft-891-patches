/* Host C99 reference-model unit tests for patches/true-ipo.
 *
 * Models MAIN 01-10 rf_frontend_gpio_update (0x0280dc)'s (PD6, PD7) truth table,
 * the 2-byte in-place bset -> bclr opcode transform at 0x028120 / 0x028128,
 * the 2-bit synth_change_flags (0xff2014 bits 1..0) cache, and the PM2
 * (io_pmdr bit 2) + band_change_pulse_timer (0xff23d3 = 14) blanking pulse.
 */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>

typedef struct {
    uint8_t io_pddr;                 /* 0xffff5c */
    uint8_t synth_change_flags;      /* 0xff2014 (bits 1..0 cache PD6..PD7) */
    uint8_t io_pmdr;                 /* 0xffee51 (bit 2 = PM2 blanking pulse) */
    uint8_t band_change_pulse_timer; /* 0xff23d3 (reloaded to 14 on change) */
} frontend_gpio_state_t;

/* Stock MAIN 01-10 (ATT, IPO) -> (PD6, PD7) in bits 7..6 of io_pddr:
 *   att = 0xff2074 bit 0 (0=OFF, 1=ON)
 *   amp = 0xff2076 bit 1 (1=IPO OFF / AMP ON, 0=IPO ON / AMP OFF)
 */
static uint8_t stock_pd67(uint8_t att, uint8_t amp) {
    if (!att && !amp) {
        return 0xc0u; /* Stock IPO-only: PD6=1, PD7=1 */
    }
    if (!att && amp) {
        return 0x80u; /* Normal RX: PD6=0, PD7=1 */
    }
    if (att && !amp) {
        return 0x40u; /* ATT + IPO: PD6=1, PD7=0 */
    }
    return 0xc0u; /* ATT-only: PD6=1, PD7=1 */
}

/* Patched true-ipo (ATT, IPO) -> (PD6, PD7) in bits 7..6 of io_pddr. */
static uint8_t true_ipo_pd67(uint8_t att, uint8_t amp) {
    if (!att && !amp) {
        return 0x00u; /* True IPO: PD6=0, PD7=0 */
    }
    if (!att && amp) {
        return 0x80u; /* Normal RX: PD6=0, PD7=1 */
    }
    if (att && !amp) {
        return 0x40u; /* ATT + IPO: PD6=1, PD7=0 */
    }
    return 0xc0u; /* ATT-only: PD6=1, PD7=1 */
}

/* Execute the Port D PD6/PD7 update + cache/PM2/timer sequence from 0x0280dc. */
static int apply_frontend_update(
    frontend_gpio_state_t *st,
    uint8_t att,
    uint8_t amp,
    int use_true_ipo
) {
    uint8_t pd67 = use_true_ipo ? true_ipo_pd67(att, amp) : stock_pd67(att, amp);
    st->io_pddr = (uint8_t)((st->io_pddr & 0x3fu) | pd67);

    uint8_t new_cache = (uint8_t)(((st->io_pddr >> 5) & 0x02u) | ((st->io_pddr >> 7) & 0x01u));
    uint8_t old_cache = (uint8_t)(st->synth_change_flags & 0x03u);

    if (new_cache != old_cache) {
        st->synth_change_flags = (uint8_t)((st->synth_change_flags & 0xfcu) | new_cache);
        st->io_pmdr |= 0x04u;
        st->band_change_pulse_timer = 14u;
        return 1;
    }
    return 0;
}

static void test_opcode_patch_bytes(void) {
    /* H8SX 8-byte absolute-32 bit ops on io_pddr (0x00ffff5c):
     *   bset #imm, @0x00ffff5c:32 -> 6a 38 00 ff ff 5c 70 <imm<<4>
     *   bclr #imm, @0x00ffff5c:32 -> 6a 38 00 ff ff 5c 72 <imm<<4>
     * At 0x02811a (PD6) and 0x028122 (PD7), sub-opcode bytes live at +6 (0x028120)
     * and +14 (0x028128). Changing 0x70 -> 0x72 flips bset to bclr in place.
     */
    uint8_t branch[16] = {
        0x6au, 0x38u, 0x00u, 0xffu, 0xffu, 0x5cu, 0x70u, 0x60u,
        0x6au, 0x38u, 0x00u, 0xffu, 0xffu, 0x5cu, 0x70u, 0x70u,
    };
    const uint32_t base = 0x02811au;
    assert(base + 6u == 0x028120u);
    assert(base + 14u == 0x028128u);
    assert(branch[6] == 0x70u);
    assert(branch[14] == 0x70u);

    branch[6] = 0x72u;
    branch[14] = 0x72u;

    assert(branch[6] == 0x72u && branch[7] == 0x60u);  /* bclr #6 */
    assert(branch[14] == 0x72u && branch[15] == 0x70u); /* bclr #7 */
}

static void test_truth_tables(void) {
    /* (att, amp) -> expected stock, expected true-ipo */
    const struct {
        uint8_t att;
        uint8_t amp;
        uint8_t stock_pd;
        uint8_t patched_pd;
        uint8_t patched_cache;
    } cases[4] = {
        {0u, 1u, 0x80u, 0x80u, 1u}, /* ATT OFF, IPO OFF (Normal RX) */
        {0u, 0u, 0xc0u, 0x00u, 0u}, /* ATT OFF, IPO ON  (True IPO)  */
        {1u, 1u, 0xc0u, 0xc0u, 3u}, /* ATT ON,  IPO OFF (ATT only)  */
        {1u, 0u, 0x40u, 0x40u, 2u}, /* ATT ON,  IPO ON  (ATT + IPO) */
    };

    for (size_t i = 0; i < 4u; i++) {
        assert(stock_pd67(cases[i].att, cases[i].amp) == cases[i].stock_pd);
        assert(true_ipo_pd67(cases[i].att, cases[i].amp) == cases[i].patched_pd);
        assert(stock_pd67(cases[i].att, cases[i].amp) != 0x00u);
    }

    /* Verify all 4 patched outputs and cache values are distinct (bijection). */
    uint8_t seen_pd = 0u;
    uint8_t seen_cache = 0u;
    for (size_t i = 0; i < 4u; i++) {
        seen_pd |= (uint8_t)(1u << (cases[i].patched_pd >> 6));
        seen_cache |= (uint8_t)(1u << cases[i].patched_cache);
    }
    assert(seen_pd == 0x0fu);
    assert(seen_cache == 0x0fu);
}

static void test_all_4x4_transitions_and_preservation(void) {
    const uint8_t states[4][2] = {
        {0u, 1u}, /* 0: Normal RX */
        {0u, 0u}, /* 1: IPO only  */
        {1u, 1u}, /* 2: ATT only  */
        {1u, 0u}, /* 3: ATT + IPO */
    };

    /* True IPO: every off-diagonal transition (12/16) pulses PM2 + timer=14;
     * every self-transition (4/16) leaves PM2 and timer untouched. */
    for (size_t src = 0; src < 4u; src++) {
        for (size_t dst = 0; dst < 4u; dst++) {
            frontend_gpio_state_t st = {
                .io_pddr = 0x2au,            /* non-zero lower bits 5..0 */
                .synth_change_flags = 0xa8u, /* non-zero upper bits 7..2 */
                .io_pmdr = 0x51u,            /* bit 2 clear, other bits set */
                .band_change_pulse_timer = 0u,
            };

            /* Seed source state */
            apply_frontend_update(&st, states[src][0], states[src][1], 1);
            st.io_pmdr = 0x51u;
            st.band_change_pulse_timer = 0u;

            int pulsed = apply_frontend_update(&st, states[dst][0], states[dst][1], 1);
            int expect_pulse = (src != dst) ? 1 : 0;
            assert(pulsed == expect_pulse);
            assert((st.io_pddr & 0x3fu) == 0x2au);
            assert((st.io_pddr & 0xc0u) == true_ipo_pd67(states[dst][0], states[dst][1]));
            assert((st.synth_change_flags & 0xfcu) == 0xa8u);
            assert(st.io_pmdr == (uint8_t)(0x51u | (expect_pulse ? 0x04u : 0x00u)));
            assert(st.band_change_pulse_timer == (uint8_t)(expect_pulse ? 14u : 0u));
        }
    }

    /* Stock contrast: IPO-only (1) <-> ATT-only (2) never pulses PM2. */
    frontend_gpio_state_t stock = {
        .io_pddr = 0x15u,
        .synth_change_flags = 0x90u,
        .io_pmdr = 0x20u,
        .band_change_pulse_timer = 0u,
    };
    apply_frontend_update(&stock, 0u, 0u, 0); /* IPO-only -> 0xc0 */
    stock.io_pmdr = 0x20u;
    stock.band_change_pulse_timer = 0u;
    assert(apply_frontend_update(&stock, 1u, 1u, 0) == 0); /* ATT-only -> still 0xc0 */
    assert(stock.io_pmdr == 0x20u);
    assert(stock.band_change_pulse_timer == 0u);
}

int main(void) {
    test_opcode_patch_bytes();
    test_truth_tables();
    test_all_4x4_transitions_and_preservation();
    puts("true-ipo host tests: PASS");
    return 0;
}
