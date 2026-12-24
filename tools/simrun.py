"""Run H8SX CPU simulator gate checks and per-patch test_sim.s harnesses."""

import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from tools.patchbuild import binutils_dir, compile_c, read_spec
from tools.sim_contracts import run_lifecycle_scratch_suite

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


def _has_elfsim_module(study_dir: Path) -> bool:
    return (study_dir / "ft891study" / "elfsim.py").is_file()


def _has_legacy_c_elfsim(study_dir: Path) -> bool:
    return (study_dir / "sim" / "core" / "h8sx.c").is_file() and (
        study_dir / "sim" / "tools" / "h8sx_elf_run.c"
    ).is_file()


def find_study_dir(explicit: Path | None = None) -> Path | None:
    candidates: list[Path] = []
    if explicit is not None:
        candidates.append(explicit)
    if env_dir := os.environ.get("FT891_STUDY_DIR"):
        candidates.append(Path(env_dir))
    candidates.append(ROOT.parent / "ft-891-firmware-study")
    candidates.append(
        Path.home() / "src" / "github" / "rwjblue" / "ft-891-firmware-study"
    )
    for cand in candidates:
        if _has_elfsim_module(cand) or _has_legacy_c_elfsim(cand):
            return cand.resolve()
    return None


def build_mit_elf_sim(study_dir: Path) -> Path:
    if _has_elfsim_module(study_dir):
        resolved_str = str(study_dir.resolve())
        if resolved_str not in sys.path:
            sys.path.insert(0, resolved_str)
        import ft891study.elfsim as elfsim_mod

        return Path(elfsim_mod.build_elf_sim()).resolve()
    core_dir = study_dir / "sim" / "core"
    runner_src = study_dir / "sim" / "tools" / "h8sx_elf_run.c"
    inputs = [core_dir / "h8sx.h", core_dir / "h8sx.c", runner_src]
    board_h = core_dir / "ft891_board.h"
    if board_h.is_file():
        inputs.insert(1, board_h)
    h = hashlib.sha256()
    for p in inputs:
        h.update(p.name.encode("utf-8"))
        h.update(b"\0")
        h.update(p.read_bytes())
        h.update(b"\0")
    cache_dir = Path(tempfile.gettempdir()) / f"ft891-elfsim-{h.hexdigest()[:16]}"
    exe = cache_dir / "h8sx_elf_run"
    if exe.is_file():
        return exe
    cache_dir.mkdir(parents=True, exist_ok=True)
    tmp_exe = cache_dir / f".h8sx_elf_run.{os.getpid()}.tmp"
    compiler = os.environ.get("CC") or "cc"
    proc = subprocess.run(
        [
            compiler,
            "-std=c99",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-pedantic",
            "-O2",
            f"-I{core_dir}",
            str(core_dir / "h8sx.c"),
            str(runner_src),
            "-o",
            str(tmp_exe),
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        tmp_exe.unlink(missing_ok=True)
        raise RuntimeError(
            f"failed to compile MIT h8sx_elf_run ({compiler}):\n"
            f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}"
        )
    os.replace(tmp_exe, exe)
    return exe


def sim_binary(study_dir: Path | None = None) -> Path:
    if env_sim := os.environ.get("H8_SIM"):
        if os.sep not in env_sim and (os.altsep is None or os.altsep not in env_sim):
            if found_env := shutil.which(env_sim):
                return Path(found_env).resolve()
            return Path(env_sim)
        return Path(env_sim).resolve()
    found_study = find_study_dir(study_dir)
    if found_study is not None:
        return build_mit_elf_sim(found_study)
    if found := shutil.which("h8300-elf-run"):
        return Path(found).resolve()
    raise RuntimeError(
        "Could not locate ft-891-firmware-study to build MIT h8sx_elf_run "
        "(pass --study-dir, set FT891_STUDY_DIR, or set H8_SIM)."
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
    if set(spec.targets) == {"dsp"}:
        print(
            f"SKIP H8SX sim: patches/{patch_dir.name} (DSP-only target; verified via C674x audit)"
        )
        return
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
        subprocess.run(
            [as_bin, "-mach=h8300sx", "-I", ROOT, "-o", test_o, test_s], check=True
        )
        objs.append(test_o)
        for board, target in spec.targets.items():
            if board == "dsp":
                continue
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
                            [
                                as_bin,
                                "-mach=h8300sx",
                                "-I",
                                ROOT,
                                "-o",
                                obj,
                                spec.root / src,
                            ],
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


CONTRACT_SUITES: dict[str, frozenset[str]] = {
    "lifecycle-scratch": frozenset({"lifecycle-bus", "scratch-bus"}),
}


def select_contract_suites(
    patches: list[str], *, assert_contracts: bool | None
) -> tuple[str, ...]:
    """Return H8SX contract suites to run for the given CLI patch selection.

    Contracts run by default (``assert_contracts is None``) for unfiltered runs
    and for any filtered run touching a suite's provider patch. Passing
    ``--assert-contracts`` (``True``) fails closed if no suite matches; passing
    ``--no-assert-contracts`` (``False``) disables contract assertions.
    """
    if assert_contracts is False:
        return ()
    if not patches:
        matched = tuple(CONTRACT_SUITES)
    else:
        selected = set(patches)
        matched = tuple(
            name for name, required in CONTRACT_SUITES.items() if required & selected
        )
    if not matched and (assert_contracts is True or not patches):
        raise RuntimeError(
            f"--assert-contracts: no contract suite matches selected patches "
            f"{sorted(set(patches))} (need lifecycle-bus or scratch-bus); unselected != passed"
        )
    return matched


def main(argv: list[str] | None = None):
    cli = argparse.ArgumentParser(prog="mise -E h8 run test-sim")
    cli.add_argument(
        "--gcc-image", help="local H8 GCC Docker image; otherwise GCC on PATH"
    )
    cli.add_argument(
        "--study-dir",
        type=Path,
        default=None,
        help="path to rwjblue/ft-891-firmware-study checkout (or set FT891_STUDY_DIR)",
    )
    cli.add_argument(
        "--assert-contracts",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="run stock-free observer-backed contract assertions on unmodified provider bytes (default: enabled)",
    )
    cli.add_argument("patch", nargs="*", help="optional patch names under patches/")
    args = cli.parse_args(argv)

    bindir = binutils_dir()
    sim = sim_binary(args.study_dir)
    run_gate(bindir, sim)

    if args.patch:
        dirs = [ROOT / "patches" / name for name in args.patch]
    else:
        dirs = sorted(p.parent for p in (ROOT / "patches").glob("*/test_sim.s"))
    for patch_dir in dirs:
        run_patch_sim(patch_dir, bindir, sim, gcc_image=args.gcc_image)
    if not dirs:
        print("No patches/*/test_sim.s harnesses yet; simulator gate verified.")

    for suite_name in select_contract_suites(
        args.patch, assert_contracts=args.assert_contracts
    ):
        if suite_name == "lifecycle-scratch":
            metrics = run_lifecycle_scratch_suite(
                ROOT, bindir, sim, gcc_image=args.gcc_image
            )
            print(
                f"PASS H8SX contracts ({suite_name}): "
                f"run={metrics['total_insns']}/{metrics['run_insn_ceiling']} insns, "
                f"max_cb={metrics['max_callback_insns']}/{metrics['callback_insn_ceiling']} insns, "
                f"max_stack={metrics['max_callback_stack_bytes']}/{metrics['callback_stack_ceiling']} B, "
                f"events={metrics['events_emitted']}, "
                f"host_median_off={metrics['host_median_off_ms']}ms "
                f"on={metrics['host_median_on_ms']}ms"
            )
    return 0


if __name__ == "__main__":
    sys.exit(main())
