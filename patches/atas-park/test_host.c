/* Host C99 reference model & unit tests for patches/atas-park. */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

enum ap_state { ST_IDLE = 0, ST_PARKING = 1, ST_BRAKING = 2, ST_TOAST = 3 };
enum ap_res { RES_NONE = 0, RES_DONE = 1, RES_ABORT = 2, RES_FAULT = 3 };
enum ap_toast { T_NONE = 0, T_PARKED = 1, T_ABORT = 2, T_FAULT = 3, T_SET_ATAS = 4 };

struct radio {
    bool is_atas;
    bool idle_rx;
    bool ptt_pressed;
    bool overcurrent;
    uint8_t active_flags;    /* bit 5=busy, bit 4=TX, bit 1=oc, bit 0=motor */
    uint8_t persisted_flags; /* bit 7=DOWN(1)/UP(0), bit 6=known(1) */
    uint8_t dac_ch10;        /* 0x00=off, 0x51=down, 0x60=brake, 0xff=up */
    uint32_t last_freq_hz;
    unsigned tx_requests;
    unsigned complete_beeps;
    unsigned err_beeps;
    unsigned fram_17c_saves;
    unsigned fram_freq_saves;
};

struct ap {
    enum ap_state state;
    enum ap_res result;
    uint16_t timer;
    enum ap_toast toast;
    bool abort_req;
    bool swallow;
};

static void begin_brake(struct ap *a, struct radio *r, enum ap_res res) {
    a->result = res;
    a->state = ST_BRAKING;
    a->abort_req = false;
    a->timer = 10;
    r->active_flags |= 0x01;
    r->dac_ch10 = 0x60;
}

static void ap_invoke(struct ap *a, struct radio *r) {
    if (a->state == ST_PARKING) { a->abort_req = true; return; }
    if (a->state == ST_BRAKING) return;
    if (!r->is_atas) {
        a->state = ST_TOAST;
        a->toast = T_SET_ATAS;
        a->timer = 200;
        r->err_beeps++;
        return;
    }
    if (!r->idle_rx || r->ptt_pressed || (r->active_flags & 0xb0) || r->overcurrent) {
        r->err_beeps++;
        return;
    }
    r->active_flags &= (uint8_t)~0x02;
    r->active_flags |= 0x21; /* busy + motor, NEVER bit 4 TX */
    r->persisted_flags = (uint8_t)((r->persisted_flags & ~0x40) | 0x80);
    r->fram_17c_saves++;
    r->dac_ch10 = 0x51; /* DOWN DC */
    a->state = ST_PARKING;
    a->result = RES_NONE;
    a->toast = T_NONE;
    a->abort_req = false;
    a->swallow = false;
    a->timer = 6000;
}

static bool ap_key(struct ap *a, uint8_t phase) {
    if (a->state == ST_PARKING && (phase == 0 || phase == 3)) {
        a->abort_req = true;
        a->swallow = true;
        return true;
    }
    if (a->swallow) {
        if (phase == 1 || phase == 5) a->swallow = false;
        return true;
    }
    return false;
}

static void ap_tick(struct ap *a, struct radio *r) {
    assert((r->active_flags & 0x10) == 0); /* NEVER request TX! */
    if (a->state == ST_IDLE) return;
    if (a->state == ST_PARKING) {
        if (r->overcurrent || (r->active_flags & 0x02)) {
            begin_brake(a, r, RES_FAULT);
            return;
        }
        if (a->abort_req || !r->is_atas || !r->idle_rx || r->ptt_pressed || !(r->active_flags & 0x20)) {
            begin_brake(a, r, RES_ABORT);
            return;
        }
        if (--a->timer == 0) begin_brake(a, r, RES_DONE);
        return;
    }
    if (a->state == ST_BRAKING) {
        if (--a->timer > 0) return;
        r->dac_ch10 = 0x00;
        r->active_flags &= (uint8_t)~0x21;
        if (a->result == RES_DONE) {
            r->last_freq_hz = 60000000u;
            r->persisted_flags = (uint8_t)((r->persisted_flags | 0x40) & ~0x80);
            r->fram_freq_saves++;
            r->fram_17c_saves++;
            r->complete_beeps++;
            a->toast = T_PARKED;
        } else {
            r->persisted_flags &= (uint8_t)~0x40;
            r->fram_17c_saves++;
            if (a->result == RES_ABORT) {
                r->err_beeps++;
                a->toast = T_ABORT;
            } else {
                a->toast = T_FAULT;
            }
        }
        a->state = ST_TOAST;
        a->timer = 200;
        return;
    }
    if (a->state == ST_TOAST) {
        if (--a->timer == 0) { a->state = ST_IDLE; a->toast = T_NONE; }
    }
}

int main(void) {
    /* 1. Refuses cleanly when Menu 16-15 != ATAS. */
    struct radio r = { .is_atas = false, .idle_rx = true };
    struct ap a = {0};
    ap_invoke(&a, &r);
    assert(a.state == ST_TOAST && a.toast == T_SET_ATAS && r.dac_ch10 == 0 && r.err_beeps == 1);

    /* 2. Full 60 s RF-free retract -> 100 ms brake -> 0x00 off -> 60 MHz + bit6=1 bit7=0. */
    r = (struct radio){ .is_atas = true, .idle_rx = true, .last_freq_hz = 7100000u, .persisted_flags = 0x40 };
    a = (struct ap){0};
    ap_invoke(&a, &r);
    assert(a.state == ST_PARKING && r.dac_ch10 == 0x51 && (r.active_flags & 0x30) == 0x20);
    /* Releasing launch key (phase 1/5) must NOT abort! */
    assert(!ap_key(&a, 1) && !ap_key(&a, 5) && !a.abort_req);
    for (int i = 0; i < 6000; ++i) ap_tick(&a, &r);
    assert(a.state == ST_BRAKING && r.dac_ch10 == 0x60 && a.timer == 10);
    for (int i = 0; i < 10; ++i) ap_tick(&a, &r);
    assert(a.state == ST_TOAST && a.toast == T_PARKED && r.dac_ch10 == 0x00);
    assert((r.active_flags & 0x31) == 0 && r.complete_beeps == 1);
    assert(r.last_freq_hz == 60000000u && (r.persisted_flags & 0xc0) == 0x40);
    /* Next TNR on 40 m (7.1 MHz < 60 MHz) sees bit6=1 and 60 MHz > 7.1 MHz -> UP (extend)! */

    /* 3. Instant front-panel key abort clears bit 6 (unknown position) and swallows release. */
    a = (struct ap){0};
    ap_invoke(&a, &r);
    for (int i = 0; i < 100; ++i) ap_tick(&a, &r);
    assert(ap_key(&a, 0) && a.abort_req && a.swallow);
    assert(ap_key(&a, 1) && !a.swallow);
    ap_tick(&a, &r);
    assert(a.state == ST_BRAKING && r.dac_ch10 == 0x60);
    for (int i = 0; i < 10; ++i) ap_tick(&a, &r);
    assert(a.state == ST_TOAST && a.toast == T_ABORT && r.dac_ch10 == 0x00);
    assert((r.persisted_flags & 0x40) == 0 && r.err_beeps == 1);

    /* 4. Overcurrent fault aborts cleanly into PARK FAULT without double beep. */
    a = (struct ap){0};
    r.err_beeps = 0;
    ap_invoke(&a, &r);
    r.overcurrent = true;
    ap_tick(&a, &r);
    assert(a.state == ST_BRAKING && a.result == RES_FAULT);
    for (int i = 0; i < 10; ++i) ap_tick(&a, &r);
    assert(a.state == ST_TOAST && a.toast == T_FAULT && r.err_beeps == 0);
    assert((r.persisted_flags & 0x40) == 0 && r.dac_ch10 == 0x00);

    puts("atas-park host C tests passed");
    return 0;
}
