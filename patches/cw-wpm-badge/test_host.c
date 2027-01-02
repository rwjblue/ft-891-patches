/* Clean-room host behavioral model for patches/cw-wpm-badge (Menu 19-33). */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#define CWB_FRAM_MAGIC 0xa6u
#define CWB_RAM_MAGIC  0x4357u

typedef struct {
    uint16_t ram_magic;
    uint8_t enabled;
    uint8_t fram[2];
    uint8_t synth_rx_mode_id;
    uint8_t cw_key_speed_wpm;
} CwWpmBadgeModel;

typedef struct {
    uint32_t er0;
    uint32_t er1;
    uint32_t er2;
} BadgeResult;

static void cwb_ensure_loaded(CwWpmBadgeModel *m) {
    if (m->ram_magic == CWB_RAM_MAGIC) return;
    if (m->fram[0] == CWB_FRAM_MAGIC && m->fram[1] < 2u) {
        m->enabled = m->fram[1];
    } else {
        m->enabled = 1u;
    }
    m->ram_magic = CWB_RAM_MAGIC;
}

static uint8_t cwb_menu_ops(CwWpmBadgeModel *m, uint8_t op, uint8_t val) {
    cwb_ensure_loaded(m);
    if (op == 0u) return m->enabled;
    if (op == 1u) {
        m->enabled = val ? 1u : 0u;
        return m->enabled;
    }
    if (op == 2u) {
        m->fram[0] = CWB_FRAM_MAGIC;
        m->fram[1] = m->enabled;
        return m->enabled;
    }
    return 0u;
}

static BadgeResult cwb_badge(CwWpmBadgeModel *m) {
    BadgeResult out = {0u, 0u, 0u};
    cwb_ensure_loaded(m);
    if (!m->enabled) return out;
    if ((m->synth_rx_mode_id & 0x0eu) != 2u) return out;
    uint8_t wpm = m->cw_key_speed_wpm;
    if (wpm < 4u || wpm > 60u) return out;
    out.er0 = 0x8057504du; /* 0x80 "WPM" */
    if (wpm < 10u) {
        out.er1 = 0x80203020u | ((uint32_t)wpm << 8);
    } else {
        uint8_t tens = (uint8_t)(wpm / 10u);
        uint8_t ones = (uint8_t)(wpm % 10u);
        out.er1 = 0xa0303020u | ((uint32_t)tens << 16) | ((uint32_t)ones << 8);
    }
    out.er2 = 0u;
    return out;
}

int main(void) {
    CwWpmBadgeModel m = {
        .fram = {0xffu, 0xffu},
        .synth_rx_mode_id = 2u,
        .cw_key_speed_wpm = 20u,
    };

    /* Fresh FRAM defaults ON in CW (2) and CW-R (3). */
    BadgeResult r = cwb_badge(&m);
    assert(r.er0 == 0x8057504du);
    assert(r.er1 == 0xa0323020u);
    assert(r.er2 == 0u);

    m.synth_rx_mode_id = 3u;
    m.cw_key_speed_wpm = 4u;
    r = cwb_badge(&m);
    assert(r.er0 == 0x8057504du);
    assert(r.er1 == 0x80203420u);

    m.cw_key_speed_wpm = 60u;
    r = cwb_badge(&m);
    assert(r.er1 == 0xa0363020u);

    /* Out-of-range WPM withdraws cleanly. */
    m.cw_key_speed_wpm = 3u;
    assert(cwb_badge(&m).er0 == 0u);
    m.cw_key_speed_wpm = 61u;
    assert(cwb_badge(&m).er0 == 0u);
    m.cw_key_speed_wpm = 20u;

    /* Hidden on all non-CW modes. */
    const uint8_t non_cw[] = {0u, 1u, 4u, 5u, 6u, 7u, 8u, 9u};
    for (size_t i = 0; i < sizeof(non_cw); i++) {
        m.synth_rx_mode_id = non_cw[i];
        assert(cwb_badge(&m).er0 == 0u);
    }

    /* Menu 19-33 OFF hides badge and persists across cold boot. */
    m.synth_rx_mode_id = 2u;
    assert(cwb_menu_ops(&m, 1u, 0u) == 0u);
    assert(cwb_menu_ops(&m, 2u, 0u) == 0u);
    assert(cwb_badge(&m).er0 == 0u);

    m.ram_magic = 0u;
    m.enabled = 1u;
    assert(cwb_badge(&m).er0 == 0u);
    assert(m.enabled == 0u);

    /* Corrupt FRAM falls back to ON. */
    m.ram_magic = 0u;
    m.fram[1] = 2u;
    assert(cwb_badge(&m).er0 == 0x8057504du);
    assert(m.enabled == 1u);

    puts("cw-wpm-badge host tests passed");
    return 0;
}
