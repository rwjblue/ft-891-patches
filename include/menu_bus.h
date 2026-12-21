/* Shared Menu Bus ABI 1 constants and descriptor layout (MAIN 01-10).
 *
 * Slot table: 0x51000..0x51180 (96 x 4-byte erased pointers -> Menus 19-01..19-96,
 * CAT EX1901..EX1996). ABI marker "MBB1" lives at 0x51180.
 */
#ifndef FT891_MENU_BUS_H
#define FT891_MENU_BUS_H

#include <stdint.h>

#define MENU_BUS_SLOTS_ADDR    0x051000u
#define MENU_BUS_MAX_SLOTS     96u
#define MENU_BUS_ABI_ADDR      0x051180u
#define MENU_BUS_ABI_VERSION   1u
#define MENU_BUS_STOCK_COUNT   159u

#define MB_KIND_MASK           0x03u
#define MB_KIND_BOOL           0x00u
#define MB_KIND_ENUM           0x01u
#define MB_KIND_INT            0x02u
#define MB_KIND_CALLBACK       0x03u

#define MB_FLAG_READ_ONLY      0x10u
#define MB_FLAG_VFO_REFRESH    0x20u

#define MB_OP_GET              0u
#define MB_OP_SET              1u
#define MB_OP_COMMIT           2u
#define MB_OP_FORMAT           3u

#define MB_DESC_SIZE           32u
#define MB_TITLE_LEN           15u
#define MB_VALUE_VISIBLE_LEN   10u

#endif /* FT891_MENU_BUS_H */
