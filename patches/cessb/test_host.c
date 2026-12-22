/* Host C99 behavioral model for patches/cessb MAIN 01-10 Menu 19-13 toggle. */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>

#define CESSB_FRAM_MAGIC 0xAAu
#define CESSB_RAM_MAGIC  0x4345u
#define CESSB_BYPASS_BIT 0x4000u

#define MB_OP_GET    0u
#define MB_OP_SET    1u
#define MB_OP_COMMIT 2u

typedef struct {
    uint8_t fram[2];
    uint16_t ram_magic;
    uint8_t enabled;
    uint8_t dsp_last_queued_56;
    uint8_t last_cmd;
    uint16_t last_arg;
    unsigned fram_reads;
    unsigned fram_writes;
    unsigned push_calls;
} CessbMainState;

static void ensure_loaded(CessbMainState *s) {
    if (s->ram_magic == CESSB_RAM_MAGIC) return;
    s->fram_reads++;
    if (s->fram[0] == CESSB_FRAM_MAGIC && s->fram[1] < 2u) {
        s->enabled = s->fram[1];
    } else {
        s->enabled = 1u;
    }
    s->ram_magic = CESSB_RAM_MAGIC;
}

static void save_fram(CessbMainState *s) {
    s->fram_writes++;
    s->fram[0] = CESSB_FRAM_MAGIC;
    s->fram[1] = s->enabled;
}

static uint16_t queue_56(CessbMainState *s, uint8_t cmd, uint16_t arg) {
    ensure_loaded(s);
    if (s->enabled == 0u && (arg & 0x0FFFu) != 0u) {
        arg |= CESSB_BYPASS_BIT;
    }
    s->last_cmd = cmd;
    s->last_arg = arg;
    s->push_calls++;
    return arg;
}

static uint8_t menu_ops(CessbMainState *s, uint8_t op, uint8_t val) {
    ensure_loaded(s);
    if (op == MB_OP_GET) return s->enabled;
    if (op == MB_OP_SET) {
        s->enabled = val ? 1u : 0u;
        s->dsp_last_queued_56 = 0xFFu;
        return s->enabled;
    }
    if (op == MB_OP_COMMIT) {
        save_fram(s);
        s->dsp_last_queued_56 = 0xFFu;
        return s->enabled;
    }
    return s->enabled;
}

int main(void) {
    /* 1. Fresh/blank FRAM defaults ON (1), bit 14 clear on PROC ON and PROC OFF. */
    CessbMainState s = { .fram = {0xFFu, 0xFFu}, .dsp_last_queued_56 = 50u };
    assert(menu_ops(&s, MB_OP_GET, 0) == 1u);
    assert(s.fram_reads == 1u);
    assert(s.fram_writes == 0u);
    assert(queue_56(&s, 0x56u, 0x1000u) == 0x1000u);
    assert(queue_56(&s, 0x56u, 68u) == 68u);
    assert(s.fram_reads == 1u); /* cached in RAM */

    /* 2. Toggle OFF via MB_OP_SET -> invalidates dsp_last_queued_56, sets bit 14 ONLY on PROC ON. */
    menu_ops(&s, MB_OP_SET, 0u);
    assert(s.enabled == 0u);
    assert(s.dsp_last_queued_56 == 0xFFu);
    assert(queue_56(&s, 0x56u, 0x1000u) == 0x1000u);        /* PROC OFF untouched */
    assert(queue_56(&s, 0x56u, 0x0000u) == 0x0000u);        /* zero level untouched */
    assert(queue_56(&s, 0x56u, 1u) == (0x4000u | 1u));      /* PROC 1 -> bypass */
    assert(queue_56(&s, 0x56u, 68u) == (0x4000u | 68u));    /* PROC 50 -> bypass */
    assert(queue_56(&s, 0x56u, 100u) == (0x4000u | 100u));  /* PROC 100 -> bypass */
    assert((s.last_arg & 0x8000u) == 0u);                   /* never sets bit 15 */

    /* 3. Commit persists [0xAA, 0] to FRAM and survives cold boot. */
    s.dsp_last_queued_56 = 68u;
    menu_ops(&s, MB_OP_COMMIT, 0u);
    assert(s.fram[0] == CESSB_FRAM_MAGIC && s.fram[1] == 0u);
    assert(s.dsp_last_queued_56 == 0xFFu);
    s.ram_magic = 0u;
    s.enabled = 1u;
    assert(queue_56(&s, 0x56u, 68u) == (0x4000u | 68u));
    assert(s.fram_reads == 2u);

    /* 4. Non-zero MB_OP_SET clamps to 1 and restores bit 14 = 0. */
    menu_ops(&s, MB_OP_SET, 7u);
    assert(s.enabled == 1u);
    assert(queue_56(&s, 0x56u, 68u) == 68u);

    /* 5. Corrupt FRAM value (> 1) safely falls back to default ON (1). */
    s.fram[0] = CESSB_FRAM_MAGIC;
    s.fram[1] = 2u;
    s.ram_magic = 0u;
    assert(menu_ops(&s, MB_OP_GET, 0u) == 1u);

    puts("cessb host C tests passed");
    return 0;
}
