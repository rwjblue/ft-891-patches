/* Reference contract for the fixed operating-frame callbacks. */
#include <assert.h>
#include <stdint.h>

static unsigned display_slots(
    uint8_t opcode,
    const uint32_t base[8],
    const uint32_t ext[8]
) {
    unsigned count = 0;
    if (opcode == 0x20u) {
        for (unsigned i = 0; i < 8; ++i) {
            if (base[i] >= 0x40000u && base[i] < 0x60000u && !(base[i] & 1u)) {
                count = count * 17u + (i + 1u);
            }
        }
        for (unsigned i = 0; i < 8; ++i) {
            if (ext[i] >= 0x40000u && ext[i] < 0x60000u && !(ext[i] & 1u)) {
                count = count * 17u + (i + 9u);
            }
        }
    }
    return count;
}

int main(void) {
    const uint32_t empty[8] = {
        0xffffffffu, 0xffffffffu, 0xffffffffu, 0xffffffffu,
        0xffffffffu, 0xffffffffu, 0xffffffffu, 0xffffffffu,
    };
    const uint32_t base_all[8] = {
        0x40000u, 0x5fffeu, 0x4d010u, 0x50000u, 0x57000u, 0x4e400u, 0x50600u, 0x59000u,
    };
    const uint32_t base_bad[8] = {
        0x40001u, 0x60000u, 0xffffffffu, 0x50001u, 0x57001u, 0x4e401u, 0x50601u, 0x59001u,
    };
    const uint32_t ext_first[8] = {
        0x5d000u, 0xffffffffu, 0xffffffffu, 0xffffffffu,
        0xffffffffu, 0xffffffffu, 0xffffffffu, 0xffffffffu,
    };
    const uint32_t ext_last[8] = {
        0xffffffffu, 0xffffffffu, 0xffffffffu, 0xffffffffu,
        0xffffffffu, 0xffffffffu, 0xffffffffu, 0x5d400u,
    };
    assert(display_slots(0x20, base_bad, empty) == 0);
    assert(display_slots(0x43, base_all, ext_first) == 0);
    assert(display_slots(0x20, empty, ext_first) == 9);
    assert(display_slots(0x20, empty, ext_last) == 16);
    assert(display_slots(0x20, base_all, ext_first) ==
           display_slots(0x20, base_all, empty) * 17u + 9u);
    return 0;
}
