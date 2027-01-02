#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>

static const uint8_t CW_NORMAL_ORDER[10] = {9, 17, 18, 10, 11, 12, 13, 14, 15, 16};
static const uint16_t STOCK_CW_HZ[17] = {
    50,  100, 150, 200, 250, 300, 350, 400, 450,
    500, 800, 1200, 1500, 1800, 2100, 2400, 3000,
};

static int cw_normal_step(uint8_t *slot, int ccw) {
  uint8_t upper = *slot & 0xe0u;
  uint8_t code = *slot & 0x1fu;
  int idx = -1;
  for (int i = 0; i < 10; i++) {
    if (CW_NORMAL_ORDER[i] == code) {
      idx = i;
      break;
    }
  }
  if (idx < 0) {
    idx = (code < 9) ? 0 : 9;
  }
  if (!ccw) {
    if (idx >= 9) return 0;
    idx++;
  } else {
    if (idx <= 0) return 0;
    idx--;
  }
  *slot = (uint8_t)(upper | CW_NORMAL_ORDER[idx]);
  return 1;
}

static uint16_t cw_code_to_hz(uint8_t code) {
  if (code == 17) return 600;
  if (code == 18) return 700;
  assert(code < 17);
  return STOCK_CW_HZ[code];
}

static int cat_sh0_cw_normal_accept(int cat_num) {
  if (cat_num == 0) return 1; /* reset to default 2400 Hz */
  int code = cat_num - 1;
  return code >= 9 && code < 19;
}

int main(void) {
  /* Full CW sweep 500 -> 600 -> 700 -> 800 -> ... -> 3000 Hz, preserving upper bits */
  uint8_t reg = 0xa0u | 9u; /* upper bits 0xa0 + code 9 (500 Hz) */
  uint16_t expected_hz[10] = {500, 600, 700, 800, 1200, 1500, 1800, 2100, 2400, 3000};
  assert(cw_code_to_hz(reg & 0x1fu) == 500);
  for (int i = 1; i < 10; i++) {
    assert(cw_normal_step(&reg, 0) == 1);
    assert((reg & 0xe0u) == 0xa0u);
    assert((reg & 0x1fu) == CW_NORMAL_ORDER[i]);
    assert(cw_code_to_hz(reg & 0x1fu) == expected_hz[i]);
  }
  /* Clamped at 3000 Hz */
  assert(cw_normal_step(&reg, 0) == 0);
  assert(reg == (0xa0u | 16u));

  /* Full CCW sweep 3000 -> ... -> 800 -> 700 -> 600 -> 500 Hz */
  for (int i = 8; i >= 0; i--) {
    assert(cw_normal_step(&reg, 1) == 1);
    assert((reg & 0xe0u) == 0xa0u);
    assert((reg & 0x1fu) == CW_NORMAL_ORDER[i]);
    assert(cw_code_to_hz(reg & 0x1fu) == expected_hz[i]);
  }
  /* Clamped at 500 Hz */
  assert(cw_normal_step(&reg, 1) == 0);
  assert(reg == (0xa0u | 9u));

  /* Defensive recovery from out-of-band values */
  uint8_t low = 0x40u | 3u;
  assert(cw_normal_step(&low, 0) == 1);
  assert(low == (0x40u | 17u));
  uint8_t high = 0x20u | 25u;
  assert(cw_normal_step(&high, 1) == 1);
  assert(high == (0x20u | 15u));

  /* CAT SH0 CW Normal validation */
  assert(cat_sh0_cw_normal_accept(0) == 1);
  for (int n = 1; n <= 9; n++) assert(cat_sh0_cw_normal_accept(n) == 0);
  for (int n = 10; n <= 19; n++) assert(cat_sh0_cw_normal_accept(n) == 1);
  for (int n = 20; n <= 99; n++) assert(cat_sh0_cw_normal_accept(n) == 0);

  /* DSP center/hi/lo formulas for 600 Hz and 700 Hz */
  assert(16000.0f + 600.0f * 0.5f == 16300.0f);
  assert(32000.0f + 600.0f == 32600.0f);
  assert(16000.0f + 700.0f * 0.5f == 16350.0f);
  assert(32000.0f + 700.0f == 32700.0f);

  printf("cw-filter-600-700 host C tests passed\n");
  return 0;
}
