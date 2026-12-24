#!/usr/bin/env bash
# 组装 SoulNote.app：Swift 菜单栏 App + soul-note CLI + 原生 MCP helper。
#
# tools/mac-sign.mjs 的签名只保证本机可运行；分发需要开发者证书、公证与重新授权。
#
# 环境变量：
#   UNIVERSAL=1     同时构建 arm64 与 x86_64（发布包用；默认只构本机架构）
#   BUILD_NUMBER=n  覆盖 CFBundleVersion
#   SWIFT_FLAGS=""  追加给 swift build 的参数
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
PRODUCT="SoulNote"
APP="build/$PRODUCT.app"
EXE="soul-note"
CLI="soul-note-cli"

VERSION="$(sed -n 's/.*static let value = "\(.*\)".*/\1/p' Sources/SoulNoteCore/Version.swift | head -1)"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
if [ -z "$VERSION" ]; then
  echo "error: 未能从 Version.swift 读出 VERSION" >&2
  exit 1
fi

SWIFT_ARGS=(-c "$CONFIG")
if [ -n "${SWIFT_FLAGS:-}" ]; then
  # shellcheck disable=SC2206
  EXTRA_FLAGS=($SWIFT_FLAGS)
  SWIFT_ARGS+=("${EXTRA_FLAGS[@]}")
fi

if [ "${UNIVERSAL:-0}" = "1" ]; then
  echo "==> swift build ${SWIFT_ARGS[*]}（arm64 + x86_64 分架构构建）"
  swift build "${SWIFT_ARGS[@]}" --arch arm64 --scratch-path .build/arm64
  swift build "${SWIFT_ARGS[@]}" --arch x86_64 --scratch-path .build/x86_64
  ARM_BIN_DIR="$(swift build "${SWIFT_ARGS[@]}" --arch arm64 --scratch-path .build/arm64 --show-bin-path)"
  X86_BIN_DIR="$(swift build "${SWIFT_ARGS[@]}" --arch x86_64 --scratch-path .build/x86_64 --show-bin-path)"
  BIN_DIR="build/universal"
  mkdir -p "$BIN_DIR"
  for bin in "$EXE" "$CLI"; do
    lipo -create "$ARM_BIN_DIR/$bin" "$X86_BIN_DIR/$bin" -output "$BIN_DIR/$bin"
  done
else
  echo "==> swift build ${SWIFT_ARGS[*]}"
  swift build "${SWIFT_ARGS[@]}"
  BIN_DIR="$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)"
fi

echo "==> cargo build --release --locked（MCP helper）"
if [ "${UNIVERSAL:-0}" = "1" ]; then
  (cd mcp && cargo build --release --locked --target aarch64-apple-darwin)
  (cd mcp && cargo build --release --locked --target x86_64-apple-darwin)
  mkdir -p mcp/target/release
  lipo -create \
    mcp/target/aarch64-apple-darwin/release/soul-note-mcp \
    mcp/target/x86_64-apple-darwin/release/soul-note-mcp \
    -output mcp/target/release/soul-note-mcp
else
  (cd mcp && cargo build --release --locked)
fi

echo "==> assemble $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$EXE" "$APP/Contents/MacOS/$EXE"
cp "$BIN_DIR/$CLI" "$APP/Contents/MacOS/$CLI"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$APP/Contents/Info.plist"

cp "mcp/target/release/soul-note-mcp" "$APP/Contents/MacOS/soul-note-mcp"
chmod +x "$APP/Contents/MacOS/soul-note-mcp"

if [ -f LICENSE ]; then
  cp LICENSE "$APP/Contents/Resources/LICENSE"
fi

ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
cp Resources/AppIcon-16.png "$ICONSET/icon_16x16.png"
cp Resources/AppIcon-32.png "$ICONSET/icon_16x16@2x.png"
cp Resources/AppIcon-32.png "$ICONSET/icon_32x32.png"
cp Resources/AppIcon-64.png "$ICONSET/icon_32x32@2x.png"
cp Resources/AppIcon-128.png "$ICONSET/icon_128x128.png"
cp Resources/AppIcon-256.png "$ICONSET/icon_128x128@2x.png"
cp Resources/AppIcon-256.png "$ICONSET/icon_256x256.png"
cp Resources/AppIcon-512.png "$ICONSET/icon_256x256@2x.png"
cp Resources/AppIcon-512.png "$ICONSET/icon_512x512.png"
cp Resources/AppIcon-1024.png "$ICONSET/icon_512x512@2x.png"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

if [ ! -f tools/mac-sign.mjs ]; then
  echo "error: 找不到 tools/mac-sign.mjs" >&2
  exit 1
fi
node tools/mac-sign.mjs "$APP" --nested

echo "built $APP"
echo "版本 ${VERSION}，构建号 ${BUILD_NUMBER}"
echo "运行：open \"$APP\""
echo "命令行：\"$APP/Contents/MacOS/$CLI\" status"
