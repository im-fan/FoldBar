#!/bin/bash
# 生成本地应用，不安装、不运行，也不请求辅助功能权限。
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -m)" != arm64 ]]; then
    echo "请在 Apple Silicon 的原生终端中构建。" >&2
    exit 1
fi
# 固定身份在钥匙串中跨构建保留。丢失、重名或指定临时签名时禁止出包。
identity="${FOLDBAR_SIGN_IDENTITY-$(security find-certificate -a -c 'FoldBar Local Code Signing' -Z | awk '/^SHA-1 hash:/ {print $3}')}"
if [[ ! "$identity" =~ ^[0-9a-fA-F]{40}$ ]]; then
    echo "需要唯一的固定签名证书。首次构建请运行 ./Tools/setup-local-signing.sh，或指定 FOLDBAR_SIGN_IDENTITY 证书指纹。" >&2
    exit 1
fi
requirement="identifier \"local.foldbar.FoldBar\" and certificate leaf = H\"$identity\""
installed=/Applications/FoldBar.app
# 允许旧临时签名迁移一次。之后先核对已装版本，避免无意换证导致授权失效。
if [[ -d "$installed" ]] && ! codesign -dv "$installed" 2>&1 | grep -x 'Signature=adhoc' >/dev/null; then
    if ! codesign --verify --strict -R="$requirement" "$installed"; then
        echo "签名与本机已安装的折栏不匹配，请沿用原证书。" >&2
        exit 1
    fi
fi
# 使用 SwiftPM 原生后端，兼容仅装 Command Line Tools 的本机环境。
swift build -c release --build-system native -Xswiftc -Osize
bin="$(swift build -c release --build-system native --show-bin-path)"
mkdir -p dist
stage="$(mktemp -d dist/.build.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT
app="$stage/FoldBar.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"
cp Resources/Info.plist "$app/Contents/"
cp Resources/Frost-MIT.txt "$resources/"
cp LICENSE "$resources/FoldBar-LICENSE.txt"
cp "$bin/FoldBar" "$app/Contents/MacOS/"
strip -x "$app/Contents/MacOS/FoldBar"
if [[ ! -f .build/FoldBar.icns || Tools/Icon.swift -nt .build/FoldBar.icns ]]; then
    swift Tools/Icon.swift .build/FoldBar.iconset
    iconutil -c icns .build/FoldBar.iconset -o .build/FoldBar.icns
fi
cp .build/FoldBar.icns "$resources/"
codesign --force --sign "$identity" --options runtime --timestamp=none "$app"
codesign --verify --strict -R="$requirement" "$app"
# 发布包只带签名后的应用文件，排除 Finder 扩展属性及本机用户、组标识。
(cd "$stage" && /usr/bin/zip -X -qr FoldBar-macOS-arm64.zip FoldBar.app -x '*/.DS_Store' '*/._*')
if [[ -d dist/FoldBar.app ]]; then mv dist/FoldBar.app "$stage/previous.app"; fi
mv "$app" "$stage/FoldBar-macOS-arm64.zip" dist/
du -sh dist/FoldBar.app dist/FoldBar-macOS-arm64.zip
