#!/bin/bash
# torchsparse 2.1.0+cu128torch2.8 for Linux x64 (CPython 3.11, torch 2.8.0+cu128, CUDA 12.8): the twin of the
# Windows wheel that build_torchsparse_win.py makes, for TriFlow.
#
# Source: https://github.com/mit-han-lab/torchsparse  commit 385f5ce8718fcae93540511b7f5832f4e71fd835
#         sparsehash's headers: https://github.com/sparsehash/sparsehash  tag sparsehash-2.0.4
#         (commit f93c0c69e959c1c77611d0ba8d107aa971338811), configured by sparsehash_msvc/ of this folder
#         (the same sparseconfig.h as sparsehash's ./configure writes on Linux)
#
#   build_torchsparse_linux.sh <output folder> [work folder, default ./torchsparse-build]
#
# The sources are compiled as they are: patch_torchsparse_win.py's edits only make them pass MSVC. The one edit
# here is the wheel's version label (+cu128torch2.8, as on Windows). CUDA kernels for GTX 10xx .. RTX 50xx
# (ARCH_LIST below, the Windows wheel's); host code for any x86-64 CPU (no -march).
#
# Needs: gcc / g++, the CUDA 12.8 toolkit (CUDA_HOME, default /usr/local/cuda-12.8), git, and a CPython 3.11 with
# its headers (PYTHON, default python3.11). torch 2.8.0+cu128 goes into a build venv in the work folder.
# MAX_JOBS sets the parallel compile jobs (default: every core).
set -euo pipefail

PIN=385f5ce8718fcae93540511b7f5832f4e71fd835
SPARSEHASH_TAG=sparsehash-2.0.4
SPARSEHASH_PIN=f93c0c69e959c1c77611d0ba8d107aa971338811
LOCAL_VERSION=cu128torch2.8
ARCH_LIST="6.1;7.0;7.5;8.0;8.6;8.9;9.0;10.0;12.0+PTX"
SM_EXPECTED="61 70 75 80 86 89 90 100 120"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${1:?usage: build_torchsparse_linux.sh <output folder> [work folder]}"
WORK="${2:-$PWD/torchsparse-build}"
PYTHON="${PYTHON:-python3.11}"
export CUDA_HOME="${CUDA_HOME:-/usr/local/cuda-12.8}"
mkdir -p "$OUT" "$WORK"
OUT="$(cd "$OUT" && pwd)"
WORK="$(cd "$WORK" && pwd)"
START=$(date +%s)

fetch() {   # <folder> <url> <what to fetch> <the commit it must be>
    if [ ! -d "$1/.git" ]; then
        git init -q "$1"
        git -C "$1" remote add origin "$2"
        git -C "$1" fetch -q --depth 1 origin "$3"
        git -C "$1" checkout -q --detach FETCH_HEAD
    fi
    [ "$(git -C "$1" rev-parse HEAD)" = "$4" ] || { echo "$1 is not at $4" >&2; exit 1; }
    [ -z "$(git -C "$1" status --porcelain)" ] || { echo "$1 is modified" >&2; exit 1; }
}
fetch "$WORK/torchsparse" https://github.com/mit-han-lab/torchsparse.git "$PIN" "$PIN"
fetch "$WORK/sparsehash" https://github.com/sparsehash/sparsehash.git "refs/tags/$SPARSEHASH_TAG" "$SPARSEHASH_PIN"

# an export of the pinned tree is built: the clone stays as it is
rm -rf "$WORK/src" "$WORK/wheel-out" "$WORK/unpacked"
mkdir -p "$WORK/src" "$WORK/wheel-out" "$WORK/unpacked"
git -C "$WORK/torchsparse" archive --format=tar "$PIN" | tar -x -C "$WORK/src"
[ "$(grep -c '^    version=version,$' "$WORK/src/setup.py")" = 1 ] || { echo "setup.py: no version line" >&2; exit 1; }
sed -i "s/^    version=version,\$/    version=version + \"+$LOCAL_VERSION\",/" "$WORK/src/setup.py"
# sparsehash's templates are compiled into the extension, so its licence ships in the wheel (dist-info/licenses)
cp "$WORK/sparsehash/COPYING" "$WORK/src/LICENSE-sparsehash"

[ -x "$WORK/venv/bin/python" ] || "$PYTHON" -m venv "$WORK/venv"
PY="$WORK/venv/bin/python"
"$PY" -m pip install -q --disable-pip-version-check setuptools==80.9.0 wheel==0.45.1 ninja==1.13.2
"$PY" -m pip install -q --disable-pip-version-check torch==2.8.0+cu128 --index-url https://download.pytorch.org/whl/cu128

export PATH="$WORK/venv/bin:$CUDA_HOME/bin:$PATH"
export CC=gcc CXX=g++ FORCE_CUDA=1 TORCH_CUDA_ARCH_LIST="$ARCH_LIST" MAX_JOBS="${MAX_JOBS:-$(nproc)}"
export CPATH="$HERE/sparsehash_msvc:$WORK/sparsehash/src${CPATH:+:$CPATH}"
# setup.py compiles with -g: the debug information stays out of the shipped library
export LDFLAGS="-Wl,--strip-debug"
(cd "$WORK" && "$PY" -m pip wheel "$WORK/src" --no-deps --no-build-isolation --disable-pip-version-check -v \
    -w "$WORK/wheel-out") > "$WORK/build.log" 2>&1 || { tail -n 40 "$WORK/build.log" >&2; exit 1; }

WHEEL="$WORK/wheel-out/torchsparse-2.1.0+$LOCAL_VERSION-cp311-cp311-linux_x86_64.whl"
[ -f "$WHEEL" ] || { echo "the build did not make $(basename "$WHEEL"):" >&2; ls "$WORK/wheel-out" >&2; exit 1; }
if grep -E -q -e '-march=|-mavx|-mfma|-mbmi' "$WORK/build.log"; then
    echo "a compile command names a CPU instruction set (see $WORK/build.log)" >&2; exit 1
fi
# the kernels the extension holds must be the list asked for
"$PY" -m zipfile -e "$WHEEL" "$WORK/unpacked"
SO="$(find "$WORK/unpacked/torchsparse" -maxdepth 1 -name 'backend*.so')"
SM="$(cuobjdump --list-elf "$SO" | sed -n 's/.*\.sm_\([0-9]*\)\..*/\1/p' | sort -n -u | tr '\n' ' ' | sed 's/ $//')"
[ "$SM" = "$SM_EXPECTED" ] || { echo "the extension holds kernels for sm_ $SM, not $SM_EXPECTED" >&2; exit 1; }
ls "$WORK/unpacked"/*.dist-info/licenses/LICENSE-sparsehash > /dev/null

cp "$WHEEL" "$OUT/"
echo "built in $(( $(date +%s) - START )) s; kernels sm_ $SM; PTX: $(cuobjdump --list-ptx "$SO" | sed -n 's/.*\.sm_\([0-9]*\)\..*/\1/p' | sort -n -u | tr '\n' ' ')"
ls -l "$OUT/$(basename "$WHEEL")"
sha256sum "$OUT/$(basename "$WHEEL")"
