#!/bin/bash
# sageattention 2.2.0+cu128torch2.8.0.post9 as a Linux wheel (cp39-abi3, x86_64) for torch 2.8.0+cu128: the fork's
# commit the Windows wheel is built from, with its extensions for sm_61 (Pascal), sm_75 (Turing), sm_80 / 86 / 89
# (+ PTX of sm_89 for the cards after), sm_89 / sm_120a (fp8), sm_90a, and the fused quantisers (sm_75 and up).
#
#   CUDA_HOME=/usr/local/cuda-12.8 PYTHON=/workspace/venv/bin/python \
#       bash build_sageattention_linux.sh <output folder> [work folder, default ./sageattention-build]
#
# Needs gcc / g++, git, the CUDA 12.8 toolkit at $CUDA_HOME and a venv with torch 2.8.0+cu128, setuptools, wheel,
# ninja and packaging (PYTHON: its interpreter, default `python`). The work folder takes the clone, the build tree
# and build.log; MAX_JOBS (default 8) is the number of compiles at a time.
set -euo pipefail

REPO=https://github.com/IgorAherne/SageAttention.git
REV=954bf705edaf7321b9ae9bb7815e648b4c102fa4
SUFFIX=+cu128torch2.8.0.post9
WHEEL=sageattention-2.2.0$SUFFIX-cp39-abi3-linux_x86_64.whl
# the Windows wheel's list; setup.py gives each extension its own architectures of it (_fused needs sm_70, so 7.5
# must be listed beside 6.1)
ARCH_LIST="6.1;7.5;8.0;8.6;8.9;9.0;12.0"

OUT=$(mkdir -p "${1:?usage: $0 <output folder> [work folder]}" && cd "$1" && pwd)
PYTHON=${PYTHON:-python}
WORK=${2:-${WORK:-$PWD/sageattention-build}}
mkdir -p "$WORK" && WORK=$(cd "$WORK" && pwd)
: "${CUDA_HOME:?set CUDA_HOME to the CUDA 12.8 toolkit}"
"$PYTHON" -c "import sys, torch, packaging; sys.exit(torch.__version__ != '2.8.0+cu128')" ||
    { echo "$PYTHON has no torch 2.8.0+cu128 (or no packaging)" >&2; exit 1; }

export CUDA_HOME PATH="$CUDA_HOME/bin:$PATH"
export FORCE_CUDA=1 MAX_JOBS="${MAX_JOBS:-8}" TORCH_CUDA_ARCH_LIST="$ARCH_LIST"
export SAGEATTENTION_WHEEL_VERSION_SUFFIX="$SUFFIX"
export SAGEATTENTION_SM80_PTX=1     # PTX of _qattn_sm80's newest target, for the cards after it
export NVCC_THREADS=1 EXT_PARALLEL=1 # one extension and one architecture at a time: MAX_JOBS stays the number of compiles
# _qattn_sm90 links -lcuda: the toolkit's stub of the driver's library stands in at link time
export LIBRARY_PATH="$CUDA_HOME/lib64/stubs${LIBRARY_PATH:+:$LIBRARY_PATH}"
# The host compiler and its flags are named here, not taken from the Python's own build (a standalone CPython names
# clang and its flags). No -march: the host code must run on a CPU with AVX but without AVX2.
export CC=gcc CXX=g++ CFLAGS="-pthread -O3 -DNDEBUG -fwrapv"
export LDSHARED="gcc -pthread -shared" LDCXXSHARED="g++ -pthread -shared"
export LDFLAGS="-Wl,--strip-debug"  # setup.py compiles the host code with -g: the wheel carries no debug sections
unset CXXFLAGS CPPFLAGS NVCC_PREPEND_FLAGS NVCC_APPEND_FLAGS

mkdir -p "$WORK"
[ -d "$WORK/src/.git" ] || git clone -q "$REPO" "$WORK/src"
git -C "$WORK/src" cat-file -e "$REV^{commit}" 2>/dev/null || git -C "$WORK/src" fetch -q origin "$REV"
git -C "$WORK/src" checkout -q -f "$REV"
rm -rf "$WORK/src/build" "$WORK/wheel"

echo "building $WHEEL (log: $WORK/build.log)"
(cd "$WORK/src" && "$PYTHON" -m pip wheel . --no-deps --no-build-isolation --disable-pip-version-check -v \
    -w "$WORK/wheel") > "$WORK/build.log" 2>&1 || { tail -n 40 "$WORK/build.log"; exit 1; }
[ -f "$WORK/wheel/$WHEEL" ] || { echo "expected $WHEEL, got: $(ls "$WORK/wheel")" >&2; exit 1; }
if grep -E -q -e '-m(arch|tune|avx|fma|bmi)' "$WORK/build.log"; then
    echo "a compile command names a CPU flag (see $WORK/build.log)" >&2; exit 1
fi

# what was built: the SASS and PTX architectures of each extension
rm -rf "$WORK/check" && "$PYTHON" -m zipfile -e "$WORK/wheel/$WHEEL" "$WORK/check"
find "$WORK/check" -name '*.so' | sort | while read -r so; do
    echo "${so#"$WORK/check/"}: SASS $(cuobjdump --list-elf "$so" 2>/dev/null | grep -o 'sm_[0-9a-z]*' | sort -uV | tr '\n' ' ')" \
         "| PTX $(cuobjdump --list-ptx "$so" 2>/dev/null | grep -o 'sm_[0-9a-z]*' | sort -uV | tr '\n' ' ')"
done
mv "$WORK/wheel/$WHEEL" "$OUT/"
echo "$OUT/$WHEEL  sha256 $(sha256sum "$OUT/$WHEEL" | cut -d' ' -f1)  built in $SECONDS s"
