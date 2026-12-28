#!/bin/bash
# Manual Mac regression for the real background picker. Never called by CI or the app.
# Without --select-pending it only compiles the check, without launching any client.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" != 0 && ( "$#" != 2 || "$1" != "--select-pending" ) ]]; then
    echo 'Usage: bash Tests/mode-smoke.sh [--select-pending RUN_UUID]' >&2
    exit 2
fi
tmp=$(mktemp -d /private/tmp/BuddyBenchMode.XXXXXXXX)
python3 -B - "$tmp" <<'PY'
from pathlib import Path
import sys

# Use the shipping control lookup and post-focus checks, with all paths for
# navigation, creating a group, filling text and submitting removed at build time.
s = Path('Sources/Driver.swift').read_text()
def edit(src, start, end, replacement):
    first = src.index(start)
    last = src.index(end, first)
    return src[:first] + replacement + src[last:]

s=edit(s,'    func send(question:','    private struct Problem:',r'''    static func modeCheck() throws {
        typealias Row = [String:Any]
        guard CommandLine.arguments.count == 2, let id=UUID(uuidString:CommandLine.arguments[1])?.uuidString else {throw Problem("缺少批次标识")}
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/BuddyBench/Runs/"+id+".json")
        guard try url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else {throw Problem("请使用原批次文件")}
        let data=try Data(contentsOf:url)
        guard let run=try JSONSerialization.jsonObject(with:data) as? Row, (run["id"] as? String)?.uppercased() == id,
              let rows=run["tasks"] as? [Row], !rows.isEmpty, run["stoppedAt"] == nil,
              rows.allSatisfy({["done","failed","pending","invalid","skip"].contains($0["state"] as? String ?? "")}),
              let task=rows.first(where:{$0["state"] as? String == "pending"}), task["since"] == nil, task["session"] == nil,
              task["noResend"] as? Bool != true, (task["issue"] as? String ?? "").isEmpty,
              let mode=task["mode"] as? String,!mode.isEmpty,(task["risk"] as? String ?? "").isEmpty,
              let env=rows.first(where:{$0["session"] != nil})?["environment"] as? Row,
              let group=env["group"] as? String,group == "评测-"+id.replacingOccurrences(of:"-",with:"").prefix(10),
              let key=env["groupID"] as? String,key == run["verifiedGroupID"] as? String,
              let name=env["application"] as? String,let model=env["model"] as? String else {throw Problem("没有符合条件的暂停批次")}
        let driver=Driver()
        guard AXIsProcessTrusted(), let host=driver.running else {throw Problem("客户端或权限未就绪")}
        guard let previous=NSWorkspace.shared.frontmostApplication, previous.processIdentifier != host.processIdentifier else {
            throw Problem("请在其他应用处于前台时进行后台检查")
        }
        try Attempt().probe(pid:host.processIdentifier,mode:mode,group:group,groupID:key,application:name,model:model)
        guard try Data(contentsOf:url) == data else { throw Problem("原批状态变化") }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == previous.processIdentifier else { throw Problem("前台应用变化，请重查后台切换") }
        print("Saved run and foreground unchanged")
    }

''')
s=edit(s,'        private func type(','        func readPreview(','')
s=edit(s,'        func submit(','        private func waitForLocalFocus(',r'''        func probe(pid:pid_t, mode:String, group:String, groupID:String, application:String, model:String) throws {
            let prior = try readPreview(pid:pid)
            guard prior.application == application, prior.model.replacingOccurrences(of:"Select model: ",with:"") == model else {
                throw Problem("当前应用或模型变化")
            }
            defer { endWindow() }
            try beginWindow()
            let page = try inspect()
            guard page.home, page.homeSlot, page.idle, page.hasGroup(group), page.models == [prior.model], page.application == application else {
                throw Problem("未处于原分组、应用和模型下的空白新任务")
            }
            let verifyGroup = {
                guard try Trace.groupID(named:group) == groupID else {throw Problem("分组编号变化")}
            }
            try verifyGroup()
            let target = try Scene.target(mode,application:application,fallback:prior.mode,labels:page.scenes.map{$0.label},general:page.general)
            print("WorkBuddy: blank composer, bound group, app and model verified.",prior.mode,"→",target)
            let result = try confirmedComposer(wanted:target,request:mode,before:page,group:group,verifyGroup:verifyGroup)
            try verifyGroup()
            guard result.input.blank, result.page.idle, result.page.hasGroup(group),result.identity.mode == target,
                  result.page.values == [target], result.page.styled == [target], delivery == .blocked, sentAt == nil else {
                throw Problem("切换后核对未通过")
            }
            print("Confirmed selected mode and focus. 0 drafts, 0 sends. Verified switches:",sceneEvents.count)
        }

''')
s=edit(s,'        private func press(','        // In a covered Electron window','')
s=edit(s,'    func press() -> AXError','\n}','')

s=edit(s,'    private func bringForward(', '    static func modeCheck()', '')
for forbidden in ('kAXPressAction','keyboardSetUnicodeString','submit.press','func send(',
                  'func submit(','func type(','.post(tap:', 'activate(options:', 'prepareGroup('):
    if forbidden in s:
        raise SystemExit('Abort: unexpected submission code in the mode probe')
s += '\ndo {try Driver.modeCheck()} catch {print("check stopped",error);exit(2)}\n'
(Path(sys.argv[1]) / 'main.swift').write_text(s)
PY
xcrun swiftc -swift-version 5 -module-cache-path "$tmp/cache" Sources/{Evidence,Trace}.swift "$tmp/main.swift" -o "$tmp/check-mode-only"
if [[ "$#" == 2 ]]; then
    "$tmp/check-mode-only" "$2"
else
    echo 'Compiled picker probe without typing, sending or group creation. No foreground access.'
fi
