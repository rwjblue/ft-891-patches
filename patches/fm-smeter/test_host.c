/* Clean-room host behavioral model for patches/fm-smeter (Menu 19-32). */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#define FMS_FRAM_MAGIC 0xa5u
#define FMS_RAM_MAGIC  0x4653u

typedef struct {
    uint16_t ram_magic;
    uint8_t mode;          /* 0 = STOCK, 1 = DSP */
    uint8_t fram[2];
    uint8_t radio_mode_flags;
    uint8_t synth_rx_mode_id;
} FmSmeterModel;

static void fms_ensure_loaded(FmSmeterModel *m) {
    if (m->ram_magic == FMS_RAM_MAGIC) return;
    if (m->fram[0] == FMS_FRAM_MAGIC && m->fram[1] < 2u) {
        m->mode = m->fram[1];
    } else {
        m->mode = 0u;
    }
    m->ram_magic = FMS_RAM_MAGIC;
}

static uint8_t fms_menu_ops(FmSmeterModel *m, uint8_t op, uint8_t val) {
    fms_ensure_loaded(m);
    if (op == 0u) return m->mode;
    if (op == 1u) {
        m->mode = val ? 1u : 0u;
        return m->mode;
    }
    if (op == 2u) {
        m->fram[0] = FMS_FRAM_MAGIC;
        m->fram[1] = m->mode;
        return m->mode;
    }
    return 0u;
}

/* Returns true when meter_calc_rx_smeter should take the analog FM AN2 path
 * (Z == 1), false when it should take the DSP S-meter path (Z == 0). */
static bool fms_use_analog_fm(FmSmeterModel *m) {
    bool stock_is_fm = (m->synth_rx_mode_id == 5u);
    if (m->radio_mode_flags & 0x80u) return stock_is_fm;
    fms_ensure_loaded(m);
    if (m->mode == 0u) return stock_is_fm;
    return false;
}

int main(void) {
    FmSmeterModel m = { .fram = {0xffu, 0xffu}, .synth_rx_mode_id = 5u };

    /* Erased FRAM defaults to STOCK (0): FM uses analog AN2 path. */
    assert(fms_use_analog_fm(&m) == true);
    assert(fms_menu_ops(&m, 0u, 0u) == 0u);

    /* Non-FM mode always uses DSP path regardless of setting. */
    m.synth_rx_mode_id = 1u; /* USB */
    assert(fms_use_analog_fm(&m) == false);

    /* Enable DSP via SET + COMMIT: FM uses DSP path. */
    m.synth_rx_mode_id = 5u;
    assert(fms_menu_ops(&m, 1u, 1u) == 1u);
    assert(fms_menu_ops(&m, 2u, 0u) == 1u);
    assert(m.fram[0] == FMS_FRAM_MAGIC && m.fram[1] == 1u);
    assert(fms_use_analog_fm(&m) == false);

    /* Service Alignment Mode (bit 7) bypasses DSP override back to stock FM. */
    m.radio_mode_flags = 0x80u;
    assert(fms_use_analog_fm(&m) == true);
    m.radio_mode_flags = 0x00u;
    assert(fms_use_analog_fm(&m) == false);

    /* Cold boot reloads DSP from FRAM; corrupt FRAM falls back to STOCK. */
    m.ram_magic = 0u;
    m.mode = 0u;
    assert(fms_use_analog_fm(&m) == false);
    assert(m.mode == 1u);

    m.ram_magic = 0u;
    m.fram[1] = 2u; /* invalid */
    assert(fms_use_analog_fm(&m) == true);
    assert(m.mode == 0u);

    /* Non-zero SET clamps to 1; 0 returns to STOCK. */
    assert(fms_menu_ops(&m, 1u, 7u) == 1u);
    assert(fms_menu_ops(&m, 1u, 0u) == 0u);

    puts("fm-smeter host tests passed");
    return 0;
}
