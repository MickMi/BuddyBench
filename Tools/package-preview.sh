#!/bin/bash
# Assemble a local, unnotarized preview from a fresh build. Do not replace an installation.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:?Provide the local build directory from build.sh}"
app="$out/BuddyBench.app"
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
cmp Info.plist "$app/Contents/Info.plist"
disk="$out/BuddyBench-$version.dmg"
demo="$out/百题示例报告.html"
[[ -d "$app" && -f "$out/BuddyBench-Mac.zip" && ! -e "$disk" && ! -e "$demo" ]]
codesign --verify --strict --verbose=2 "$app"
xcrun lipo "$app/Contents/MacOS/BuddyBench" -verify_arch arm64 x86_64
for item in index.html app.js insights.js report.js export.js style.css; do
    cmp "Resources/$item" "$app/Contents/Resources/$item"
done
node Tests/insights.js "$demo"
stage=$(mktemp -d /private/tmp/BuddyBenchVolume.XXXXXXXX)
ditto "$app" "$stage/BuddyBench.app"
ln -s /Applications "$stage/Applications"
for note in 快速开始.txt 评测样表.csv 百题只读示例.csv; do
    [[ ! -e "$out/$note" ]]
    cp "$note" "$out/$note"
    cp "$note" "$stage/$note"
done
cp "$demo" "$stage/"
hdiutil create -volname "BuddyBench $version" -fs HFS+ -srcfolder "$stage" -format UDZO "$disk"
hdiutil verify "$disk"
shasum -a 256 "$disk" "$demo"
