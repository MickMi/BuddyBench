#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
output="${1:-dist}"
# Production signing must be an explicit choice. Never pick a certificate
# from the developer's keychain by a partial name or retry with ad-hoc signing.
identity="${BUDDYBENCH_SIGN_IDENTITY--}"
if [[ "$identity" != "-" && ! "$identity" =~ ^[0-9a-fA-F]{40}$ ]]; then
    echo '请明确指定签名证书的完整标识（40 位十六进制），或取消该变量以生成临时签名的本地预览。' >&2
    exit 2
fi
mkdir -p "$output"
if [[ -e "$output/BuddyBench.app" || -e "$output/BuddyBench-Mac.zip" ]]; then
    echo '输出目录已有应用或压缩包，请指定新目录。' >&2
    exit 2
fi
build=$(mktemp -d "${TMPDIR:-/tmp}/BuddyBenchBuild.XXXXXXXX")
app="$build/BuddyBench.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
plutil -lint "$app/Contents/Info.plist"
cp Resources/index.html Resources/app.js Resources/insights.js Resources/report.js Resources/export.js Resources/style.css "$app/Contents/Resources/"
sdk=$(xcrun --sdk macosx --show-sdk-path)
for arch in arm64 x86_64; do
    echo "Compiling $arch"
    xcrun swiftc -sdk "$sdk" -swift-version 5 -target "$arch-apple-macosx13.0" -module-cache-path "$build/cache" -O -whole-module-optimization Sources/*.swift -o "$build/$arch"
done
xcrun lipo -create "$build/arm64" "$build/x86_64" -output "$app/Contents/MacOS/BuddyBench"
xcrun swift -module-cache-path "$build/cache" Tools/AppIcon.swift "$app/Contents/Resources/BuddyBench.icns"
test -s "$app/Contents/Resources/BuddyBench.icns"
if [[ "$identity" == "-" ]]; then
    echo '临时签名预览版。升级后旧的辅助功能授权可能失效，请用安装版验证自动发题。' >&2
    /usr/bin/codesign --sign - --timestamp=none "$app"
else
    /usr/bin/codesign --sign "$identity" "$app"
fi
/usr/bin/codesign --verify --strict --verbose=2 "$app"
# A valid new signature alone does not prove macOS will recognise the update.
for previous in "$HOME/Applications/BuddyBench.app" /Applications/BuddyBench.app; do
    [[ -d "$previous" ]] || continue
    if bash Tools/check-upgrade.sh "$previous" "$app"; then
        continue
    else
        rc=$?
        # Keep an intentionally different local preview usable. Explicit
        # checks against a reference version can also be run by Tests/check.sh.
        if [[ "$rc" == 3 ]]; then
            echo '升级提示：安装后请重新核对辅助功能权限，具体步骤见《快速开始》。' >&2
        else
            echo '无法核对已安装版本的签名，请在发版前用明确的旧版路径复查。' >&2
        fi
    fi
done
/usr/bin/ditto "$app" "$output/BuddyBench.app"
/usr/bin/ditto -c -k --keepParent "$app" "$output/BuddyBench-Mac.zip"
xcrun lipo -archs "$app/Contents/MacOS/BuddyBench"
shasum -a 256 "$output/BuddyBench-Mac.zip"
