#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT="$ROOT_DIR/GostreamController/GostreamController.xcodeproj"
SCHEME="GostreamController"
BUILD_DIR="$ROOT_DIR/build"
ARCHIVE_PATH="$BUILD_DIR/GostreamController.xcarchive"
DIST_DIR="$ROOT_DIR/dist"
PAYLOAD_DIR="$BUILD_DIR/Payload"
IPA_PATH="$DIST_DIR/GostreamController.ipa"

echo "==> 清理舊建置目錄..."
rm -rf "$BUILD_DIR" "$DIST_DIR"
mkdir -p "$BUILD_DIR" "$DIST_DIR"

echo "==> 建置並封存 iOS arm64 Archive..."
EXTRA_ARGS=()
if [ -n "${MARKETING_VERSION:-}" ]; then
  echo "    套用版本號 MARKETING_VERSION=${MARKETING_VERSION}"
  EXTRA_ARGS+=("MARKETING_VERSION=${MARKETING_VERSION}")
fi

xcodebuild archive \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath "$ARCHIVE_PATH" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  "${EXTRA_ARGS[@]}"

APP_PATH="$ARCHIVE_PATH/Products/Applications/GostreamController.app"
if [ ! -d "$APP_PATH" ]; then
  echo "錯誤：找不到 $APP_PATH" >&2
  exit 1
fi

echo "==> 封裝成 SideStore 可用的 .ipa..."
mkdir -p "$PAYLOAD_DIR"
cp -R "$APP_PATH" "$PAYLOAD_DIR/"
(cd "$BUILD_DIR" && zip -qry "$IPA_PATH" Payload)

echo ""
echo "打包完成：$IPA_PATH"
echo "請將此 .ipa 透過 AirDrop 傳到 iPad，並在 SideStore 點「+」安裝。"
