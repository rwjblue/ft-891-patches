/*
 * Host C99 reference model for patches/dual-tx-meter (MAIN 01-10 + PANEL 01-01).
 *
 * Mirrors main_entry.s (_dtm_main_hook, _dtm_menu_ops) and panel_entry.s
 * (_dtm_panel_hook) bit-for-bit so offline host tests cover Menu 19-14
 * persistence, AUTO and explicit secondary choices, TX/COMP/ID/ALC/SWR/PO
 * gates, scaling, SWR floor, and Page 4 framebuffer boundaries.
 */

#ifndef FT891_DUAL_TX_METER_H
#define FT891_DUAL_TX_METER_H

#include <stdint.h>
#include <string.h>

#include "include/menu_bus.h"

#define DTM_SCALE_PO   0u
#define DTM_SCALE_ALC  1u
#define DTM_SCALE_SWR  2u
#define DTM_SCALE_COMP 3u
#define DTM_SCALE_ID   4u
#define DTM_SCALE_MAX  5u

#define DTM_CFG_AUTO   0u
#define DTM_CFG_PO     1u
#define DTM_CFG_ALC    2u
#define DTM_CFG_SWR    3u
#define DTM_CFG_COMP   4u
#define DTM_CFG_ID     5u
#define DTM_CFG_COUNT  6u

#define DTM_RAM_MAGIC  0x4454u /* 'DT' */
#define DTM_FRAM_MAGIC 0xabu

#define DTM_MODE_ACTIVE_BIT 0x80u
#define DTM_CW_LINE_ACTIVE_BIT 0x01u

#define DTM_RADIO_ALIGN_BIT 0x80u
#define DTM_WAIT_TX_BIT     0x80u
#define DTM_TUNER_MUTE_BIT  0x02u
#define DTM_IO_TX_KEY_BIT   0x04u

#define DTM_LCD_WIDTH         160u
#define DTM_BADGE_X           21u
#define DTM_BADGE_W           19u
#define DTM_BAR_X             41u
#define DTM_BAR_TOTAL_W       98u
#define DTM_BAR_INNER_W       96u
#define DTM_SPLIT_BAR_TOTAL_W 34u
#define DTM_SPLIT_BAR_INNER_W 32u
#define DTM_SPLIT_TEXT_X      77u
#define DTM_SPLIT_TEXT_YBIT   1u
#define DTM_SPLIT_TEXT_LEN    10u
#define DTM_SPLIT_TEXT_PITCH  6u
#define DTM_SPLIT_GLYPH_W     5u
#define DTM_SUB_TEXT_LEN      15u

#define DTM_PIX_BORDER      0x7fu
#define DTM_PIX_FILL        0x5du
#define DTM_PIX_EMPTY       0x41u
#define DTM_PIX_TICK        0x63u
#define DTM_PIX_TEXT_MODEL  0x2au /* bits 1,3,5 -> inside y=33..37 */

typedef struct {
    uint8_t radio_mode_flags;      /* 0xff2023 (bit 7 = alignment/service) */
    uint8_t wait_display_flags;    /* 0xff2011 (bit 7 = TX display active) */
    uint8_t tuner_active_flags;    /* 0xff202b (bit 1 = WAIT/tuner meter mute) */
    uint8_t io_phdr;               /* 0xfffba4 (bit 2 = hardware TX key) */
    uint8_t panel_meter_mode_byte; /* 0xff2c2e (bits 2..0 = effective primary scale) */
    uint8_t tx_meter_po_bar;       /* 0xff2402 */
    uint8_t tx_meter_alc;          /* 0xff2447 */
    uint8_t tx_meter_swr_bar;      /* 0xff2448 */
    uint8_t tx_meter_id;           /* 0xff244a */
    uint8_t comp_bar_val;          /* return value of stock meter_calc_comp (0x02b79a) */

    /* Menu 19-14 RAM cache (0xff9594..0xff9597) & FRAM (0x5b7e..0x5b7f) */
    uint16_t ram_magic;
    uint8_t ram_setting;
    uint8_t fram[2];

    uint8_t status_badge_calls;
    uint8_t comp_calc_calls;
    uint8_t fram_reads;
    uint8_t fram_writes;
    uint8_t payload_tail[10];      /* offsets 162..171; [0..5] status, [6..7] dual meter */
} DualTxMainState;

typedef struct {
    uint8_t op_tx_meter2_mode;              /* 0xff2a03 (bit 7 active, bits 2..0 scale) */
    uint8_t op_tx_meter2_value;             /* 0xff2a04 (0..255) */
    uint8_t op_cw_decode_flags;             /* 0xff2a07 (bit 0 = CW_DECODE_LINE_ACTIVE) */
    uint8_t op_sub_text_line[DTM_SUB_TEXT_LEN]; /* 0xff2984..0xff2992 */
    uint8_t badge_bitmaps[DTM_SCALE_MAX][DTM_BADGE_W];
    uint8_t page4[DTM_LCD_WIDTH];           /* 0xff2776..0xff2815 */

    uint8_t stock_sub_display_calls;
    uint8_t badge_blit_calls;
    uint8_t last_badge_idx;
    uint8_t small_text_calls;
    uint8_t last_text_x;
    uint8_t last_text_ybit;
    uint8_t last_text_len;
    char last_text[DTM_SPLIT_TEXT_LEN];
} DualTxPanelState;

static inline void dtm_ensure_loaded(DualTxMainState *s) {
    if (s->ram_magic == DTM_RAM_MAGIC) {
        return;
    }
    s->fram_reads++;
    uint8_t val = DTM_CFG_AUTO;
    if (s->fram[0] == DTM_FRAM_MAGIC && s->fram[1] < DTM_CFG_COUNT) {
        val = s->fram[1];
    }
    s->ram_setting = val;
    s->ram_magic = DTM_RAM_MAGIC;
}

static inline void dtm_save_fram(DualTxMainState *s, uint8_t val) {
    s->fram[0] = DTM_FRAM_MAGIC;
    s->fram[1] = val;
    s->fram_writes++;
}

static inline uint8_t dtm_menu_ops(DualTxMainState *s, uint8_t op, uint8_t val) {
    dtm_ensure_loaded(s);
    if (op == MB_OP_SET) {
        if (val < DTM_CFG_COUNT) {
            s->ram_setting = val;
        }
    } else if (op == MB_OP_COMMIT) {
        dtm_save_fram(s, s->ram_setting);
    }
    return s->ram_setting;
}

static inline void dtm_main_hook(DualTxMainState *s) {
    uint8_t mode = 0u;
    uint8_t val = 0u;

    /* Always run stock panel_format_status_badge first */
    s->status_badge_calls++;

    if ((s->radio_mode_flags & DTM_RADIO_ALIGN_BIT) == 0u &&
        (s->wait_display_flags & DTM_WAIT_TX_BIT) != 0u) {
        dtm_ensure_loaded(s);

        uint8_t cfg = s->ram_setting;
        uint8_t sec_scale = 0xffu;

        if (cfg != DTM_CFG_AUTO && cfg < DTM_CFG_COUNT) {
            sec_scale = (uint8_t)(cfg - 1u);
        } else {
            uint8_t primary = (uint8_t)(s->panel_meter_mode_byte & 0x07u);
            switch (primary) {
            case DTM_SCALE_PO:
                sec_scale = DTM_SCALE_SWR;
                break;
            case DTM_SCALE_ALC:
            case DTM_SCALE_SWR:
            case DTM_SCALE_ID:
                sec_scale = DTM_SCALE_PO;
                break;
            case DTM_SCALE_COMP:
                sec_scale = DTM_SCALE_ALC;
                break;
            default:
                break;
            }
        }

        if (sec_scale < DTM_SCALE_MAX) {
            mode = (uint8_t)(DTM_MODE_ACTIVE_BIT | sec_scale);
            if ((s->tuner_active_flags & DTM_TUNER_MUTE_BIT) == 0u &&
                (s->io_phdr & DTM_IO_TX_KEY_BIT) != 0u) {
                switch (sec_scale) {
                case DTM_SCALE_PO:
                    val = s->tx_meter_po_bar;
                    break;
                case DTM_SCALE_ALC:
                    val = s->tx_meter_alc;
                    break;
                case DTM_SCALE_SWR:
                    val = s->tx_meter_swr_bar;
                    break;
                case DTM_SCALE_COMP:
                    s->comp_calc_calls++;
                    val = s->comp_bar_val;
                    break;
                case DTM_SCALE_ID:
                    val = s->tx_meter_id;
                    break;
                default:
                    break;
                }
            }
        }
    }

    s->payload_tail[6] = mode;
    s->payload_tail[7] = val;
}

static inline uint8_t dtm_panel_scale_cols_width(
    uint8_t mode_idx,
    uint8_t raw_val,
    uint8_t inner_w
) {
    uint16_t prod = (uint16_t)((uint16_t)raw_val * inner_w);
    uint8_t cols = (uint8_t)(prod >> 8);
    if ((prod & 0xffu) >= 0x80u) {
        cols++;
    }
    if (cols == 0u) {
        if (mode_idx == DTM_SCALE_SWR) {
            cols = 1u;
        }
    } else if (cols > inner_w) {
        cols = inner_w;
    }
    return cols;
}

static inline uint8_t dtm_panel_scale_cols(uint8_t mode_idx, uint8_t raw_val) {
    return dtm_panel_scale_cols_width(mode_idx, raw_val, DTM_BAR_INNER_W);
}

static inline void dtm_panel_hook(DualTxPanelState *s) {
    uint8_t mode_byte = s->op_tx_meter2_mode;
    uint8_t mode_idx = (uint8_t)(mode_byte & 0x07u);

    if ((mode_byte & DTM_MODE_ACTIVE_BIT) == 0u || mode_idx >= DTM_SCALE_MAX) {
        s->stock_sub_display_calls++;
        return;
    }

    /* Blit 19x7 stock badge to Page 4 x=21..39 */
    for (uint8_t i = 0u; i < DTM_BADGE_W; i++) {
        s->page4[DTM_BADGE_X + i] =
            (uint8_t)((s->page4[DTM_BADGE_X + i] & 0x80u) |
                      (s->badge_bitmaps[mode_idx][i] & 0x7fu));
    }
    s->badge_blit_calls++;
    s->last_badge_idx = mode_idx;

    /* Choose full-width (96 inner cols) vs CW-split (32 inner cols) */
    int split = (s->op_cw_decode_flags & DTM_CW_LINE_ACTIVE_BIT) != 0u;
    uint8_t inner_w = split ? DTM_SPLIT_BAR_INNER_W : DTM_BAR_INNER_W;
    uint8_t tick1 = (uint8_t)(inner_w / 4u);
    uint8_t tick2 = (uint8_t)(inner_w / 2u);
    uint8_t tick3 = (uint8_t)(tick1 + tick2);

    uint8_t draw_cols = dtm_panel_scale_cols_width(mode_idx, s->op_tx_meter2_value, inner_w);
    s->page4[DTM_BAR_X] = DTM_PIX_BORDER;
    for (uint8_t col = 0u; col < inner_w; col++) {
        uint8_t pix;
        if (col < draw_cols) {
            pix = DTM_PIX_FILL;
        } else if (col == tick1 || col == tick2 || col == tick3) {
            pix = DTM_PIX_TICK;
        } else {
            pix = DTM_PIX_EMPTY;
        }
        s->page4[DTM_BAR_X + 1u + col] = pix;
    }
    s->page4[DTM_BAR_X + 1u + inner_w] = DTM_PIX_BORDER;

    if (split) {
        s->small_text_calls++;
        s->last_text_x = DTM_SPLIT_TEXT_X;
        s->last_text_ybit = DTM_SPLIT_TEXT_YBIT;
        s->last_text_len = DTM_SPLIT_TEXT_LEN;
        memcpy(s->last_text, &s->op_sub_text_line[5], DTM_SPLIT_TEXT_LEN);
        for (uint8_t i = 0u; i < DTM_SPLIT_TEXT_LEN; i++) {
            uint8_t ch = s->op_sub_text_line[5u + i];
            uint8_t pix = (ch != ' ' && ch != 0u) ? DTM_PIX_TEXT_MODEL : 0x00u;
            uint8_t base = (uint8_t)(DTM_SPLIT_TEXT_X + i * DTM_SPLIT_TEXT_PITCH);
            for (uint8_t g = 0u; g < DTM_SPLIT_GLYPH_W; g++) {
                s->page4[base + g] = (uint8_t)((s->page4[base + g] & 0xc1u) | (pix & 0x3eu));
            }
        }
    }
}

#endif /* FT891_DUAL_TX_METER_H */
