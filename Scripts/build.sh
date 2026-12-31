#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Launch Services reopens the live process even after its bundle is replaced.
# Leave the running copy intact, including unsaved drafts in its memory.
require_closed_bundle() {
    local executable="$PWD/dist/随译.app/Contents/MacOS/SuiYi"
    if [[ -f "$executable" ]] && /usr/sbin/lsof -nP -t -a -d txt "$executable" >/dev/null; then
        echo "随译正在运行，未替换应用。请保留草稿，在随译中按 ⌘Q 退出后重新打包。" >&2
        exit 1
    fi
}
require_closed_bundle
swift build --configuration release -Xswiftc -warnings-as-errors
bin="$(swift build --configuration release --show-bin-path)"
mkdir -p dist
stage="$(mktemp -d "$PWD/.build/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/随译.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/AppIcon.iconset"
cp Scripts/Info.plist "$app/Contents/"
plutil -lint "$app/Contents/Info.plist"
cp "$bin/SuiYi" "$app/Contents/MacOS/"
swift Scripts/Icon.swift "$stage/AppIcon.iconset"
iconutil --convert icns "$stage/AppIcon.iconset" --output "$app/Contents/Resources/AppIcon.icns"
# macOS ties screen recording, accessibility and keychain access to the signature. An ad-hoc
# signature changes with every build and loses them, a certificate keeps them.
identity="$(security find-identity -v -p codesigning | awk '/"Apple Development: / && !found++ { print $2 }')"
[[ -n "$identity" ]] || echo "未找到 Apple Development 证书，改用临时签名。更新后需要重新授权。" >&2
codesign --force --sign "${identity:--}" --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
if [[ -e dist/随译.app ]]; then
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' dist/随译.app/Contents/Info.plist)" == local.suiyi.desktop ]]
    require_closed_bundle
    mv dist/随译.app "$stage/previous.app"
fi
mv "$app" dist/
echo "已生成 $PWD/dist/随译.app"
