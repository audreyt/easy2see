#!/usr/bin/env bash
# Build libsotto.so and libnano_asr.so for arm64-v8a deterministically from
# the pinned sources fetched by fetch-native.sh.
#
# Usage: build-native.sh <work-dir> <stage-dir> <build-root>
#   <work-dir>   output of fetch-native.sh (llama/, transcribe.cpp/)
#   <stage-dir>  Gradle staging tree; libraries land in jniLibs/arm64-v8a/
#   <build-root> scratch dir for copies and build trees (outside any repo)
#
# Determinism controls (see notes/13 or the release notepad for evidence):
# git-less source copies pin the embedded commit stamps to "unknown";
# -ffile-prefix-map rewrites __FILE__ paths in .rodata; GGML_NATIVE/CCACHE/LTO
# off; pinned NDK llvm-ar; SOURCE_DATE_EPOCH exported; libraries stripped.
set -euo pipefail

WORK_DIR="${1:?usage: build-native.sh <work-dir> <stage-dir> <build-root>}"
STAGE_DIR="${2:?usage: build-native.sh <work-dir> <stage-dir> <build-root>}"
BUILD_ROOT="${3:?usage: build-native.sh <work-dir> <stage-dir> <build-root>}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WRAPPER_ROOT="$SCRIPT_DIR/../../modules/bluetooth-sdk/android/src/main/cpp"

LLAMA_SHA="5ecbe1ac17ec0484c5b44af0bd580cdc9c428ed4"

ANDROID_SDK_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
NDK="${ANDROID_NDK_HOME:-$ANDROID_SDK_HOME/ndk/27.1.12297006}"
TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake"
case "$(uname -s)" in
  Darwin) NDK_HOST="darwin-x86_64" ;;
  Linux) NDK_HOST="linux-x86_64" ;;
  *) echo "unsupported build host: $(uname -s)" >&2; exit 1 ;;
esac
LLVM_AR="$NDK/toolchains/llvm/prebuilt/$NDK_HOST/bin/llvm-ar"
LLVM_RANLIB="$NDK/toolchains/llvm/prebuilt/$NDK_HOST/bin/llvm-ranlib"
LLVM_STRIP="$NDK/toolchains/llvm/prebuilt/$NDK_HOST/bin/llvm-strip"
for tool in "$TOOLCHAIN_FILE" "$LLVM_AR" "$LLVM_RANLIB" "$LLVM_STRIP"; do
  if [ ! -e "$tool" ]; then echo "missing NDK tool: $tool" >&2; exit 1; fi
done

SRC_LLAMA="$BUILD_ROOT/src/llama"
SRC_TRANS="$BUILD_ROOT/src/transcribe.cpp"
mkdir -p "$SRC_LLAMA" "$SRC_TRANS" "$STAGE_DIR/jniLibs/arm64-v8a"
# Git-less copies: an enclosing .git would stamp its HEAD into the binaries
# (and a dirty index would add a nondeterministic "-dirty" suffix).
rsync -a --exclude=.git --delete "$WORK_DIR/llama/" "$SRC_LLAMA/"
rsync -a --exclude=.git --delete "$WORK_DIR/transcribe.cpp/" "$SRC_TRANS/"

export TZ=UTC LC_ALL=C ZERO_AR_DATE=1
if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
  SOURCE_DATE_EPOCH="$(git -C "$WORK_DIR/llama" log -1 --format=%ct "$LLAMA_SHA" 2>/dev/null || echo 0)"
fi
export SOURCE_DATE_EPOCH
export CFLAGS="-Wno-builtin-macro-redefined -D__DATE__='\"Jan  1 1970\"' -D__TIME__='\"00:00:00\"'"
export CXXFLAGS="$CFLAGS"

COMMON_FLAGS="-ffile-prefix-map=$SRC_LLAMA=. -ffile-prefix-map=$SRC_TRANS=. -ffile-prefix-map=$BUILD_ROOT=. -ffile-prefix-map=$WRAPPER_ROOT=."
COMMON_FLAGS="$COMMON_FLAGS -fmacro-prefix-map=$SRC_LLAMA=. -fmacro-prefix-map=$SRC_TRANS=. -fmacro-prefix-map=$BUILD_ROOT=."
COMMON_FLAGS="$COMMON_FLAGS -fdebug-prefix-map=$SRC_LLAMA=. -fdebug-prefix-map=$SRC_TRANS=. -fdebug-prefix-map=$BUILD_ROOT=."
COMMON_FLAGS="$COMMON_FLAGS -gno-record-gcc-switches -fno-ident"

JOBS="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}"

build_one() { # <name> <wrapper-subdir> <extra cmake args...>
  local name="$1" subdir="$2"
  shift 2
  local build_dir="$BUILD_ROOT/build-$name"
  local out_dir="$BUILD_ROOT/out-$name"
  mkdir -p "$out_dir"
  cmake -S "$WRAPPER_ROOT/$subdir" -B "$build_dir" -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN_FILE" \
    -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-28 \
    -DANDROID_STL=c++_static -DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS="$COMMON_FLAGS" -DCMAKE_CXX_FLAGS="$COMMON_FLAGS" \
    -DCMAKE_AR="$LLVM_AR" -DCMAKE_RANLIB="$LLVM_RANLIB" \
    -DCMAKE_INSTALL_PREFIX=/fixed/prefix \
    -DGGML_NATIVE=OFF -DGGML_CCACHE=OFF -DGGML_LTO=OFF \
    -DCMAKE_LIBRARY_OUTPUT_DIRECTORY="$out_dir" \
    "$@"
  cmake --build "$build_dir" -j "$JOBS"
}

build_one sotto sotto \
  -DLLAMA_DIR="$SRC_LLAMA" -DLLAMA_BUILD_UI=OFF -DLLAMA_LLGUIDANCE=OFF
build_one nano transcribe \
  -DTRANSCRIBE_DIR="$SRC_TRANS"

cp "$BUILD_ROOT/out-sotto/libsotto.so" "$STAGE_DIR/jniLibs/arm64-v8a/libsotto.so"
cp "$BUILD_ROOT/out-nano/libnano_asr.so" "$STAGE_DIR/jniLibs/arm64-v8a/libnano_asr.so"
"$LLVM_STRIP" --strip-all --remove-section=.comment \
  "$STAGE_DIR/jniLibs/arm64-v8a/libsotto.so" \
  "$STAGE_DIR/jniLibs/arm64-v8a/libnano_asr.so"

echo "BUILT libraries:"
shasum -a 256 "$STAGE_DIR/jniLibs/arm64-v8a/libsotto.so" \
  "$STAGE_DIR/jniLibs/arm64-v8a/libnano_asr.so"
ls -l "$STAGE_DIR/jniLibs/arm64-v8a/"
