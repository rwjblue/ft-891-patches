/* Exercise the receiver via its two-byte poll input, no stock files. */
#include <assert.h>
#include "decoder.h"

static struct decoder d;
static uint8_t sequence, history;

static void start(enum rx_mode mode, unsigned wpm)
{
    decoder_reset(&d, mode, wpm);
    sequence = 250; /* cross 255 -> 0 in every test */
    history = 0xff;
    decoder_poll(&d, history, sequence); /* baseline, no replay */
}

static void feed(unsigned value, unsigned frames)
{
    while (frames--) {
        history = (history << 2) | value;
        /* Deliberately uneven spacing, plus duplicate replies. */
        if (++sequence % 4 == 0 || sequence % 7 == 0) {
            decoder_poll(&d, history, sequence);
            decoder_poll(&d, history, sequence);
        }
    }
}

static void expect(const char *text)
{
    decoder_poll(&d, history, sequence);
    size_t n = strlen(text);
    assert(n <= sizeof(d.line));
    for (size_t i = 0; i < sizeof(d.line) - n; i++) assert(d.line[i] == ' ');
    assert(!memcmp(d.line + sizeof(d.line) - n, text, n));
}

static void morse(const char *pattern, unsigned dot)
{
    while (*pattern) {
        feed(MARK, (*pattern++ == '-' ? 3 : 1) * dot);
        feed(QUIET, dot);
    }
    feed(QUIET, 2 * dot);
}

static void cw_tests(void)
{
    for (unsigned wpm = 10; wpm <= 35; wpm++) {
        unsigned dot = (300 + wpm / 2) / wpm;
        start(RX_CW, wpm);
        feed(MARK, 1); /* click */
        feed(QUIET, 400);
        morse("-.-.", dot);
        morse("--.-", dot);
        feed(QUIET, 4 * dot);
        morse("-.--", dot);
        morse(".----", dot);
        morse("-..-.", dot);
        morse(".--.", dot);
        feed(QUIET, 500);
        expect("CQ Y1/P");
    }
    start(RX_CW, 20);
    morse("......", 15);
    expect("?");
    feed(MARK, 10);
    sequence += 5; /* overrun: throw away the partial letter */
    decoder_poll(&d, history, sequence);
    feed(QUIET, 50);
    expect("?");
    start(RX_CW, 20);
    for (int i = 0; i < 16; i++) morse(i & 1 ? "-" : ".", 15);
    expect("TETETETETETETET");
    start(RX_CW, 20);
    feed(MARK, 15);
    feed(INVALID, 4);
    feed(QUIET, 100);
    expect("");
    start(RX_OFF, 0);
    morse("-", 15);
    expect("");
}

static void baudot(unsigned code, int good_stop)
{
    /* Five LSB-first bits between start and stop, sampled every 4 ms. */
    for (unsigned t = 0; t < 165; t += 4) {
        unsigned bit = t / 22;
        int mark = bit >= 6 ? good_stop : bit && (code & (1u << (bit - 1)));
        feed(mark ? MARK : SPACE, 1);
    }
}

static void rtty_tests(void)
{
    start(RX_RTTY, 0);
    feed(QUIET, 50);
    feed(MARK, 10);
    baudot(10, 0); /* bad stop */
    feed(MARK, 10);
    expect("");
    const unsigned message[] = {31, 10, 21, 4, 27, 23, 19, 1, 22, 8, 2, 31, 3};
    for (size_t i = 0; i < sizeof(message) / sizeof(*message); i++) baudot(message[i], 1);
    expect("RY 1230 A");
    feed(SPACE, 9);
    feed(QUIET, 60); /* no carrier during data */
    expect("RY 1230 A");
    feed(MARK, 12);
    baudot(27, 1);
    feed(SPACE, 10);
    start(RX_RTTY, 0); /* new receive session starts in letters */
    feed(MARK, 15);
    baudot(1, 1);
    expect("E");
}

int main(void)
{
    cw_tests();
    rtty_tests();
    return 0;
}
