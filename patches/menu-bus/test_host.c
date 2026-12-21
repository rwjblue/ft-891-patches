/* Host C99 unit tests mirroring patches/menu-bus/entry.s logic. */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "../../include/menu_bus.h"

typedef struct {
    uint8_t abi;
    uint8_t kind_flags;
    uint8_t default_val;
    uint8_t min_val;
    uint8_t max_val;
    uint8_t step_val;
    uint8_t group_id;
    uint8_t reserved;
    const char *options;
    uint8_t (*ops)(uint8_t op, uint8_t arg, void *ctx, char *buf);
    void *ctx;
    char title[16];
} mb_desc_t;

static bool ptr_valid(const mb_desc_t *d) {
    if (!d || d->abi != MENU_BUS_ABI_VERSION || !d->ops) {
        return false;
    }
    if ((d->kind_flags & MB_KIND_MASK) == MB_KIND_ENUM && !d->options) {
        return false;
    }
    return true;
}

static uint8_t count_slots(const mb_desc_t *const slots[MENU_BUS_MAX_SLOTS]) {
    uint8_t n = 0;
    for (uint8_t k = 0; k < MENU_BUS_MAX_SLOTS; ++k) {
        if (ptr_valid(slots[k])) {
            ++n;
        }
    }
    return n;
}

static const mb_desc_t *nth_slot(const mb_desc_t *const slots[MENU_BUS_MAX_SLOTS],
                                 uint8_t ordinal, uint8_t *out_k) {
    for (uint8_t k = 0; k < MENU_BUS_MAX_SLOTS; ++k) {
        if (!ptr_valid(slots[k])) {
            continue;
        }
        if (ordinal == 0) {
            if (out_k) {
                *out_k = k;
            }
            return slots[k];
        }
        --ordinal;
    }
    return NULL;
}

static uint8_t step_value(const mb_desc_t *d, uint8_t cur, bool ccw) {
    uint16_t step = d->step_val ? d->step_val : 1u;
    uint16_t next;
    if (!ccw) {
        next = (uint16_t)cur + step;
        if (next > d->max_val) {
            next = d->max_val;
        }
        if (next < d->min_val) {
            next = d->min_val;
        }
    } else {
        if ((uint16_t)cur <= (uint16_t)d->min_val + step) {
            next = d->min_val;
        } else {
            next = (uint16_t)cur - step;
            if (next > d->max_val) {
                next = d->max_val;
            }
        }
    }
    return (uint8_t)next;
}

static void format_value(const mb_desc_t *d, uint8_t val, char out[15]) {
    memset(out, ' ', 15);
    switch (d->kind_flags & MB_KIND_MASK) {
    case MB_KIND_BOOL:
        memcpy(out, val ? "ON" : "OFF", val ? 2 : 3);
        break;
    case MB_KIND_ENUM: {
        uint8_t v = val <= d->max_val ? val : d->max_val;
        memcpy(out, d->options + (size_t)v * 10u, 10);
        break;
    }
    case MB_KIND_INT: {
        char *p = out;
        if (val >= 100) {
            *p++ = (char)('0' + (val / 100));
            *p++ = (char)('0' + ((val % 100) / 10));
            *p++ = (char)('0' + (val % 10));
        } else if (val >= 10) {
            *p++ = (char)('0' + (val / 10));
            *p++ = (char)('0' + (val % 10));
        } else {
            *p++ = (char)('0' + val);
        }
        break;
    }
    case MB_KIND_CALLBACK:
        d->ops(MB_OP_FORMAT, val, d->ctx, out);
        break;
    }
}

static uint8_t cat_width(uint8_t max_val) {
    if (max_val <= 9) {
        return 1;
    }
    if (max_val <= 99) {
        return 2;
    }
    return 3;
}

static int cat_ex19(const mb_desc_t *const slots[MENU_BUS_MAX_SLOTS],
                    const char *cmd, char reply[32], bool *vfo_refreshed) {
    size_t len = strlen(cmd);
    if (len < 7 || cmd[len - 1] != ';') {
        strcpy(reply, "?;");
        return -1;
    }
    if (cmd[0] != 'E' || cmd[1] != 'X' || cmd[2] != '1' || cmd[3] != '9') {
        return 1; /* stock pass-through */
    }
    if (cmd[4] < '0' || cmd[4] > '9' || cmd[5] < '0' || cmd[5] > '9') {
        strcpy(reply, "?;");
        return -1;
    }
    uint8_t item = (uint8_t)((cmd[4] - '0') * 10 + (cmd[5] - '0'));
    if (item == 0 || item > MENU_BUS_MAX_SLOTS) {
        strcpy(reply, "?;");
        return -1;
    }
    const mb_desc_t *d = slots[item - 1];
    if (!ptr_valid(d)) {
        strcpy(reply, "?;");
        return -1;
    }
    uint8_t w = cat_width(d->max_val);
    size_t plen = len - 3; /* excluding "EX" and ";" */
    if (plen == 4) {
        uint8_t val = d->ops(MB_OP_GET, 0, d->ctx, NULL);
        if (val > d->max_val) {
            val = d->max_val;
        }
        memcpy(reply, cmd, 6);
        char *p = reply + 6;
        if (w == 3) {
            *p++ = (char)('0' + (val / 100));
            val %= 100;
        }
        if (w >= 2) {
            *p++ = (char)('0' + (val / 10));
            val %= 10;
        }
        *p++ = (char)('0' + val);
        *p++ = ';';
        *p = '\0';
        return 0;
    }
    if (plen != (size_t)(4 + w) || (d->kind_flags & MB_FLAG_READ_ONLY)) {
        strcpy(reply, "?;");
        return -1;
    }
    uint16_t parsed = 0;
    for (uint8_t i = 0; i < w; ++i) {
        char ch = cmd[6 + i];
        if (ch < '0' || ch > '9') {
            strcpy(reply, "?;");
            return -1;
        }
        parsed = (uint16_t)(parsed * 10u + (uint16_t)(ch - '0'));
    }
    if (parsed < d->min_val || parsed > d->max_val) {
        strcpy(reply, "?;");
        return -1;
    }
    d->ops(MB_OP_SET, (uint8_t)parsed, d->ctx, NULL);
    d->ops(MB_OP_COMMIT, 0, d->ctx, NULL);
    if (d->kind_flags & MB_FLAG_VFO_REFRESH) {
        *vfo_refreshed = true;
    }
    reply[0] = '\0';
    return 0;
}

typedef struct {
    uint8_t live;
    uint8_t saved;
    uint8_t commits;
} mock_state_t;

static uint8_t mock_ops(uint8_t op, uint8_t arg, void *ctx, char *buf) {
    mock_state_t *s = (mock_state_t *)ctx;
    if (op == MB_OP_GET) {
        return s->live;
    }
    if (op == MB_OP_SET) {
        s->live = arg;
        return s->live;
    }
    if (op == MB_OP_COMMIT) {
        s->saved = s->live;
        s->commits++;
        return 0;
    }
    if (op == MB_OP_FORMAT && buf) {
        static const char *const tags[4] = {"<=1.5     ", "<=1.8     ", "<=2.0     ", "MIN DIP   "};
        memcpy(buf, tags[arg & 3], 10);
    }
    return 0;
}

int main(void) {
    const mb_desc_t *slots[MENU_BUS_MAX_SLOTS];
    memset(slots, 0, sizeof(slots));

    /* Empty bus: count == 0, CAT EX1901 returns ?;, stock EX passes through. */
    assert(count_slots(slots) == 0);
    char reply[32];
    bool vfo_refreshed = false;
    assert(cat_ex19(slots, "EX1901;", reply, &vfo_refreshed) == -1);
    assert(strcmp(reply, "?;") == 0);
    assert(cat_ex19(slots, "EX1107;", reply, &vfo_refreshed) == 1);

    static const char enum_opts[] =
        "PICKER    "
        "UP-DN     "
        "HYBRID    ";

    mock_state_t st_bool = {0, 0, 0};
    mock_state_t st_enum = {1, 1, 0};
    mock_state_t st_int = {10, 10, 0};
    mock_state_t st_cb = {2, 2, 0};
    mock_state_t st_ro = {120, 120, 0};

    mb_desc_t d_bool = {1, MB_KIND_BOOL, 0, 0, 1, 1, 0, 0, NULL, mock_ops, &st_bool, "SWR TONE       "};
    mb_desc_t d_enum = {1, MB_KIND_ENUM | MB_FLAG_VFO_REFRESH, 0, 0, 2, 1, 0, 0, enum_opts, mock_ops, &st_enum, "BAND KEY       "};
    mb_desc_t d_int = {1, MB_KIND_INT, 15, 5, 250, 5, 0, 0, NULL, mock_ops, &st_int, "WAIT DEFER     "};
    mb_desc_t d_cb = {1, MB_KIND_CALLBACK, 0, 0, 3, 1, 0, 0, NULL, mock_ops, &st_cb, "ATAS TARGET    "};
    mb_desc_t d_ro = {1, MB_KIND_INT | MB_FLAG_READ_ONLY, 120, 0, 255, 1, 0, 0, NULL, mock_ops, &st_ro, "INFO VAL       "};
    mb_desc_t d_bad_abi = {2, MB_KIND_BOOL, 0, 0, 1, 1, 0, 0, NULL, mock_ops, &st_bool, "BAD ABI        "};
    mb_desc_t d_bad_enum = {1, MB_KIND_ENUM, 0, 0, 1, 1, 0, 0, NULL, mock_ops, &st_bool, "BAD ENUM       "};

    /* Non-contiguous slots including max slot 95 (19-96) + invalid entries. */
    slots[0] = &d_bool;     /* 19-01 */
    slots[2] = &d_enum;     /* 19-03 */
    slots[3] = &d_bad_abi;  /* ignored */
    slots[4] = &d_bad_enum; /* ignored */
    slots[5] = &d_cb;       /* 19-06 */
    slots[7] = &d_ro;       /* 19-08 */
    slots[95] = &d_int;     /* 19-96 */

    assert(count_slots(slots) == 5);
    uint8_t k = 0;
    assert(nth_slot(slots, 0, &k) == &d_bool && k == 0);
    assert(nth_slot(slots, 1, &k) == &d_enum && k == 2);
    assert(nth_slot(slots, 2, &k) == &d_cb && k == 5);
    assert(nth_slot(slots, 3, &k) == &d_ro && k == 7);
    assert(nth_slot(slots, 4, &k) == &d_int && k == 95);
    assert(nth_slot(slots, 5, &k) == NULL);

    /* Stepping and clamping (including near 0 and 255 without wrap). */
    assert(step_value(&d_bool, 0, false) == 1);
    assert(step_value(&d_bool, 1, false) == 1);
    assert(step_value(&d_bool, 0, true) == 0);
    assert(step_value(&d_int, 5, true) == 5);
    assert(step_value(&d_int, 7, true) == 5);
    assert(step_value(&d_int, 248, false) == 250);
    assert(step_value(&d_int, 250, false) == 250);
    assert(step_value(&d_int, 255, false) == 250);

    /* Formatting across all 4 kinds. */
    char out[15];
    format_value(&d_bool, 0, out);
    assert(memcmp(out, "OFF            ", 15) == 0);
    format_value(&d_bool, 1, out);
    assert(memcmp(out, "ON             ", 15) == 0);
    format_value(&d_enum, 1, out);
    assert(memcmp(out, "UP-DN          ", 15) == 0);
    format_value(&d_enum, 9, out); /* clamps to max_val=2 */
    assert(memcmp(out, "HYBRID         ", 15) == 0);
    format_value(&d_int, 0, out);
    assert(memcmp(out, "0              ", 15) == 0);
    format_value(&d_int, 45, out);
    assert(memcmp(out, "45             ", 15) == 0);
    format_value(&d_int, 250, out);
    assert(memcmp(out, "250            ", 15) == 0);
    format_value(&d_cb, 3, out);
    assert(memcmp(out, "MIN DIP        ", 15) == 0);

    /* CAT EX19XX reads, writes, widths 1 & 3, READ_ONLY, uninstalled, bounds. */
    assert(cat_ex19(slots, "EX1901;", reply, &vfo_refreshed) == 0);
    assert(strcmp(reply, "EX19010;") == 0);
    assert(cat_ex19(slots, "EX1902;", reply, &vfo_refreshed) == -1);
    assert(strcmp(reply, "?;") == 0);
    assert(cat_ex19(slots, "EX1900;", reply, &vfo_refreshed) == -1);
    assert(cat_ex19(slots, "EX1997;", reply, &vfo_refreshed) == -1);

    assert(cat_ex19(slots, "EX19032;", reply, &vfo_refreshed) == 0);
    assert(reply[0] == '\0' && st_enum.live == 2 && st_enum.saved == 2 && st_enum.commits == 1);
    assert(vfo_refreshed);
    assert(cat_ex19(slots, "EX19033;", reply, &vfo_refreshed) == -1); /* > max_val */
    assert(cat_ex19(slots, "EX190302;", reply, &vfo_refreshed) == -1); /* wrong width */

    assert(cat_ex19(slots, "EX1996;", reply, &vfo_refreshed) == 0);
    assert(strcmp(reply, "EX1996010;") == 0);
    assert(cat_ex19(slots, "EX1996004;", reply, &vfo_refreshed) == -1); /* < min_val */
    assert(cat_ex19(slots, "EX1996256;", reply, &vfo_refreshed) == -1); /* > max_val */
    assert(cat_ex19(slots, "EX1996125;", reply, &vfo_refreshed) == 0);
    assert(st_int.live == 125 && st_int.saved == 125);

    assert(cat_ex19(slots, "EX1908;", reply, &vfo_refreshed) == 0);
    assert(strcmp(reply, "EX1908120;") == 0);
    assert(cat_ex19(slots, "EX1908050;", reply, &vfo_refreshed) == -1); /* READ_ONLY */
    assert(st_ro.live == 120);

    puts("menu-bus host C tests passed");
    return 0;
}
