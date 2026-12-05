#!/bin/bash
# o_voxel 0.0.1 as a Linux wheel (cp311, x86_64) for torch 2.8.0+cu128: the folder o-voxel of the TRELLIS.2 fork at
# the commit the Windows wheel was built from, CUDA kernels for sm_61..sm_120 + PTX, host code for any x86-64 CPU.
#
#   CUDA_HOME=/usr/local/cuda-12.8 PYTHON=/workspace/venv/bin/python \
#       bash build_o_voxel_linux.sh <output folder> [work folder, default ./o_voxel-build]
#
# Needs gcc / g++, git, the CUDA 12.8 toolkit at $CUDA_HOME and a venv with torch 2.8.0+cu128, setuptools, wheel and
# ninja (PYTHON: its interpreter, default `python`). The work folder takes the clone, the
# build tree and build.log; MAX_JOBS (default 8) is the number of compiles at a time.
#
# One build-time edit of setup.py: it names its own -gencode list (sm_61, 75, 86, 89, 90 + PTX of 90, what the
# Windows wheel holds) and overwrites TORCH_CUDA_ARCH_LIST; both lines are removed, so that ARCH_LIST below decides
# and the cards after sm_90 get their own code instead of a compile of the PTX at first use. ARCH_LIST=source keeps
# setup.py as it is.
set -euo pipefail

REPO=https://github.com/IgorAherne/TRELLIS.2-stableprojectorz.git
REV=ac2616fe85d2fe93abf51dfb1e1283a20be92b96
FOLDER=o-voxel                                          # eigen is the repository's submodule inside it
WHEEL=o_voxel-0.0.1-cp311-cp311-linux_x86_64.whl
ARCH_LIST=${ARCH_LIST:-"6.1;7.0;7.5;8.0;8.6;8.9;9.0;10.0;12.0+PTX"}

OUT=$(mkdir -p "${1:?usage: $0 <output folder> [work folder]}" && cd "$1" && pwd)
PYTHON=${PYTHON:-python}
WORK=${2:-${WORK:-$PWD/o_voxel-build}}
mkdir -p "$WORK" && WORK=$(cd "$WORK" && pwd)
: "${CUDA_HOME:?set CUDA_HOME to the CUDA 12.8 toolkit}"
"$PYTHON" -c "import sys, torch; sys.exit(torch.__version__ != '2.8.0+cu128')" ||
    { echo "$PYTHON has no torch 2.8.0+cu128" >&2; exit 1; }

export CUDA_HOME PATH="$CUDA_HOME/bin:$PATH"
export FORCE_CUDA=1 MAX_JOBS="${MAX_JOBS:-8}"
# The host compiler and its flags are named here, not taken from the Python's own build (a standalone CPython names
# clang and its flags). No -march: the host code must run on a CPU with AVX but without AVX2.
export CC=gcc CXX=g++ CFLAGS="-pthread -O3 -DNDEBUG -fwrapv"
export LDSHARED="gcc -pthread -shared" LDCXXSHARED="g++ -pthread -shared"
unset CXXFLAGS CPPFLAGS LDFLAGS NVCC_PREPEND_FLAGS NVCC_APPEND_FLAGS

mkdir -p "$WORK"
if [ ! -d "$WORK/src/.git" ]; then      # one folder of a big tree: no file contents but that folder's
    git clone -q --filter=blob:none --no-checkout "$REPO" "$WORK/src"
    git -C "$WORK/src" sparse-checkout set "$FOLDER"
fi
git -C "$WORK/src" cat-file -e "$REV^{commit}" 2>/dev/null || git -C "$WORK/src" fetch -q --filter=blob:none origin "$REV"
git -C "$WORK/src" checkout -q -f "$REV"
git -C "$WORK/src" submodule update -q --init --recursive
SRC="$WORK/src/$FOLDER"
rm -rf "$SRC/build" "$WORK/wheel"
if [ "$ARCH_LIST" != source ]; then
    export TORCH_CUDA_ARCH_LIST="$ARCH_LIST"
    sed -i -e '/^nvcc_flags\.extend(arch_flags)$/d' -e "/^os\.environ\['TORCH_CUDA_ARCH_LIST'\] = /d" "$SRC/setup.py"
    if grep -q -e 'nvcc_flags\.extend(arch_flags)' -e "^os\.environ\['TORCH_CUDA_ARCH_LIST'\]" "$SRC/setup.py"; then
        echo "setup.py still names its own architectures" >&2; exit 1
    fi
fi

echo "building $WHEEL (log: $WORK/build.log)"
(cd "$SRC" && "$PYTHON" -m pip wheel . --no-deps --no-build-isolation --disable-pip-version-check -v \
    -w "$WORK/wheel") > "$WORK/build.log" 2>&1 || { tail -n 40 "$WORK/build.log"; exit 1; }
[ -f "$WORK/wheel/$WHEEL" ] || { echo "expected $WHEEL, got: $(ls "$WORK/wheel")" >&2; exit 1; }
if grep -E -q -e '-m(arch|tune|avx|fma|bmi)' "$WORK/build.log"; then
    echo "a compile command names a CPU flag (see $WORK/build.log)" >&2; exit 1
fi

# what was built: the SASS and PTX architectures of the extension
rm -rf "$WORK/check" && "$PYTHON" -m zipfile -e "$WORK/wheel/$WHEEL" "$WORK/check"
find "$WORK/check" -name '*.so' | sort | while read -r so; do
    echo "${so#"$WORK/check/"}: SASS $(cuobjdump --list-elf "$so" 2>/dev/null | grep -o 'sm_[0-9a-z]*' | sort -uV | tr '\n' ' ')" \
         "| PTX $(cuobjdump --list-ptx "$so" 2>/dev/null | grep -o 'sm_[0-9a-z]*' | sort -uV | tr '\n' ' ')"
done
mv "$WORK/wheel/$WHEEL" "$OUT/"
echo "$OUT/$WHEEL  sha256 $(sha256sum "$OUT/$WHEEL" | cut -d' ' -f1)  built in $SECONDS s"
