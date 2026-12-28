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
                let tasks = record["tasks"] as? [Object] ?? []
                let states = Set(tasks.compactMap { $0["state"] as? String })
                let state = record["stoppedAt"] != nil ? "已停止" : record["startedAt"] == nil ? "待开始" :
                    !states.isDisjoint(with:["waiting","sending","running","uncertain","match","check"]) ? "待核对" :
                    states.contains("pending") ? "已暂停" : "已结束"
                return ["id": url.deletingPathExtension().lastPathComponent, "name":record["name"] as? String ?? "未命名",
                        "count":tasks.count, "state":state,"startedAt":(record["startedAt"] as? NSNumber)?.int64Value ?? 0,
                        "time": Int64(date.timeIntervalSince1970 * 1000)]
            }.sorted { ($0["time"] as? Int64 ?? 0) > ($1["time"] as? Int64 ?? 0) }
    }
    // Accessed only on App.worker. Store self-contained files even when the
    // bridge supplies just the rows that changed. Keep notes scrubbed on disk.
    private static var cachedID = ""
    private static var encodedRows = [Data]()
    private static func safeRow(_ original:Object) -> Object {
        var row=original
        if let note = row["note"] as? String { row["note"] = Evidence.redact(note) }
        if let notes = row["observations"] as? [String:String] { row["observations"] = notes.mapValues(Evidence.redact) }
        if let labels = row["manualIntents"] as? [String] { row["manualIntents"] = labels.map(Evidence.scrub) }
        return row
    }
    static func save(_ batch: Object, changed:Set<Int>? = nil) throws {
        let id=batch["id"] as? String ?? ""
        let url=try file(id)
        var header=batch
        let tasks = header.removeValue(forKey:"tasks") as? [Object] ?? []
        let incremental = changed != nil && id==cachedID && tasks.count==encodedRows.count
        var next = incremental ? encodedRows : Array(repeating:Data(),count:tasks.count)
        for i in tasks.indices where !incremental || changed!.contains(i) {
            next[i] = try JSONSerialization.data(withJSONObject:safeRow(tasks[i]))
        }
        var data = try JSONSerialization.data(withJSONObject:header)
        guard data.last==125 else {throw Failure("无法保存批次信息。")}
        data.removeLast()
        data.reserveCapacity(data.count+next.reduce(12){$0+1+$1.count})
        data.append(contentsOf:",\"tasks\":[".utf8)
        for i in next.indices {
            if i != 0 {data.append(44)}
            data.append(next[i])
        }
        data.append(contentsOf:"]}".utf8)
        try data.write(to:url, options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600], ofItemAtPath:url.path)
        cachedID=id
        encodedRows=next
    }
}
private final class App: NSObject, NSApplicationDelegate, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    var window: NSWindow!
    var view: WKWebView!
    let worker = DispatchQueue(label: "local.buddybench.io", qos: .userInitiated)
    private let readers = Trace.Readers()
    private var liveRows: Trace.LiveRows?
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
    // A provisional slot requires both the full original in the selected
    // conversation and a unique new local session. It never counts as a turn.
    private var early = [String:String]()
    private var receipts = [String: [String: Set<String>]]()
    private var activity: NSObjectProtocol?

    private func releaseBatch(stopCurrent: Bool) {
        permitted.removeAll()
        authorizedRun = nil
        cap = 1
        liveRows = nil
        dispatched.removeAll()
        receipts.removeAll()
        early.removeAll()
        boundGroup = nil
        if stopCurrent { driver.cancel() }
        if let activity = activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    private var onDiskImage: Bool {
        let path = Bundle.main.bundleURL.standardizedFileURL.path
        return path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
    }
    private var installedCopy: Bool {
        let parent = Bundle.main.bundleURL.standardizedFileURL.deletingLastPathComponent().path
        return parent == "/Applications" || parent == fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
    }
    private func authorize(_ items: [Object], selection: String) throws {
        guard !onDiskImage, !selection.isEmpty, !items.isEmpty else { throw Failure("请从安装副本重新核对发题目标。") }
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
            guard [1,2,4,8,100].contains(chosen) else { throw Failure("请重新选择同时运行的题数。") }
            let remaining = rows.filter { ["pending","check"].contains($0["state"] as? String ?? "") }
            guard zip(remaining,pending).allSatisfy({ $0.0["id"] as? String == $0.1.id }) else {
                throw Failure("请先处理队列中待确认的题目。")
            }
            cap = chosen
            liveRows = chosen == 100 ? Trace.LiveRows() : nil
            let baseline = (run["target"] as? Object)?["mode"] as? String
            guard driver.confirmPreview(selection, modes:pending.map { $0.mode }, baseline:baseline) else {
                throw Failure("工作窗口或可用模式已变化，请重新核对后开始。")
            }
            let binding = try GroupBinding(run:run)
            authorizedRun = runID
            boundGroup = binding.id
        }
        permitted = pending[...]
        if !pending.isEmpty {
            activity = ProcessInfo.processInfo.beginActivity(options:.userInitiated,
                                                             reason:"等待 WorkBuddy 完成当前批次")
        }
    }
    private func verifySlot(run: Object, rows: [Object]) throws {
        let limit = (run["effectiveLimit"] as? NSNumber)?.intValue ?? cap
        let pauseUntil = (run["backoffUntil"] as? NSNumber)?.doubleValue ?? 0
        // A high ceiling is granted only after each previous stage has
        // received distinct evidence. Throttling may also choose 50, 25, 12...
        let maxLevel = [8,16,32,64].first(where:{receipts.count < $0}) ?? 100
        guard limit >= 1, limit <= min(cap,maxLevel),
              pauseUntil <= Date().timeIntervalSince1970 * 1000,
              rows.filter({ $0["state"] as? String == "sending" }).count == 1 else {
            throw Failure("当前并行上限或等待时间已变化，请核对后继续。")
        }
        var current = Set<String>()
        var sessions = Set<String>()
        var activeCount = 0, unconfirmed = 0
        for row in rows {
            guard let id = row["id"] as? String, dispatched.contains(id) else { continue }
            if cap==100,let reserved=early[id],row["session"]==nil {
                guard current.insert(id).inserted,sessions.insert(reserved.lowercased()).inserted,
                      row["allocatedSession"] as? String==reserved,row["state"] as? String=="running",
                      row["delivery"] as? String=="sent",row["noResend"] as? Bool==true,
                      row["result"]==nil,(row["environment"] as? Object)?["groupID"] as? String==boundGroup,
                      (row["bindingIssue"] as? String ?? "").isEmpty else {
                    throw Failure("已发送题的独立会话核对中，暂停补题。")
                }
                activeCount+=1
                unconfirmed+=1
                continue
            }
            guard current.insert(id).inserted, let session = row["session"] as? String,
                  early[id].map({ $0.lowercased()==session.lowercased() }) ?? true,
                  sessions.insert(session.lowercased()).inserted,
                  let state = row["state"] as? String, receipts[id]?[session]?.contains(state) == true,
                  let result = row["result"] as? Object, result["session"] as? String == session,
                  result["groupID"] as? String == boundGroup, result["groupVerified"] as? Bool == true,
                  result["state"] as? String == state, result["writeSuspected"] as? Bool != true,
                  ["running","done","failed"].contains(state), (row["bindingIssue"] as? String ?? "").isEmpty
            else { throw Failure("上一题的独立会话或运行状态尚未核实，请核对后继续。") }
            if state == "running" { activeCount += 1 }
        }
        // Only independent first-turn receipts raise maxLevel. A provisional
        // session occupies both its waiting slot and its overall slot.
        let waitingLimit = cap == 100 ? min(16, max(1, limit / 2)) : 1
        guard current == dispatched, activeCount < limit, unconfirmed < waitingLimit else {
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
        // Keep scheduling queue and session checks while the user works in another app.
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
        worker.async {Self.respond(reply,body)}
    }

    private static func respond(_ reply: @escaping Reply, _ body: () throws -> Any) {
        do {
            let result = try body()
            DispatchQueue.main.async { reply(result,nil) }
        } catch { DispatchQueue.main.async { reply(nil,error.localizedDescription) } }
    }

    // Only independent transcript scans for a live 100-slot batch run
    // concurrently. Cancel, authorization, slot accounting and writes stay
    // serialized. The existing per-question job gate prevents duplicate polls.
    private func readTranscript(firstReceipt:Bool, _ reply:@escaping Reply, _ body:@escaping () throws -> Any) {
        guard cap==100,authorizedRun != nil else {background(reply,body);return}
        readers.submit(firstReceipt:firstReceipt) {Self.respond(reply,body)}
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
            state["rowUpdates"] = true
            state["benchVersion"] = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String
            state["benchBuild"] = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String
            state["onDiskImage"] = onDiskImage
            state["benchInstalled"] = installedCopy
            reply(state,nil)
        case "previewTarget":
            guard !onDiskImage, !sending, permitted.isEmpty else { reply(nil,"请先从已安装的副本打开并等候本批任务结束。"); return }
            let modes = m["modes"] as? [String] ?? []
            guard modes.count <= 2000 else { reply(nil,"请重新核对题集行数。"); return }
            driver.previewTarget(modes:modes, baseline:m["baseline"] as? String) { reply($0,nil) }
        case "open": driver.open(); reply(true,nil)
        case "locate": NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]); reply(true,nil)
        case "settings","resetAccess":
            guard !onDiskImage, !sending, permitted.isEmpty else { reply(nil,"请从安装副本核对权限。"); return }
            if op == "settings" { driver.settings(); reply(true,nil); return }
            guard m["confirmed"] as? Bool == true else { reply(nil,"请先确认重置。"); return }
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
        case "saveRows":
            guard var next=m["run"] as? Object, next["tasks"]==nil, let runID=next["id"] as? String,
                  let prior=snapshot, prior["id"] as? String==runID,
                  (prior["limit"] as? NSNumber)?.intValue==100,
                  (next["limit"] as? NSNumber)?.intValue==100,
                  var tasks=prior["tasks"] as? [Object], tasks.count==(m["count"] as? NSNumber)?.intValue,
                  let edits=m["edits"] as? [Object], edits.count<=tasks.count else {
                reply(nil,"原批次已变化，已中止保存。");return
            }
            var updated=Set<Int>()
            for row in edits {
                guard let n=(row["number"] as? NSNumber)?.intValue,n>0,n<=tasks.count,updated.insert(n-1).inserted,
                      let key=tasks[n-1]["id"] as? String, row["id"] as? String==key,
                      ["question","mode","issue","risk"].allSatisfy({row[$0] as? String==tasks[n-1][$0] as? String})
                      else {reply(nil,"题号或题目内容变化，未保存增量。");return}
                tasks[n-1]=row
            }
            if let key=verifiedGroups[runID] ?? prior["verifiedGroupID"] as? String {next["verifiedGroupID"]=key}
            next["tasks"]=tasks
            let run=next, changes=updated
            background({ value,error in
                if error==nil { self.snapshot=run }
                reply(value,error)
            }) {try Library.save(run,changed:changes);return true}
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
                    return ["name": Evidence.scrub(url.lastPathComponent),"rows":rows] as Object
                }
            }
        case "export":
            let format = (m["format"] as? String) ?? "csv"
            let json = format == "json", html = format == "html"
            let p = NSSavePanel()
            p.allowedContentTypes = [json ? .json : html ? .html : .commaSeparatedText]
            let labels = ["template":"题集模板","questions":"逐题结果","usage":"用量","times":"时间明细",
                          "calls":"逐次调用","errors":"错误明细","people":"意图与使用者"]
            let category = labels[m["category"] as? String ?? ""] ?? "评测结果"
            p.nameFieldStringValue = json ? "BuddyBench-脱敏记录.json" : html ? "BuddyBench-评测报告.html" : "BuddyBench-" + category + ".csv"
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
            let priorTime = driver.sentAt
            let priorRows = rows.filter { row in
                guard let priorTime,(row["sentAt"] as? NSNumber)?.int64Value==priorTime,
                      let key=row["id"] as? String,dispatched.contains(key),
                      row["delivery"] as? String=="sent",row["noResend"] as? Bool==true,
                      (row["bindingIssue"] as? String ?? "").isEmpty else{return false}
                return true
            }
            driver.send(question:text, mode:mode, group:binding.name, existing:binding.id != nil, verifyPrevious:{ old,scene in
                guard let priorTime,priorRows.count==1,let row=priorRows.first,
                      let submitted=row["question"] as? String,submitted.utf8.elementsEqual(old.utf8),
                      let env=row["environment"] as? Object,env["groupID"] as? String==binding.id,
                      env["mode"] as? String==scene,env["group"] as? String==binding.name,
                      env["application"] as? String=="微信小店",env["model"] as? String=="Hy4.1 flash",
                      let sid=(row["session"] as? String) ?? (row["allocatedSession"] as? String),
                      let baseline=rows.compactMap({$0["result"]as?Object}).first(where:{$0["groupVerified"] as? Bool==true})
                      else{return false}
                #if QUEUE_PROBE
                let proof=try Trace.scan(question:old,since:priorTime,session:sid,root:Driver.root)
                #else
                let proof=try Trace.scan(question:old,since:priorTime,session:sid)
                #endif
                if proof.isEmpty,row["session"]==nil,row["allocatedSession"]as?String==sid {return nil}
                guard proof.count==1,let found=proof.first,found["session"]as?String==sid,
                      found["groupVerified"]as?Bool==true,found["groupID"]as?String==binding.id,found["groupName"]as?String==binding.name,
                      found["mode"]as?String=="微信小店 · "+scene,["running","done"].contains(found["state"]as?String ?? ""),
                      found["writeSuspected"]as?Bool != true,found["rateLimited"]as?Bool != true,
                      ["account","applicationID","configuredModel","permissionMode"].allSatisfy({
                         (baseline[$0]as?String)?.isEmpty==false && found[$0]as?String==baseline[$0]as?String
                      }) else{return false}
                return true
            }, verifyGroup:{
                receipt.set(try binding.verifySelection())
            }) { hint, delivery in
                self.sending = false
                // A new, explicit batch confirmation can retry a blocked preflight
                // only if this attempt never typed into the client's editor.
                if delivery == .blocked { self.issued.remove(id) }
                if delivery == .sent, self.authorizedRun == runID { self.dispatched.insert(id) }
                if delivery != .sent { self.releaseBatch(stopCurrent:false) }
                var env = delivery == .sent ? self.driver.environment : [:]
                if let key = receipt.get() {
                    self.verifiedGroups[runID] = key
                    if self.authorizedRun == runID { self.boundGroup = key }
                    env["group"] = binding.name
                    env["groupID"] = key
                }
                var result: Object = ["problem":hint, "delivery":delivery.rawValue, "environment":env]
                result["sceneEvents"] = self.driver.sceneEvents
                if delivery == .sent { result["sentAt"] = self.driver.sentAt }
                reply(result,nil)
            }
        case "release", "cancel":
            releaseBatch(stopCurrent:op == "cancel" || m["interrupt"] as? Bool == true)
            if m["attention"] as? Bool == true && !NSApp.isActive {
                NSApp.requestUserAttention(.informationalRequest)
            }
            reply(true,nil)
        case "checkAllocation":
            // Only the just-sent row of a verified, high-concurrency batch can
            // use this path. It permits limited look-ahead, never a result.
            guard cap==100,!sending,let runID=authorizedRun,let group=boundGroup,let run=snapshot,
                  run["id"] as? String==runID,let rows=run["tasks"] as? [Object],
                  let record=rows.first(where:{$0["id"] as? String==id}),
                  dispatched.contains(id),!receipts.isEmpty,early[id]==nil,record["session"]==nil,
                  record["state"] as? String=="running",record["delivery"] as? String=="sent",
                  record["noResend"] as? Bool==true,record["question"] as? String==text,
                  rows.filter({($0["question"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines)==text.trimmingCharacters(in:.whitespacesAndNewlines)}).count==1,
                  let sent=(record["sentAt"] as? NSNumber)?.int64Value,sent==driver.sentAt,
                  let env=record["environment"] as? Object,let name=env["group"] as? String,
                  env["groupID"] as? String==group,name==GroupBinding.name(for:runID),
                  let visible=driver.visiblePrompt(text,group:name,sent:sent) else{reply(false,nil);return}
            let taken=Set(rows.compactMap{($0["session"] as? String)?.lowercased()}).union(early.values.map{$0.lowercased()})
            background({ value,_ in
                guard let proof=value as? Object,let sid=proof["session"] as? String,
                      self.authorizedRun==runID,self.boundGroup==group,!self.sending,self.driver.sentAt==sent,
                      self.receipts[id]==nil,self.dispatched.contains(id),self.early[id]==nil else{reply(false,nil);return}
                self.early[id]=sid
                reply(proof,nil)
            }) {
                #if QUEUE_PROBE
                let folder:URL?=Driver.root
                #else
                let folder:URL?=nil
                #endif
                guard let receipt=try Trace.allocation(question:text,submitted:sent,group:group,root:folder),
                      receipt["groupName"] as? String==name,let sid=receipt["session"] as? String,
                      !taken.contains(sid.lowercased()),visible() else{return false}
                return receipt
            }
        case "scan":
            guard !text.isEmpty, let since = (m["since"] as? NSNumber)?.int64Value, since > 0 else {
                reply(nil,"缺少本次发题时间。"); return
            }
            guard let task = m["taskID"] as? String, UUID(uuidString:task) != nil,
                  let tasks = snapshot?["tasks"] as? [Object],
                  let record = tasks.first(where:{ $0["id"] as? String == task }),
                  (record["since"] as? NSNumber)?.int64Value == since, record["question"] as? String == text,
                  (record["session"] as? String).map({ $0 == id }) ?? true,
                  id.isEmpty || !tasks.contains(where:{ $0["id"] as? String != task &&
                      ($0["session"] as? String)?.lowercased() == id.lowercased() }) else {
                reply(nil,"未能核对原题或该会话已被其他题占用。"); return
            }
            var target = record["environment"] as? Object
            if target == nil, record["manual"] as? Bool != true, let runID=snapshot?["id"] as? String,
               let key = verifiedGroups[runID] ?? snapshot?["verifiedGroupID"] as? String {
                target = ["group":GroupBinding.name(for:runID),"groupID":key]
            }
            guard let expected = target, let group = expected["group"] as? String, !group.isEmpty else {
                reply(nil,"缺少发题时的分组凭据。请在 WorkBuddy 核对原会话，禁止重新发送。"); return
            }
            let reserved = Set(tasks.filter { $0["id"] as? String != task }.compactMap { ($0["session"] as? String)?.lowercased() })
            let otherAllocations = Set(tasks.compactMap { row -> String? in
                guard let key = row["id"] as? String, key != task else { return nil }
                return (row["allocatedSession"] as? String ?? early[key])?.lowercased()
            })
            let allocated = (record["allocatedSession"] as? String ?? early[task])?.lowercased()
            let currentRun = authorizedRun
            let taskID = record["id"] as? String
            let cache = currentRun != nil && !id.isEmpty && record["state"] as? String=="running" ? liveRows : nil
            readTranscript(firstReceipt:id.isEmpty,{ value, error in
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
                let matches = try Trace.scan(question:text,since:since,session:id,excluding:id.isEmpty ? reserved : [],live:cache)
                let candidates=try GroupBinding.scoped(matches,expected:expected)
                guard !candidates.contains(where:{ otherAllocations.contains(($0["session"] as? String ?? "").lowercased()) }) else {
                    throw Failure("本题回执与其他题的新会话冲突，未继续发题。请核对已发会话，不能重发。")
                }
                if let allocated,candidates.contains(where:{($0["session"] as? String)?.lowercased() != allocated}){
                    throw Failure("新会话与首条原题记录不一致，已暂停。请核对已发会话，不能重发。")
                }
                return candidates.filter {
                    !reserved.contains(($0["session"] as? String ?? "").lowercased())
                }.map { row -> Object in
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
