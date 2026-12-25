import Cocoa
import WebKit
import UniformTypeIdentifiers

private typealias Object = [String: Any]
private typealias Reply = (Any?, String?) -> Void
private let fm = FileManager.default
private let greeting = "请只回复「连接成功」，不要调用工具或访问任何文件。"

private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

// Never select an existing space by its display name alone. Its stable ID
// comes from a previous receipt in this run, or from a newly created space.
private struct GroupBinding {
    let name: String
    let id: String?

    static func lookup(_ name: String) throws -> String? {
        #if QUEUE_PROBE
        return try Trace.groupID(named:name, root:Driver.root)
        #else
        return try Trace.groupID(named:name)
        #endif
    }

    static func name(for runID: String) -> String {
        "评测-" + runID.replacingOccurrences(of:"-", with:"").prefix(10).uppercased()
    }

    init(run: Object) throws {
        guard let runID = run["id"] as? String, UUID(uuidString:runID) != nil,
              let tasks = run["tasks"] as? [Object] else { throw Failure("请重新核对本批题集。") }
        let label = Self.name(for:runID)
        var bindings = Set<String>()
        if let saved = run["verifiedGroupID"] as? String { bindings.insert(saved) }
        for task in tasks {
            guard let env = task["environment"] as? Object, let group = env["group"] as? String, !group.isEmpty else { continue }
            guard group == label, let key = env["groupID"] as? String, UUID(uuidString:key) != nil else {
                throw Failure("已有会话的分组与本批不符。")
            }
            bindings.insert(key)
        }
        guard bindings.count <= 1, try Self.lookup(label) == bindings.first else {
            throw Failure("原分组已变化或名称重复，请核对 WorkBuddy。本批不会加入其他分组。")
        }
        name=label
        id=bindings.first
    }

    func verifySelection() throws -> String {
        guard let key = try Self.lookup(name), id == nil || id == key else {
            throw Failure("无法核实本批分组，请核对分组是否改名、重复或已关联文件夹。")
        }
        return key
    }

    static func scoped(_ rows: [Object], expected: Object?) throws -> [Object] {
        guard let env = expected, let name=env["group"] as? String, !name.isEmpty else { return rows }
        guard let id=env["groupID"] as? String, try lookup(name) == id else {
            throw Failure("分组已变化，请回到原会话核对。")
        }
        let matches = rows.filter { row in
            row["groupVerified"] as? Bool == true && row["groupID"] as? String == id && row["groupName"] as? String == name
        }
        if matches.isEmpty && !rows.isEmpty {
            throw Failure("找到相同原题，但无法核实它属于本批分组。请核对原会话，勿重复发送。")
        }
        return matches
    }
}

// A cancellation callback can race the off-main selection check. Only a
// verified space can be reused when the user restarts a blocked submission.
private final class GroupReceipt {
    private let lock = NSLock()
    private var key: String?
    func set(_ value: String) { lock.lock(); defer { lock.unlock() }; key=value }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return key }
}

private enum Library {
    static func folder() throws -> URL {
        let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("BuddyBench/Runs", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }
    static func file(_ id: String) throws -> URL {
        guard let uuid = UUID(uuidString: id) else { throw Failure("找不到这批任务。") }
        return try folder().appendingPathComponent(uuid.uuidString + ".json")
    }
    static func list() throws -> [Object] {
        let dir = try folder()
        return try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
            .compactMap { url -> Object? in
                guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                      let record = try? JSONSerialization.jsonObject(with: data) as? Object else { return nil }
                return ["id": url.deletingPathExtension().lastPathComponent, "name":record["name"] as? String ?? "未命名",
                        "time": Int64(date.timeIntervalSince1970 * 1000)]
            }.sorted { ($0["time"] as? Int64 ?? 0) > ($1["time"] as? Int64 ?? 0) }
    }
    static func save(_ batch: Object) throws {
        let url = try file(batch["id"] as? String ?? "")
        let data = try JSONSerialization.data(withJSONObject: batch)
        try data.write(to: url, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
private final class App: NSObject, NSApplicationDelegate, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    var window: NSWindow!
    var view: WKWebView!
    let worker = DispatchQueue(label: "local.buddybench.io", qos: .userInitiated)
    let driver = Driver()
    var sending = false
    private var snapshot: Object?
    private var authorizedRun: String?
    private var boundGroup: String?
    private var verifiedGroups: [String:String] = [:]
    private struct DispatchItem: Equatable {
        let id: String
        let question: String
        let mode: String
    }
    private var permitted = ArraySlice<DispatchItem>()
    private var issued = Set<String>()
    private var cap = 1
    private var dispatched = Set<String>()
    // The reader returns the exact sessions it checked in the local database.
    // Before opening another conversation, require a saved, distinct receipt
    // for every prior automatic send in this authorization.
    private var receipts = [String: [String: Set<String>]]()
    private var activity: NSObjectProtocol?

    private func releaseBatch(stopCurrent: Bool) {
        permitted.removeAll()
        authorizedRun = nil
        cap = 1
        dispatched.removeAll()
        receipts.removeAll()
        boundGroup = nil
        if stopCurrent { driver.cancel() }
        if let activity = activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    private func authorize(_ items: [Object], selection: String) throws {
        guard !sending, items.count <= 2000 else { throw Failure("请先核对上一批任务。") }
        releaseBatch(stopCurrent: true)
        var ids = Set<String>()
        let pending = try items.map { item -> DispatchItem in
            guard let id = item["id"] as? String, UUID(uuidString:id) != nil,
                  ids.insert(id).inserted, !issued.contains(id),
                  let mode = item["mode"] as? String,
                  let q = item["q"] as? String, !q.isEmpty,
                  q == greeting || Importer.risk(for:q).isEmpty else {
                throw Failure("有题目需要本人核对，未开启自动发送。")
            }
            return DispatchItem(id:id, question:q, mode:mode)
        }
        if !pending.isEmpty {
            guard driver.status()["ax"] as? Bool == true else {
                throw Failure("请允许 BuddyBench 使用辅助功能，才能自动发题。")
            }
            guard let run=snapshot, let runID=run["id"] as? String, let rows=run["tasks"] as? [Object] else {
                throw Failure("请先保存要运行的题集。")
            }
            let order = rows.filter { ids.contains($0["id"] as? String ?? "") }
            guard order.count == pending.count, zip(order,pending).allSatisfy({ row, item in
                row["id"] as? String == item.id && row["question"] as? String == item.question &&
                    (row["mode"] as? String ?? "") == item.mode && row["since"] == nil &&
                    (row["risk"] as? String ?? "").isEmpty && (row["issue"] as? String ?? "").isEmpty &&
                    ["pending","check"].contains(row["state"] as? String ?? "")
            }) else { throw Failure("发送内容与已保存的题目不一致，请重新核对。") }
            let chosen = (run["limit"] as? NSNumber)?.intValue ?? 1
            guard [1,2,4,8].contains(chosen) else { throw Failure("请重新选择同时运行的题数。") }
            let remaining = rows.filter { ["pending","check"].contains($0["state"] as? String ?? "") }
            guard zip(remaining,pending).allSatisfy({ $0.0["id"] as? String == $0.1.id }) else {
                throw Failure("请先处理队列中待确认的题目。")
            }
            cap = chosen
            guard driver.confirmPreview(selection) else { throw Failure("工作窗口已变化，请重新核对后开始。") }
            let binding = try GroupBinding(run:run)
            authorizedRun = runID
            boundGroup = binding.id
        }
        permitted = pending[...]
        if !pending.isEmpty {
            activity = ProcessInfo.processInfo.beginActivity(options:.userInitiatedAllowingIdleSystemSleep,
                                                             reason:"等待 WorkBuddy 完成当前批次")
        }
    }
    private func verifySlot(run: Object, rows: [Object]) throws {
        let limit = (run["effectiveLimit"] as? NSNumber)?.intValue ?? cap
        let pauseUntil = (run["backoffUntil"] as? NSNumber)?.doubleValue ?? 0
        guard [1,2,4,8].contains(limit), limit <= cap,
              pauseUntil <= Date().timeIntervalSince1970 * 1000,
              rows.filter({ $0["state"] as? String == "sending" }).count == 1 else {
            throw Failure("当前并行上限或等待时间已变化，请核对后继续。")
        }
        var current = Set<String>()
        var sessions = Set<String>()
        var activeCount = 0
        for row in rows {
            guard let id = row["id"] as? String, dispatched.contains(id) else { continue }
            guard current.insert(id).inserted, let session = row["session"] as? String,
                  sessions.insert(session.lowercased()).inserted,
                  let state = row["state"] as? String, receipts[id]?[session]?.contains(state) == true,
                  let result = row["result"] as? Object, result["session"] as? String == session,
                  result["groupID"] as? String == boundGroup, result["groupVerified"] as? Bool == true,
                  state == "running" || state == "done" || (state == "failed" && result["rateFailure"] as? Bool == true)
            else { throw Failure("上一题的独立会话或运行状态尚未核实，请核对后继续。") }
            if state == "running" { activeCount += 1 }
        }
        guard current == dispatched, activeCount < limit else {
            throw Failure("当前批次已达到并行上限，未继续发题。")
        }
    }
    var entry: URL { Bundle.main.url(forResource:"index", withExtension:"html")! }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bar = NSMenu()
        let first = bar.addItem(withTitle:"BuddyBench", action:nil, keyEquivalent:"")
        let menu = NSMenu()
        menu.addItem(withTitle:"关于 BuddyBench", action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent:"")
        menu.addItem(.separator())
        menu.addItem(withTitle:"退出 BuddyBench", action:#selector(NSApplication.terminate(_:)), keyEquivalent:"q")
        first.submenu = menu
        let edit = bar.addItem(withTitle:"编辑", action:nil, keyEquivalent:"")
        let e = NSMenu(title:"编辑")
        for (name,key,selector) in [("撤销","z","undo:"),("剪切","x","cut:"),("复制","c","copy:"),("粘贴","v","paste:"),("全选","a","selectAll:")] {
            e.addItem(withTitle:name, action:NSSelectorFromString(selector), keyEquivalent:key)
        }
        edit.submenu = e
        NSApp.mainMenu = bar
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // WorkBuddy is frontmost during submission. Keep polling its session even
        // when this web view is completely covered by the WorkBuddy window.
        if #available(macOS 14, *) { config.preferences.inactiveSchedulingPolicy = .none }
        config.userContentController.addScriptMessageHandler(self, contentWorld:.page, name:"bench")
        view = WKWebView(frame:.zero,configuration:config)
        view.navigationDelegate = self
        view.allowsBackForwardNavigationGestures = false
        window = NSWindow(contentRect:NSRect(x:0,y:0,width:1112,height:720), styleMask:[.titled,.closable,.miniaturizable,.resizable], backing:.buffered, defer:false)
        window.title = "BuddyBench"
        window.titleVisibility = .hidden
        window.contentMinSize = NSSize(width:900,height:610)
        window.contentView = view
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("BuddyBench.Main")
        view.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && action.request.url?.standardizedFileURL == entry.standardizedFileURL ? .allow : .cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        releaseBatch(stopCurrent:true)
        view.reload()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { releaseBatch(stopCurrent:true); worker.sync {} }
    func applicationDidBecomeActive(_ notification: Notification) {
        view?.evaluateJavaScript("window.refreshEnv?.()", completionHandler:nil)
    }
    func background(_ reply: @escaping Reply, _ body: @escaping () throws -> Any) {
        worker.async {
            do {
                let result = try body()
                DispatchQueue.main.async { reply(result,nil) }
            } catch { DispatchQueue.main.async { reply(nil,error.localizedDescription) } }
        }
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler reply: @escaping Reply) {
        guard message.frameInfo.isMainFrame, message.webView === view, view.url?.standardizedFileURL == entry.standardizedFileURL,
              let m = message.body as? Object, let op = m["op"] as? String else { reply(nil,"无法识别此操作。"); return }
        let text = m["text"] as? String ?? ""
        let id = m["id"] as? String ?? ""
        switch op {
        case "env":
            var state = driver.status()
            state["sample"] = greeting
            reply(state,nil)
        case "previewTarget":
            guard !sending, permitted.isEmpty else { reply(nil,"请等候本批任务结束。"); return }
            driver.previewTarget { reply($0, nil) }
        case "open": driver.open(); reply(true,nil)
        case "settings": driver.settings(); reply(true,nil)
        case "resetAccess":
            let bundle = Bundle.main.bundleIdentifier ?? "local.buddybench.mac"
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            task.arguments = ["reset", "Accessibility", bundle]
            let outPipe = Pipe(), errPipe = Pipe()
            task.standardOutput = outPipe
            task.standardError = errPipe
            do {
                try task.run()
                task.waitUntilExit()
                func text(_ data: Data) -> String {
                    String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
                let output = text(outPipe.fileHandleForReading.readDataToEndOfFile())
                let errors = text(errPipe.fileHandleForReading.readDataToEndOfFile())
                // Some macOS versions print a stderr "Failed to reset" attempt and still
                // reset the user's approval, printing "Successfully reset" to stdout.
                let reset = output.localizedCaseInsensitiveContains("Successfully reset")
                if task.terminationStatus == 0 || reset {
                    driver.settings()
                    reply(["ok": true, "message": output] as Object, nil)
                } else {
                    let detail = errors.isEmpty ? output : errors
                    reply(nil, detail.isEmpty ? "无法重置辅助功能授权（错误 \(task.terminationStatus)）。"
                                              : "无法重置辅助功能授权：\(detail)")
                }
            } catch { reply(nil, "无法重置辅助功能授权：\(error.localizedDescription)") }
        case "install": NSWorkspace.shared.open(URL(string:"https://www.workbuddy.cn/")!); reply(true,nil)
        case "copy":
            let paste = NSPasteboard.general
            paste.clearContents()
            reply(paste.setString(text, forType:.string),nil)
        case "list": background(reply) { try Library.list() }
        case "load":
            guard !sending, permitted.isEmpty else { reply(nil,"请先暂停评测。"); return }
            background({ value, error in
                if error == nil { self.snapshot = value as? Object }
                reply(value,error)
            }) {
                let url = try Library.file(id)
                return try JSONSerialization.jsonObject(with: Data(contentsOf:url))
            }
        case "save":
            guard var snapshot = m["run"] as? Object else { reply(nil,"这批任务无法保存。"); return }
            if let runID=snapshot["id"] as? String, let key=verifiedGroups[runID] {
                snapshot["verifiedGroupID"] = key
            }
            let run=snapshot
            background({ value, error in
                if error == nil { self.snapshot = run }
                reply(value,error)
            }) { try Library.save(run); return true }
        case "import":
            let p = NSOpenPanel()
            p.title = "选择本机题集"
            p.allowedContentTypes = ["xlsx","csv","jsonl","json"].compactMap { UTType(filenameExtension:$0) }
            p.allowsMultipleSelection = false
            p.beginSheetModal(for:window) { result in
                guard result == .OK, let url = p.url else { reply(false,nil); return }
                self.background(reply) {
                    let rows = try Importer.read(url)
                    return ["name": url.deletingPathExtension().lastPathComponent,"rows":rows] as Object
                }
            }
        case "export":
            let format = (m["format"] as? String) ?? "csv"
            let json = format == "json", html = format == "html"
            let p = NSSavePanel()
            p.allowedContentTypes = [json ? .json : html ? .html : .commaSeparatedText]
            p.nameFieldStringValue = json ? "BuddyBench-评测报告.json" : html ? "BuddyBench-评测报告.html" : ((m["template"] as? Bool) == true ? "BuddyBench-题集模板.csv" : "BuddyBench-评测结果.csv")
            p.beginSheetModal(for:window) { result in
                guard result == .OK, let url = p.url else { reply(false,nil); return }
                self.background(reply) {
                    let prefix = format == "csv" ? "\u{feff}" : ""
                    try Data((prefix + text).utf8).write(to:url,options:.atomic)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath:url.path)
                    return true
                }
            }
        case "authorizeBatch":
            guard let items = m["items"] as? [Object] else { reply(nil,"找不到题集。"); return }
            do { try authorize(items,selection:m["selection"] as? String ?? ""); reply(true,nil) }
            catch { reply(nil,error.localizedDescription) }
        case "send":
            let mode = m["mode"] as? String ?? ""
            let item = DispatchItem(id:id, question:text, mode:mode)
            guard !sending, permitted.first == item, !issued.contains(id) else {
                reply(nil,"本题与已核对的队列不符。请核对原会话，避免重复提交。"); return
            }
            guard let run=snapshot, let runID=authorizedRun, runID == run["id"] as? String,
                  let rows=run["tasks"] as? [Object],
                  rows.contains(where:{ $0["id"] as? String == id && $0["state"] as? String == "sending" &&
                       $0["question"] as? String == text && $0["since"] != nil }) else {
                releaseBatch(stopCurrent:true)
                reply(nil,"未找到已保存的本题发送记录。"); return
            }
            let binding: GroupBinding
            do {
                try verifySlot(run:run, rows:rows)
                binding = try GroupBinding(run:run)
                guard binding.id == boundGroup else { throw Failure("本批任务分组发生变化。") }
            } catch {
                releaseBatch(stopCurrent:true)
                reply(["problem":error.localizedDescription, "delivery":"blocked"] as Object, nil)
                return
            }
            permitted.removeFirst()
            sending = true
            issued.insert(id)
            // Driver invokes this check on its serial worker after selection,
            // before filling the editor. The callback runs on main afterwards.
            let receipt = GroupReceipt()
            driver.send(question:text, mode:mode, group:binding.name, existing:binding.id != nil, verifyGroup:{
                receipt.set(try binding.verifySelection())
            }) { hint, delivery in
                self.sending = false
                // A new, explicit batch confirmation can retry a blocked preflight
                // only if this attempt never typed into the client's editor.
                if delivery == .blocked { self.issued.remove(id) }
                if delivery == .sent, self.authorizedRun == runID { self.dispatched.insert(id) }
                if delivery != .sent { self.releaseBatch(stopCurrent:false) }
                var env = self.driver.environment
                if let key = receipt.get() {
                    self.verifiedGroups[runID] = key
                    if self.authorizedRun == runID { self.boundGroup = key }
                    env["group"] = binding.name
                    env["groupID"] = key
                }
                let result: Object = ["problem":hint, "delivery":delivery.rawValue, "environment":env]
                reply(result,nil)
            }
        case "release", "cancel":
            releaseBatch(stopCurrent:op == "cancel" || m["interrupt"] as? Bool == true)
            if m["attention"] as? Bool == true && !NSApp.isActive {
                if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.tencent.workbuddy.mac" {
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps:true)
                } else {
                    NSApp.requestUserAttention(.informationalRequest)
                }
            }
            reply(true,nil)
        case "scan":
            guard !text.isEmpty, let since = (m["since"] as? NSNumber)?.int64Value, since > 0 else {
                reply(nil,"缺少本次发题时间。"); return
            }
            let record = (snapshot?["tasks"] as? [Object])?.first {
                ($0["since"] as? NSNumber)?.int64Value == since && $0["question"] as? String == text
            }
            guard let record else { reply(nil,"未能核对已保存的原题，请从本批记录重新打开。"); return }
            var target = record["environment"] as? Object
            if target == nil, record["manual"] as? Bool != true, let runID=snapshot?["id"] as? String,
               let key = verifiedGroups[runID] ?? snapshot?["verifiedGroupID"] as? String {
                target = ["group":GroupBinding.name(for:runID),"groupID":key]
            }
            let expected = target
            let currentRun = authorizedRun
            let taskID = record["id"] as? String
            background({ value, error in
                if error == nil, let taskID, currentRun == self.authorizedRun,
                   self.dispatched.contains(taskID), let rows = value as? [Object] {
                    for r in rows {
                        if let sid = r["session"] as? String, let state = r["state"] as? String,
                           r["groupVerified"] as? Bool == true, r["groupID"] as? String == self.boundGroup {
                            // A completed result may arrive while the worker still
                            // has a prior running snapshot queued for persistence.
                            if state == "waiting" {
                                self.receipts[taskID, default: [:]][sid] = [state]
                            } else {
                                self.receipts[taskID, default: [:]][sid, default: []].insert(state)
                            }
                        }
                    }
                }
                reply(value,error)
            }) {
                let matches = try Trace.scan(question:text,since:since,session:id)
                return try GroupBinding.scoped(matches,expected:expected).map { row -> Object in
                    guard row["writeSuspected"] as? Bool == true else { return row }
                    var alert = row
                    alert["state"]="waiting"
                    alert["error"]="只读评测中检测到疑似写入调用，已暂停后续发题。请核实店铺实际变化，勿重复提交。"
                    return alert
                }
            }
        default: reply(nil,"此操作不可用。")
        }
    }
}

private let controller = App()
let application = NSApplication.shared
application.setActivationPolicy(.regular)
application.delegate = controller
application.run()
