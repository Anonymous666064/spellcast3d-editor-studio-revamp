#!/bin/bash
# flex_gemm 0.0.1 as a Linux wheel (cp311, x86_64) for torch 2.8.0+cu128: JeffreyXiang/FlexGEMM at the commit the
# Windows wheel's Python files come from, CUDA kernels for sm_61..sm_120 + PTX, host code for any x86-64 CPU. The
# wheel holds flex_gemm/kernels/triton (the Triton kernels Pixal3D's sparse convolution calls).
#
#   CUDA_HOME=/usr/local/cuda-12.8 PYTHON=/workspace/venv/bin/python \
#       bash build_flex_gemm_linux.sh <output folder> [work folder, default ./flex_gemm-build]
#
# Needs gcc / g++, git, the CUDA 12.8 toolkit at $CUDA_HOME and a venv with torch 2.8.0+cu128, setuptools, wheel and
# ninja (PYTHON: its interpreter, default `python`). The work folder takes the clone, the
# build tree and build.log; MAX_JOBS (default 8) is the number of compiles at a time.
set -euo pipefail

REPO=https://github.com/JeffreyXiang/FlexGEMM.git
REV=6f4147d7a22017f491167d2b6b37ce673566e8ee
WHEEL=flex_gemm-0.0.1-cp311-cp311-linux_x86_64.whl
ARCH_LIST="6.1;7.0;7.5;8.0;8.6;8.9;9.0;10.0;12.0+PTX"

OUT=$(mkdir -p "${1:?usage: $0 <output folder> [work folder]}" && cd "$1" && pwd)
PYTHON=${PYTHON:-python}
WORK=${2:-${WORK:-$PWD/flex_gemm-build}}
mkdir -p "$WORK" && WORK=$(cd "$WORK" && pwd)
: "${CUDA_HOME:?set CUDA_HOME to the CUDA 12.8 toolkit}"
"$PYTHON" -c "import sys, torch; sys.exit(torch.__version__ != '2.8.0+cu128')" ||
    { echo "$PYTHON has no torch 2.8.0+cu128" >&2; exit 1; }

export CUDA_HOME PATH="$CUDA_HOME/bin:$PATH"
export FORCE_CUDA=1 MAX_JOBS="${MAX_JOBS:-8}" TORCH_CUDA_ARCH_LIST="$ARCH_LIST"
# The host compiler and its flags are named here, not taken from the Python's own build (a standalone CPython names
# clang and its flags). No -march: the host code must run on a CPU with AVX but without AVX2.
export CC=gcc CXX=g++ CFLAGS="-pthread -O3 -DNDEBUG -fwrapv"
export LDSHARED="gcc -pthread -shared" LDCXXSHARED="g++ -pthread -shared"
unset CXXFLAGS CPPFLAGS LDFLAGS NVCC_PREPEND_FLAGS NVCC_APPEND_FLAGS

mkdir -p "$WORK/home"
[ -d "$WORK/src/.git" ] || git clone -q "$REPO" "$WORK/src"
git -C "$WORK/src" checkout -q -f "$REV"
rm -rf "$WORK/src/build" "$WORK/wheel"

echo "building $WHEEL (log: $WORK/build.log)"
# HOME: FlexGEMM's setup.py copies its autotune_cache.json into ~/.flex_gemm whenever it runs
(cd "$WORK/src" && HOME="$WORK/home" "$PYTHON" -m pip wheel . --no-deps --no-build-isolation \
    --disable-pip-version-check -v -w "$WORK/wheel") > "$WORK/build.log" 2>&1 || { tail -n 40 "$WORK/build.log"; exit 1; }
[ -f "$WORK/wheel/$WHEEL" ] || { echo "expected $WHEEL, got: $(ls "$WORK/wheel")" >&2; exit 1; }
if grep -E -q -e '-m(arch|tune|avx|fma|bmi)' "$WORK/build.log"; then
    echo "a compile command names a CPU flag (see $WORK/build.log)" >&2; exit 1
fi

# what was built: the Triton kernels, and the SASS and PTX architectures of the extension
rm -rf "$WORK/check" && "$PYTHON" -m zipfile -e "$WORK/wheel/$WHEEL" "$WORK/check"
[ -f "$WORK/check/flex_gemm/kernels/triton/spconv/__init__.py" ] ||
    { echo "$WHEEL has no flex_gemm/kernels/triton" >&2; exit 1; }
find "$WORK/check" -name '*.so' | sort | while read -r so; do
    echo "${so#"$WORK/check/"}: SASS $(cuobjdump --list-elf "$so" 2>/dev/null | grep -o 'sm_[0-9a-z]*' | sort -uV | tr '\n' ' ')" \
         "| PTX $(cuobjdump --list-ptx "$so" 2>/dev/null | grep -o 'sm_[0-9a-z]*' | sort -uV | tr '\n' ' ')"
done
mv "$WORK/wheel/$WHEEL" "$OUT/"
echo "$OUT/$WHEEL  sha256 $(sha256sum "$OUT/$WHEEL" | cut -d' ' -f1)  built in $SECONDS s"
