#!/bin/bash
# pyfqmr-triflow 0.5.0+triflow for Linux x64 (CPython 3.11, CPU only): the twin of the Windows wheel that
# build_pyfqmr_triflow_win.py makes, for TriFlow.
#
# Source: https://github.com/DerKleineLi/pyfqmr-triflow  commit c93a7671ba4a2163dd3c7ea6ab6b52ad0167cc72
#         (the commit TriFlow pins in third_party/pyfqmr-triflow)
#
#   build_pyfqmr_triflow_linux.sh <output folder> [work folder, default ./pyfqmr-triflow-build]
#
# No source patches. Built from an export of the pinned tree with the Windows build's pinned tools (setuptools,
# wheel, Cython, numpy) in a build venv in the work folder; host code for any x86-64 CPU (no -march).
#
# Needs: gcc / g++, git, and a CPython 3.11 with its headers (PYTHON, default python3.11).
set -euo pipefail

PIN=c93a7671ba4a2163dd3c7ea6ab6b52ad0167cc72

OUT="${1:?usage: build_pyfqmr_triflow_linux.sh <output folder> [work folder]}"
WORK="${2:-$PWD/pyfqmr-triflow-build}"
PYTHON="${PYTHON:-python3.11}"
mkdir -p "$OUT" "$WORK"
OUT="$(cd "$OUT" && pwd)"
WORK="$(cd "$WORK" && pwd)"
START=$(date +%s)

CLONE="$WORK/pyfqmr-triflow"
if [ ! -d "$CLONE/.git" ]; then
    git init -q "$CLONE"
    git -C "$CLONE" remote add origin https://github.com/DerKleineLi/pyfqmr-triflow.git
    git -C "$CLONE" fetch -q --depth 1 origin "$PIN"
    git -C "$CLONE" checkout -q --detach FETCH_HEAD
fi
[ "$(git -C "$CLONE" rev-parse HEAD)" = "$PIN" ] || { echo "$CLONE is not at $PIN" >&2; exit 1; }
[ -z "$(git -C "$CLONE" status --porcelain)" ] || { echo "$CLONE is modified" >&2; exit 1; }

# an export of the pinned tree is built: the generated Simplify.cpp and build/ never land in the clone
rm -rf "$WORK/src" "$WORK/wheel-out" "$WORK/unpacked"
mkdir -p "$WORK/src" "$WORK/wheel-out" "$WORK/unpacked"
git -C "$CLONE" archive --format=tar "$PIN" | tar -x -C "$WORK/src"

[ -x "$WORK/venv/bin/python" ] || "$PYTHON" -m venv "$WORK/venv"
PY="$WORK/venv/bin/python"
"$PY" -m pip install -q --disable-pip-version-check setuptools==80.9.0 wheel==0.45.1 Cython==3.2.4 numpy==2.2.6

export CC=gcc CXX=g++
# Python's own compile flags may hold -g: the debug information stays out of the shipped library
export LDFLAGS="-Wl,--strip-debug"
# the wheel's file times are the pinned commit's; Cython writes its code in one order
export SOURCE_DATE_EPOCH="$(git -C "$CLONE" log -1 --format=%ct "$PIN")" PYTHONHASHSEED=0
(cd "$WORK" && "$PY" -m pip wheel "$WORK/src" --no-deps --no-build-isolation --disable-pip-version-check -v \
    -w "$WORK/wheel-out") > "$WORK/build.log" 2>&1 || { tail -n 40 "$WORK/build.log" >&2; exit 1; }

WHEEL="$WORK/wheel-out/pyfqmr_triflow-0.5.0+triflow-cp311-cp311-linux_x86_64.whl"
[ -f "$WHEEL" ] || { echo "the build did not make $(basename "$WHEEL"):" >&2; ls "$WORK/wheel-out" >&2; exit 1; }
if grep -E -q -e '-march=|-mavx|-mfma|-mbmi' "$WORK/build.log"; then
    echo "a compile command names a CPU instruction set (see $WORK/build.log)" >&2; exit 1
fi
"$PY" -m zipfile -e "$WHEEL" "$WORK/unpacked"
cmp "$WORK/src/LICENSE" "$WORK/unpacked"/*.dist-info/licenses/LICENSE

cp "$WHEEL" "$OUT/"
echo "built in $(( $(date +%s) - START )) s"
ls -l "$OUT/$(basename "$WHEEL")"
sha256sum "$OUT/$(basename "$WHEEL")"
