#!/usr/bin/env bash
# Called after mise verifies and extracts the GNU Binutils source archive.
set -euo pipefail

prefix="${MISE_TOOL_INSTALL_PATH:?Run this hook through mise}"
src="$prefix/binutils-${MISE_TOOL_VERSION:?Missing Binutils version}"
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT
cd "$build"

export MAKEINFO=true
"$src/configure" --target=h8300-elf --prefix="$prefix" \
  --disable-nls --disable-werror --disable-shared \
  --disable-gdb --disable-sim --disable-gprofng \
  --without-zstd --without-debuginfod
make -j"${H8_BUILD_JOBS:-4}" all-gas all-ld all-binutils
make install-gas install-ld install-binutils

for tool in as ld objcopy; do
  ln -sf "h8300-elf-$tool" "$prefix/bin/h8300-linux-gnu-$tool"
done

rm -rf "$src"
