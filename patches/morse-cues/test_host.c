/* Host C99 reference model & unit tests for patches/morse-cues. */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

enum mc_setting { MC_OFF = 0, MC_MODE = 1, MC_BAND = 2, MC_MODE_BAND = 3 };
enum mc_evt_bits { MC_EVT_MODE = 0x01, MC_EVT_BAND = 0x02 };
enum mc_pb_state { PB_IDLE = 0, PB_WAIT = 1, PB_MARK = 2, PB_SPACE = 3, PB_STOPPING = 4 };

static const uint8_t EVENT_MASK[4] = { 0x00, MC_EVT_MODE, MC_EVT_BAND, MC_EVT_MODE | MC_EVT_BAND };
static const char MODE_CHARS[10] = { 'L', 'U', 'C', 'C', 'A', 'F', 'R', 'R', 'D', 'D' };
static const char CURSOR_CHARS[6] = { 'U', 'C', 'R', 'D', 'A', 'F' };
static const char *const BAND_STRS[13] = {
    "160", "80", "60", "40", "30", "20", "17", "15", "12", "10", "6", "MW", "G"
};

struct morse_entry { char ch; uint8_t code; const char *itu; };
static const struct morse_entry MORSE_TABLE[] = {
    { '0', 0xfc, "-----" }, { '1', 0x7c, ".----" }, { '2', 0x3c, "..---" },
    { '3', 0x1c, "...--" }, { '4', 0x0c, "....-" }, { '5', 0x04, "....." },
    { '6', 0x84, "-...." }, { '7', 0xc4, "--..." }, { '8', 0xe4, "---.." },
    { '9', 0xf4, "----." }, { 'A', 0x60, ".-"    }, { 'C', 0xa8, "-.-."  },
    { 'D', 0x90, "-.."   }, { 'F', 0x28, "..-."  }, { 'G', 0xd0, "--."   },
    { 'L', 0x48, ".-.."  }, { 'M', 0xe0, "--"    }, { 'R', 0x50, ".-."   },
    { 'U', 0x30, "..-"   }, { 'W', 0x70, ".--"   },
};

static uint8_t lookup_morse(char ch) {
    for (size_t i = 0; i < sizeof(MORSE_TABLE) / sizeof(MORSE_TABLE[0]); ++i) {
        if (MORSE_TABLE[i].ch == ch) return MORSE_TABLE[i].code;
    }
    return 0;
}

static void decode_morse_code(uint8_t code, char *out) {
    size_t n = 0;
    while (code != 0x80 && n < 8) {
        bool dah = (code & 0x80) != 0;
        code = (uint8_t)(code << 1);
        out[n++] = dah ? '-' : '.';
    }
    out[n] = '\0';
}

struct radio_env {
    uint8_t fram[4];
    uint8_t mode;
    uint8_t band;
    uint8_t cursor;
    uint8_t popup_flags;
    uint8_t beep_level;
    bool tx_or_lockout;
    bool stock_tpu3_busy;
    bool our_tone_on;
    unsigned stops_called;
    unsigned starts_called;
};

struct mc_state {
    bool loaded;
    bool synced;
    bool in_mode_popup;
    bool cur_ch_valid;
    uint8_t setting;
    uint8_t last_mode;
    uint8_t last_band;
    uint8_t last_cursor;
    char last_cur_ch;
    enum mc_pb_state pb;
    uint8_t timer;
    uint8_t cur_bits;
    uint8_t q_pos;
    uint8_t q_len;
    char q_buf[6];
};

static void mc_load(struct mc_state *s, struct radio_env *e) {
    if (s->loaded) return;
    if (e->fram[0] == 'M' && e->fram[1] == 1 && e->fram[2] <= 3) {
        s->setting = e->fram[2];
    } else {
        s->setting = MC_OFF;
    }
    s->loaded = true;
}

static void mc_abort(struct mc_state *s, struct radio_env *e) {
    if (s->pb == PB_MARK && !e->stock_tpu3_busy && e->our_tone_on) {
        e->our_tone_on = false;
        e->stops_called++;
    }
    s->pb = PB_IDLE;
    s->timer = 0;
    s->cur_bits = 0;
    s->q_pos = 0;
    s->q_len = 0;
}

static void mc_arm(struct mc_state *s, struct radio_env *e, const char *str) {
    size_t len = strlen(str);
    if (len > 6) len = 6;
    memcpy(s->q_buf, str, len);
    s->q_len = (uint8_t)len;
    if (e->beep_level == 0) {
        mc_abort(s, e);
        return;
    }
    if (s->pb == PB_MARK && !e->stock_tpu3_busy && e->our_tone_on) {
        e->our_tone_on = false;
        e->stops_called++;
    }
    s->q_pos = 0;
    s->cur_bits = 0;
    s->pb = PB_WAIT;
    s->timer = 50;
}

static void mc_step_pb(struct mc_state *s, struct radio_env *e, char *emitted, size_t *en) {
    if (s->pb == PB_IDLE) return;
    if (e->beep_level == 0) { mc_abort(s, e); return; }
    if (s->pb == PB_WAIT) {
        if (e->stock_tpu3_busy) {
            if (s->timer == 0 || --s->timer == 0) s->pb = PB_IDLE;
            return;
        }
        goto next_elem;
    }
    if (s->pb == PB_MARK) {
        if (e->stock_tpu3_busy || !e->our_tone_on) {
            s->pb = PB_IDLE;
            return;
        }
        if (s->timer > 0 && --s->timer > 0) return;
        e->our_tone_on = false;
        e->stops_called++;
        if (s->cur_bits == 0x80) {
            if (s->q_pos < s->q_len) {
                s->pb = PB_SPACE;
                s->timer = 18;
            } else {
                s->pb = PB_IDLE;
            }
        } else {
            s->pb = PB_SPACE;
            s->timer = 6;
        }
        return;
    }
    if (s->pb == PB_SPACE) {
        if (e->stock_tpu3_busy) { s->pb = PB_IDLE; return; }
        if (s->timer > 0 && --s->timer > 0) return;
        goto next_elem;
    }
    return;

next_elem:
    if (s->cur_bits == 0 || s->cur_bits == 0x80) {
        if (s->q_pos >= s->q_len) { s->pb = PB_IDLE; return; }
        char ch = s->q_buf[s->q_pos++];
        if (ch == ' ') {
            if (emitted) emitted[(*en)++] = ' ';
            s->cur_bits = 0;
            s->pb = PB_SPACE;
            s->timer = 30;
            return;
        }
        s->cur_bits = lookup_morse(ch);
        if (!s->cur_bits) goto next_elem;
        if (emitted && *en > 0 && emitted[*en - 1] != ' ') emitted[(*en)++] = '/';
    }
    if (e->stock_tpu3_busy) { s->pb = PB_WAIT; s->timer = 50; return; }
    bool dah = (s->cur_bits & 0x80) != 0;
    s->cur_bits = (uint8_t)(s->cur_bits << 1);
    s->pb = PB_MARK;
    s->timer = dah ? 18 : 6;
    e->our_tone_on = true;
    e->starts_called++;
    if (emitted) emitted[(*en)++] = dah ? '-' : '.';
}

static void mc_tick(struct mc_state *s, struct radio_env *e, char *emitted, size_t *en) {
    mc_load(s, e);
    if (s->setting == MC_OFF || e->tx_or_lockout) {
        mc_abort(s, e);
        s->last_mode = e->mode;
        s->last_band = e->band;
        s->synced = true;
        s->in_mode_popup = false;
        s->cur_ch_valid = false;
        return;
    }
    if (!s->synced) {
        s->last_mode = e->mode;
        s->last_band = e->band;
        s->synced = true;
        return;
    }
    uint8_t mask = EVENT_MASK[s->setting];
    if (e->popup_flags & 0x20) {
        if (!s->in_mode_popup) {
            s->in_mode_popup = true;
            s->cur_ch_valid = false;
            s->last_cursor = e->cursor;
        } else if (e->cursor != s->last_cursor) {
            s->last_cursor = e->cursor;
            if ((mask & MC_EVT_MODE) && e->cursor < 6) {
                char c = CURSOR_CHARS[e->cursor];
                s->last_cur_ch = c;
                s->cur_ch_valid = true;
                char tmp[2] = { c, '\0' };
                mc_arm(s, e, tmp);
            }
        }
        mc_step_pb(s, e, emitted, en);
        return;
    }
    bool had_cur_ch = s->cur_ch_valid;
    s->in_mode_popup = false;
    s->cur_ch_valid = false;

    bool band_chg = false;
    char mode_ch = 0;
    if (e->band != s->last_band) {
        s->last_band = e->band;
        if ((mask & MC_EVT_BAND) && e->band < 13) band_chg = true;
    }
    if (e->mode != s->last_mode) {
        s->last_mode = e->mode;
        if ((mask & MC_EVT_MODE) && e->mode < 10) {
            char c = MODE_CHARS[e->mode];
            if (!(had_cur_ch && c == s->last_cur_ch)) mode_ch = c;
        }
    }
    if (band_chg || mode_ch) {
        char buf[8] = {0};
        if (band_chg) strcat(buf, BAND_STRS[e->band]);
        if (band_chg && mode_ch) strcat(buf, " ");
        if (mode_ch) {
            size_t l = strlen(buf);
            buf[l] = mode_ch;
            buf[l + 1] = '\0';
        }
        mc_arm(s, e, buf);
    }
    mc_step_pb(s, e, emitted, en);
}

int main(void) {
    /* 1. Verify every ITU Morse encoding matches its canonical dot/dash string. */
    for (size_t i = 0; i < sizeof(MORSE_TABLE) / sizeof(MORSE_TABLE[0]); ++i) {
        char out[16];
        decode_morse_code(MORSE_TABLE[i].code, out);
        assert(strcmp(out, MORSE_TABLE[i].itu) == 0);
    }

    /* 2. Default OFF on erased FRAM -> completely silent. */
    struct radio_env env = { .fram = {0xff, 0xff, 0xff, 0xff}, .mode = 0, .band = 3, .beep_level = 10 };
    struct mc_state st = {0};
    char log[64] = {0};
    size_t log_n = 0;
    mc_tick(&st, &env, log, &log_n);
    assert(st.setting == MC_OFF);
    env.mode = 1; env.band = 5;
    for (int i = 0; i < 100; ++i) mc_tick(&st, &env, log, &log_n);
    assert(env.starts_called == 0 && log_n == 0);

    /* 3. MODE+BAND combined cue: 40m LSB -> 20m USB emits "20 U". */
    env.fram[0] = 'M'; env.fram[1] = 1; env.fram[2] = MC_MODE_BAND;
    memset(&st, 0, sizeof(st));
    env.mode = 0; env.band = 3; env.starts_called = 0; env.stops_called = 0;
    mc_tick(&st, &env, log, &log_n); /* sync baseline */
    env.band = 5; env.mode = 1; /* 20m USB */
    for (int i = 0; i < 400; ++i) mc_tick(&st, &env, log, &log_n);
    log[log_n] = '\0';
    assert(strcmp(log, "..---/----- ..-") == 0);
    assert(env.starts_called == env.stops_called && !env.our_tone_on);

    /* 4. MODE only suppresses band cues; BAND only suppresses mode cues. */
    st.setting = MC_MODE;
    log_n = 0;
    env.band = 7; /* 15m, same mode */
    for (int i = 0; i < 100; ++i) mc_tick(&st, &env, log, &log_n);
    assert(log_n == 0);
    st.setting = MC_BAND;
    env.mode = 2; /* CW, same band */
    for (int i = 0; i < 100; ++i) mc_tick(&st, &env, log, &log_n);
    assert(log_n == 0);

    /* 5. Mode Select scroll plays C, committing CW does not double-play. */
    st.setting = MC_MODE;
    env.mode = 1; env.cursor = 0; env.popup_flags = 0;
    mc_tick(&st, &env, log, &log_n);
    for (int i = 0; i < 100; ++i) mc_tick(&st, &env, log, &log_n);
    log_n = 0;
    env.popup_flags = 0x20;
    mc_tick(&st, &env, log, &log_n); /* open at SSB */
    assert(log_n == 0);
    env.cursor = 1; /* scroll to CW -> 'C' */
    for (int i = 0; i < 120; ++i) mc_tick(&st, &env, log, &log_n);
    log[log_n] = '\0';
    assert(strcmp(log, "-.-.") == 0);
    log_n = 0;
    env.popup_flags = 0; env.mode = 2; /* commit CW */
    for (int i = 0; i < 120; ++i) mc_tick(&st, &env, log, &log_n);
    assert(log_n == 0);

    /* 6. Fast cancel-and-restart + TX lockout + Menu 05-04 mute + stock preemption yield. */
    env.mode = 4; /* AM -> .- */
    mc_tick(&st, &env, log, &log_n);
    assert(env.our_tone_on);
    env.tx_or_lockout = true;
    mc_tick(&st, &env, log, &log_n);
    assert(!env.our_tone_on && st.pb == PB_IDLE);
    env.tx_or_lockout = false;
    env.mode = 5; /* FM */
    mc_tick(&st, &env, log, &log_n);
    assert(env.our_tone_on);
    unsigned stops_before = env.stops_called;
    env.stock_tpu3_busy = true; /* stock preempted TPU3 -> yield without stopping! */
    mc_tick(&st, &env, log, &log_n);
    assert(env.stops_called == stops_before && st.pb == PB_IDLE);
    env.stock_tpu3_busy = false; env.our_tone_on = false;
    env.beep_level = 0; env.mode = 0;
    for (int i = 0; i < 50; ++i) mc_tick(&st, &env, log, &log_n);
    assert(!env.our_tone_on);

    puts("morse-cues host C tests passed");
    return 0;
}
