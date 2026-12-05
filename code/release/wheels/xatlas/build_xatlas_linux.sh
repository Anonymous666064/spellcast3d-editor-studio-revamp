#!/bin/bash
# xatlas 0.0.11+spellcast3d.2 for Linux x64 (CPython 3.11, CPU only): the twin of the Windows wheel that
# build_xatlas_win.py makes, for Instant Meshes' UV unwrap.
#
# Source: https://github.com/IgorAherne/xatlas-python  branch spellcast3d
#         commit 17a9ebf2ddd7dbd119b0d257ad150f2b2f2ee28a, with its submodules:
#         extern/xatlas   https://github.com/IgorAherne/xatlas  e71b24a0fce9fbd670be2afb8798184538d00e46
#         extern/pybind11 https://github.com/pybind/pybind11    a2e59f0e7065404b44dfe92a28aca47ba1378dc4
#
#   build_xatlas_linux.sh <output folder> [work folder, default ./xatlas-build]
#
# No source patches. pip's isolated build (scikit-build-core at the version ../../build-constraints.txt pins);
# CMake's Release flags, host code for any x86-64 CPU (no -march).
#
# Needs: gcc / g++, cmake >= 3.15, ninja or make, git, and a CPython 3.11 with its headers and pip (PYTHON,
# default python3.11).
set -euo pipefail

PIN=17a9ebf2ddd7dbd119b0d257ad150f2b2f2ee28a
XATLAS_PIN=e71b24a0fce9fbd670be2afb8798184538d00e46
PYBIND11_PIN=a2e59f0e7065404b44dfe92a28aca47ba1378dc4

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${1:?usage: build_xatlas_linux.sh <output folder> [work folder]}"
WORK="${2:-$PWD/xatlas-build}"
PYTHON="${PYTHON:-python3.11}"
mkdir -p "$OUT" "$WORK"
OUT="$(cd "$OUT" && pwd)"
WORK="$(cd "$WORK" && pwd)"
START=$(date +%s)

SRC="$WORK/xatlas-python"
[ -d "$SRC/.git" ] || git clone -q --branch spellcast3d https://github.com/IgorAherne/xatlas-python.git "$SRC"
git -C "$SRC" checkout -q --detach "$PIN"
git -C "$SRC" submodule update -q --init extern/xatlas extern/pybind11
[ "$(git -C "$SRC" rev-parse HEAD)" = "$PIN" ] || { echo "$SRC is not at $PIN" >&2; exit 1; }
[ "$(git -C "$SRC/extern/xatlas" rev-parse HEAD)" = "$XATLAS_PIN" ] || { echo "extern/xatlas is not at $XATLAS_PIN" >&2; exit 1; }
[ "$(git -C "$SRC/extern/pybind11" rev-parse HEAD)" = "$PYBIND11_PIN" ] || { echo "extern/pybind11 is not at $PYBIND11_PIN" >&2; exit 1; }
[ -z "$(git -C "$SRC" status --porcelain)" ] || { echo "$SRC is modified" >&2; exit 1; }

rm -rf "$WORK/build" "$WORK/wheel-out"
mkdir -p "$WORK/wheel-out"
export CC=gcc CXX=g++
export PIP_CONSTRAINT="$HERE/../../build-constraints.txt" PIP_BUILD_CONSTRAINT="$HERE/../../build-constraints.txt"
# build-dir: the project's default would build inside the clone
(cd "$WORK" && "$PYTHON" -m pip wheel "$SRC" --no-deps --isolated --disable-pip-version-check -v \
    -w "$WORK/wheel-out" -C "build-dir=$WORK/build" -C build.verbose=true) > "$WORK/build.log" 2>&1 \
    || { tail -n 40 "$WORK/build.log" >&2; exit 1; }

WHEEL="$WORK/wheel-out/xatlas-0.0.11+spellcast3d.2-cp311-cp311-linux_x86_64.whl"
[ -f "$WHEEL" ] || { echo "the build did not make $(basename "$WHEEL"):" >&2; ls "$WORK/wheel-out" >&2; exit 1; }
if grep -E -q -e '-march=|-mavx|-mfma|-mbmi' "$WORK/build.log"; then
    echo "a compile command names a CPU instruction set (see $WORK/build.log)" >&2; exit 1
fi

cp "$WHEEL" "$OUT/"
echo "built in $(( $(date +%s) - START )) s"
ls -l "$OUT/$(basename "$WHEEL")"
sha256sum "$OUT/$(basename "$WHEEL")"
