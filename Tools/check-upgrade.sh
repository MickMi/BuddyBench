#!/bin/bash
# Read-only upgrade test. Does not request, clear, or grant macOS permissions.
set -euo pipefail
if [[ "$#" -ne 2 ]]; then
    echo '用法：bash Tools/check-upgrade.sh 旧版.app 新版.app' >&2
    exit 2
fi
old="$1"
new="$2"
for app in "$old" "$new"; do
    if [[ ! -f "$app/Contents/Info.plist" ]] ||
       [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != local.buddybench.mac ]]; then
        echo '无法确认是 BuddyBench 应用，请检查路径。' >&2
        exit 2
    fi
    /usr/bin/codesign --verify --strict --all-architectures "$app" || exit 2
done
changed=()
for arch in arm64 x86_64; do
    # ad-hoc code has an implicit "# designated" requirement, different for
    # each slice. Check what the *old* installation expects from a successor.
    req=$(/usr/bin/codesign --display --architecture "$arch" -r- "$old" 2>/dev/null |
        /usr/bin/sed -nE 's/^(# )?designated => //p') || exit 2
    if [[ -z "$req" || "$req" == *$'\n'* ]]; then
        echo "无法核实 $arch 的旧版签名要求。" >&2
        exit 2
    fi
    if /usr/bin/codesign --verify --strict --architecture "$arch" -R "=$req" "$new" 2>/dev/null; then
        continue
    else
        rc=$?
        if [[ "$rc" != 3 ]]; then
            echo "无法核实 $arch 的升级身份。" >&2
            exit 2
        fi
        changed+=("$arch")
    fi
done
if [[ "${#changed[@]}" -gt 0 ]]; then
    echo "新版不满足旧版的签名要求（${changed[*]}），已有辅助功能开关可能无效。" >&2
    exit 3
fi
echo '两个架构的新版签名均符合旧版要求。授权状态仍以安装版实际检查为准。'
