/* Thin C ABI shim around decoder.h so probe.rs exercises the exact C consumer. */
#include <stdint.h>
#include <string.h>
#include "decoder.h"

static struct decoder g_dec;

void rx_dec_reset(unsigned mode, unsigned wpm)
{
    decoder_reset(&g_dec, (enum rx_mode)mode, wpm);
}

void rx_dec_poll(uint8_t history, uint8_t sequence)
{
    decoder_poll(&g_dec, history, sequence);
}

uint8_t rx_dec_synced(void)
{
    return g_dec.synced;
}

uint8_t rx_dec_sequence(void)
{
    return g_dec.sequence;
}

void rx_dec_line(uint8_t out[15])
{
    memcpy(out, g_dec.line, 15);
}
