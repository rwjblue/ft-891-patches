/*
 * Shared host model constants and helper for probing optional TX-Bus
 * (Quick Tune 0x5401 + SWR Sweep 0x5301).
 *
 * Original code (MIT). Keep in lockstep with include/tx_bus_probe.inc.
 */

#ifndef FT891_SHARED_TX_BUS_PROBE_H
#define FT891_SHARED_TX_BUS_PROBE_H

#include <stdbool.h>
#include <stdint.h>

#define TXB_ABI_QT 0x5401u
#define TXB_ABI_SWEEP 0x5301u
#define TXB_OP_QT_STATUS 0x0100u
#define TXB_OP_SWEEP_STATUS 0x0200u

static inline bool tx_bus_probe_is_busy(
    uint16_t qt_abi,
    uint8_t qt_status,
    uint16_t sweep_abi,
    uint8_t sweep_status
) {
    if (qt_abi != TXB_ABI_QT) {
        return false;
    }
    if (qt_status != 0u) {
        return true;
    }
    if (sweep_abi != TXB_ABI_SWEEP) {
        return false;
    }
    return sweep_status != 0u;
}

#endif /* FT891_SHARED_TX_BUS_PROBE_H */
