/* Host model of the MAIN consumer, not linked into any radio image. */
#ifndef RX_DECODER_H
#define RX_DECODER_H

#include <stdint.h>
#include <string.h>

enum rx_mode { RX_OFF, RX_CW, RX_RTTY };
enum decision { QUIET = 0, INVALID = 1, MARK = 2, SPACE = 3 };

struct decoder {
    char line[15]; /* Page 4 field, space padded, NOT NUL terminated */
    enum rx_mode mode;
    uint8_t synced, sequence;
    uint8_t dot, down, duration, debounce, path, word_gap;
    uint8_t marks, phase, bit, code, figures;
};

/* Reset on RX exit, link loss, re-tune or settings change. */
static void decoder_reset(struct decoder *d, enum rx_mode mode, unsigned wpm)
{
    memset(d, 0, sizeof(*d));
    memset(d->line, ' ', sizeof(d->line));
    d->mode = mode;
    d->dot = wpm >= 10 && wpm <= 35 ? (300 + wpm / 2) / wpm : 15;
    d->path = 1;
}

static void append(struct decoder *d, char c)
{
    memmove(d->line, d->line + 1, sizeof(d->line) - 1);
    d->line[sizeof(d->line) - 1] = c;
}

static void cw_frame(struct decoder *d, int down)
{
    /* Binary heap: root 1, dot = left, dash = right. */
    static const char morse[] =
        "  ETIANMSURWDKGO"
        "HVF L PJBXCYZQ  "
        "54 3   2       1"
        "6=/     7   8 90";
    if (d->duration < 255) d->duration++;
    if (down == d->down) {
        d->debounce = 0;
    } else if (++d->debounce == 2) {
        d->debounce = 0;
        d->down = down;
        unsigned n = d->duration;
        d->duration = 0;
        if (!down && n >= d->dot / 2u) {
            int dash = n >= 2u * d->dot;
            if (n > 4u * d->dot || d->path >= 32) {
                d->path = 64; /* oversized or unknown character */
            } else {
                d->path = 2 * d->path + dash;
                /* Track small speed changes without learning a stuck carrier. */
                unsigned estimate = dash ? (n + 1) / 3 : n;
                if (estimate >= 9 && estimate <= 30)
                    d->dot = (3 * d->dot + estimate + 2) / 4;
            }
        }
    }
    if (d->down) return;
    if (d->duration >= 2 * d->dot && d->path != 1) {
        char c = d->path < sizeof(morse) - 1 ? morse[d->path] : ' ';
        if (d->word_gap) append(d, ' ');
        append(d, c == ' ' ? '?' : c);
        d->word_gap = 0;
        d->path = 1;
    }
    if (d->duration >= 5 * d->dot && d->line[14] != ' ') d->word_gap = 1;
}

static void ita2(struct decoder *d)
{
    static const char letters[] = " E\nA SIU\rDRJNFCKTZLWHYPQOBG MXV ";
    static const char figures[] = " 3\n- '87\r 4 ,!:(5+)2 6019?& ./= ";
    if (d->code == 27 || d->code == 31) {
        d->figures = d->code == 27;
        return;
    }
    char c = (d->figures ? figures : letters)[d->code];
    if (c == ' ' && d->code != 4) return; /* NUL or unsupported control */
    if (c == '\r' || c == '\n') {
        if (d->line[14] == ' ') return;
        c = ' ';
    }
    append(d, c);
}

static void rtty_frame(struct decoder *d, unsigned sample)
{
    /* 45.45 baud: 22 ms, not an integral number of 4 ms frames. Trigger
     * on idle mark -> space, check start, five data centers and first stop.
     * A mixed transition frame can be quiet; never vote it as a data bit. */
    if (!d->phase) {
        if (sample == MARK) {
            if (d->marks < 4) d->marks++;
            return;
        }
        if (sample == QUIET) {
            if (d->marks) d->marks--;
            return;
        }
        if (d->marks >= 2) {
            d->phase = 2;
            d->bit = d->code = 0;
        }
        d->marks = 0;
        return;
    }
    d->phase += 4;
    if (d->phase < 11 + 22 * d->bit) return;
    if (sample == QUIET || (!d->bit && sample != SPACE)) {
        d->phase = 0;
    } else if (d->bit == 6) {
        if (sample == MARK) ita2(d);
        d->phase = 0;
    } else {
        if (d->bit && sample == MARK) d->code |= 1u << (d->bit - 1);
        d->bit++;
    }
}

/* Poll returns the last four 2-bit observations and the newest sequence.
 * Never bridge a gap. The caller must also expire the link on timeout;
 * the 8-bit counter alone cannot detect a whole second of missing replies. */
static void decoder_poll(struct decoder *d, uint8_t history, uint8_t sequence)
{
    if (d->mode == RX_OFF) return;
    uint8_t count = sequence - d->sequence;
    d->sequence = sequence;
    if (!d->synced || count > 4) {
        d->down = d->duration = d->debounce = d->word_gap = 0;
        d->path = 1;
        d->marks = d->phase = d->figures = 0;
        d->synced = 1;
        return;
    }
    while (count) {
        unsigned sample = (history >> (2 * --count)) & 3;
        if (sample == INVALID || (d->mode == RX_CW && sample == SPACE)) {
            d->synced = 0;
            return;
        }
        if (d->mode == RX_CW) cw_frame(d, sample == MARK);
        else rtty_frame(d, sample);
    }
}

#endif
