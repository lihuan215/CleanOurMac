#!/bin/bash
# CleanOurMac 发布脚本：归档 → 制作 DMG → Developer ID 签名 → 公证/装订 → Sparkle 2 appcast
# 用法：
#   FEED_URL="https://example.com/appcast.xml" TEAM_ID="XXXXXXXXXX" NOTARY_PROFILE="cleanourmac-notary" \
#   DOWNLOAD_URL_PREFIX="https://example.com/" ./scripts/release.sh 1.0.1 5
# 可选环境变量：
#   SIGN_IDENTITY       默认 "Developer ID Application"
#   SPARKLE_ACCOUNT     默认 "com.cleanourmac.app"（钥匙串中的 EdDSA 账号）
#   SPARKLE_KEY_FILE    私钥文件路径；设置后优先使用 --ed-key-file
#   SPARKLE_TOOLS_DIR   generate_appcast 所在目录，默认 ~/.config/cleanourmac/sparkle-tools
#   SKIP_NOTARIZE=1     跳过公证（仅本地验证打包与 appcast 用）
#   DIST_DIR            产物目录，默认 ./dist
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:-${VERSION:-}}"
BUILD="${2:-${BUILD:-}}"
# 未显式传入构建号时，从 project.yml 的 CURRENT_PROJECT_VERSION 读取，保证 Sparkle 版本号单调递增
if [[ -z "$BUILD" && -f "$ROOT/project.yml" ]]; then
    BUILD="$(sed -n 's/^[[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*"\{0,1\}\([0-9][0-9]*\)"\{0,1\}[[:space:]]*$/\1/p' "$ROOT/project.yml" | head -1)"
fi
if [[ -z "$VERSION" || -z "$BUILD" ]]; then
    echo "用法：FEED_URL=... TEAM_ID=... NOTARY_PROFILE=... ./scripts/release.sh <版本号> [构建号]" >&2
    echo "（省略构建号时使用 project.yml 中的 CURRENT_PROJECT_VERSION）" >&2
    exit 1
fi

: "${FEED_URL:?请设置 FEED_URL，例如 https://cleanourmac.example.com/appcast.xml}"
SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application}"
TEAM_ID="${TEAM_ID:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
SPARKLE_ACCOUNT="${SPARKLE_ACCOUNT:-com.cleanourmac.app}"
SPARKLE_KEY_FILE="${SPARKLE_KEY_FILE:-$HOME/.config/cleanourmac/sparkle_ed_private_key}"
SPARKLE_TOOLS_DIR="${SPARKLE_TOOLS_DIR:-$HOME/.config/cleanourmac/sparkle-tools}"
DIST_DIR="${DIST_DIR:-$ROOT/dist}"

if [[ "${SKIP_NOTARIZE:-0}" != "1" ]]; then
    [[ -n "$TEAM_ID" ]] || { echo "缺少 TEAM_ID（Developer ID 团队 ID）" >&2; exit 1; }
    [[ -n "$NOTARY_PROFILE" ]] || { echo "缺少 NOTARY_PROFILE（先用 notarytool store-credentials 保存凭据）" >&2; exit 1; }
fi

if [[ -z "${DOWNLOAD_URL_PREFIX:-}" ]]; then
    if [[ "$FEED_URL" == *"/releases/latest/download/"* ]]; then
        # GitHub Releases：当前版本用 v<版本号> 的 tag 下载地址
        FEED_BASE="${FEED_URL%%/releases/latest/download/*}"
        DOWNLOAD_URL_PREFIX="${FEED_BASE}/releases/download/v${VERSION}/"
    else
        DOWNLOAD_URL_PREFIX="${FEED_URL%/*}/"
    fi
fi

GENERATE_APPCAST="$SPARKLE_TOOLS_DIR/generate_appcast"
if [[ ! -x "$GENERATE_APPCAST" ]]; then
    echo "找不到 $GENERATE_APPCAST，请把 Sparkle 发布工具放到该目录或设置 SPARKLE_TOOLS_DIR" >&2
    exit 1
fi

WORK="$ROOT/build/release-$VERSION-$BUILD"
ARCHIVE="$WORK/CleanOurMac.xcarchive"
APP="$ARCHIVE/Products/Applications/CleanOurMac.app"
DMG="$WORK/CleanOurMac-$VERSION.dmg"
rm -rf "$WORK"
mkdir -p "$WORK" "$DIST_DIR"

echo "==> 生成工程"
(cd "$ROOT" && xcodegen generate >/dev/null)

echo "==> 归档 $VERSION ($BUILD)"
XCODE_ARGS=(
    -project "$ROOT/CleanOurMac.xcodeproj"
    -scheme CleanOurMac
    -configuration Release
    -derivedDataPath "$WORK/DerivedData"
    -archivePath "$ARCHIVE"
    MARKETING_VERSION="$VERSION"
    CURRENT_PROJECT_VERSION="$BUILD"
    SPARKLE_FEED_URL="$FEED_URL"
    CODE_SIGN_STYLE=Manual
    CODE_SIGN_IDENTITY="$SIGN_IDENTITY"
    DEVELOPMENT_TEAM="$TEAM_ID"
    ENABLE_HARDENED_RUNTIME=YES
    # 发布包固定为 Universal（Apple Silicon + Intel），不受构建机架构影响
    ARCHS="arm64 x86_64"
    ONLY_ACTIVE_ARCH=NO
)
xcodebuild "${XCODE_ARGS[@]}" archive | tail -5

[[ -d "$APP" ]] || { echo "归档产物中找不到 App：$APP" >&2; exit 1; }

echo "==> 校验处理器架构"
FOUND_ARCHS="$(lipo -archs "$APP/Contents/MacOS/CleanOurMac")"
case "$FOUND_ARCHS" in
    *arm64*x86_64*|*x86_64*arm64*) echo "    Universal: $FOUND_ARCHS" ;;
    *) echo "发布包必须同时包含 arm64 与 x86_64，实际为：$FOUND_ARCHS" >&2; exit 1 ;;
esac

echo "==> 校验 App 签名"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "==> 制作 DMG"
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/CleanOurMac.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "CleanOurMac" -srcfolder "$STAGE" -ov -format UDZO "$DMG"

if [[ "${SKIP_NOTARIZE:-0}" == "1" ]]; then
    echo "==> 跳过 DMG 签名与公证（SKIP_NOTARIZE=1）"
else
    echo "==> DMG 签名"
    codesign --force --sign "$SIGN_IDENTITY" --timestamp --options runtime "$DMG"

    echo "==> 公证（$NOTARY_PROFILE）"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait

    echo "==> 装订公证票据"
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
fi

echo "==> 生成签名 appcast"
APPCAST_DIR="$WORK/appcast"
mkdir -p "$APPCAST_DIR"
cp "$DMG" "$APPCAST_DIR/CleanOurMac-$VERSION.dmg"
if [[ -f "$SPARKLE_KEY_FILE" ]]; then
    "$GENERATE_APPCAST" --ed-key-file "$SPARKLE_KEY_FILE" \
        --download-url-prefix "$DOWNLOAD_URL_PREFIX" "$APPCAST_DIR"
else
    "$GENERATE_APPCAST" --account "$SPARKLE_ACCOUNT" \
        --download-url-prefix "$DOWNLOAD_URL_PREFIX" "$APPCAST_DIR"
fi

cp "$DMG" "$DIST_DIR/"
cp "$APPCAST_DIR/appcast.xml" "$DIST_DIR/appcast.xml"

echo
echo "==> 发布产物已生成："
echo "    $DIST_DIR/CleanOurMac-$VERSION.dmg"
echo "    $DIST_DIR/appcast.xml"
echo "    Feed URL: $FEED_URL"
echo "    Download URL 前缀: $DOWNLOAD_URL_PREFIX"
echo "请把 CleanOurMac-$VERSION.dmg 与 appcast.xml 上传到托管位置（appcast 放版本目录或覆盖根目录后，将 Feed URL 写入 SPARKLE_FEED_URL 构建即可）。"
