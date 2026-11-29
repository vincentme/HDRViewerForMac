#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VCPKG_ROOT="$ROOT/vendor/tools/vcpkg"
VCPKG_INSTALLED="$ROOT/vendor/vcpkg_installed/arm64-osx-min15"
PREFIX="$ROOT/vendor/macos-15-arm64"
TRIPLET="arm64-osx-min15"
OVERLAY="$ROOT/scripts/vcpkg-triplets"
LIBULTRAHDR_SRC="$ROOT/vendor/src/libultrahdr"
LIBULTRAHDR_TAG="v2.0.2"

# App 只链接 release 库，跳过 vcpkg 的 debug 构建。
export VCPKG_BUILD_TYPE=release

mkdir -p "$ROOT/vendor/tools" "$ROOT/vendor/src" "$PREFIX"

if [ ! -x "$VCPKG_ROOT/vcpkg" ]; then
  if [ ! -d "$VCPKG_ROOT/.git" ]; then
    git clone --depth 1 https://github.com/microsoft/vcpkg.git "$VCPKG_ROOT"
  fi
  "$VCPKG_ROOT/bootstrap-vcpkg.sh" -disableMetrics
fi

"$VCPKG_ROOT/vcpkg" install libjxl libjpeg-turbo \
  --triplet="$TRIPLET" \
  --overlay-triplets="$OVERLAY" \
  --x-install-root="$ROOT/vendor/vcpkg_installed" \
  --clean-after-build

if [ ! -d "$LIBULTRAHDR_SRC/.git" ]; then
  git clone --depth 1 --branch "$LIBULTRAHDR_TAG" \
    https://github.com/google/libultrahdr.git "$LIBULTRAHDR_SRC"
fi

cmake -S "$LIBULTRAHDR_SRC" -B "$ROOT/vendor/build-uhdr" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
  -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_INSTALL_NAME_DIR=@rpath \
  -DCMAKE_INSTALL_RPATH=@rpath \
  -DBUILD_SHARED_LIBS=ON \
  -DUHDR_BUILD_DEPS=OFF \
  -DUHDR_ENABLE_HEIF=OFF \
  -DUHDR_BUILD_EXAMPLES=OFF \
  -DUHDR_BUILD_TESTS=OFF \
  -DUHDR_BUILD_BENCHMARK=OFF \
  -DUHDR_BUILD_JAVA=OFF \
  -DCMAKE_PREFIX_PATH="$VCPKG_INSTALLED" \
  -DJPEG_LIBRARY="$VCPKG_INSTALLED/lib/libjpeg.dylib" \
  -DJPEG_INCLUDE_DIR="$VCPKG_INSTALLED/include"

cmake --build "$ROOT/vendor/build-uhdr" --parallel
cmake --install "$ROOT/vendor/build-uhdr"

echo
echo "== verifying minimum macOS versions =="
for f in "$PREFIX"/lib/*.dylib "$VCPKG_INSTALLED"/lib/*.dylib; do
  [ -f "$f" ] || continue
  echo "== $f"
  xcrun vtool -show-build "$f" | grep -E "minos|sdk" || true
done
