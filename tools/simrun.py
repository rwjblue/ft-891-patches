"""Run H8SX CPU simulator gate checks and per-patch test_sim.s harnesses."""

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from tools.patchbuild import binutils_dir, compile_c, read_spec

ROOT = Path(__file__).resolve().parents[1]
START_S = ROOT / "tests" / "h8" / "start.s"

SIM_LINKER = """OUTPUT_FORMAT("elf32-h8300")
OUTPUT_ARCH(h8300sx)
ENTRY(_start)
SECTIONS {
  .text 0x001000 : { *(.text .text.*) *(.rodata .rodata.*) }
  .data 0x040000 : { *(.data .data.*) }
  .bss  0x048000 : { *(.bss .bss.*) *(COMMON) }
  /DISCARD/ : { *(.comment .note.GNU-stack) }
}
"""

GATE_EXIT37_S = """\t.h8300sx
\t.text
\t.global _main
_main:
\tmov.b #37, r0l
\trts
"""

GATE_BTST_AND_STACK_S = """\t.h8300sx
\t.text
\t.global _main
_main:
\tmov.b #0x04, r0l
\tmov.b r0l, @0x048000:32
\tbtst #2, @0x048000:32
\tbeq .fail
\tmov.l #0x12345678, er3
\tmov.l er3, @-er7
\tmov.l #0x00000000, er3
\tmov.l @er7+, er3
\tcmp.l #0x12345678, er3
\tbne .fail
\tsub.b r0l, r0l
\trts
.fail:
\tmov.b #1, r0l
\trts
"""


def sim_binary():
    if env_sim := os.environ.get("H8_SIM"):
        return Path(env_sim)
    if found := shutil.which("h8300-elf-run"):
        return Path(found)
    return (
        Path(
            subprocess.check_output(
                ["mise", "where", "http:ft891-h8-sim@17.2-cw1"], text=True
            ).strip()
        )
        / "bin"
        / "h8300-elf-run"
    )


def run_sim_elf(sim, elf, *, expected_exit=0):
    res = subprocess.run(
        [sim, "--h8300sx", elf],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != expected_exit:
        raise RuntimeError(
            f"simulator {elf.name}: expected exit {expected_exit}, got {res.returncode}\n"
            f"stdout: {res.stdout}\nstderr: {res.stderr}"
        )


def run_gate(bindir, sim):
    as_bin = bindir / "h8300-elf-as"
    ld_bin = bindir / "h8300-elf-ld"
    with tempfile.TemporaryDirectory(prefix="ft891-simgate-") as tmp:
        work = Path(tmp)
        (work / "sim.x").write_text(SIM_LINKER, encoding="ascii")
        start_o = work / "start.o"
        subprocess.run([as_bin, "-mach=h8300sx", "-o", start_o, START_S], check=True)
        for name, asm, code in (
            ("exit37", GATE_EXIT37_S, 37),
            ("btst_stack", GATE_BTST_AND_STACK_S, 0),
        ):
            src = work / f"{name}.s"
            obj = work / f"{name}.o"
            elf = work / f"{name}.elf"
            src.write_text(asm, encoding="ascii")
            subprocess.run([as_bin, "-mach=h8300sx", "-o", obj, src], check=True)
            subprocess.run(
                [
                    ld_bin,
                    "-m",
                    "h8300sxelf",
                    "--no-relax",
                    "-T",
                    work / "sim.x",
                    "-o",
                    elf,
                    start_o,
                    obj,
                ],
                check=True,
            )
            run_sim_elf(sim, elf, expected_exit=code)
    print(
        "H8SX simulator gate passed (exit-37, btst, single-register stack round-trip)"
    )


def run_patch_sim(patch_dir, bindir, sim, gcc_image=None):
    test_s = patch_dir / "test_sim.s"
    spec = read_spec(patch_dir / "patch.toml")
    as_bin = bindir / "h8300-elf-as"
    ld_bin = bindir / "h8300-elf-ld"
    with tempfile.TemporaryDirectory(prefix=f"ft891-sim-{patch_dir.name}-") as tmp:
        work = Path(tmp)
        (work / "sim.x").write_text(SIM_LINKER, encoding="ascii")
        objs = []
        start_o = work / "start.o"
        subprocess.run([as_bin, "-mach=h8300sx", "-o", start_o, START_S], check=True)
        objs.append(start_o)
        test_o = work / "test_sim.o"
        subprocess.run([as_bin, "-mach=h8300sx", "-o", test_o, test_s], check=True)
        objs.append(test_o)
        for board, target in spec.targets.items():
            for i, place in enumerate(target.places):
                for j, src in enumerate(place.sources):
                    obj = work / f"{board}_{i}_{j}.o"
                    if src.endswith(".c"):
                        compile_c(
                            src,
                            obj,
                            bindir,
                            gcc_image,
                            root=spec.root,
                            headers=place.headers,
                        )
                    else:
                        subprocess.run(
                            [as_bin, "-mach=h8300sx", "-o", obj, spec.root / src],
                            check=True,
                        )
                    objs.append(obj)
        elf = work / f"{patch_dir.name}.elf"
        subprocess.run(
            [
                ld_bin,
                "-m",
                "h8300sxelf",
                "--no-relax",
                "-T",
                work / "sim.x",
                "-o",
                elf,
                *objs,
            ],
            check=True,
        )
        run_sim_elf(sim, elf, expected_exit=0)
    print(f"PASS H8SX sim: patches/{patch_dir.name}/test_sim.s")


def main():
    cli = argparse.ArgumentParser(prog="mise -E h8 -E sim run test-sim")
    cli.add_argument(
        "--gcc-image", help="local H8 GCC Docker image; otherwise GCC on PATH"
    )
    cli.add_argument("patch", nargs="*", help="optional patch names under patches/")
    args = cli.parse_args()

    bindir = binutils_dir()
    sim = sim_binary()
    run_gate(bindir, sim)

    if args.patch:
        dirs = [ROOT / "patches" / name for name in args.patch]
    else:
        dirs = sorted(p.parent for p in (ROOT / "patches").glob("*/test_sim.s"))
    for patch_dir in dirs:
        run_patch_sim(patch_dir, bindir, sim, gcc_image=args.gcc_image)
    if not dirs:
        print("No patches/*/test_sim.s harnesses yet; simulator gate verified.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
