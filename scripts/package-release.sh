#!/usr/bin/env bash
#
# 打一个可发布的 arm64 Release 包：
#   dist/HDRViewer-for-Mac-<version>-macos15-arm64.zip
#
# 用法：
#   ./scripts/package-release.sh              # 版本取 project.yml 的 MARKETING_VERSION
#   VERSION=0.2 ./scripts/package-release.sh  # 覆盖版本号
#   OUT=/tmp/dist ./scripts/package-release.sh
#
# 包里包含：HDRViewer for Mac.app（ad-hoc 签名）、LICENSE、NOTICE、THIRD_PARTY_NOTICES.md、Licenses/。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED="${DERIVED:-$ROOT/build-release}"
OUT="${OUT:-$ROOT/dist}"
VENDOR_LIB="$ROOT/vendor/macos-15-arm64/lib"
VCPKG_SHARE="$ROOT/vendor/vcpkg_installed/arm64-osx-min15/share"

VERSION="${VERSION:-$(awk -F': *' '/^[[:space:]]*MARKETING_VERSION:/ {print $2; exit}' "$ROOT/project.yml" | tr -d '"')}"
VERSION="${VERSION:-0.0}"
ZIP_NAME="HDRViewer-for-Mac-${VERSION}-macos15-arm64.zip"
APP="$DERIVED/Build/Products/Release/HDRViewer.app"

info() { printf '\033[1;34m==>\033[0m %s\n' "$1"; }
fail() { printf '\033[1;31m错误:\033[0m %s\n' "$1" >&2; exit 1; }

command -v xcodebuild >/dev/null 2>&1 || fail "找不到 xcodebuild，请安装 Xcode"
[ -d "$VENDOR_LIB" ] || fail "缺少 vendor 依赖，先运行 ./scripts/build-deps.sh"

BUILD_COMMIT="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || true)"
[ -n "$BUILD_COMMIT" ] || BUILD_COMMIT="unknown"
if [ "$BUILD_COMMIT" != "unknown" ] && \
   [ -n "$(git -C "$ROOT" status --porcelain 2>/dev/null)" ]; then
  BUILD_COMMIT="${BUILD_COMMIT}-dirty"
fi
BUILD_TIME="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"

info "构建 Release (arm64, ${DERIVED})"
xcodebuild \
  -project "$ROOT/HDRViewer.xcodeproj" \
  -scheme HDRViewer \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO \
  BUILD_COMMIT="$BUILD_COMMIT" \
  BUILD_TIME="$BUILD_TIME" \
  build > "$DERIVED/build.log" 2>&1 || {
    tail -30 "$DERIVED/build.log" >&2
    fail "构建失败，完整日志见 $DERIVED/build.log"
  }

[ -d "$APP" ] || fail "构建产物不存在：$APP"

info "校验架构"
check_arch() {
  local archs
  archs="$(lipo -archs "$1" 2>/dev/null || true)"
  case " $archs " in
    *" arm64 "*) ;;
    *) fail "$(basename "$1") 不含 arm64 切片：${archs:-未知}" ;;
  esac
  case " $archs " in
    *" x86_64 "*) printf '    提示：%s 含 x86_64，仍按 arm64 标注\n' "$(basename "$1")" ;;
  esac
}
check_arch "$APP/Contents/MacOS/HDRViewer"
for dylib in "$APP/Contents/Frameworks"/*.dylib; do
  [ -f "$dylib" ] || continue
  check_arch "$dylib"
done

info "校验签名（ad-hoc）"
codesign --verify --deep --strict "$APP" || fail "签名校验失败"
codesign --display --verbose=2 "$APP" 2>&1 | awk -F= '/^Signature|^Identifier|^Format/ {print "    " $0}'

if ! spctl --assess --type execute --verbose=2 "$APP" >/dev/null 2>&1; then
  printf '    说明：未公证，Gatekeeper 首次打开会拦截（README 有放行步骤）\n'
fi

info "收集第三方许可"
STAGE="$(mktemp -d)/stage"
mkdir -p "$STAGE/Licenses"
APP_BUNDLE_NAME="HDRViewer for Mac"
ditto "$APP" "$STAGE/$APP_BUNDLE_NAME.app"

for package in libjxl brotli highway lcms libjpeg-turbo; do
  source_file="$VCPKG_SHARE/$package/copyright"
  if [ -f "$source_file" ]; then
    cp "$source_file" "$STAGE/Licenses/$package.txt"
  else
    printf '    警告：缺少 %s 的许可文件\n' "$package"
  fi
done

for license in LICENSE LICENSE-APACHE LICENSE-MIT; do
  [ -f "$ROOT/vendor/src/libultrahdr/$license" ] || continue
  cp "$ROOT/vendor/src/libultrahdr/$license" "$STAGE/Licenses/libultrahdr-$license.txt"
done

cp "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGE/THIRD_PARTY_NOTICES.md"
cp "$ROOT/GMNet-LICENSE.txt" "$STAGE/Licenses/GMNet-LICENSE.txt"
# Apache-2.0 要求随分发附带 LICENSE 与 NOTICE
cp "$ROOT/LICENSE" "$STAGE/LICENSE"
cp "$ROOT/NOTICE" "$STAGE/NOTICE"
# Apache-2.0 要求随分发附带 LICENSE 与 NOTICE
cp "$ROOT/LICENSE" "$STAGE/LICENSE"
cp "$ROOT/NOTICE" "$STAGE/NOTICE"

info "打包"
mkdir -p "$OUT"
rm -f "$OUT/$ZIP_NAME"
# 不带 --keepParent：压缩包根目录直接是 HDRViewer for Mac.app、LICENSE、NOTICE、Licenses、THIRD_PARTY_NOTICES.md
ditto -c -k "$STAGE" "$OUT/$ZIP_NAME"

SIZE="$(du -h "$OUT/$ZIP_NAME" | awk '{print $1}')"
SHA="$(shasum -a 256 "$OUT/$ZIP_NAME" | awk '{print $1}')"

info "完成"
printf '    文件：%s\n' "$OUT/$ZIP_NAME"
printf '    体积：%s\n' "$SIZE"
printf '    SHA256：%s\n' "$SHA"
printf '\n    发布前建议：解压后双击运行一次，确认首次打开与各格式解码正常。\n'
