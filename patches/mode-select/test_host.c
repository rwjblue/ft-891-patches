/* Independent model of the picker and the effective-mode hook contract. */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

enum { LEFT, CENTER, RIGHT };
enum { LSB, USB, STOCK }; /* STOCK delegates to the original dispatcher. */

static bool per_record_ssb(unsigned menu, bool allows_bfo) {
    return !allows_bfo || (menu & 3) == 2;
}

static bool can_select_ssb(bool mem_only, bool mem_editable) {
    return !mem_only || mem_editable;
}

static unsigned effective(unsigned mode, unsigned menu, bool allows_bfo) {
    return mode < 2 && per_record_ssb(menu, allows_bfo) ? mode : STOCK;
}

struct state {
    uint8_t menu, flags, mode;
    unsigned saves;
};

static void accept(
    struct state *vfo,
    unsigned cell,
    unsigned hz,
    bool permitted,
    bool allows_bfo
) {
    if (!permitted)
        return;
    bool standard_usb = (hz >= 5000000 && hz < 5500000) || hz >= 10000000;
    unsigned usb = cell == CENTER ? standard_usb : cell == RIGHT;
    vfo->mode = (vfo->mode & 0xf0) | usb;
    vfo->flags = (vfo->flags & 0x7f) | (usb << 7);
    if (allows_bfo && (vfo->menu & 3) != 2) {
        vfo->menu = (vfo->menu & 0xfc) | 2;
        vfo->saves++;
    }
}

static unsigned mode_id_to_cursor(unsigned mode_id) {
    static const uint8_t map[11] = {0, 0, 1, 1, 4, 5, 2, 2, 3, 3, 5};
    return mode_id <= 10 ? map[mode_id] : 0;
}

static bool tool_rx_allowed(
    uint8_t radio_mode,
    uint8_t popup,
    uint8_t tx_state,
    uint8_t tuner_active,
    uint8_t port2
) {
    if (radio_mode & 0x89u)
        return false;
    if (popup & 0xf0u)
        return false;
    if (tx_state != 0)
        return false;
    if (tuner_active & 0x02u)
        return false;
    return (port2 & 0x90u) == 0x90u;
}

int main(void) {
    static const struct { unsigned hz, standard; } cases[] = {
        {4999999, LSB}, {5000000, USB}, {5499999, USB}, {5500000, LSB},
        {9999999, LSB}, {10000000, USB},
    };
    for (unsigned menu = 0; menu <= 255; ++menu) {
        for (unsigned mode = 0; mode <= 10; ++mode) {
            assert(effective(mode, menu, false) == (mode <= USB ? mode : STOCK));
            unsigned expected = (menu % 4 == 2 && mode <= USB) ? mode : STOCK;
            assert(effective(mode, menu, true) == expected);
        }
        assert(per_record_ssb(menu, false));
        assert(per_record_ssb(menu, true) == ((menu & 3) == 2));
        for (unsigned i = 0; i < sizeof cases / sizeof cases[0]; ++i) {
            const unsigned modes[] = {LSB, cases[i].standard, USB};
            for (unsigned cell = LEFT; cell <= RIGHT; ++cell) {
                struct state vfo = {menu, 0x55, 0xa2, 0};
                accept(&vfo, cell, cases[i].hz, false, true);
                assert(vfo.mode == 0xa2 && vfo.flags == 0x55);
                assert(vfo.menu == menu && !vfo.saves);
                accept(&vfo, cell, cases[i].hz, true, true);
                assert(vfo.mode == 0xa0 + modes[cell]);
                assert(vfo.flags == (modes[cell] == USB ? 0xd5 : 0x55));
                assert(vfo.menu == (menu & 0xfc) + 2);
                accept(&vfo, cell, cases[i].hz, true, true);
                assert(vfo.saves == ((menu & 3) != 2));

                /* Non-VFO (QMB / MT / M-CH / PMS): apply sideband without rewriting 11-07. */
                struct state mem = {menu, 0x55, 0xa2, 0};
                accept(&mem, cell, cases[i].hz, true, false);
                assert(mem.mode == 0xa0 + modes[cell]);
                assert(mem.flags == (modes[cell] == USB ? 0xd5 : 0x55));
                assert(mem.menu == menu && mem.saves == 0);
            }
        }
    }
    assert(can_select_ssb(false, false));
    assert(can_select_ssb(false, true));
    assert(can_select_ssb(true, true));
    assert(!can_select_ssb(true, false));
    assert(mode_id_to_cursor(0) == 0 && mode_id_to_cursor(1) == 0);
    assert(mode_id_to_cursor(2) == 1 && mode_id_to_cursor(3) == 1);
    assert(mode_id_to_cursor(6) == 2 && mode_id_to_cursor(7) == 2);
    assert(mode_id_to_cursor(8) == 3 && mode_id_to_cursor(9) == 3);
    assert(mode_id_to_cursor(4) == 4 && mode_id_to_cursor(5) == 5);
    assert(mode_id_to_cursor(10) == 5 && mode_id_to_cursor(11) == 0);
    assert(tool_rx_allowed(0x00, 0x00, 0, 0, 0xff));
    assert(tool_rx_allowed(0x06, 0x08, 0, 0, 0x90));
    assert(!tool_rx_allowed(0x08, 0x00, 0, 0, 0xff));
    assert(!tool_rx_allowed(0x00, 0x20, 0, 0, 0xff));
    assert(!tool_rx_allowed(0x00, 0x00, 1, 0, 0xff));
    assert(!tool_rx_allowed(0x00, 0x00, 0, 2, 0xff));
    assert(!tool_rx_allowed(0x00, 0x00, 0, 0, 0x10));
    puts("mode-select: effective mode, VFO, hotkey guard and menu choices passed");
    return 0;
}
