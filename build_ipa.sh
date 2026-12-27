#!/bin/bash
# PackageHub -> unsigned IPA (for TrollStore)
# 用法：  bash build_ipa.sh
#         RUN_TESTS=1 bash build_ipa.sh   # 先跑 iOS Simulator 单元测试再打包
# 要求：  macOS + 完整 Xcode（只有 Command Line Tools 不够，xcodebuild 和 iOS SDK 都在 Xcode.app 里）
#         安装 Xcode 后如仍报错： sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
set -euo pipefail

cd "$(dirname "$0")"
PROJECT="PackageHub.xcodeproj"
TARGET="PackageHub"
BUILD_DIR="$PWD/build"
OUT_DIR="$PWD/dist"
APP_PATH="$BUILD_DIR/Release-iphoneos/$TARGET.app"
IPA_PATH="$OUT_DIR/$TARGET.ipa"

echo "==> 环境诊断"
sw_vers || true
echo "xcode-select: $(xcode-select -p 2>&1 || true)"
ls /Applications 2>/dev/null | grep -i xcode || true

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "错误：找不到 xcodebuild。只有 CLT（Command Line Tools）不够，需要安装完整 Xcode。"
  exit 1
fi

echo "==> 检查 xcodebuild"
set +e
VER="$(xcodebuild -version 2>&1)"
RC=$?
set -e
echo "$VER"
echo "xcodebuild -version exit=$RC"
case "$VER" in
  *Xcode*) : ;;
  *)
    echo "错误：当前 developer directory 不是完整 Xcode（多半只装了 Command Line Tools）。"
    echo "请从 App Store 安装 Xcode，然后执行："
    echo "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
    exit 1
    ;;
esac

if [ "${RUN_TESTS:-0}" = "1" ]; then
  echo "==> 运行单元测试（iOS Simulator）"
  DEVICE_ID="$(xcrun simctl list devices available | grep -m1 -E 'iPhone (16|15|14|SE)' | sed -E 's/.*\(([0-9A-Fa-f-]{36})\).*/\1/' || true)"
  if [ -z "$DEVICE_ID" ]; then
    DEVICE_ID="$(xcrun simctl list devices available | grep -m1 -E 'iPad' | sed -E 's/.*\(([0-9A-Fa-f-]{36})\).*/\1/' || true)"
  fi
  TEST_DEST="platform=iOS Simulator,name=iPhone 16"
  if [ -n "$DEVICE_ID" ]; then
    TEST_DEST="platform=iOS Simulator,id=$DEVICE_ID"
  fi
  echo "测试设备：$TEST_DEST"
  xcodebuild test \
    -project "$PROJECT" \
    -scheme PackageHub \
    -destination "$TEST_DEST" \
    -derivedDataPath "$BUILD_DIR/TestDerivedData" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO
fi

echo "==> 清理旧产物"
rm -rf "$BUILD_DIR" "$OUT_DIR"
mkdir -p "$OUT_DIR"

echo "==> 编译 Release（arm64，不签名）"
xcodebuild \
  -project "$PROJECT" \
  -target "$TARGET" \
  -configuration Release \
  -sdk iphoneos \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  SYMROOT="$BUILD_DIR" \
  OBJROOT="$BUILD_DIR/Intermediates" \
  CONFIGURATION_BUILD_DIR="$BUILD_DIR/Release-iphoneos" \
  build

echo "==> 打包 IPA"
if [ ! -d "$APP_PATH" ]; then
  echo "错误：未找到 $APP_PATH"
  exit 1
fi

echo "==> 写入构建时间"
BUILD_TIME="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
/usr/libexec/PlistBuddy -c "Delete :PackageHubBuildTime" "$APP_PATH/Info.plist" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c "Add :PackageHubBuildTime string $BUILD_TIME" "$APP_PATH/Info.plist"
TMP_PAYLOAD="$(mktemp -d)"
mkdir -p "$TMP_PAYLOAD/Payload"
cp -R "$APP_PATH" "$TMP_PAYLOAD/Payload/"
(cd "$TMP_PAYLOAD" && zip -qry "$IPA_PATH" Payload)
rm -rf "$TMP_PAYLOAD"

echo "==> 完成：$IPA_PATH"
echo "    AirDrop / 文件 App 传到手机，点开选择 TrollStore 安装（未签名 IPA，TrollStore 会自己签名，不过期）。"