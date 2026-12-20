/*
 * Host C99 unit tests for patches/idle-sleep (MAIN + PANEL sleep guards and
 * PANEL vector_irq0 SSBY restoration).
 */

#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define SBYCR_STOCK_STANDBY 0xc8u
#define SBYCR_SSBY_MASK     0x80u
#define SCI_SSR_RDRF        0x40u
#define MAIN_PANEL_ACK_BIT  0x20u
#define PANEL_LINK_BUSY_MSK 0x33u

typedef struct {
    uint8_t tx_rx_seq_state;
    uint8_t scope_sweep_state;
    uint8_t cat_rx_queue_count;
    uint8_t cat_rx_parser_state;
    uint8_t panel_link_flags;
    uint8_t io_ssr_2;
    uint8_t io_ssr_4;
    uint8_t io_ssr_5;
    uint8_t main_dial_counter;
    uint8_t tick_prev_isr_count;
    uint8_t io_sbycr;
    unsigned freq_tx_task_calls;
    unsigned cat_timeout_calls;
    unsigned sleep_calls;
} IdleSleepMainState;

typedef struct {
    uint32_t rx_ring_read_ptr;
    uint32_t rx_ring_write_ptr;
    uint8_t link_status_flags;
    uint8_t io_ssr_4;
    uint8_t tick_isr_counter;
    uint8_t tick_prev_isr_count;
    uint8_t io_sbycr;
    unsigned key_input_calls;
    unsigned delay_40_calls;
    unsigned sleep_calls;
} IdleSleepPanelState;

static void main_idle_step(IdleSleepMainState *s) {
    if (s->cat_rx_queue_count != 0u && s->cat_rx_parser_state != 0u) {
        s->cat_timeout_calls++;
        return;
    }
    s->freq_tx_task_calls++;
    if (s->tx_rx_seq_state != 0u) return;
    if (s->scope_sweep_state != 0u) return;
    if (s->cat_rx_queue_count != 0u) return;
    if (s->cat_rx_parser_state != 0u) return;
    if ((s->panel_link_flags & MAIN_PANEL_ACK_BIT) != 0u) return;
    if ((s->io_ssr_2 & SCI_SSR_RDRF) != 0u) return;
    if ((s->io_ssr_4 & SCI_SSR_RDRF) != 0u) return;
    if ((s->io_ssr_5 & SCI_SSR_RDRF) != 0u) return;
    if (s->main_dial_counter != s->tick_prev_isr_count) return;

    s->io_sbycr &= (uint8_t)~SBYCR_SSBY_MASK;
    s->sleep_calls++;
}

static void panel_idle_step(IdleSleepPanelState *s) {
    s->key_input_calls++;
    if (s->rx_ring_read_ptr != s->rx_ring_write_ptr) return;
    if ((s->link_status_flags & PANEL_LINK_BUSY_MSK) != 0u) return;
    if ((s->io_ssr_4 & SCI_SSR_RDRF) != 0u) return;
    if (s->tick_isr_counter != s->tick_prev_isr_count) return;

    s->io_sbycr &= (uint8_t)~SBYCR_SSBY_MASK;
    s->sleep_calls++;
}

static void panel_irq0_hook(IdleSleepPanelState *s) {
    s->delay_40_calls++;
    s->io_sbycr = SBYCR_STOCK_STANDBY;
}

static IdleSleepMainState make_idle_main(void) {
    IdleSleepMainState s;
    memset(&s, 0, sizeof(s));
    s.panel_link_flags = 0x80u; /* PANEL ready, no pending ACK */
    s.io_ssr_2 = 0x84u;         /* TDRE | TEND, RDRF=0 */
    s.io_ssr_4 = 0x84u;
    s.io_ssr_5 = 0x84u;
    s.main_dial_counter = 42u;
    s.tick_prev_isr_count = 42u;
    s.io_sbycr = SBYCR_STOCK_STANDBY;
    return s;
}

static IdleSleepPanelState make_idle_panel(void) {
    IdleSleepPanelState s;
    memset(&s, 0, sizeof(s));
    s.rx_ring_read_ptr = 0x00ff2010u;
    s.rx_ring_write_ptr = 0x00ff2010u;
    s.link_status_flags = 0x80u; /* awaiting ACK, bits 0,1,4,5 clear */
    s.io_ssr_4 = 0x84u;          /* TDRE | TEND, RDRF=0 */
    s.tick_isr_counter = 17u;
    s.tick_prev_isr_count = 17u;
    s.io_sbycr = SBYCR_STOCK_STANDBY;
    return s;
}

static void test_main_sleep_and_guards(void) {
    /* Quiet RX enters CPU sleep and clears SSBY while preserving STS/OPE */
    IdleSleepMainState s = make_idle_main();
    main_idle_step(&s);
    assert(s.freq_tx_task_calls == 1u);
    assert(s.sleep_calls == 1u);
    assert(s.io_sbycr == 0x48u);

    /* Each active guard skips SLEEP without mutating SBYCR */
    s = make_idle_main();
    s.tx_rx_seq_state = 1u;
    main_idle_step(&s);
    assert(s.freq_tx_task_calls == 1u && s.sleep_calls == 0u && s.io_sbycr == SBYCR_STOCK_STANDBY);

    s = make_idle_main();
    s.scope_sweep_state = 3u;
    main_idle_step(&s);
    assert(s.sleep_calls == 0u && s.io_sbycr == SBYCR_STOCK_STANDBY);

    s = make_idle_main();
    s.cat_rx_queue_count = 1u;
    main_idle_step(&s);
    assert(s.freq_tx_task_calls == 1u && s.cat_timeout_calls == 0u && s.sleep_calls == 0u &&
           s.io_sbycr == SBYCR_STOCK_STANDBY);

    /* Mid-command CAT RX alone calls stock frequency_tx_task but stays awake */
    s = make_idle_main();
    s.cat_rx_parser_state = 8u;
    main_idle_step(&s);
    assert(s.freq_tx_task_calls == 1u && s.cat_timeout_calls == 0u && s.sleep_calls == 0u &&
           s.io_sbycr == SBYCR_STOCK_STANDBY);

    /* Queued + mid-command CAT burst defers cat_command_poll via cat_rx_timeout_tick */
    s = make_idle_main();
    s.cat_rx_queue_count = 2u;
    s.cat_rx_parser_state = 8u;
    main_idle_step(&s);
    assert(s.freq_tx_task_calls == 0u && s.cat_timeout_calls == 1u && s.sleep_calls == 0u &&
           s.io_sbycr == SBYCR_STOCK_STANDBY);

    s = make_idle_main();
    s.panel_link_flags |= MAIN_PANEL_ACK_BIT;
    main_idle_step(&s);
    assert(s.sleep_calls == 0u && s.io_sbycr == SBYCR_STOCK_STANDBY);

    s = make_idle_main();
    s.io_ssr_2 |= SCI_SSR_RDRF;
    main_idle_step(&s);
    assert(s.sleep_calls == 0u && s.io_sbycr == SBYCR_STOCK_STANDBY);

    s = make_idle_main();
    s.io_ssr_4 |= SCI_SSR_RDRF;
    main_idle_step(&s);
    assert(s.sleep_calls == 0u && s.io_sbycr == SBYCR_STOCK_STANDBY);

    s = make_idle_main();
    s.io_ssr_5 |= SCI_SSR_RDRF;
    main_idle_step(&s);
    assert(s.sleep_calls == 0u && s.io_sbycr == SBYCR_STOCK_STANDBY);

    s = make_idle_main();
    s.main_dial_counter = 43u;
    main_idle_step(&s);
    assert(s.sleep_calls == 0u && s.io_sbycr == SBYCR_STOCK_STANDBY);
}

static void test_panel_sleep_guards_and_irq0_restore(void) {
    /* Quiet PANEL enters CPU sleep and clears SSBY while preserving STS/OPE */
    IdleSleepPanelState s = make_idle_panel();
    panel_idle_step(&s);
    assert(s.key_input_calls == 1u);
    assert(s.sleep_calls == 1u);
    assert(s.io_sbycr == 0x48u);

    /* Power-loss IRQ0 restores SSBY = 1 (0xc8) after delay_40_iters */
    panel_irq0_hook(&s);
    assert(s.delay_40_calls == 1u);
    assert(s.io_sbycr == SBYCR_STOCK_STANDBY);

    /* Unread RX ring bytes skip SLEEP */
    s = make_idle_panel();
    s.rx_ring_write_ptr = 0x00ff2030u;
    panel_idle_step(&s);
    assert(s.key_input_calls == 1u && s.sleep_calls == 0u && s.io_sbycr == SBYCR_STOCK_STANDBY);

    /* Pending link_status_flags (0x01, 0x02, 0x10, 0x20) skip SLEEP */
    const uint8_t busy_bits[] = {0x01u, 0x02u, 0x10u, 0x20u};
    for (size_t i = 0; i < sizeof(busy_bits); i++) {
        s = make_idle_panel();
        s.link_status_flags = busy_bits[i];
        panel_idle_step(&s);
        assert(s.sleep_calls == 0u && s.io_sbycr == SBYCR_STOCK_STANDBY);
    }

    /* Pending SCI4 RDRF skips SLEEP */
    s = make_idle_panel();
    s.io_ssr_4 |= SCI_SSR_RDRF;
    panel_idle_step(&s);
    assert(s.sleep_calls == 0u && s.io_sbycr == SBYCR_STOCK_STANDBY);

    /* Pending 1 ms TGI3A tick skips SLEEP */
    s = make_idle_panel();
    s.tick_isr_counter = 18u;
    panel_idle_step(&s);
    assert(s.sleep_calls == 0u && s.io_sbycr == SBYCR_STOCK_STANDBY);
}

int main(void) {
    test_main_sleep_and_guards();
    test_panel_sleep_guards_and_irq0_restore();
    puts("idle-sleep host C tests: 2/2 passed");
    return 0;
}
