/* Host C99 behavioral model for patches/spectral-dnr MAIN 01-10 Menu 19-16 toggle. */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>

#define SDNR_FRAM_MAGIC 0xAAu
#define SDNR_RAM_MAGIC  0x5344u
#define SDNR_DSP_OPCODE 0x48u

#define MB_OP_GET    0u
#define MB_OP_SET    1u
#define MB_OP_COMMIT 2u

typedef struct {
    uint8_t fram[2];
    uint16_t ram_magic;
    uint8_t enabled;
    uint8_t last_sent;
    uint8_t dsp_last_dnr_level;
    uint8_t pushed_cmds[8];
    uint16_t pushed_args[8];
    unsigned push_cnt;
    unsigned fram_reads;
    unsigned fram_writes;
} SdnrMainState;

static void ensure_loaded(SdnrMainState *s) {
    if (s->ram_magic == SDNR_RAM_MAGIC) return;
    s->fram_reads++;
    if (s->fram[0] == SDNR_FRAM_MAGIC && s->fram[1] < 2u) {
        s->enabled = s->fram[1];
    } else {
        s->enabled = 1u;
    }
    s->last_sent = 0xFFu;
    s->ram_magic = SDNR_RAM_MAGIC;
}

static void save_fram(SdnrMainState *s) {
    s->fram_writes++;
    s->fram[0] = SDNR_FRAM_MAGIC;
    s->fram[1] = s->enabled;
}

static void push_cmd(SdnrMainState *s, uint8_t cmd, uint16_t arg) {
    assert(s->push_cnt < 8u);
    s->pushed_cmds[s->push_cnt] = cmd;
    s->pushed_args[s->push_cnt] = arg;
    s->push_cnt++;
}

static void queue_45(SdnrMainState *s, uint16_t level) {
    ensure_loaded(s);
    if (s->last_sent != s->enabled) {
        s->last_sent = s->enabled;
        push_cmd(s, SDNR_DSP_OPCODE, s->enabled);
    }
    push_cmd(s, 0x45u, level);
}

static uint8_t menu_ops(SdnrMainState *s, uint8_t op, uint8_t val) {
    ensure_loaded(s);
    if (op == MB_OP_GET) return s->enabled;
    if (op == MB_OP_SET) {
        s->enabled = val ? 1u : 0u;
        if (s->last_sent != s->enabled) {
            s->last_sent = s->enabled;
            push_cmd(s, SDNR_DSP_OPCODE, s->enabled);
        }
        return s->enabled;
    }
    if (op == MB_OP_COMMIT) {
        save_fram(s);
        if (s->last_sent != s->enabled) {
            s->last_sent = s->enabled;
            push_cmd(s, SDNR_DSP_OPCODE, s->enabled);
        }
        return s->enabled;
    }
    return s->enabled;
}

int main(void) {
    /* 1. Blank FRAM defaults SPECTRAL (1); first DNR sync sends 0x48=1 then 0x45. */
    SdnrMainState s = { .fram = {0xFFu, 0xFFu}, .dsp_last_dnr_level = 0u };
    assert(menu_ops(&s, MB_OP_GET, 0) == 1u);
    assert(s.fram_reads == 1u && s.fram_writes == 0u);
    queue_45(&s, 6u);
    assert(s.push_cnt == 2u);
    assert(s.pushed_cmds[0] == 0x48u && s.pushed_args[0] == 1u);
    assert(s.pushed_cmds[1] == 0x45u && s.pushed_args[1] == 6u);

    /* 2. Subsequent DNR level change skips redundant 0x48. */
    s.push_cnt = 0u;
    queue_45(&s, 10u);
    assert(s.push_cnt == 1u);
    assert(s.pushed_cmds[0] == 0x45u && s.pushed_args[0] == 10u);

    /* 3. Toggle to YAESU (0) pushes 0x48=0 immediately; next 0x45 skips duplicate 0x48. */
    s.push_cnt = 0u;
    menu_ops(&s, MB_OP_SET, 0u);
    assert(s.enabled == 0u && s.last_sent == 0u);
    assert(s.push_cnt == 1u);
    assert(s.pushed_cmds[0] == 0x48u && s.pushed_args[0] == 0u);
    s.push_cnt = 0u;
    queue_45(&s, 10u);
    assert(s.push_cnt == 1u);
    assert(s.pushed_cmds[0] == 0x45u && s.pushed_args[0] == 10u);

    /* 4. Commit persists [0xAA, 0] and survives cold boot. */
    menu_ops(&s, MB_OP_COMMIT, 0u);
    assert(s.fram[0] == SDNR_FRAM_MAGIC && s.fram[1] == 0u);
    s.ram_magic = 0u;
    s.enabled = 1u;
    s.push_cnt = 0u;
    queue_45(&s, 3u);
    assert(s.fram_reads == 2u);
    assert(s.push_cnt == 2u);
    assert(s.pushed_cmds[0] == 0x48u && s.pushed_args[0] == 0u);
    assert(s.pushed_cmds[1] == 0x45u && s.pushed_args[1] == 3u);

    /* 5. Corrupt FRAM byte >= 2 falls back safely to SPECTRAL (1). */
    s.ram_magic = 0u;
    s.fram[1] = 7u;
    assert(menu_ops(&s, MB_OP_GET, 0) == 1u);

    printf("spectral-dnr host model OK\n");
    return 0;
}
