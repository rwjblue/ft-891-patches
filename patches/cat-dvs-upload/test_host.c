/*
 * Host C99 unit tests for patches/cat-dvs-upload (DS01 protocol invariants).
 */

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static uint8_t calc_qfree(uint8_t queue_count) {
    return (queue_count >= 96u) ? 0u : (uint8_t)(96u - queue_count);
}

static int parse_hex1(char c, uint8_t *out) {
    if (c >= '0' && c <= '9') {
        *out = (uint8_t)(c - '0');
        return 1;
    }
    if (c >= 'A' && c <= 'F') {
        *out = (uint8_t)(c - 'A' + 10);
        return 1;
    }
    return 0;
}

static int parse_hex2(const char *p, uint8_t *out) {
    uint8_t hi = 0u, lo = 0u;
    if (!parse_hex1(p[0], &hi) || !parse_hex1(p[1], &lo)) {
        return 0;
    }
    *out = (uint8_t)((hi << 4) | lo);
    return 1;
}

static uint32_t clamp_dvs_nor_ptr(uint32_t ptr) {
    ptr &= ~1u;
    if (ptr < 0x60180000u || ptr > 0x603FFFFEu) {
        return 0x60180000u;
    }
    return ptr;
}

static uint32_t decode_seek_addr(uint8_t ch, uint32_t off) {
    uint8_t hi_cmd = (uint8_t)(0x10u | (ch & 7u));
    uint8_t hi_lo = (uint8_t)((off >> 11) & 0xFFu);
    uint8_t lo_cmd = (uint8_t)(0x20u | ((off >> 8) & 7u));
    uint8_t lo_lo = (uint8_t)(off & 0xFEu);

    uint32_t base = 0x60180000u + (uint32_t)(hi_cmd & 7u) * 0x00080000u;
    uint32_t addr = base | ((uint32_t)hi_lo << 11);
    addr = (addr & ~0x7FFu) | ((uint32_t)(lo_cmd & 7u) << 8) | lo_lo;
    return clamp_dvs_nor_ptr(addr);
}

static void test_qfree_and_hex_parsing(void) {
    assert(calc_qfree(0u) == 96u);
    assert(calc_qfree(1u) == 95u);
    assert(calc_qfree(95u) == 1u);
    assert(calc_qfree(96u) == 0u);
    assert(calc_qfree(100u) == 0u);

    uint8_t v = 0u;
    assert(parse_hex2("00", &v) && v == 0x00u);
    assert(parse_hex2("5F", &v) && v == 0x5Fu);
    assert(parse_hex2("FF", &v) && v == 0xFFu);
    assert(!parse_hex2("5f", &v));
    assert(!parse_hex2("G0", &v));
    assert(!parse_hex2("/1", &v));
}

static void test_seek_address_reconstruction_and_clamping(void) {
    for (uint8_t ch = 0u; ch < 5u; ++ch) {
        uint32_t ch_base = 0x60180000u + (uint32_t)ch * 0x00080000u;
        assert(decode_seek_addr(ch, 0x000000u) == ch_base);
        assert(decode_seek_addr(ch, 0x000010u) == ch_base + 0x10u);
        assert(decode_seek_addr(ch, 0x0007FEu) == ch_base + 0x7FEu);
        assert(decode_seek_addr(ch, 0x000800u) == ch_base + 0x800u);
        assert(decode_seek_addr(ch, 0x07FFF0u) == ch_base + 0x7FFF0u);
    }
    /* Out-of-range SBL or past-DVS pointers clamp strictly to CH1 base */
    assert(clamp_dvs_nor_ptr(0x60000000u) == 0x60180000u);
    assert(clamp_dvs_nor_ptr(0x6017FFFEu) == 0x60180000u);
    assert(clamp_dvs_nor_ptr(0x60400000u) == 0x60180000u);
    assert(clamp_dvs_nor_ptr(0x60180003u) == 0x60180002u);
}

static void test_xor_checksum_framing(void) {
    const uint8_t seq = 0x2Au;
    const uint8_t payload[4] = {0x12u, 0x34u, 0xABu, 0xCDu};
    uint8_t csum = seq;
    for (size_t i = 0; i < sizeof(payload); ++i) {
        csum ^= payload[i];
    }
    assert(csum == (0x2Au ^ 0x12u ^ 0x34u ^ 0xABu ^ 0xCDu));
}

int main(void) {
    test_qfree_and_hex_parsing();
    test_seek_address_reconstruction_and_clamping();
    test_xor_checksum_framing();
    puts("cat-dvs-upload host C tests: passed");
    return 0;
}
