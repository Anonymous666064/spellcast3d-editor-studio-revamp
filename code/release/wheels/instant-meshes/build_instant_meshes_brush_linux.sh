#!/bin/bash
# instant_meshes_brush 0.1.0 for Linux x64 (CPython 3.11, CPU only): the twin of the Windows wheel that
# `prepare_release.py build-wheel` makes.
#
# Source: https://github.com/IgorAherne/instant-meshes-py  commit c1c8c69c488e6483261d3cc2d4752c79d3f1e766
#         with the submodules ext/dset, ext/pss and ext/pcg32 only
#
#   build_instant_meshes_brush_linux.sh <output folder> [work folder, default ./instant-meshes-build]
#
# No source patches. ext/nanogui stays uninitialised (never --recursive): CMake would take its Eigen 3.2.9, which
# lacks Eigen::Index. Eigen 3.4.0 is downloaded by the project's CMake instead (pinned by its SHA-256), also where
# the system has an Eigen. pip's isolated build with the versions ../../build-constraints.txt pins (those of the
# Windows wheel); CMake's Release flags, host code for any x86-64 CPU (no -march). The extension uses
# std::thread: no OpenMP or TBB runtime is needed.
#
# Needs: gcc / g++ with C++17, cmake >= 3.18, ninja or make, git, and a CPython 3.11 with its headers and pip
# (PYTHON, default python3.11).
set -euo pipefail

PIN=c1c8c69c488e6483261d3cc2d4752c79d3f1e766

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${1:?usage: build_instant_meshes_brush_linux.sh <output folder> [work folder]}"
WORK="${2:-$PWD/instant-meshes-build}"
PYTHON="${PYTHON:-python3.11}"
mkdir -p "$OUT" "$WORK"
OUT="$(cd "$OUT" && pwd)"
WORK="$(cd "$WORK" && pwd)"
START=$(date +%s)

SRC="$WORK/instant-meshes-py"
[ -d "$SRC/.git" ] || git clone -q https://github.com/IgorAherne/instant-meshes-py.git "$SRC"
git -C "$SRC" checkout -q --detach "$PIN"
git -C "$SRC" submodule update -q --init ext/dset ext/pss ext/pcg32
[ "$(git -C "$SRC" rev-parse HEAD)" = "$PIN" ] || { echo "$SRC is not at $PIN" >&2; exit 1; }
[ -z "$(git -C "$SRC" status --porcelain --untracked-files=no)" ] || { echo "$SRC is modified" >&2; exit 1; }
[ ! -e "$SRC/ext/nanogui/ext/eigen" ] || { echo "ext/nanogui is initialised: git submodule deinit -f ext/nanogui" >&2; exit 1; }

rm -rf "$WORK/build" "$WORK/wheel-out"
mkdir -p "$WORK/wheel-out"
export CC=gcc CXX=g++
export PIP_CONSTRAINT="$HERE/../../build-constraints.txt" PIP_BUILD_CONSTRAINT="$HERE/../../build-constraints.txt"
# build-dir: the project's default would build inside the clone
(cd "$WORK" && "$PYTHON" -m pip wheel "$SRC" --no-deps --isolated --disable-pip-version-check -v \
    -w "$WORK/wheel-out" -C "build-dir=$WORK/build" -C build.verbose=true \
    -C cmake.define.CMAKE_DISABLE_FIND_PACKAGE_Eigen3=ON) > "$WORK/build.log" 2>&1 \
    || { tail -n 40 "$WORK/build.log" >&2; exit 1; }

WHEEL="$WORK/wheel-out/instant_meshes_brush-0.1.0-cp311-cp311-linux_x86_64.whl"
[ -f "$WHEEL" ] || { echo "the build did not make $(basename "$WHEEL"):" >&2; ls "$WORK/wheel-out" >&2; exit 1; }
grep -q "Eigen: not found locally, downloading 3.4.0" "$WORK/build.log" || { echo "Eigen 3.4.0 was not the one used (see $WORK/build.log)" >&2; exit 1; }
if grep -E -q -e '-march=|-mavx|-mfma|-mbmi' "$WORK/build.log"; then
    echo "a compile command names a CPU instruction set (see $WORK/build.log)" >&2; exit 1
fi

cp "$WHEEL" "$OUT/"
echo "built in $(( $(date +%s) - START )) s"
ls -l "$OUT/$(basename "$WHEEL")"
sha256sum "$OUT/$(basename "$WHEEL")"
