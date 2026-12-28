#!/bin/bash
set -euo pipefail
archive="$1"
previous="${2:-}"
if [[ -n "$previous" && "$previous" != /* ]]; then previous="$PWD/$previous"; fi
tmp=$(mktemp -d /private/tmp/BuddyBenchCheck.XXXXXXXX)
unzip -tq "$archive"
ditto -x -k "$archive" "$tmp"
app="$tmp/BuddyBench.app"
plutil -lint "$app/Contents/Info.plist"
codesign --verify --strict --verbose=2 "$app"
xcrun lipo "$app/Contents/MacOS/BuddyBench" -verify_arch arm64 x86_64
cd "$(dirname "$0")/.."
for item in index.html app.js insights.js report.js export.js style.css; do
    cmp "Resources/$item" "$app/Contents/Resources/$item"
done
cmp Info.plist "$app/Contents/Info.plist"
python3 -B Tests/background.py
test -s "$app/Contents/Resources/BuddyBench.icns"
if [[ -n "$previous" ]]; then
    bash Tools/check-upgrade.sh "$previous" "$app"
fi
xcrun swiftc -swift-version 5 -module-cache-path "$tmp/cache" Sources/Evidence.swift Sources/Importer.swift Tests/ImportChecks.swift -o "$tmp/import"
"$tmp/import" 评测样表.csv 百题只读示例.csv
xcrun swiftc -swift-version 5 -module-cache-path "$tmp/cache" Sources/Evidence.swift Sources/Trace.swift Tests/TraceChecks.swift -o "$tmp/trace"
"$tmp/trace"
xcrun swiftc -swift-version 5 -module-cache-path "$tmp/cache" Sources/Driver.swift Tests/DriverChecks.swift -o "$tmp/driver"
"$tmp/driver"
echo 'Archive, signature, both CPU targets, resources, import, record parsing and driver checks OK'
