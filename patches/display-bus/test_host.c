/* Reference contract for the fixed operating-frame callbacks. */
#include <assert.h>
#include <stdint.h>

static unsigned display_slots(
    uint8_t opcode,
    uint32_t first,
    uint32_t second,
    uint32_t third,
    uint32_t fourth,
    uint32_t fifth,
    uint32_t sixth,
    uint32_t seventh,
    uint32_t eighth
) {
    const uint32_t slots[] = {first, second, third, fourth, fifth, sixth, seventh, eighth};
    unsigned order = 0;
    if (opcode == 0x20u) {
        for (unsigned i = 0; i < 8; ++i) {
            if (slots[i] >= 0x40000u && slots[i] < 0x60000u && !(slots[i] & 1u)) {
                order = order * 10u + i + 1u;
            }
        }
    }
    return order;
}

int main(void) {
    assert(display_slots(0x20, 0x40000, 0x5fffe, 0x4d010, 0x50000, 0x57000, 0x4e400, 0x50600, 0x59000) == 12345678);
    assert(display_slots(0x20, 0x40000, 0xffffffff, 0, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff) == 1);
    assert(display_slots(0x20, 0x3fffe, 0x5fffe, 0x4d010, 0x50000, 0x57000, 0x4e400, 0x50600, 0x59000) == 2345678);
    assert(display_slots(0x20, 0x40001, 0x60000, 0xffffffff, 0x50001, 0x57001, 0x4e401, 0x50601, 0x59001) == 0);
    assert(display_slots(0x20, 0, 0xffffffff, 0x40000, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff) == 3);
    assert(display_slots(0x20, 0xffffffff, 0xffffffff, 0xffffffff, 0x50000, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff) == 4);
    assert(display_slots(0x20, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x57000, 0xffffffff, 0xffffffff, 0xffffffff) == 5);
    assert(display_slots(0x20, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x4e400, 0xffffffff, 0xffffffff) == 6);
    assert(display_slots(0x20, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x50600, 0xffffffff) == 7);
    assert(display_slots(0x20, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0x59000) == 8);
    assert(display_slots(0x43, 0x40000, 0x5fffe, 0x4d010, 0x50000, 0x57000, 0x4e400, 0x50600, 0x59000) == 0);
    return 0;
}
