#!/bin/bash
# nvdiffrast 0.4.0+spellcast3d.1 as a Linux wheel (cp311, x86_64) for torch 2.8.0+cu128: the source and the one
# change of the Windows wheel (build_nvdiffrast_win.py: the files of NVlabs' tag v0.4.0 from the fork's pinned
# commit, the version in pyproject.toml), CUDA kernels for sm_61..sm_90 + PTX, host code for any x86-64 CPU.
#
#   CUDA_HOME=/usr/local/cuda-12.8 PYTHON=/workspace/venv/bin/python \
#       bash build_nvdiffrast_linux.sh <output folder> [work folder, default ./nvdiffrast-build]
#
# Needs gcc / g++, git, the CUDA 12.8 toolkit at $CUDA_HOME and a venv with torch 2.8.0+cu128, setuptools, wheel and
# ninja (PYTHON: its interpreter, default `python`). The work folder takes the clone, the
# build tree and build.log; MAX_JOBS (default 8) is the number of compiles at a time.
set -euo pipefail

REPO=https://github.com/IgorAherne/nvdiffrast.git       # branch updates-1
REV=933724c7d81c58f0231cb5d5e8bc70024ac01b29
# The commit's paths the build reads, each the same git object as at NVlabs/nvdiffrast v0.4.0 (253ac4f); the rest
# of the commit is old build outputs (~600 MB), which a blob-less sparse checkout never fetches.
EXPORT="/csrc/ /nvdiffrast/ /setup.py /pyproject.toml /LICENSE.txt /README.md /MANIFEST.in"
SOURCE_VERSION=0.4.0
VERSION=0.4.0+spellcast3d.1
WHEEL=nvdiffrast-$VERSION-cp311-cp311-linux_x86_64.whl
ARCH_LIST="6.1;7.0;7.5;8.0;8.6;8.9;9.0+PTX"             # the Windows wheel's

OUT=$(mkdir -p "${1:?usage: $0 <output folder> [work folder]}" && cd "$1" && pwd)
PYTHON=${PYTHON:-python}
WORK=${2:-${WORK:-$PWD/nvdiffrast-build}}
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

mkdir -p "$WORK"
if [ ! -d "$WORK/src/.git" ]; then
    git clone -q --filter=blob:none --no-checkout "$REPO" "$WORK/src"
    # shellcheck disable=SC2086
    git -C "$WORK/src" sparse-checkout set --no-cone $EXPORT
fi
git -C "$WORK/src" cat-file -e "$REV^{commit}" 2>/dev/null || git -C "$WORK/src" fetch -q --filter=blob:none origin "$REV"
git -C "$WORK/src" checkout -q -f "$REV"
rm -rf "$WORK/src/build" "$WORK/wheel"
# the one source change: a local version, so that pip replaces an installed 0.4.0
sed -i "s/^version = \"$SOURCE_VERSION\"\$/version = \"$VERSION\"/" "$WORK/src/pyproject.toml"
grep -q "^version = \"$VERSION\"\$" "$WORK/src/pyproject.toml" || { echo "pyproject.toml has no version line" >&2; exit 1; }

echo "building $WHEEL (log: $WORK/build.log)"
(cd "$WORK/src" && "$PYTHON" -m pip wheel . --no-deps --no-build-isolation --disable-pip-version-check -v \
    -w "$WORK/wheel") > "$WORK/build.log" 2>&1 || { tail -n 40 "$WORK/build.log"; exit 1; }
[ -f "$WORK/wheel/$WHEEL" ] || { echo "expected $WHEEL, got: $(ls "$WORK/wheel")" >&2; exit 1; }
if grep -E -q -e '-m(arch|tune|avx|fma|bmi)' "$WORK/build.log"; then
    echo "a compile command names a CPU flag (see $WORK/build.log)" >&2; exit 1
fi

# what was built: the licence, and the SASS and PTX architectures of the extension
rm -rf "$WORK/check" && "$PYTHON" -m zipfile -e "$WORK/wheel/$WHEEL" "$WORK/check"
find "$WORK/check" -path '*.dist-info/*' -name LICENSE.txt | grep -q . || { echo "$WHEEL has no LICENSE.txt" >&2; exit 1; }
find "$WORK/check" -name '*.so' | sort | while read -r so; do
    echo "${so#"$WORK/check/"}: SASS $(cuobjdump --list-elf "$so" 2>/dev/null | grep -o 'sm_[0-9a-z]*' | sort -uV | tr '\n' ' ')" \
         "| PTX $(cuobjdump --list-ptx "$so" 2>/dev/null | grep -o 'sm_[0-9a-z]*' | sort -uV | tr '\n' ' ')"
done
mv "$WORK/wheel/$WHEEL" "$OUT/"
echo "$OUT/$WHEEL  sha256 $(sha256sum "$OUT/$WHEEL" | cut -d' ' -f1)  built in $SECONDS s"
