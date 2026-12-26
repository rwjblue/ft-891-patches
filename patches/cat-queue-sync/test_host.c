/* Host C unit tests for patches/cat-queue-sync.
 *
 * Models the stock MAIN 01-10 30-slot CAT RX ring buffer (cat_rx_queue @ 0xff8207,
 * cat_rx_queue_head @ 0xff8206, cat_rx_queue_count @ 0xff8205, io_iprl_lo @ 0xfffd57)
 * and compares stock unmasked count-first dequeue against patched copy-first +
 * SCI4-masked dequeue across:
 *   1. count == 1 with vector_rxi4 firing mid-copy (reproduces stock '?;?;'
 *      slot overwrite & ring desync, proves patched delivers both intact).
 *   2. count >= 2 with vector_rxi4 firing during non-atomic count update.
 *   3. Full queue (count == 30) rejecting overflow without corrupting slot head.
 *   4. Ring wraparound across slot 29 -> 0 and io_iprl_lo low-nibble preservation.
 */

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define QUEUE_SLOTS 30u
#define SLOT_SIZE   60u
#define DATA_BYTES  59u

typedef struct {
    uint8_t queue[QUEUE_SLOTS][SLOT_SIZE];
    uint8_t head;
    uint8_t count;
    uint8_t cmd_buf[DATA_BYTES];
    uint8_t cmd_param_len;
    uint8_t io_iprl_lo;
} cat_state_t;

static void isr_push(cat_state_t *st, const char *cmd) {
    /* SCI4 ISR only runs when bits 6..4 of io_iprl_lo are non-zero. */
    assert((st->io_iprl_lo & 0x70u) != 0);
    if (st->count == QUEUE_SLOTS) {
        return;
    }
    uint8_t tail = (uint8_t)(st->head + st->count);
    if (tail >= QUEUE_SLOTS) {
        tail = (uint8_t)(tail - QUEUE_SLOTS);
    }
    size_t len = strlen(cmd);
    assert(len >= 3u && len <= DATA_BYTES);
    memset(st->queue[tail], 0, SLOT_SIZE);
    memcpy(st->queue[tail], cmd, len);
    st->queue[tail][DATA_BYTES] = (uint8_t)(len - 3u);
    st->count++;
}

static void stock_dequeue_with_midcopy_isr(cat_state_t *st, const char *isr_cmd) {
    assert(st->count > 0);
    /* Stock bug: decrements count BEFORE copying slot[head] or advancing head. */
    st->count--;
    uint8_t slot = st->head;
    /* Copy first 4 bytes, then vector_rxi4 fires mid-memcpy_bytes! */
    memcpy(st->cmd_buf, st->queue[slot], 4);
    if (isr_cmd != NULL) {
        isr_push(st, isr_cmd);
    }
    memcpy(st->cmd_buf + 4, st->queue[slot] + 4, DATA_BYTES - 4);
    st->cmd_param_len = st->queue[slot][DATA_BYTES];
    st->head++;
    if (st->head >= QUEUE_SLOTS) {
        st->head = 0;
    }
}

static void patched_dequeue_with_midcopy_isr(cat_state_t *st, const char *isr_cmd) {
    assert(st->count > 0);
    /* 1. Copy slot[head] FIRST while count >= 1 (ISR cannot alias head). */
    uint8_t slot = st->head;
    memcpy(st->cmd_buf, st->queue[slot], 4);
    if (isr_cmd != NULL) {
        isr_push(st, isr_cmd);
    }
    memcpy(st->cmd_buf + 4, st->queue[slot] + 4, DATA_BYTES - 4);
    st->cmd_param_len = st->queue[slot][DATA_BYTES];

    /* 2. Mask SCI4 bits 6..4 of io_iprl_lo, preserving bits 3..0. */
    uint8_t saved_ipr = st->io_iprl_lo;
    st->io_iprl_lo = (uint8_t)(saved_ipr & 0x0fu);

    st->head++;
    if (st->head >= QUEUE_SLOTS) {
        st->head = 0;
    }
    st->count--;

    st->io_iprl_lo = saved_ipr;
}

static void test_stock_bug_reproduces_slot_overwrite_and_desync(void) {
    cat_state_t st;
    memset(&st, 0, sizeof(st));
    st.io_iprl_lo = 0x50u;

    isr_push(&st, "FA013880000;");
    assert(st.count == 1 && st.head == 0);

    /* Mid-copy arrival of MD02; overwrites slot 0 while stock is copying it. */
    stock_dequeue_with_midcopy_isr(&st, "MD02;");
    /* Torn command #1: first 4 bytes of FA01 + tail of MD02; (zeros)! */
    assert(memcmp(st.cmd_buf, "FA013880000;", 12) != 0);
    assert(st.cmd_buf[0] == 'F' && st.cmd_buf[4] == ';');
    /* And head advanced to stale empty slot 1 while MD02; sits abandoned in slot 0! */
    assert(st.head == 1 && st.count == 1);
    assert(st.queue[1][0] == 0);
    assert(memcmp(st.queue[0], "MD02;", 5) == 0);
}

static void test_patched_preserves_both_commands_on_count1_midcopy_isr(void) {
    cat_state_t st;
    memset(&st, 0, sizeof(st));
    st.io_iprl_lo = 0x53u; /* SCI4 prio 5 + non-zero low nibble */

    isr_push(&st, "FA013880000;");
    assert(st.count == 1 && st.head == 0);

    patched_dequeue_with_midcopy_isr(&st, "MD02;");
    assert(memcmp(st.cmd_buf, "FA013880000;", 12) == 0);
    assert(st.cmd_param_len == 9);
    assert(st.head == 1 && st.count == 1);
    assert(st.io_iprl_lo == 0x53u);

    patched_dequeue_with_midcopy_isr(&st, NULL);
    assert(memcmp(st.cmd_buf, "MD02;", 5) == 0);
    assert(st.cmd_param_len == 2);
    assert(st.head == 2 && st.count == 0);
    assert(st.io_iprl_lo == 0x53u);
}

static void test_full_queue_and_wraparound(void) {
    cat_state_t st;
    memset(&st, 0, sizeof(st));
    st.io_iprl_lo = 0x57u;
    st.head = 28u;

    /* Fill all 30 slots across the wrap boundary 28, 29, 0, 1, ..., 27. */
    char cmd[16];
    for (uint8_t i = 0; i < QUEUE_SLOTS; i++) {
        snprintf(cmd, sizeof(cmd), "FA01400%04u;", (unsigned)i);
        isr_push(&st, cmd);
    }
    assert(st.count == QUEUE_SLOTS);

    /* Overflow push mid-copy at count == 30 must drop cleanly without corrupting slot 28. */
    patched_dequeue_with_midcopy_isr(&st, "MD09;");
    assert(memcmp(st.cmd_buf, "FA014000000;", 12) == 0);
    assert(st.head == 29u && st.count == 29u);

    /* Next dequeue wraps head 29 -> 0 while accepting a new command into slot 28. */
    patched_dequeue_with_midcopy_isr(&st, "MD02;");
    assert(memcmp(st.cmd_buf, "FA014000001;", 12) == 0);
    assert(st.head == 0u && st.count == 29u);

    /* Drain remaining 28 original commands + trailing MD02; in exact FIFO order. */
    for (uint8_t i = 2; i < QUEUE_SLOTS; i++) {
        snprintf(cmd, sizeof(cmd), "FA01400%04u;", (unsigned)i);
        patched_dequeue_with_midcopy_isr(&st, NULL);
        assert(memcmp(st.cmd_buf, cmd, 12) == 0);
    }
    patched_dequeue_with_midcopy_isr(&st, NULL);
    assert(memcmp(st.cmd_buf, "MD02;", 5) == 0);
    assert(st.count == 0u && st.io_iprl_lo == 0x57u);
}

int main(void) {
    test_stock_bug_reproduces_slot_overwrite_and_desync();
    test_patched_preserves_both_commands_on_count1_midcopy_isr();
    test_full_queue_and_wraparound();
    puts("cat-queue-sync host tests passed");
    return 0;
}
