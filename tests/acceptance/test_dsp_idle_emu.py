"""Zero-Java native C674x behavioral acceptance tests for patches/dsp-idle."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any

from tools.acceptance import (
    ROOT,
    AcceptanceConfigError,
    discover_study_dir,
    get_active_session,
)
from tools.c674x import compose_dsp_dat, decode_dsp_l2_image, link_dsp_target
from tools.patchbuild import patch_document, read_spec

_PHASE2_PROBE_C = r"""
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ft891_dsp_board.h"

static uint16_t rd16(const struct ft891_dsp_board *b, uint32_t addr)
{
    uint32_t off = addr - FT891_DSP_L2_BASE;
    return (uint16_t)b->l2_ram[off] | ((uint16_t)b->l2_ram[off + 1u] << 8);
}

static uint32_t rd32(const struct ft891_dsp_board *b, uint32_t addr)
{
    uint32_t off = addr - FT891_DSP_L2_BASE;
    return (uint32_t)b->l2_ram[off]
         | ((uint32_t)b->l2_ram[off + 1u] << 8)
         | ((uint32_t)b->l2_ram[off + 2u] << 16)
         | ((uint32_t)b->l2_ram[off + 3u] << 24);
}

static void wr16(struct ft891_dsp_board *b, uint32_t addr, uint16_t v)
{
    uint32_t off = addr - FT891_DSP_L2_BASE;
    b->l2_ram[off] = (uint8_t)(v & 0xffu);
    b->l2_ram[off + 1u] = (uint8_t)(v >> 8);
}

static void wr32(struct ft891_dsp_board *b, uint32_t addr, uint32_t v)
{
    uint32_t off = addr - FT891_DSP_L2_BASE;
    b->l2_ram[off] = (uint8_t)(v & 0xffu);
    b->l2_ram[off + 1u] = (uint8_t)((v >> 8) & 0xffu);
    b->l2_ram[off + 2u] = (uint8_t)((v >> 16) & 0xffu);
    b->l2_ram[off + 3u] = (uint8_t)((v >> 24) & 0xffu);
}

static uint8_t *load_file(const char *path, size_t *out_len)
{
    FILE *fp = fopen(path, "rb");
    if (!fp) return NULL;
    uint8_t *buf = (uint8_t *)calloc(1, FT891_DSP_L2_SIZE);
    if (!buf) { fclose(fp); return NULL; }
    *out_len = fread(buf, 1, FT891_DSP_L2_SIZE, fp);
    fclose(fp);
    return buf;
}

static void inject_cmd3(struct ft891_dsp_board *b, const char *label,
                        uint8_t op, uint8_t lo, uint8_t hi)
{
    uint8_t tx[3] = { op, lo, hi };
    (void)ft891_dsp_board_add_uart_cmd(b, label, tx, 3u, 1u);
    if (b->active_uart_cmd < 0) {
        b->next_uart_cmd_inject_cycle = b->cpu.cycle + 1000u;
    }
}

static int cmd_unmuted_rx(const char *img_path, int64_t min_int5)
{
    size_t n = 0;
    uint8_t *img = load_file(img_path, &n);
    if (!img) return 2;
    struct ft891_dsp_board *b = (struct ft891_dsp_board *)calloc(1, sizeof(*b));
    ft891_dsp_board_init(b);
    ft891_dsp_board_load_l2(b, img, n);
    free(img);

    b->cpu.pc = FT891_DSP_ADDR_ENTRY;
    b->max_cycles = 40000000ULL;
    b->target_min_int5 = min_int5;
    b->timer2_prescale = 100ULL;
    b->gpio_in01 |= (1u << 9); /* GP0[9]=1: unmuted RX AF chain active */
    ft891_dsp_board_add_default_uart_script(b);

    int rc = ft891_dsp_board_run(b);
    printf("{\"status\":%d,\"total_cycles\":%" PRIu64 ",\"active_cycles\":%" PRIu64
           ",\"idle_cycles\":%" PRIu64 ",\"megpd_sleep_cycles\":%" PRIu64
           ",\"int5_frames\":%" PRIu64 ",\"audio_frame_overruns\":%" PRIu64
           ",\"tx_audio_blocks\":%" PRIu64 ",\"tx_audio_checksum\":\"0x%016" PRIx64 "\""
           ",\"emifa_writes\":%" PRIu64 ",\"emifa_sbl_faults\":%" PRIu64
           ",\"dnr_cur\":%u,\"dnr_prev\":%u,\"dnf_cache\":%u}\n",
           rc, b->cpu.cycle, b->cpu.active_cycles, b->cpu.idle_cycles,
           b->megpd_sleep_cycles, b->int5_frames, b->audio_frame_overruns,
           b->tx_audio_blocks, b->tx_audio_checksum, b->emifa_writes,
           b->emifa_sbl_faults, (unsigned)rd16(b, 0x1182f5c4u),
           (unsigned)rd16(b, 0x1182f5c6u), (unsigned)rd16(b, 0x11822006u));
    free(b);
    return rc == C674X_OK ? 0 : 1;
}

static int cmd_staged_toggle(const char *img_path, int test_dnf)
{
    size_t n = 0;
    uint8_t *img = load_file(img_path, &n);
    if (!img) return 2;
    struct ft891_dsp_board *b = (struct ft891_dsp_board *)calloc(1, sizeof(*b));
    ft891_dsp_board_init(b);
    ft891_dsp_board_load_l2(b, img, n);
    free(img);

    b->cpu.pc = FT891_DSP_ADDR_ENTRY;
    b->timer2_prescale = 100ULL;
    b->gpio_in01 |= (1u << 9);
    ft891_dsp_board_add_default_uart_script(b);

    /* Phase 1: OFF */
    b->target_min_int5 = 72;
    b->max_cycles = 25000000ULL;
    if (ft891_dsp_board_run(b) != C674X_OK) { free(b); return 1; }
    uint64_t c1 = b->cpu.cycle, m1 = b->megpd_sleep_cycles;

    /* Phase 2: ON */
    if (!test_dnf) inject_cmd3(b, "dnr_on", 0x45u, 5u, 0u);
    else           inject_cmd3(b, "dnf_on", 0x46u, 1u, 0u);
    b->target_min_int5 = 168;
    b->max_cycles = 60000000ULL;
    if (ft891_dsp_board_run(b) != C674X_OK) { free(b); return 1; }
    uint64_t c2 = b->cpu.cycle, m2 = b->megpd_sleep_cycles;
    uint16_t p2_dnr_cur = rd16(b, 0x1182f5c4u), p2_dnr_prev = rd16(b, 0x1182f5c6u);
    uint32_t p2_dnr_ramp = rd32(b, 0x1182f5d0u);
    uint16_t p2_dnf_cache = rd16(b, 0x11822006u);
    uint32_t p2_dnf_fcnt = rd32(b, 0x11835e74u);

    /* Phase 3: OFF */
    if (!test_dnf) inject_cmd3(b, "dnr_off", 0x45u, 0u, 0u);
    else           inject_cmd3(b, "dnf_off", 0x46u, 0u, 0u);
    b->target_min_int5 = 264;
    b->max_cycles = 95000000ULL;
    if (ft891_dsp_board_run(b) != C674X_OK) { free(b); return 1; }
    uint64_t c3 = b->cpu.cycle, m3 = b->megpd_sleep_cycles;
    uint16_t p3_dnr_cur = rd16(b, 0x1182f5c4u), p3_dnr_prev = rd16(b, 0x1182f5c6u);
    uint32_t p3_dnr_ramp = rd32(b, 0x1182f5d0u);
    uint16_t p3_dnf_cache = rd16(b, 0x11822006u);

    /* Phase 4: RE-ON (2 frames) */
    if (!test_dnf) inject_cmd3(b, "dnr_re_on", 0x45u, 5u, 0u);
    else           inject_cmd3(b, "dnf_re_on", 0x46u, 1u, 0u);
    b->target_min_int5 = 288;
    b->max_cycles = 110000000ULL;
    if (ft891_dsp_board_run(b) != C674X_OK) { free(b); return 1; }
    uint16_t p4_dnr_prev = rd16(b, 0x1182f5c6u);
    uint32_t p4_dnr_ramp = rd32(b, 0x1182f5d0u);
    uint16_t p4_dnf_cache = rd16(b, 0x11822006u);
    uint32_t p4_dnf_fcnt = rd32(b, 0x11835e74u);

    printf("{\"p1_megpd_ratio\":%.6f,\"p2_megpd_ratio\":%.6f,\"p3_megpd_ratio\":%.6f"
           ",\"p2_dnr_cur\":%u,\"p2_dnr_prev\":%u,\"p2_dnr_ramp\":%u"
           ",\"p3_dnr_cur\":%u,\"p3_dnr_prev\":%u,\"p3_dnr_ramp\":%u"
           ",\"p4_dnr_prev\":%u,\"p4_dnr_ramp\":%u"
           ",\"p2_dnf_cache\":%u,\"p2_dnf_fcnt\":%u,\"p3_dnf_cache\":%u"
           ",\"p4_dnf_cache\":%u,\"p4_dnf_fcnt\":%u"
           ",\"overruns\":%" PRIu64 ",\"emifa_writes\":%" PRIu64 "}\n",
           (double)m1 / (double)c1,
           (double)(m2 - m1) / (double)(c2 - c1),
           (double)(m3 - m2) / (double)(c3 - c2),
           (unsigned)p2_dnr_cur, (unsigned)p2_dnr_prev, p2_dnr_ramp,
           (unsigned)p3_dnr_cur, (unsigned)p3_dnr_prev, p3_dnr_ramp,
           (unsigned)p4_dnr_prev, p4_dnr_ramp,
           (unsigned)p2_dnf_cache, p2_dnf_fcnt, (unsigned)p3_dnf_cache,
           (unsigned)p4_dnf_cache, p4_dnf_fcnt,
           b->audio_frame_overruns, b->emifa_writes);
    free(b);
    return 0;
}

static int cmd_gate_unit(const char *img_path, uint32_t dnr_gate_pc, uint32_t dnf_gate_pc)
{
    size_t n = 0;
    uint8_t *img = load_file(img_path, &n);
    if (!img) return 2;

    /* 1. DNF OFF clamp + 0x11822006 reset + callee-saved preservation */
    struct ft891_dsp_board *b = (struct ft891_dsp_board *)calloc(1, sizeof(*b));
    ft891_dsp_board_init(b);
    ft891_dsp_board_load_l2(b, img, n);

    const uint32_t buf_addr = 0x1183d000u;
    const uint32_t ret_addr = 0x1183d200u;
    static const uint32_t special[14] = {
        0x40200000u, /* +2.5f -> +0.9f */
        0x3f666667u, /* nextafter(+0.9f, +inf) -> +0.9f */
        0x3f666666u, /* +0.9f -> +0.9f */
        0x3f000000u, /* +0.5f -> +0.5f */
        0x00000000u, /* +0.0f -> +0.0f */
        0x80000000u, /* -0.0f -> -0.0f */
        0xbf000000u, /* -0.5f -> -0.5f */
        0xbf666666u, /* -0.9f -> -0.9f */
        0xbf666667u, /* nextafter(-0.9f, -inf) -> -0.9f */
        0xc0200000u, /* -2.5f -> -0.9f */
        0x7f800000u, /* +inf -> +0.9f */
        0xff800000u, /* -inf -> -0.9f */
        0x7fc00000u, /* qNaN -> untouched */
        0x00000001u, /* tiny subnormal -> untouched */
    };
    static const uint32_t special_exp[14] = {
        0x3f666666u, 0x3f666666u, 0x3f666666u, 0x3f000000u,
        0x00000000u, 0x80000000u, 0xbf000000u, 0xbf666666u,
        0xbf666666u, 0xbf666666u, 0x3f666666u, 0xbf666666u,
        0x7fc00000u, 0x00000001u,
    };
    uint32_t exp_bits[48];
    for (int i = 0; i < 48; i++) {
        uint32_t in_w;
        if (i < 14) { in_w = special[i]; exp_bits[i] = special_exp[i]; }
        else if (i == 47) { in_w = 0x41200000u; exp_bits[i] = 0x3f666666u; }
        else { in_w = 0x3e800000u; exp_bits[i] = 0x3e800000u; }
        wr32(b, buf_addr + (uint32_t)i * 4u, in_w);
    }
    wr16(b, 0x11832098u, 0u);
    wr16(b, 0x11822006u, 1u);
    for (unsigned r = 10; r <= 15; r++) {
        b->cpu.gpr[C674X_REG_A(r)] = 0xa0000000u | r;
        b->cpu.gpr[C674X_REG_B(r)] = 0xb0000000u | r;
    }
    b->cpu.gpr[C674X_REG_A(4)] = buf_addr;
    b->cpu.gpr[C674X_REG_B(3)] = ret_addr;
    b->cpu.pc = dnf_gate_pc;
    b->stop_on_breakpoint = 1u;
    b->breakpoint_pc = ret_addr;
    b->max_cycles = 50000ULL;
    b->target_min_int5 = 999999;

    int rc1 = ft891_dsp_board_run(b);
    int clamp_mismatches = 0;
    for (int i = 0; i < 48; i++) {
        if (rd32(b, buf_addr + (uint32_t)i * 4u) != exp_bits[i]) clamp_mismatches++;
    }
    int callee_clobbers = 0;
    for (unsigned r = 10; r <= 15; r++) {
        if (b->cpu.gpr[C674X_REG_A(r)] != (0xa0000000u | r)) callee_clobbers++;
        if (b->cpu.gpr[C674X_REG_B(r)] != (0xb0000000u | r)) callee_clobbers++;
    }
    uint64_t clamp_cycles = b->cpu.cycle;
    uint16_t dnf_cached_after = rd16(b, 0x11822006u);

    /* 2. DNR gate paths: (level=5 -> 0x1180da0c), (level=0, prev=5 -> 0x1180d800),
     *    (level=0, prev=0 -> ret_addr) */
    uint32_t dnr_targets[3] = { 0, 0, 0 };
    uint32_t dnr_a4[3] = { 0, 0, 0 };
    uint32_t dnr_b3[3] = { 0, 0, 0 };
    const uint16_t lvls[3] = { 5u, 0u, 0u };
    const uint16_t prevs[3] = { 0u, 5u, 0u };
    const uint32_t bps[3] = { 0x1180da0cu, 0x1180d800u, ret_addr };
    for (int t = 0; t < 3; t++) {
        ft891_dsp_board_init(b);
        ft891_dsp_board_load_l2(b, img, n);
        wr16(b, 0x11832096u, lvls[t]);
        wr16(b, 0x1182f5c6u, prevs[t]);
        b->cpu.gpr[C674X_REG_A(4)] = buf_addr;
        b->cpu.gpr[C674X_REG_B(3)] = ret_addr;
        b->cpu.pc = dnr_gate_pc;
        b->stop_on_breakpoint = 1u;
        b->breakpoint_pc = bps[t];
        b->max_cycles = 1000ULL;
        b->target_min_int5 = 999999;
        if (ft891_dsp_board_run(b) != C674X_OK) { free(b); free(img); return 1; }
        dnr_targets[t] = b->cpu.pc;
        dnr_a4[t] = b->cpu.gpr[C674X_REG_A(4)];
        dnr_b3[t] = b->cpu.gpr[C674X_REG_B(3)];
    }

    printf("{\"clamp_rc\":%d,\"clamp_cycles\":%" PRIu64 ",\"clamp_mismatches\":%d"
           ",\"callee_clobbers\":%d,\"dnf_cached_after\":%u"
           ",\"dnr_on_pc\":\"0x%08x\",\"dnr_on_a4\":\"0x%08x\",\"dnr_on_b3\":\"0x%08x\""
           ",\"dnr_reset_pc\":\"0x%08x\",\"dnr_reset_a4\":\"0x%08x\",\"dnr_reset_b3\":\"0x%08x\""
           ",\"dnr_off_pc\":\"0x%08x\"}\n",
           rc1, clamp_cycles, clamp_mismatches, callee_clobbers,
           (unsigned)dnf_cached_after,
           dnr_targets[0], dnr_a4[0], dnr_b3[0],
           dnr_targets[1], dnr_a4[1], dnr_b3[1],
           dnr_targets[2]);
    free(b);
    free(img);
    return rc1 == C674X_OK ? 0 : 1;
}

int main(int argc, char **argv)
{
    if (argc < 3) return 2;
    if (strcmp(argv[1], "unmuted") == 0) {
        int64_t min_int5 = argc >= 4 ? (int64_t)strtoll(argv[3], NULL, 0) : 120;
        return cmd_unmuted_rx(argv[2], min_int5);
    }
    if (strcmp(argv[1], "toggle-dnr") == 0) return cmd_staged_toggle(argv[2], 0);
    if (strcmp(argv[1], "toggle-dnf") == 0) return cmd_staged_toggle(argv[2], 1);
    if (strcmp(argv[1], "gate-unit") == 0 && argc >= 5) {
        return cmd_gate_unit(argv[2],
                             (uint32_t)strtoul(argv[3], NULL, 0),
                             (uint32_t)strtoul(argv[4], NULL, 0));
    }
    return 2;
}
"""


def _has_native_dsp_emu(study_dir: Path) -> bool:
    """Return True when study_dir ships the native C674x DSP system emulator."""
    return (study_dir / "tools" / "check_dsp_sys_emu.py").is_file() and (
        study_dir / "sim" / "core" / "c674x.c"
    ).is_file()


def _replies_by_label(metrics: dict[str, Any]) -> dict[str, dict[str, Any]]:
    return {
        str(row["label"]): row
        for row in (metrics.get("uart0_replies") or [])
        if isinstance(row, dict) and "label" in row
    }


class DspIdleEmuAcceptanceTests(unittest.TestCase):
    """Run stock, solo dsp-idle, and ft891_scope + dsp-idle on native C674x emu."""

    _study_dir: Path
    _scope_patch_path: Path | None = None
    _tmpdir: tempfile.TemporaryDirectory[str] | None = None
    _stock_dat_path: Path
    _stock_l2_path: Path
    _dsp_idle_patch_path: Path
    _v02_l2_path: Path
    _v01_l2_path: Path
    _gates_only_l2_path: Path
    _placed_syms: dict[str, int]
    _phase2_probe_bin: Path | None = None
    _stock_metrics: dict[str, Any] | None = None

    @classmethod
    def setUpClass(cls) -> None:
        super().setUpClass()
        try:
            session = get_active_session()
        except AcceptanceConfigError as exc:
            raise unittest.SkipTest(str(exc)) from exc

        if session.stock_dsp is None:
            raise unittest.SkipTest(
                "stock AH065_V0205.dat not supplied (pass --zip or --dsp)"
            )

        study_dir = session.study_dir
        if study_dir is None:
            try:
                study_dir = discover_study_dir()
            except AcceptanceConfigError as exc:
                raise unittest.SkipTest(str(exc)) from exc

        if not _has_native_dsp_emu(study_dir):
            raise unittest.SkipTest(
                f"native C674x DSP emulator not available in {study_dir} "
                "(missing tools/check_dsp_sys_emu.py or sim/core/c674x.c)"
            )

        scope_patch_path: Path | None = None
        if session.flash_patches_dir is not None:
            cand = session.flash_patches_dir / "ft891_scope.patch.json"
            if cand.is_file():
                scope_patch_path = cand

        tmpdir = tempfile.TemporaryDirectory(prefix="ft891-dsp-idle-emu-")
        try:
            tmp_path = Path(tmpdir.name)
            stock_dat_path = tmp_path / "AH065_V0205.dat"
            stock_dat_path.write_bytes(session.stock_dsp)

            _, stock_l2 = decode_dsp_l2_image(session.stock_dsp)
            stock_l2_path = tmp_path / "AH065_V0205.bin"
            stock_l2_path.write_bytes(stock_l2)

            spec = read_spec(ROOT / "patches" / "dsp-idle" / "patch.toml")
            linked_regions, _, placed_syms = link_dsp_target(
                spec.targets["dsp"], spec.root
            )
            patch_doc = patch_document(
                spec,
                {"dsp": linked_regions},
                {"dsp": session.stock_dsp},
                stackable=True,
            )
            dsp_idle_patch_path = tmp_path / "dsp-idle.patch.json"
            dsp_idle_patch_path.write_text(
                json.dumps(patch_doc, indent=2) + "\n", encoding="utf-8"
            )

            # Compose v0.2.0, v0.1.0-equivalent (without Phase 2 DNR/DNF hooks),
            # and gates-only (without SPI1/IDLE) L2 binaries for Phase 2 emu tests.
            v02_dat = compose_dsp_dat(session.stock_dsp, [patch_doc])
            _, v02_l2 = decode_dsp_l2_image(v02_dat)
            v02_l2_path = tmp_path / "dsp-idle-v02.bin"
            v02_l2_path.write_bytes(v02_l2)

            v01_doc = json.loads(json.dumps(patch_doc))
            v01_doc["targets"]["dsp"]["regions"] = [
                row
                for row in v01_doc["targets"]["dsp"]["regions"]
                if row["offset"] not in ("0x1180928c", "0x11809294")
            ]
            v01_dat = compose_dsp_dat(session.stock_dsp, [v01_doc])
            _, v01_l2 = decode_dsp_l2_image(v01_dat)
            v01_l2_path = tmp_path / "dsp-idle-v01.bin"
            v01_l2_path.write_bytes(v01_l2)

            gates_doc = json.loads(json.dumps(patch_doc))
            gates_doc["targets"]["dsp"]["regions"] = [
                row
                for row in gates_doc["targets"]["dsp"]["regions"]
                if row["offset"] in ("0x1180928c", "0x11809294")
            ]
            gates_dat = compose_dsp_dat(session.stock_dsp, [gates_doc])
            _, gates_l2 = decode_dsp_l2_image(gates_dat)
            gates_only_l2_path = tmp_path / "dsp-idle-gates-only.bin"
            gates_only_l2_path.write_bytes(gates_l2)
        except Exception:
            tmpdir.cleanup()
            raise

        cls._study_dir = study_dir
        cls._scope_patch_path = scope_patch_path
        cls._tmpdir = tmpdir
        cls._stock_dat_path = stock_dat_path
        cls._stock_l2_path = stock_l2_path
        cls._dsp_idle_patch_path = dsp_idle_patch_path
        cls._v02_l2_path = v02_l2_path
        cls._v01_l2_path = v01_l2_path
        cls._gates_only_l2_path = gates_only_l2_path
        cls._placed_syms = placed_syms
        cls._phase2_probe_bin = None
        cls._stock_metrics = None

    @classmethod
    def tearDownClass(cls) -> None:
        if cls._tmpdir is not None:
            cls._tmpdir.cleanup()
            cls._tmpdir = None
        cls._stock_metrics = None
        super().tearDownClass()

    @classmethod
    def _emu_supports_fail_on_overrun(cls) -> bool:
        script = cls._study_dir / "tools" / "check_dsp_sys_emu.py"
        return "--fail-on-overrun" in script.read_text(encoding="utf-8")

    @classmethod
    def _run_emu(
        cls,
        *,
        patch_jsons: list[Path] | None = None,
        include_stock_dat: bool = False,
    ) -> dict[str, Any]:
        cmd = [
            sys.executable,
            "-m",
            "tools.check_dsp_sys_emu",
            str(cls._stock_l2_path),
            "--backend",
            "native",
            "--skip-stock-assertions",
            "--json",
        ]
        if cls._emu_supports_fail_on_overrun():
            cmd.append("--fail-on-overrun")
        if include_stock_dat:
            cmd.extend(["--stock-dat", str(cls._stock_dat_path)])
        for patch_path in patch_jsons or []:
            cmd.extend(["--patch-json", str(patch_path)])

        env = {**os.environ, "PYTHONPATH": str(cls._study_dir)}
        proc = subprocess.run(
            cmd,
            cwd=cls._study_dir,
            env=env,
            capture_output=True,
            text=True,
            timeout=180,
            check=False,
        )
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout).strip()
            raise AssertionError(
                f"check_dsp_sys_emu.py failed (rc={proc.returncode}): {detail}"
            )
        return json.loads(proc.stdout)

    @classmethod
    def _get_stock_metrics(cls) -> dict[str, Any]:
        if cls._stock_metrics is None:
            cls._stock_metrics = cls._run_emu()
        return cls._stock_metrics

    def _assert_common_invariants(self, metrics: dict[str, Any], *, label: str) -> None:
        self.assertEqual(metrics.get("status"), "ok", f"{label}: status != ok")
        self.assertTrue(
            metrics.get("reached_dsp_main"),
            f"{label}: DSP did not reach dsp_main",
        )
        self.assertGreaterEqual(
            int(metrics.get("int5_frames", 0)),
            40,
            f"{label}: expected >= 40 INT5 audio frames",
        )
        self.assertEqual(
            int(metrics.get("audio_frame_overruns", -1)),
            0,
            f"{label}: unexpected audio frame overruns",
        )
        self.assertLessEqual(
            float(metrics.get("uart0_max_reply_latency_us", float("inf"))),
            1000.0,
            f"{label}: UART0 max reply latency exceeded 1000 us",
        )
        self.assertTrue(
            metrics.get("tx_toggle_tested"),
            f"{label}: tx_toggle_tested was not True",
        )
        self.assertTrue(
            metrics.get("tx_active_observed"),
            f"{label}: tx_active_observed was not True",
        )
        self.assertTrue(
            metrics.get("rx_return_observed"),
            f"{label}: rx_return_observed was not True",
        )
        self.assertEqual(
            int(metrics.get("emifa_writes", -1)),
            0,
            f"{label}: unexpected EMIFA writes",
        )
        self.assertEqual(
            int(metrics.get("emifa_sbl_faults", -1)),
            0,
            f"{label}: unexpected EMIFA SBL faults",
        )
        if "dvs_state_unexpected_writes" in metrics:
            self.assertEqual(
                int(metrics["dvs_state_unexpected_writes"]),
                0,
                f"{label}: unexpected dsp_dvs_state writes",
            )
        profile = metrics.get("profile")
        if isinstance(profile, dict):
            self.assertEqual(
                int(profile.get("int5_overruns", -1)),
                0,
                f"{label}: unexpected INT5 CPU budget overruns",
            )
            self.assertEqual(
                int(profile.get("frame4ms_overruns", -1)),
                0,
                f"{label}: unexpected 4 ms AF-frame CPU budget overruns",
            )

        replies = _replies_by_label(metrics)
        self.assertEqual(
            replies.get("version", {}).get("reply"),
            "0502",
            f"{label}: UART0 version reply mismatch",
        )
        self.assertEqual(
            replies.get("rx_mode_usb", {}).get("reply"),
            "06",
            f"{label}: UART0 rx_mode_usb reply mismatch",
        )

    def _assert_dsp_idle_invariants(
        self,
        metrics: dict[str, Any],
        stock: dict[str, Any],
        *,
        label: str,
    ) -> None:
        self._assert_common_invariants(metrics, label=label)

        # Bit-exact audio fidelity vs stock AH065_V0205
        self.assertGreater(
            int(metrics.get("tx_audio_blocks", 0)),
            0,
            f"{label}: expected > 0 TX audio blocks",
        )
        self.assertEqual(
            metrics.get("tx_audio_checksum"),
            stock.get("tx_audio_checksum"),
            f"{label}: tx_audio_checksum diverged from stock",
        )

        # Real MEGPD sleep savings
        total_cycles = int(metrics.get("total_cycles", 0))
        megpd_sleep = int(metrics.get("megpd_sleep_cycles", 0))
        idle_cycles = int(metrics.get("idle_cycles", 0))
        self.assertGreater(total_cycles, 0, f"{label}: total_cycles must be > 0")
        self.assertGreaterEqual(
            megpd_sleep / total_cycles,
            0.60,
            f"{label}: megpd_sleep_cycles / total_cycles below 0.60",
        )
        self.assertGreater(
            int(metrics.get("megpd_idle_entries", 0)),
            0,
            f"{label}: expected megpd_idle_entries > 0",
        )
        self.assertEqual(
            megpd_sleep,
            idle_cycles,
            f"{label}: megpd_sleep_cycles must equal idle_cycles",
        )

        # Throttled SPI1 / INT7 polling (~250 Hz, once per 4 ms audio frame)
        self.assertLessEqual(
            int(metrics.get("spi1_transfers", 999)),
            10,
            f"{label}: SPI1 transfers not throttled to <= 10",
        )
        spi_rate = float(metrics.get("spi1_rate_hz", 0.0))
        self.assertGreaterEqual(
            spi_rate, 200.0, f"{label}: spi1_rate_hz below 200.0 Hz"
        )
        self.assertLessEqual(spi_rate, 300.0, f"{label}: spi1_rate_hz above 300.0 Hz")

        # Fast S-meter readiness (ready in 4 ms -> "fe00" vs stock "ff00")
        replies = _replies_by_label(metrics)
        self.assertEqual(
            replies.get("smeter", {}).get("reply"),
            "fe00",
            f"{label}: UART0 0xa1 S-meter reply expected 'fe00'",
        )

    def test_stock_dsp_baseline(self) -> None:
        stock = self._get_stock_metrics()
        self._assert_common_invariants(stock, label="stock")
        self.assertEqual(stock.get("patches_applied"), [])
        self.assertGreaterEqual(
            int(stock.get("spi1_transfers", 0)),
            200,
            "stock: expected >= 200 SPI1 transfers at ~48 kHz",
        )
        self.assertEqual(int(stock.get("megpd_sleep_cycles", -1)), 0)
        self.assertEqual(int(stock.get("megpd_idle_entries", -1)), 0)
        replies = _replies_by_label(stock)
        self.assertEqual(
            replies.get("smeter", {}).get("reply"),
            "ff00",
            "stock: expected 'ff00' S-meter reply before 40 s warm-up",
        )

    def test_dsp_idle_solo(self) -> None:
        stock = self._get_stock_metrics()
        metrics = self._run_emu(patch_jsons=[self._dsp_idle_patch_path])
        self.assertEqual(metrics.get("patches_applied"), ["dsp-idle"])
        self._assert_dsp_idle_invariants(metrics, stock, label="dsp-idle solo")

    @classmethod
    def _ensure_phase2_probe(cls) -> Path:
        if cls._phase2_probe_bin is not None and cls._phase2_probe_bin.is_file():
            return cls._phase2_probe_bin
        assert cls._tmpdir is not None
        cc = (
            os.environ.get("CC")
            or shutil.which("cc")
            or shutil.which("clang")
            or shutil.which("gcc")
        )
        if not cc:
            raise unittest.SkipTest(
                "no C compiler available to build Phase 2 DSP probe"
            )
        tmp_path = Path(cls._tmpdir.name)
        src_path = tmp_path / "phase2_probe.c"
        bin_path = tmp_path / "phase2_probe"
        src_path.write_text(_PHASE2_PROBE_C, encoding="utf-8")
        sim_core = cls._study_dir / "sim" / "core"
        subprocess.run(
            [
                cc,
                "-std=c99",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-O2",
                f"-I{sim_core}",
                str(src_path),
                str(sim_core / "c674x.c"),
                str(sim_core / "ft891_dsp_board.c"),
                "-o",
                str(bin_path),
            ],
            check=True,
        )
        cls._phase2_probe_bin = bin_path
        return bin_path

    @classmethod
    def _run_phase2_probe(cls, *args: str) -> dict[str, Any]:
        probe = cls._ensure_phase2_probe()
        proc = subprocess.run(
            [str(probe), *args],
            capture_output=True,
            text=True,
            timeout=180,
            check=False,
        )
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout).strip()
            raise AssertionError(
                f"phase2_probe {' '.join(args)} failed (rc={proc.returncode}): {detail}"
            )
        return json.loads(proc.stdout)

    def test_dsp_idle_stacked_with_ft891_scope(self) -> None:
        if self._scope_patch_path is None:
            self.skipTest("ft891_scope.patch.json not available (set FT891_FLASH_DIR)")
        stock = self._get_stock_metrics()
        metrics = self._run_emu(
            patch_jsons=[self._scope_patch_path, self._dsp_idle_patch_path],
            include_stock_dat=True,
        )
        applied = metrics.get("patches_applied") or []
        self.assertEqual(len(applied), 2)
        self.assertIn("dsp-idle", applied)
        self._assert_dsp_idle_invariants(metrics, stock, label="ft891_scope + dsp-idle")

    def test_dsp_idle_phase2_unmuted_rx_sleep_boost_and_audio_parity(self) -> None:
        """Verify Phase 2 DNR/DNF gating boosts active-RX MEGPD sleep with bit-exact audio."""
        stock = self._run_phase2_probe("unmuted", str(self._stock_l2_path), "120")
        gates = self._run_phase2_probe("unmuted", str(self._gates_only_l2_path), "120")
        v01 = self._run_phase2_probe("unmuted", str(self._v01_l2_path), "120")
        v02 = self._run_phase2_probe("unmuted", str(self._v02_l2_path), "120")

        for label, row in (
            ("stock", stock),
            ("gates", gates),
            ("v01", v01),
            ("v02", v02),
        ):
            self.assertEqual(row["status"], 0, f"{label}: CPU status != C674X_OK")
            self.assertEqual(row["audio_frame_overruns"], 0, f"{label}: audio overruns")
            self.assertEqual(row["emifa_writes"], 0, f"{label}: EMIFA writes")
            self.assertEqual(row["emifa_sbl_faults"], 0, f"{label}: EMIFA SBL faults")

        # DNR/DNF gates alone are 100% bit-identical to stock in active unmuted RX.
        self.assertEqual(
            gates["tx_audio_checksum"],
            stock["tx_audio_checksum"],
            "DNR/DNF gates diverged from stock audio in active unmuted RX",
        )
        # Full v0.2.0 is 100% bit-identical to v0.1.0 in active unmuted RX.
        self.assertEqual(
            v02["tx_audio_checksum"],
            v01["tx_audio_checksum"],
            "dsp-idle v0.2.0 diverged from v0.1.0 audio in active unmuted RX",
        )

        # Significant MEGPD sleep gain when AF chain is active (DNR=OFF, DNF=OFF):
        # v0.1.0 ~53.1% -> v0.2.0 ~70.9% (+17.7% absolute sleep gain).
        v01_ratio = v01["megpd_sleep_cycles"] / v01["total_cycles"]
        v02_ratio = v02["megpd_sleep_cycles"] / v02["total_cycles"]
        self.assertGreaterEqual(
            v02_ratio, 0.70, f"v0.2.0 unmuted MEGPD ratio too low: {v02_ratio:.4f}"
        )
        self.assertGreaterEqual(
            v02_ratio - v01_ratio,
            0.15,
            f"v0.2.0 Phase 2 sleep gain too small: v01={v01_ratio:.4f}, v02={v02_ratio:.4f}",
        )
        self.assertEqual(v02["megpd_sleep_cycles"], v02["idle_cycles"])
        self.assertEqual(v02["dnr_cur"], 999)
        self.assertEqual(v02["dnr_prev"], 0)
        self.assertEqual(v02["dnf_cache"], 0)

    def test_dsp_idle_phase2_dnr_and_dnf_toggle_resets(self) -> None:
        """Verify live UART0 0x45 (DNR) and 0x46 (DNF) OFF->ON->OFF->RE-ON transitions."""
        dnr = self._run_phase2_probe("toggle-dnr", str(self._v02_l2_path))
        self.assertEqual(dnr["overruns"], 0)
        self.assertEqual(dnr["emifa_writes"], 0)
        self.assertGreater(dnr["p1_megpd_ratio"], 0.68)
        self.assertLess(dnr["p2_megpd_ratio"], dnr["p1_megpd_ratio"] - 0.08)
        self.assertGreater(dnr["p3_megpd_ratio"], dnr["p2_megpd_ratio"] + 0.06)
        self.assertEqual(dnr["p2_dnr_cur"], 5)
        self.assertEqual(dnr["p2_dnr_prev"], 5)
        self.assertGreater(dnr["p2_dnr_ramp"], 0)
        # Disabling DNR (5 -> 0) triggers dsp_dnr_init once: resets cur=999, prev=0, ramp=0.
        self.assertEqual(dnr["p3_dnr_cur"], 999)
        self.assertEqual(dnr["p3_dnr_prev"], 0)
        self.assertEqual(dnr["p3_dnr_ramp"], 0)
        # Re-enabling DNR (0 -> 5) starts cleanly from 0 ramp (strictly below phase 2's ramp).
        self.assertEqual(dnr["p4_dnr_prev"], 5)
        self.assertGreater(dnr["p4_dnr_ramp"], 0)
        self.assertLess(dnr["p4_dnr_ramp"], dnr["p2_dnr_ramp"])

        dnf = self._run_phase2_probe("toggle-dnf", str(self._v02_l2_path))
        self.assertEqual(dnf["overruns"], 0)
        self.assertEqual(dnf["emifa_writes"], 0)
        self.assertGreater(dnf["p1_megpd_ratio"], 0.68)
        self.assertLess(dnf["p2_megpd_ratio"], dnf["p1_megpd_ratio"] - 0.05)
        self.assertGreater(dnf["p3_megpd_ratio"], dnf["p2_megpd_ratio"] + 0.04)
        self.assertEqual(dnf["p2_dnf_cache"], 1)
        self.assertGreater(dnf["p2_dnf_fcnt"], 1)
        # Disabling DNF (1 -> 0) clears 0x11822006 so next 0 -> 1 triggers full stock LMS reset.
        self.assertEqual(dnf["p3_dnf_cache"], 0)
        self.assertEqual(dnf["p4_dnf_cache"], 1)
        self.assertLess(dnf["p4_dnf_fcnt"], dnf["p2_dnf_fcnt"])

    def test_dsp_idle_phase2_gate_clamp_and_dispatch_units(self) -> None:
        """Execute dsp_auto_notch_gate and dsp_dnr_gate directly on native C674x core."""
        res = self._run_phase2_probe(
            "gate-unit",
            str(self._v02_l2_path),
            hex(self._placed_syms["dsp_dnr_gate"]),
            hex(self._placed_syms["dsp_auto_notch_gate"]),
        )
        self.assertEqual(res["clamp_rc"], 0)
        self.assertEqual(res["clamp_mismatches"], 0)
        self.assertEqual(res["callee_clobbers"], 0)
        self.assertEqual(res["dnf_cached_after"], 0)
        self.assertLess(res["clamp_cycles"], 1000)
        # DNR gate tail-branch targets and A4/B3 preservation
        self.assertEqual(res["dnr_on_pc"], "0x1180da0c")
        self.assertEqual(res["dnr_on_a4"], "0x1183d000")
        self.assertEqual(res["dnr_on_b3"], "0x1183d200")
        self.assertEqual(res["dnr_reset_pc"], "0x1180d800")
        self.assertEqual(res["dnr_reset_a4"], "0x1183d000")
        self.assertEqual(res["dnr_reset_b3"], "0x1183d200")
        self.assertEqual(res["dnr_off_pc"], "0x1183d200")


if __name__ == "__main__":
    unittest.main()
