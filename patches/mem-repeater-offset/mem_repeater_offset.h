/* Clean-room host model for patches/mem-repeater-offset.
 *
 * Models the MAIN 01-10 per-memory FM repeater offset / odd-split FRAM sidecar
 * table (channels M-01..M-99 -> indices 0..98) and its 20-byte RAM cache.
 */

#ifndef MEM_REPEATER_OFFSET_H
#define MEM_REPEATER_OFFSET_H

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#define MRO_MAX_CHANNELS      99u
#define MRO_FRAM_BASE         0x6c00u
#define MRO_FRAM_HEADER_SIZE  16u
#define MRO_FRAM_SLOTS_BASE   (MRO_FRAM_BASE + MRO_FRAM_HEADER_SIZE)
#define MRO_SLOT_SIZE         8u
#define MRO_FRAM_END          (MRO_FRAM_SLOTS_BASE + MRO_MAX_CHANNELS * MRO_SLOT_SIZE)

#define MRO_HEADER_MAGIC      0x4d524f31u /* "MRO1" */
#define MRO_RAM_MAGIC         0x4d52u     /* "MR" */
#define MRO_SLOT_TAG          0xa5u
#define MRO_SLOT_XOR_SEED     0x5au

#define MRO_FLAG_ODD_SPLIT    0x01u

#define MRO_BAND_OTHER        0u
#define MRO_BAND_10M          1u
#define MRO_BAND_6M           2u

#define MRO_10M_MIN_HZ        28000000u
#define MRO_10M_MAX_HZ        29700000u
#define MRO_6M_MIN_HZ         50000000u
#define MRO_6M_MAX_HZ         54000000u

#define MRO_MODE_FM           5u

/* Stock vfo_rx_option_flags (0xff2073) bits 3..2 encoding:
 *   0x00 -> '-' shift
 *   0x04 -> SIMP (no shift)
 *   0x08 -> '+' shift
 */
#define MRO_SHIFT_MASK        0x0cu
#define MRO_SHIFT_MINUS       0x00u
#define MRO_SHIFT_SIMP        0x04u
#define MRO_SHIFT_PLUS        0x08u

typedef struct {
    uint16_t init_magic;
    uint8_t header_valid;
    uint8_t cached_ch;
    uint8_t cached_valid;
    uint8_t cached_flags;
    uint32_t cached_off_hz;
} mro_ram_cache_t;

typedef struct {
    uint8_t operating_mode;
    uint8_t vfo_rx_option_flags;
    uint32_t freq_hz;
} mro_vfo_t;

typedef struct {
    uint8_t fram[0x8000];
    mro_ram_cache_t cache;

    /* Modeled MAIN RAM state */
    uint8_t band_step_flags;        /* bit 5 = direct-freq validation */
    uint8_t vfo_memory_mode_flags;  /* 0x40 on mask 0x7e = plain memory mode */
    uint8_t vfo_synth_flags;        /* bit 3 = VFO-B loaded into working buffer */
    uint8_t proc_eq_and_split_flags;/* bit 7 = VFO-B active, bit 4 = SPL */
    uint8_t active_mem_ch;          /* 0..130 (0..98 = M-01..M-99) */
    uint8_t repeater_rev_flags;     /* bit 3 = REV, bit 1 = shifted, bit 0 = '+' */
    uint16_t menu_shift_28m_khz;    /* Menu 09-04 */
    uint16_t menu_shift_50m_khz;    /* Menu 09-05 */
    uint32_t synth_work_freq_hz;

    mro_vfo_t working;
    mro_vfo_t vfo_a;
    mro_vfo_t vfo_b;

    /* Counters for test verification */
    uint32_t fram_reads;
    uint32_t fram_writes;
} mro_radio_t;

static inline uint32_t mro_be32_read(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static inline void mro_be32_write(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}

static inline uint8_t mro_classify_band(uint32_t freq_hz) {
    if (freq_hz >= MRO_10M_MIN_HZ && freq_hz <= MRO_10M_MAX_HZ) {
        return MRO_BAND_10M;
    }
    if (freq_hz >= MRO_6M_MIN_HZ && freq_hz <= MRO_6M_MAX_HZ) {
        return MRO_BAND_6M;
    }
    return MRO_BAND_OTHER;
}

static inline uint8_t mro_calc_xor(const uint8_t slot[MRO_SLOT_SIZE]) {
    return (uint8_t)(slot[0] ^ slot[1] ^ slot[4] ^ slot[5] ^ slot[6] ^ slot[7] ^ MRO_SLOT_XOR_SEED);
}

static inline bool mro_is_fm(uint8_t operating_mode) {
    return (operating_mode & 0x0fu) == MRO_MODE_FM;
}

static inline bool mro_is_simp(uint8_t rx_opt) {
    return ((rx_opt & 0x08u) == 0u) && ((rx_opt & 0x04u) != 0u);
}

static inline bool mro_is_plus(uint8_t rx_opt) {
    return (rx_opt & 0x08u) != 0u;
}

static inline void mro_fram_read(mro_radio_t *r, uint16_t addr, uint8_t *dst, uint16_t len) {
    memcpy(dst, &r->fram[addr], len);
    r->fram_reads++;
}

static inline void mro_fram_write(mro_radio_t *r, uint16_t addr, const uint8_t *src, uint16_t len) {
    memcpy(&r->fram[addr], src, len);
    r->fram_writes++;
}

static inline void mro_ensure_init(mro_radio_t *r) {
    if (r->cache.init_magic == MRO_RAM_MAGIC) {
        return;
    }
    uint8_t hdr[4];
    mro_fram_read(r, MRO_FRAM_BASE, hdr, 4);
    r->cache.header_valid = (mro_be32_read(hdr) == MRO_HEADER_MAGIC) ? 1u : 0u;
    r->cache.cached_ch = 0xffu;
    r->cache.cached_valid = 0u;
    r->cache.cached_flags = 0u;
    r->cache.cached_off_hz = 0u;
    r->cache.init_magic = MRO_RAM_MAGIC;
}

static inline void mro_format_if_needed(mro_radio_t *r) {
    uint8_t zeros[MRO_SLOT_SIZE] = {0};
    for (uint16_t ch = 0; ch < MRO_MAX_CHANNELS; ch++) {
        mro_fram_write(r, (uint16_t)(MRO_FRAM_SLOTS_BASE + ch * MRO_SLOT_SIZE), zeros, MRO_SLOT_SIZE);
    }
    mro_fram_write(r, (uint16_t)(MRO_FRAM_BASE + 8u), zeros, 8u);
    uint8_t hdr[8] = {0};
    mro_be32_write(hdr, MRO_HEADER_MAGIC);
    mro_fram_write(r, MRO_FRAM_BASE, hdr, 8u);
    r->cache.header_valid = 1u;
    r->cache.cached_ch = 0xffu;
    r->cache.cached_valid = 0u;
    r->cache.cached_flags = 0u;
    r->cache.cached_off_hz = 0u;
}

static inline bool mro_load_slot(mro_radio_t *r, uint8_t ch, uint32_t *offset_out) {
    *offset_out = 0u;
    if (ch >= MRO_MAX_CHANNELS) {
        return false;
    }
    mro_ensure_init(r);
    if (!r->cache.header_valid) {
        return false;
    }
    if (r->cache.cached_ch == ch) {
        *offset_out = r->cache.cached_off_hz;
        return r->cache.cached_valid != 0u;
    }
    uint8_t slot[MRO_SLOT_SIZE];
    mro_fram_read(r, (uint16_t)(MRO_FRAM_SLOTS_BASE + (uint16_t)ch * MRO_SLOT_SIZE), slot, MRO_SLOT_SIZE);
    uint32_t off = mro_be32_read(&slot[4]);
    bool ok = (slot[0] == MRO_SLOT_TAG) &&
              (off > 0u) &&
              (off <= MRO_6M_MAX_HZ) &&
              (slot[2] == mro_calc_xor(slot));
    r->cache.cached_ch = ch;
    r->cache.cached_valid = ok ? 1u : 0u;
    r->cache.cached_flags = ok ? slot[1] : 0u;
    r->cache.cached_off_hz = ok ? off : 0u;
    *offset_out = r->cache.cached_off_hz;
    return ok;
}

static inline void mro_store_slot(mro_radio_t *r, uint8_t ch, uint8_t flags, uint32_t offset_hz) {
    if (ch >= MRO_MAX_CHANNELS || offset_hz == 0u || offset_hz > MRO_6M_MAX_HZ) {
        return;
    }
    mro_ensure_init(r);
    if (!r->cache.header_valid) {
        mro_format_if_needed(r);
    }
    uint8_t slot[MRO_SLOT_SIZE] = {0};
    slot[0] = MRO_SLOT_TAG;
    slot[1] = flags;
    mro_be32_write(&slot[4], offset_hz);
    slot[2] = mro_calc_xor(slot);
    mro_fram_write(r, (uint16_t)(MRO_FRAM_SLOTS_BASE + (uint16_t)ch * MRO_SLOT_SIZE), slot, MRO_SLOT_SIZE);
    r->cache.cached_ch = ch;
    r->cache.cached_valid = 1u;
    r->cache.cached_flags = flags;
    r->cache.cached_off_hz = offset_hz;
}

static inline void mro_clear_slot(mro_radio_t *r, uint8_t ch) {
    if (ch >= MRO_MAX_CHANNELS) {
        return;
    }
    mro_ensure_init(r);
    if (!r->cache.header_valid) {
        return;
    }
    uint8_t zeros[MRO_SLOT_SIZE] = {0};
    mro_fram_write(r, (uint16_t)(MRO_FRAM_SLOTS_BASE + (uint16_t)ch * MRO_SLOT_SIZE), zeros, MRO_SLOT_SIZE);
    if (r->cache.cached_ch == ch) {
        r->cache.cached_valid = 0u;
        r->cache.cached_flags = 0u;
        r->cache.cached_off_hz = 0u;
    }
}

static inline uint32_t mro_menu_shift_hz(const mro_radio_t *r, uint8_t band) {
    if (band == MRO_BAND_10M) {
        return (uint32_t)r->menu_shift_28m_khz * 1000u;
    }
    if (band == MRO_BAND_6M) {
        return (uint32_t)r->menu_shift_50m_khz * 1000u;
    }
    return 0u;
}

/* Models stock + patched vfo_apply_fm_repeater_shift (0x026818). */
static inline void mro_apply_fm_repeater_shift(mro_radio_t *r) {
    r->repeater_rev_flags &= (uint8_t)~0x02u;
    if (!mro_is_fm(r->working.operating_mode)) {
        return;
    }

    uint8_t band = mro_classify_band(r->synth_work_freq_hz);
    if (band == MRO_BAND_OTHER) {
        return;
    }
    if (mro_is_simp(r->working.vfo_rx_option_flags)) {
        return;
    }

    uint32_t offset_hz = 0u;
    bool use_sidecar = false;
    bool direct_check = (r->band_step_flags & 0x20u) != 0u;
    bool plain_mem = (r->vfo_memory_mode_flags & 0x7eu) == 0x40u;
    bool working_is_rx = ((r->vfo_synth_flags >> 3) & 1u) == ((r->proc_eq_and_split_flags >> 7) & 1u);

    if (!direct_check && plain_mem && working_is_rx && r->active_mem_ch < MRO_MAX_CHANNELS) {
        use_sidecar = mro_load_slot(r, r->active_mem_ch, &offset_hz);
    }

    if (!use_sidecar) {
        offset_hz = mro_menu_shift_hz(r, band);
    }

    if (mro_is_plus(r->working.vfo_rx_option_flags)) {
        r->synth_work_freq_hz += offset_hz;
        r->repeater_rev_flags = (uint8_t)((r->repeater_rev_flags & 0xfeu) | 0x03u);
    } else {
        if (use_sidecar && r->synth_work_freq_hz < offset_hz) {
            return;
        }
        r->synth_work_freq_hz -= offset_hz;
        r->repeater_rev_flags = (uint8_t)((r->repeater_rev_flags & 0xfeu) | 0x02u);
    }
}

/* Models A->M save hook (allow_spl = true) and CAT MW save hook (allow_spl = false). */
static inline void mro_on_save_memory(mro_radio_t *r, bool allow_spl) {
    uint8_t ch = r->active_mem_ch;
    if (ch >= MRO_MAX_CHANNELS) {
        return;
    }
    if (!mro_is_fm(r->working.operating_mode)) {
        mro_clear_slot(r, ch);
        return;
    }
    uint8_t band = mro_classify_band(r->working.freq_hz);
    if (band == MRO_BAND_OTHER) {
        mro_clear_slot(r, ch);
        return;
    }

    if (allow_spl && (r->proc_eq_and_split_flags & 0x10u) != 0u) {
        const mro_vfo_t *opp = ((r->vfo_synth_flags & 0x08u) == 0u) ? &r->vfo_b : &r->vfo_a;
        if (mro_is_fm(opp->operating_mode) &&
            mro_classify_band(opp->freq_hz) != MRO_BAND_OTHER &&
            opp->freq_hz != r->working.freq_hz) {
            uint32_t mag;
            if (opp->freq_hz > r->working.freq_hz) {
                mag = opp->freq_hz - r->working.freq_hz;
                r->working.vfo_rx_option_flags =
                    (uint8_t)((r->working.vfo_rx_option_flags & ~MRO_SHIFT_MASK) | MRO_SHIFT_PLUS);
            } else {
                mag = r->working.freq_hz - opp->freq_hz;
                r->working.vfo_rx_option_flags =
                    (uint8_t)((r->working.vfo_rx_option_flags & ~MRO_SHIFT_MASK) | MRO_SHIFT_MINUS);
            }
            mro_store_slot(r, ch, MRO_FLAG_ODD_SPLIT, mag);
            return;
        }
    }

    if (mro_is_simp(r->working.vfo_rx_option_flags)) {
        mro_clear_slot(r, ch);
        return;
    }
    uint32_t shift_hz = mro_menu_shift_hz(r, band);
    if (shift_hz == 0u) {
        mro_clear_slot(r, ch);
    } else {
        mro_store_slot(r, ch, 0u, shift_hz);
    }
}

/* Models M->A hook at 0x0062be. Returns true if SPL VFO-A/VFO-B pair was populated. */
static inline bool mro_on_m_to_a(mro_radio_t *r) {
    uint8_t ch = r->active_mem_ch;
    if (ch >= MRO_MAX_CHANNELS) {
        return false;
    }
    bool working_is_rx = ((r->vfo_synth_flags >> 3) & 1u) == ((r->proc_eq_and_split_flags >> 7) & 1u);
    if (!working_is_rx) {
        return false;
    }
    if (!mro_is_fm(r->working.operating_mode)) {
        return false;
    }
    uint8_t band = mro_classify_band(r->working.freq_hz);
    if (band == MRO_BAND_OTHER || mro_is_simp(r->working.vfo_rx_option_flags)) {
        return false;
    }
    uint32_t off_hz = 0u;
    if (!mro_load_slot(r, ch, &off_hz)) {
        return false;
    }
    if (off_hz == mro_menu_shift_hz(r, band)) {
        return false;
    }
    uint32_t tx_hz;
    if (mro_is_plus(r->working.vfo_rx_option_flags)) {
        tx_hz = r->working.freq_hz + off_hz;
    } else {
        if (r->working.freq_hz < off_hz) {
            return false;
        }
        tx_hz = r->working.freq_hz - off_hz;
    }

    r->working.vfo_rx_option_flags =
        (uint8_t)((r->working.vfo_rx_option_flags & ~MRO_SHIFT_MASK) | MRO_SHIFT_SIMP);

    mro_vfo_t *rx_vfo = ((r->vfo_synth_flags & 0x08u) == 0u) ? &r->vfo_a : &r->vfo_b;
    mro_vfo_t *tx_vfo = ((r->vfo_synth_flags & 0x08u) == 0u) ? &r->vfo_b : &r->vfo_a;
    *rx_vfo = r->working;
    *tx_vfo = r->working;
    tx_vfo->freq_hz = tx_hz;
    r->proc_eq_and_split_flags |= 0x10u;
    return true;
}

#endif /* MEM_REPEATER_OFFSET_H */
