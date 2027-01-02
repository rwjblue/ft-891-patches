# FT-891 patches

Experiments with the controls, display and settings of the Yaesu FT-891.
We write the changes in C and H8SX assembly and test them against the
December 2022 update. **These are prototypes, not a firmware distribution.**
The tools here never connect to a radio.

## Start with what you want to do

- **I own a radio.** [Browse the patch guides](patches/README.md) by task
  for current SemVer versions (`1.0.0`+ once radio-tested) and bench cards.
  See the session notes from [2026-12-26](docs/bench-2026-12-26.md),
  [2026-12-23](docs/bench-2026-12-23.md),
  [2026-12-13](docs/bench-2026-12-13.md), and
  [2026-12-12](docs/bench-2026-12-12.md). You can
  [compare the controls in a browser](https://ft891.n1rwj.com/simulator.html)
  with your own ZIP, without plugging in a radio.
- **I want to suggest a change.** [Search the wishlist](https://github.com/rwjblue/ft-891-patches/issues?q=is%3Aissue+is%3Aopen+label%3Awishlist)
  or [describe the stock behavior and the gesture you'd prefer](https://github.com/rwjblue/ft-891-patches/issues/new?template=patch-idea.md).
  Include your versions, not firmware files or a settings dump.
- **I want to build or test one.** Start with the [local checks](#local-checks-and-toolchain),
  then [authoring and test setup](CONTRIBUTING.md). The [firmware study](https://github.com/rwjblue/ft-891-firmware-study)
  owns the processor maps, simulator and research notes. This repo has its
  own [patch builder](tools/patchbuild.ts). See the [CW Send Decoder](patches/cw-decode/README.md)
  for an opt-in MAIN patch for live CW sending and sidetone practice.
- **I'm looking for the updater.** [891flash](https://github.com/fventuri/891flash)
  maintains the community catalog and programming tools. A reservation in
  its allocation ledger doesn't mean a prototype is included or tested.
  We aim to propose suitable patches there after hardware verification.

## Local checks and toolchain

With [mise](https://mise.jdx.dev/), Git and a host C compiler, run from this
repo's root. After installing tools this check needs no network, companion
checkout, radio, vendor files or credentials.

```sh
mise trust
mise install
mise run check
```

For H8 builds and simulation, [install the H8 tools and point to the study](CONTRIBUTING.md#optional-h8sx-cross-toolchain-and-cpu-simulator).
For acceptance, supply your own [verified stock ZIP](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/sources.md).
Keep it, decoded images, manuals, firmware-derived output and backups outside
all checkouts. No private repository access is needed.

The [CW and RTTY decoder experiment](docs/rx-decoder.md) runs against
simulated DSP audio. It is not an installable patch.

### Include the community patches

Full acceptance and the Stage 2D kit use the **fork revision, versions, and
patch file hashes** for all 7 community patches in
[data/891flash.toml](data/891flash.toml), not necessarily upstream `main` or the
latest release. Use the exact commit, not the moving branch. The pin fails closed
on any unpinned file, SHA-256 mismatch, or JSON version mismatch for consumed
patch files, not the whole flasher. Use a fresh checkout; these commands don't
switch an existing one:

```sh
export FT891_FLASH_DIR="$(mktemp -d)/891flash"
revision=$(mise exec -- node tools/ci-helpers.ts toml-get data/891flash.toml revision)
git init "$FT891_FLASH_DIR"
git -C "$FT891_FLASH_DIR" fetch --depth 1 https://github.com/rwjblue/891flash.git "$revision"
git -C "$FT891_FLASH_DIR" checkout --detach FETCH_HEAD
mise exec -- node tools/acceptance.ts --verify-flash-pin --flash-dir "$FT891_FLASH_DIR"

ZIP="$HOME/Downloads/FT-891_Firmware_Update_2022_12.zip"
mise -E h8 run test-acceptance --zip "$ZIP"
```

Use `--flash-dir` to override `FT891_FLASH_DIR`. Without either, the tools
look for a local checkout. With no source, community patch tests and Stage 2D
are omitted. **A mismatched file is a failure**, not a reason to
substitute a different branch.

Holding BAND opened MODE SELECT on [one paired build, `0CC-000QC7`](docs/bench-2026-12-12.md#paired-main-and-panel).
That behavior matches the Band Up/Down 1.1 fix for [#73](https://github.com/rwjblue/ft-891-patches/issues/73).
The original manifest is missing, so this doesn't verify the pinned file.
The [simulator regression suite](tests/acceptance/test-bandupdown.ts) tests
the pin alone and with the earlier `0CC-000QW3` MAIN selection and stock PANEL.

## Before a bench trial

Read the study's [bench playbook](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/bench-playbook.md)
and [recovery limits](https://github.com/rwjblue/ft-891-firmware-study/blob/main/docs/recovery.md).
Keep two verified, private FRAM captures. Reinstalling stock code won't
restore settings or calibration. A bench card is a checklist, not a pass.

**The kit blocks PANEL writes**, including stock rollback. Keep both halves
of 2C and 2D offline; the kit still builds and hashes them for simulation.
Don't install just the MAIN half. The hosted study's experimental checksum
path isn't available in the CLI or bundled GUI and doesn't establish
[full verification through MAIN](https://github.com/rwjblue/ft-891-firmware-study/issues/215).

To **prepare files only**, using the setup above:

```sh
KIT=$(mktemp -d)
mise -E h8 run bench-kit --zip "$ZIP" --out-dir "$KIT"
```

Read `BENCH_COMMANDS.md` and `SHA256SUMS.txt` in the kit. Each candidate
starts from stock. [The stage definitions](tools/bench-kit.ts) are the
authority for exactly what went into it. The [mixed-pair acceptance test](tests/acceptance/test-bench-kit.ts)
boots combinations of complete images; it cannot simulate recovery from an
interrupted write.

**Check the contents before choosing a kit.** 2A separates the MAIN-only
filter changes. 2B has independent MAIN-only candidates for the UI, Profiles,
Quick Tune and ATAS. Profiles and Quick Tune each include MODS and its two
buses. Quick Tune also requires TX Bus. 2C is the dual meter by itself on MAIN and PANEL. The
optional 2D Recommended Pack **includes Quick Tune and ATAS**, unlike the
playbook's restricted 2D test. Keep the transmitter and live-antenna trials
separate. The web builder's [build identity](patches/build-version/README.md)
is not a kit stage. Record hardware results in [#25](https://github.com/rwjblue/ft-891-patches/issues/25).

[Operator changelog](CHANGELOG.md) · [Development changelog](CHANGELOG.development.md) · [MIT license](LICENSE) for original work. Not affiliated with Yaesu.
