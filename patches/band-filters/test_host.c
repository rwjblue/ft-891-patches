/*
 * Host behavioral unit tests for patches/band-filters (MAIN 01-10).
 *
 * Models the stock 90-byte VFO/band FRAM record layout (0xFF2070..0xFF20C9),
 * stock filter_reset (0x00324a) vs patched _bf_filter_reset_noop (2-byte rts),
 * band-change recall (vfo_apply_band_record), and VFO A/B swap
 * (vfo_swap_a_b + vfo_reset_inactive_filters).
 */

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define VFO_RECORD_SIZE 90

/* Offsets within the 90-byte working buffer (0xFF2070..0xFF20C9). */
#define OFF_MODE            0x00 /* operating_mode */
#define OFF_CLAR_FLAGS      0x02 /* bit 7 = Clarifier on/off */
#define OFF_RX_OPTS         0x03 /* bit 1 = NB */
#define OFF_ATT             0x04 /* bit 0 = ATT */
#define OFF_NAR             0x05 /* per-mode NAR bits */
#define OFF_PREAMP          0x06 /* bit 1 = IPO/AMP */
#define OFF_DNR             0x07 /* bit 4 = DNR on/off, bits 3..0 = level 1..15 */

/* Six 10-byte per-mode filter blocks (+0x0a..+0x45). */
#define OFF_SSB_BLOCK       0x0a
#define OFF_CW_BLOCK        0x14
#define OFF_RTTY_BLOCK      0x1e
#define OFF_DATA_BLOCK      0x28
#define OFF_AM_BLOCK        0x32
#define OFF_FM_BLOCK        0x3c

/* Sub-offsets inside each 10-byte mode filter block. */
#define BLK_OPT_FLAGS       0 /* manual notch / DNF / CW APF (bit 5) & BK-IN (bit 1) */
#define BLK_FLT_FLAGS       1 /* bit 7 = Contour, bit 1 = WDH, bit 0 = SFT, bits 6..2 = AGC */
#define BLK_CONTOUR_HI      2
#define BLK_CONTOUR_LO      3
#define BLK_NOTCH_HI        4
#define BLK_NOTCH_LO        5
#define BLK_NAR_WIDTH       6
#define BLK_NORM_WIDTH      7
#define BLK_SHIFT_HI        8
#define BLK_SHIFT_LO        9

#define OFF_CLAR_HZ_HI      0x48
#define OFF_CLAR_HZ_LO      0x49
#define OFF_FREQ_0          0x4a

typedef struct {
    uint8_t b[VFO_RECORD_SIZE];
} VfoRecord;

typedef struct {
    VfoRecord fram_a[13];
    VfoRecord fram_b[13];
    VfoRecord vfo_a;
    VfoRecord vfo_b;
    VfoRecord working;
    uint8_t band_a;
    uint8_t band_b;
    uint8_t vfo_synth_flags; /* bit 0 = cold-boot preserve, bit 3 = VFO-B selected */
} RadioState;

static void write_be16(uint8_t *p, uint16_t val) {
    p[0] = (uint8_t)(val >> 8);
    p[1] = (uint8_t)(val & 0xffu);
}

static uint16_t read_be16(const uint8_t *p) {
    return (uint16_t)(((uint16_t)p[0] << 8) | p[1]);
}

static void stock_filter_reset(RadioState *r) {
    if (r->vfo_synth_flags & 0x01u) {
        return;
    }
    uint8_t *w = r->working.b;
    w[OFF_CLAR_FLAGS] &= 0x7fu;
    w[OFF_DNR] = 0x01u;

    /* SSB */
    w[OFF_SSB_BLOCK + BLK_OPT_FLAGS] &= 0x3fu;
    w[OFF_SSB_BLOCK + BLK_FLT_FLAGS] &= 0x7cu;
    write_be16(&w[OFF_SSB_BLOCK + BLK_CONTOUR_HI], 0x001eu);
    write_be16(&w[OFF_SSB_BLOCK + BLK_NOTCH_HI], 0x0096u);
    w[OFF_SSB_BLOCK + BLK_NAR_WIDTH] = 6u;
    w[OFF_SSB_BLOCK + BLK_NORM_WIDTH] = 13u;
    write_be16(&w[OFF_SSB_BLOCK + BLK_SHIFT_HI], 0u);

    /* CW */
    w[OFF_CW_BLOCK + BLK_OPT_FLAGS] &= 0x1fu;
    w[OFF_CW_BLOCK + BLK_FLT_FLAGS] &= 0x7cu;
    write_be16(&w[OFF_CW_BLOCK + BLK_CONTOUR_HI], 0x001eu);
    write_be16(&w[OFF_CW_BLOCK + BLK_NOTCH_HI], 0x0096u);
    w[OFF_CW_BLOCK + BLK_NAR_WIDTH] = 9u;
    w[OFF_CW_BLOCK + BLK_NORM_WIDTH] = 15u;
    write_be16(&w[OFF_CW_BLOCK + BLK_SHIFT_HI], 0u);

    /* RTTY */
    w[OFF_RTTY_BLOCK + BLK_OPT_FLAGS] &= 0x3fu;
    w[OFF_RTTY_BLOCK + BLK_FLT_FLAGS] &= 0x7cu;
    write_be16(&w[OFF_RTTY_BLOCK + BLK_CONTOUR_HI], 0x001eu);
    write_be16(&w[OFF_RTTY_BLOCK + BLK_NOTCH_HI], 0x0096u);
    w[OFF_RTTY_BLOCK + BLK_NAR_WIDTH] = 5u;
    w[OFF_RTTY_BLOCK + BLK_NORM_WIDTH] = 9u;
    write_be16(&w[OFF_RTTY_BLOCK + BLK_SHIFT_HI], 0u);

    /* DATA */
    w[OFF_DATA_BLOCK + BLK_OPT_FLAGS] &= 0x3fu;
    w[OFF_DATA_BLOCK + BLK_FLT_FLAGS] &= 0x7cu;
    write_be16(&w[OFF_DATA_BLOCK + BLK_CONTOUR_HI], 0x001eu);
    write_be16(&w[OFF_DATA_BLOCK + BLK_NOTCH_HI], 0x0096u);
    w[OFF_DATA_BLOCK + BLK_NAR_WIDTH] = 5u;
    w[OFF_DATA_BLOCK + BLK_NORM_WIDTH] = 9u;
    write_be16(&w[OFF_DATA_BLOCK + BLK_SHIFT_HI], 0u);

    /* AM */
    w[OFF_AM_BLOCK + BLK_OPT_FLAGS] &= 0x3fu;
    w[OFF_AM_BLOCK + BLK_FLT_FLAGS] &= 0x7fu;
    write_be16(&w[OFF_AM_BLOCK + BLK_CONTOUR_HI], 0x001eu);
    write_be16(&w[OFF_AM_BLOCK + BLK_NOTCH_HI], 0x0096u);

    /* FM */
    w[OFF_FM_BLOCK + BLK_OPT_FLAGS] &= 0xbfu;
    write_be16(&w[OFF_FM_BLOCK + BLK_CONTOUR_HI], 0x001eu);
    write_be16(&w[OFF_FM_BLOCK + BLK_NOTCH_HI], 0x0096u);
}

static void patched_filter_reset(RadioState *r) {
    /* 2-byte rts at 0x00324a: no-op with zero side effects. */
    (void)r;
}

typedef void (*ResetFn)(RadioState *);

static void vfo_apply_band(RadioState *r, ResetFn reset_fn) {
    if ((r->vfo_synth_flags & 0x08u) == 0) {
        r->working = r->fram_a[r->band_a];
    } else {
        r->working = r->fram_b[r->band_b];
    }
    reset_fn(r);
    if ((r->vfo_synth_flags & 0x08u) == 0) {
        r->vfo_a = r->working;
    } else {
        r->vfo_b = r->working;
    }
}

static void vfo_swap_ab(RadioState *r, ResetFn reset_fn) {
    /* Flush active records to old band FRAM, swap A/B records and band indices,
     * update new band FRAM slots, then recall active VFO-A and inactive VFO-B. */
    r->fram_a[r->band_a] = r->vfo_a;
    r->fram_b[r->band_b] = r->vfo_b;

    VfoRecord tmp_rec = r->vfo_a;
    r->vfo_a = r->vfo_b;
    r->vfo_b = tmp_rec;

    uint8_t tmp_band = r->band_a;
    r->band_a = r->band_b;
    r->band_b = tmp_band;

    r->fram_a[r->band_a] = r->vfo_a;
    r->fram_b[r->band_b] = r->vfo_b;

    /* Active VFO-A recall (vfo_apply_band_record) */
    r->vfo_synth_flags &= (uint8_t)~0x08u;
    vfo_apply_band(r, reset_fn);

    /* Inactive VFO-B recall (vfo_reset_inactive_filters) */
    r->vfo_synth_flags |= 0x08u;
    vfo_apply_band(r, reset_fn);

    r->vfo_synth_flags &= (uint8_t)~0x08u;
}

static VfoRecord make_40m_cw_record(void) {
    VfoRecord rec;
    memset(&rec, 0, sizeof(rec));
    rec.b[OFF_MODE] = 2u;                  /* CW */
    rec.b[OFF_CLAR_FLAGS] = 0x80u;         /* Clarifier ON */
    rec.b[OFF_DNR] = 0x19u;                /* DNR ON + level 9 */
    rec.b[OFF_CW_BLOCK + BLK_OPT_FLAGS] = 0xe2u; /* Notch + DNF + APF ON + BK-IN ON */
    rec.b[OFF_CW_BLOCK + BLK_FLT_FLAGS] = 0x9bu; /* Contour + AGC + WDH + SFT ON */
    write_be16(&rec.b[OFF_CW_BLOCK + BLK_CONTOUR_HI], 0x0046u); /* 700 Hz */
    write_be16(&rec.b[OFF_CW_BLOCK + BLK_NOTCH_HI], 0x0050u);   /* 800 Hz */
    rec.b[OFF_CW_BLOCK + BLK_NAR_WIDTH] = 4u;  /* 250 Hz */
    rec.b[OFF_CW_BLOCK + BLK_NORM_WIDTH] = 11u; /* 1200 Hz */
    write_be16(&rec.b[OFF_CW_BLOCK + BLK_SHIFT_HI], 0x0064u); /* +100 Hz */
    write_be16(&rec.b[OFF_CLAR_HZ_HI], 0x01f4u);              /* +500 Hz */
    return rec;
}

static VfoRecord make_20m_ssb_record(void) {
    VfoRecord rec;
    memset(&rec, 0, sizeof(rec));
    rec.b[OFF_MODE] = 0u;                  /* USB */
    rec.b[OFF_CLAR_FLAGS] = 0x00u;         /* Clarifier OFF */
    rec.b[OFF_DNR] = 0x03u;                /* DNR OFF, saved level 3 */
    rec.b[OFF_SSB_BLOCK + BLK_OPT_FLAGS] = 0x80u; /* Manual notch ON */
    rec.b[OFF_SSB_BLOCK + BLK_FLT_FLAGS] = 0x83u; /* Contour + WDH + SFT ON */
    write_be16(&rec.b[OFF_SSB_BLOCK + BLK_CONTOUR_HI], 0x002du);
    write_be16(&rec.b[OFF_SSB_BLOCK + BLK_NOTCH_HI], 0x00c8u);
    rec.b[OFF_SSB_BLOCK + BLK_NAR_WIDTH] = 5u;
    rec.b[OFF_SSB_BLOCK + BLK_NORM_WIDTH] = 18u;
    write_be16(&rec.b[OFF_SSB_BLOCK + BLK_SHIFT_HI], 0x0190u); /* +400 Hz */
    return rec;
}

static VfoRecord make_all_modes_record(void) {
    VfoRecord rec;
    memset(&rec, 0, sizeof(rec));
    rec.b[OFF_CLAR_FLAGS] = 0x80u;
    rec.b[OFF_DNR] = 0x1fu; /* DNR ON + level 15 */

    const size_t blocks[6] = {
        OFF_SSB_BLOCK, OFF_CW_BLOCK, OFF_RTTY_BLOCK,
        OFF_DATA_BLOCK, OFF_AM_BLOCK, OFF_FM_BLOCK,
    };
    for (int i = 0; i < 6; i++) {
        uint8_t *blk = &rec.b[blocks[i]];
        blk[BLK_OPT_FLAGS] = (uint8_t)(0xe0u | (uint8_t)(i + 1));
        blk[BLK_FLT_FLAGS] = (uint8_t)(0x83u | ((uint8_t)i << 2));
        write_be16(&blk[BLK_CONTOUR_HI], (uint16_t)(0x0040u + i * 10));
        write_be16(&blk[BLK_NOTCH_HI], (uint16_t)(0x0070u + i * 10));
        blk[BLK_NAR_WIDTH] = (uint8_t)(2 + i);
        blk[BLK_NORM_WIDTH] = (uint8_t)(10 + i);
        write_be16(&blk[BLK_SHIFT_HI], (uint16_t)(0x0020u + i * 20));
    }
    return rec;
}

static void test_stock_clobbers_on_band_change(void) {
    RadioState r;
    memset(&r, 0, sizeof(r));
    r.band_a = 3; /* 40 m */
    r.fram_a[3] = make_40m_cw_record();
    vfo_apply_band(&r, stock_filter_reset);

    /* Confirm stock filter_reset wipes Clarifier, DNR, CW APF, WDH, SFT, Contour, Notch. */
    assert((r.vfo_a.b[OFF_CLAR_FLAGS] & 0x80u) == 0);
    assert(r.vfo_a.b[OFF_DNR] == 0x01u);
    assert((r.vfo_a.b[OFF_CW_BLOCK + BLK_OPT_FLAGS] & 0xe0u) == 0);
    assert((r.vfo_a.b[OFF_CW_BLOCK + BLK_OPT_FLAGS] & 0x02u) == 0x02u); /* BK-IN stays */
    assert(r.vfo_a.b[OFF_CW_BLOCK + BLK_NAR_WIDTH] == 9u);
    assert(r.vfo_a.b[OFF_CW_BLOCK + BLK_NORM_WIDTH] == 15u);
    assert(read_be16(&r.vfo_a.b[OFF_CW_BLOCK + BLK_SHIFT_HI]) == 0u);
}

static void test_patched_preserves_per_band_and_isolates_clarifier(void) {
    RadioState r;
    memset(&r, 0, sizeof(r));
    VfoRecord rec40 = make_40m_cw_record();
    VfoRecord rec20 = make_20m_ssb_record();
    r.fram_a[3] = rec40; /* 40 m */
    r.fram_a[5] = rec20; /* 20 m */

    /* Start on 40 m (Clarifier ON, CW filters + DNR ON level 9 + APF ON). */
    r.band_a = 3;
    vfo_apply_band(&r, patched_filter_reset);
    assert(memcmp(&r.vfo_a, &rec40, sizeof(VfoRecord)) == 0);

    /* Switch to 20 m: 20 m loads its own state; 40 m Clarifier does NOT bleed onto 20 m. */
    r.band_a = 5;
    vfo_apply_band(&r, patched_filter_reset);
    assert(memcmp(&r.vfo_a, &rec20, sizeof(VfoRecord)) == 0);
    assert((r.vfo_a.b[OFF_CLAR_FLAGS] & 0x80u) == 0);

    /* Return to 40 m: all 40 m CW/DNR/APF/Contour/Notch/Clarifier settings restore. */
    r.band_a = 3;
    vfo_apply_band(&r, patched_filter_reset);
    assert(memcmp(&r.vfo_a, &rec40, sizeof(VfoRecord)) == 0);
}

static void test_patched_preserves_all_six_modes(void) {
    RadioState r;
    memset(&r, 0, sizeof(r));
    VfoRecord full = make_all_modes_record();
    r.band_a = 4;
    r.fram_a[4] = full;

    /* Patched matches stock cold-boot preserve path bit-for-bit. */
    RadioState cold = r;
    cold.vfo_synth_flags = 0x01u;
    vfo_apply_band(&cold, stock_filter_reset);

    r.vfo_synth_flags = 0x00u;
    vfo_apply_band(&r, patched_filter_reset);
    assert(memcmp(&r.vfo_a, &full, sizeof(VfoRecord)) == 0);
    assert(memcmp(&r.vfo_a, &cold.vfo_a, sizeof(VfoRecord)) == 0);
}

static void test_patched_preserves_both_vfos_across_ab_swap(void) {
    RadioState r;
    memset(&r, 0, sizeof(r));
    VfoRecord rec40 = make_40m_cw_record();
    VfoRecord rec20 = make_20m_ssb_record();

    r.band_a = 3;
    r.band_b = 5;
    r.vfo_a = rec40;
    r.vfo_b = rec20;

    vfo_swap_ab(&r, patched_filter_reset);
    assert(r.band_a == 5 && r.band_b == 3);
    assert(memcmp(&r.vfo_a, &rec20, sizeof(VfoRecord)) == 0);
    assert(memcmp(&r.vfo_b, &rec40, sizeof(VfoRecord)) == 0);

    vfo_swap_ab(&r, patched_filter_reset);
    assert(r.band_a == 3 && r.band_b == 5);
    assert(memcmp(&r.vfo_a, &rec40, sizeof(VfoRecord)) == 0);
    assert(memcmp(&r.vfo_b, &rec20, sizeof(VfoRecord)) == 0);
}

int main(void) {
    test_stock_clobbers_on_band_change();
    test_patched_preserves_per_band_and_isolates_clarifier();
    test_patched_preserves_all_six_modes();
    test_patched_preserves_both_vfos_across_ab_swap();
    printf("PASS band-filters host tests (4/4)\n");
    return 0;
}
