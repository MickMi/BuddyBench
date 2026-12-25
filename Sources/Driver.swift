import AppKit
import ApplicationServices

/// Only the user's foreground WorkBuddy window can receive AX actions.
/// Navigation and submission use verified accessibility controls. Unicode
/// input is posted only to this process, without shortcuts or the clipboard.
final class Driver {
    private let bundleID = "com.tencent.workbuddy.mac"
    private let worker = DispatchQueue(label: "BuddyBench.WorkBuddyAX", qos: .userInitiated)
    private var active: Attempt?
    enum Delivery: String { case blocked, drafted, uncertain, sent }
    private var pendingReply: ((String, Delivery) -> Void)?
    private var bound: Target?
    private var preview: Preview?
    private var confirmed: Preview?
    private struct Preview {
        let id: String
        let pid: pid_t
        let window: AXUIElement
        let application: String
        let model: String
        let general: Bool
        let mode: String
    }

    // Read the displayed target without activating WorkBuddy or sending events.
    // During the review the user can still return to WorkBuddy to change it.
    func previewTarget(_ callback: @escaping ([String:String]) -> Void) {
        preview = nil
        guard active == nil, let host = running, AXIsProcessTrusted() else { callback([:]); return }
        let pid = host.processIdentifier
        worker.async {
            let details = try? Attempt().readPreview(pid: pid)
            DispatchQueue.main.async {
                self.preview = details
                guard let details else { callback([:]); return }
                callback(["id":details.id,"application":details.application,"mode":details.mode,
                          "model":details.model.replacingOccurrences(of:"Select model: ",with:"")])
            }
        }
    }

    func confirmPreview(_ id: String) -> Bool {
        confirmed = nil
        guard !id.isEmpty else { return preview == nil }
        guard let preview, preview.id == id else { return false }
        confirmed = preview
        return true
    }

    // Set only after a verified send. A new batch can choose a different target.
    var environment: [String:String] {
        guard let target = bound else { return [:] }
        let identity = target.identity
        let prefix = "Select model: "
        let model = identity.model.hasPrefix(prefix) ? String(identity.model.dropFirst(prefix.count)) : identity.model
        return ["application": identity.application, "mode": identity.mode, "model": model, "group": target.group]
    }

    private var running: NSRunningApplication? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { !$0.isTerminated && $0.activationPolicy == .regular }
        return apps.count == 1 ? apps.first : nil
    }

    private var installation: URL? {
        running?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    func status() -> [String:Any] {
        let url = installation
        let version = url.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }
        return ["installed": url != nil, "running": running != nil, "ax": AXIsProcessTrusted(),
                "version": version ?? ""]
    }

    private func bringForward(_ app: NSRunningApplication) {
        if app.isActive { return }
        if #available(macOS 14, *) {
            NSApp?.yieldActivation(to: app)
            _ = app.activate(options: [])
        } else {
            _ = app.activate(options: [.activateIgnoringOtherApps])
        }
    }

    func open() {
        if let app = running {
            bringForward(app)
        } else if let url = installation {
            NSWorkspace.shared.openApplication(at: url, configuration: .init(), completionHandler: nil)
        }
    }

    func settings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func cancel() {
        active?.stop()
        active = nil
        bound = nil
        let reply = pendingReply
        pendingReply = nil
        reply?("已停止自动发送，发送状态不明，请在 WorkBuddy 核对是否已发出。", .uncertain)
    }

    func send(question: String, mode: String, group: String = "", existing: Bool = false,
              verifyGroup: @escaping () throws -> Void = {},
              completion: @escaping (String, Delivery) -> Void) {
        func refuse(_ reason: String) {
            DispatchQueue.main.async { completion(reason, .blocked) }
        }
        guard active == nil else { return refuse("上一题仍在准备中，请先核对当前任务。") }
        guard AXIsProcessTrusted() else { return refuse("请开启辅助功能，或手动在 WorkBuddy 中新建任务。") }
        guard let app = running else { return refuse("请先打开 WorkBuddy 并选择应用、模式和模型。") }
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !question.contains("\0") else { return refuse("题目内容无效，请检查原题。") }
        guard Grouping.valid(group), bound == nil || bound?.group == group else {
            return refuse("本批分组名称无效或已变化，请核对后再开始。")
        }
        let attempt = Attempt()
        active = attempt
        pendingReply = completion
        let previous = bound
        let expected = confirmed
        let pid = app.processIdentifier
        let bundle = bundleID
        bringForward(app)
        worker.async { [weak self] in
            var target: Target?
            var issue = ""
            do {
                target = try attempt.submit(pid: pid, bundle: bundle, previous: previous, expected: expected, question: question, mode: mode,
                                            group: group, existing: existing || previous != nil, verifyGroup: verifyGroup)
            } catch let problem as Problem {
                issue = problem.message
            } catch {
                issue = "无法核对 WorkBuddy 当前任务，请手动检查。"
            }
            let result = (target, issue, attempt.delivery)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.active === attempt else { return }
                self.active = nil
                self.pendingReply = nil
                if let target = result.0 { self.bound = target }
                completion(result.1, result.2)
            }
        }
    }

    private struct Problem: Error {
        let message: String
        init(_ text: String) { message = text }
    }

    private struct Target {
        let pid: pid_t
        let window: AXUIElement
        let identity: Identity
        let group: String
        let baselineMode: String
    }

    enum Grouping {
        static let empty = "选择分组"
        static let create = "新建分组"

        static func valid(_ name: String) -> Bool {
            ![empty, create].contains(name) && name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
                name.rangeOfCharacter(from: .controlCharacters) == nil
        }

        static func matches(_ name: String, pickers: [String]) -> Bool {
            if name.isEmpty { return pickers.isEmpty || pickers == [empty] }
            return valid(name) && pickers == [name]
        }

        // Never create a replacement group on resume, or join a previous
        // batch because its title happens to match the newly generated title.
        static func choice(_ name: String, existing: Bool, labels: [String]) throws -> Int {
            let matching = labels.indices.filter { labels[$0] == name }
            guard valid(name), !name.isEmpty, matching.count == (existing ? 1 : 0) else {
                throw Problem("评测分组不存在或重名，未发送。请检查 WorkBuddy 分组。")
            }
            if let index = matching.first { return index }
            let options = labels.indices.filter { labels[$0] == create }
            guard options.count == 1, let index = options.first else {
                throw Problem("无法确认新建分组入口，未发送。")
            }
            return index
        }
    }

    /// The scene control has two signals on WorkBuddy 5.14. A synthetic
    /// AXPress can change AXValue alone. Never type into that partial state.
    enum Scene {
        // The group picker can restore the default scene asynchronously.
        // Require two matching samples, and only reselect on the same
        // verified, empty composer. This state never owns a Send action.
        struct Stability {
            enum Step { case sample, choose, ready }
            let desired: String
            private var matches = 0
            private var selections = 0
            init(_ desired: String) { self.desired = desired }

            mutating func observe(_ current: String?, safe: Bool) throws -> Step {
                guard safe else { throw Problem("任务分组、应用、模型或输入内容变化，未发题。") }
                if current == desired {
                    matches += 1
                    return matches >= 2 ? .ready : .sample
                }
                matches = 0
                guard let current, !current.isEmpty, !desired.isEmpty else { return .sample }
                guard selections < 2 else { throw Problem("分组内工作模式持续变化，未填写题目。") }
                selections += 1
                return .choose
            }
        }

        static func selected(values: [String], styled: [String], general: Bool) throws -> String {
            if general, values.isEmpty, styled.isEmpty { return "" }
            guard values.count == 1, values == styled, let label = values.first, !label.isEmpty else {
                throw Problem("工作模式的选中状态不一致，未填写题目。请重新打开空白任务。")
            }
            return label
        }

        static func target(_ request: String, application: String, fallback: String,
                           labels: [String], general: Bool) throws -> String {
            let parts = request.components(separatedBy: CharacterSet(charactersIn: "·/｜|"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let modes = parts.filter { $0 != application }
            let wanted = modes.first ?? fallback
            let matches = labels.filter { $0 == wanted }
            guard (request.isEmpty || !parts.isEmpty), parts.count <= 2, Set(parts).count == parts.count,
                  modes.count <= 1, (general && wanted.isEmpty && labels.isEmpty) ||
                    (!wanted.isEmpty && matches.count == 1) else {
                throw Problem("当前应用中未找到唯一的「\(request.isEmpty ? wanted : request)」工作模式，未发题。")
            }
            return wanted
        }
    }

    struct Identity: Equatable {
        let application: String
        let mode: String
        let model: String
        let general: Bool

        static func verified(home: Bool, webAreas: Int, editors: Int, buttons: Int,
                             apps: Set<String>, modes: Set<String>, models: Set<String>,
                             general: Bool, requested: String) throws -> Identity {
            guard home, webAreas == 1, editors == 1, buttons == 1,
                  apps.count == 1, let application = apps.first, !application.isEmpty,
                  models.count == 1, let model = models.first, !model.isEmpty, modes.count <= 1,
                  general || !(modes.first ?? "").isEmpty else {
                throw Problem("无法唯一识别新任务和发送控件，请手动打开目标新任务并核对。")
            }
            let selected = modes.first ?? ""
            let tokens = requested.components(separatedBy: CharacterSet(charactersIn: "·/｜|"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard (requested.isEmpty || !tokens.isEmpty),
                  tokens.allSatisfy({ $0 == application || $0 == selected }) else {
                throw Problem("未核实当前所选的 \(requested)，请检查 WorkBuddy 应用和模式。")
            }
            return Identity(application: application, mode: selected, model: model, general: general)
        }

        func matches(previous: Identity?, application: String, general: Bool,
                     modes: Set<String>, models: Set<String>) -> Bool {
            (previous == nil || previous == self) && application == self.application &&
                general == self.general && models == [model] && (modes.isEmpty || modes == [mode])
        }
    }

    // Consume before calling AX. An unanswered action is just as final as
    // a successful one. Don't hold the lock while the external app responds.
    final class Submission {
        private let lock = NSLock()
        private var cancelled = false
        private var consumed = false

        func stop() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        func check() throws {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { throw Problem("已取消本题。") }
            if consumed { throw Problem("已尝试发送本题，不要重复发送。") }
        }

        func once(_ press: () -> Bool) throws {
            lock.lock()
            let available = !cancelled && !consumed
            consumed = true
            lock.unlock()
            guard available else { throw Problem("本题已取消或已尝试发送，不要重复发送。") }
            guard press() else { throw Problem("发送状态不明，请先查看 WorkBuddy 是否已有任务，不要重复发送。") }
        }
    }

    enum Composer {
        static let attachmentClasses: Set<String> = ["cr-input-ref", "cr-input-quote-card", "cr-chip-close-btn"]

        static func canType(authorized: Bool, enabled: Bool, focused: Bool?, sameFocus: Bool) -> Bool {
            authorized && enabled && focused == true && sameFocus
        }

        static func canSend(label: String, classes: [String]) -> Bool {
            ["发送","发送消息","Send","Send message"].contains(label) &&
                classes.contains("cr-send-button") && !classes.contains("cr-send-button--stop") &&
                !classes.contains("cr-send-button--sending")
        }

        // The only permitted action on a busy conversation is navigation
        // to New Task. The stop/approval controls are never actionable here.
        static func canLeaveBusy(_ group: String, previous: String?, selectedGroups: [String],
                                 blank: Bool, label: String, classes: [String]) -> Bool {
            !group.isEmpty && previous == group && selectedGroups == [group] && blank &&
                ["停止","Stop"].contains(label) && classes.contains("cr-send-button") &&
                classes.contains("cr-send-button--sending")
        }

        static func blank(value: String?, count: Int?, placeholder: String?) -> Bool {
            // WorkBuddy 5.14 can expose an empty editor as a placeholder
            // followed by a paragraph break. Never trim actual draft whitespace.
            guard let text = value, (count ?? text.utf16.count) == text.utf16.count else { return false }
            return text.isEmpty || (text == "\u{FEFF}\n" && !(placeholder ?? "").isEmpty)
        }

        static func matches(_ original: String, value: String?) -> Bool {
            guard let text = value, !original.isEmpty else { return false }
            return text == original || text == original + "\n" || text == "\u{FEFF}" + original ||
                text == "\u{FEFF}" + original + "\n" || text == original + "\u{FEFF}\n"
        }
    }

    private final class Attempt {
        private let submission = Submission()
        private var pid: pid_t = 0
        private var app: AXUIElement!
        private var window: AXUIElement!
        private(set) var delivery: Delivery = .blocked

        func stop() { submission.stop() }
        private func check() throws { try submission.check() }

        private func foreground() -> Bool {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && app.bool("AXFrontmost") == true
        }

        private func verifyWindow() throws {
            try check()
            guard foreground(), AXIsProcessTrusted(),
                  let current = app.element("AXFocusedWindow"), CFEqual(current, window),
                  window.bool("AXMinimized") != true, window.bool("AXModal") != true else {
                throw Problem("工作窗口已切换，请回到原 WorkBuddy 窗口核对。")
            }
        }

        private func verify(_ element: AXUIElement) throws {
            try verifyWindow()
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid,
                  let w = element.element("AXWindow"), CFEqual(w, window) else {
                throw Problem("无法确认控件所属的窗口，请手动核对。")
            }
            try check()
        }

        private func wait(_ seconds: Double) throws {
            let end = ProcessInfo.processInfo.systemUptime + seconds
            repeat {
                try check()
                Thread.sleep(forTimeInterval: 0.04)
            } while ProcessInfo.processInfo.systemUptime < end
        }

        private func verifyInput(_ input: AXUIElement) throws {
            try verify(input)
            let focus = app.element("AXFocusedUIElement")
            guard Composer.canType(authorized: AXIsProcessTrusted(), enabled: input.enabled,
                                   focused: input.bool("AXFocused"), sameFocus: focus.map { CFEqual($0, input) } == true) else {
                throw Problem("输入焦点已变化。")
            }
            try check()
        }

        // In WorkBuddy's rich editor setting AXValue can report success without
        // updating the draft. Let the editor process Unicode text as normal input.
        private func type(_ text: String, into input: AXUIElement, question: Bool = true) throws {
            for character in text {
                try verifyInput(input)
                let units = Array(String(character).utf16)
                guard units.count <= 20,
                      let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
                    throw Problem("当前题目无法安全填写。")
                }
                for event in [down, up] {
                    event.flags = []
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                }
                try check()
                if question { delivery = .drafted }
                down.postToPid(pid)
                up.postToPid(pid)
                Thread.sleep(forTimeInterval: 0.006)
            }
        }

        func readPreview(pid: pid_t) throws -> Preview {
            self.pid = pid
            app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.4)
            guard let w = app.element("AXFocusedWindow") ?? (app.attribute("AXWindows") as? [AXUIElement])?.first,
                  w.string("AXRole") == "AXWindow", w.bool("AXMinimized") != true else {
                throw Problem("无法预览当前应用。")
            }
            window = w
            let page = try inspect(readOnly:true)
            guard page.apps.count == 1, page.models.count == 1, let model = page.models.first,
                  !page.application.isEmpty, page.webAreas == 1 else {
                throw Problem("无法预览当前环境。")
            }
            return Preview(id:UUID().uuidString,pid:pid,window:w,application:page.application,model:model,
                           general:page.general,mode:(try? page.selectedScene()) ?? "")
        }

        func submit(pid: pid_t, bundle: String, previous: Target?, expected: Preview?, question: String, mode: String,
                    group: String, existing: Bool, verifyGroup: () throws -> Void) throws -> Target {
            self.pid = pid
            app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.6)
            // Electron may have no AXWindows list while in the background.
            // Enable its tree first, then raise only this process's focused window.
            guard let owner = NSRunningApplication(processIdentifier: pid),
                  owner.bundleIdentifier == bundle, !owner.isTerminated else {
                throw Problem("WorkBuddy 已退出，请重新打开。")
            }
            try check()
            if app.bool("AXManualAccessibility") != true {
                _ = app.set("AXManualAccessibility", kCFBooleanTrue)
                try wait(0.16)
            }
            var stable = 0
            for tick in 0..<40 {
                try check()
                stable = foreground() ? stable + 1 : 0
                if stable == 4 { break }
                if tick == 2, stable == 0, !owner.isTerminated {
                    if let focused = app.element("AXFocusedWindow"),
                       focused.string("AXRole") == "AXWindow", focused.bool("AXModal") != true,
                       previous.map({ $0.pid == pid && CFEqual($0.window, focused) }) ?? true {
                        _ = AXUIElementPerformAction(focused, kAXRaiseAction as CFString)
                    }
                    try check()
                    _ = app.set("AXFrontmost", kCFBooleanTrue)
                }
                try wait(0.08)
            }
            guard stable == 4, foreground(), let win = app.element("AXFocusedWindow"),
                  win.string("AXRole") == "AXWindow" else {
                throw Problem("请将目标 WorkBuddy 主窗口置于前台，或手动新建任务。")
            }
            window = win
            if let prev = previous, prev.pid != pid || !CFEqual(win, prev.window) {
                throw Problem("WorkBuddy 窗口已变化，请重新核对评测环境。")
            }
            try verifyWindow()
            let before = try inspect()
            guard before.apps.count == 1, !before.application.isEmpty, before.webAreas == 1, before.models.count == 1 else {
                throw Problem("无法识别 WorkBuddy 当前应用和模型，请展开侧栏并核对。")
            }
            if let pinned = expected, pinned.pid != pid || !CFEqual(pinned.window,win) ||
                pinned.application != before.application || pinned.general != before.general || before.models != [pinned.model] {
                throw Problem("应用、窗口或模型与开始前的核对结果不一致。请检查后重新开始。")
            }
            if let prev = previous, before.application != prev.identity.application ||
                before.general != prev.identity.general || before.models != [prev.identity.model] {
                throw Problem("WorkBuddy 应用或模型与开始时不一致，请切回原环境。")
            }
            guard before.canNavigate(group, previous: previous?.group) else {
                throw Problem("检测到其他任务、草稿或未确认的窗口。请保留原内容，另开空白任务。")
            }
            var page = before
            if !before.home {
                // The side bar may still be rendering the previous response.
                // Retry only the dedicated New Task tab, never the Send action.
                for pass in 0..<2 {
                    guard !page.home, page.application == before.application, page.models == before.models,
                          page.canNavigate(group, previous: previous?.group),
                          page.create.count == 1, let create = page.create.first, create.enabled else {
                        throw Problem("未能核对「新建任务」入口，请打开目标应用的空白任务。")
                    }
                    try verify(create)
                    guard page.isNewTask(create), create.press() == .success else {
                        throw Problem("无法确认已切到新任务，请核对 WorkBuddy。")
                    }
                    try wait(0.22)
                    for _ in 0..<8 {
                        page = try inspect()
                        if page.home { break }
                        try wait(0.13)
                    }
                    if page.home { break }
                    guard pass == 0, previous != nil, page.selectedGroups == [group] else {
                        throw Problem("WorkBuddy 尚未打开空白任务，未发送。")
                    }
                }
            }
            for _ in 0..<10 {
                if page.home && page.idle && page.models.count == 1 && (try? page.selectedScene()) != nil { break }
                try wait(0.13)
                page = try inspect()
            }
            guard page.home, page.idle, page.apps == before.apps, page.models == before.models,
                  page.general == before.general else {
                throw Problem("未能确认空白新任务、应用和模型。请保留草稿，检查 WorkBuddy。")
            }
            let initial = try page.selectedScene()
            let baselineMode = previous?.baselineMode ?? expected.flatMap { $0.mode.isEmpty ? nil : $0.mode } ?? initial
            let wanted = try Scene.target(mode, application: page.application, fallback: baselineMode,
                                          labels: page.scenes.map { $0.label }, general: page.general)
            // Resolve the requested label now, but do not click a scene
            // until the group has been selected and its stable ID verified.
            if !group.isEmpty {
                try prepareGroup(group, existing: existing, page: page)
            }
            do { try verifyGroup() } catch { throw Problem(error.localizedDescription) }
            let context = try confirmedComposer(wanted: wanted, request: mode, before: before, group: group)
            page = context.page
            let identity = context.identity
            let input = context.input
            do { try verifyGroup() } catch { throw Problem(error.localizedDescription) }
            try verifyInput(input)
            guard input.blank, page.idle, page.hasGroup(group) else {
                throw Problem("输入焦点或草稿已变化，未填写题目。")
            }
            do {
                try type(question, into: input)
                // Accessibility values and the enabled state can lag behind the
                // rendered text. Poll without ever replaying the input.
                for _ in 0..<20 {
                    try wait(0.08)
                    try verifyInput(input)
                    if input.matches(question) && page.send.first?.enabled == true { break }
                }
                let ready = try inspect()
                guard try ready.identity(mode) == identity, ready.hasGroup(group),
                      let editor = ready.editors.first, CFEqual(input, editor),
                      let submit = ready.send.first, CFEqual(page.send[0], submit),
                      submit.enabled, Composer.canSend(label: submit.label, classes: submit.classes),
                      input.matches(question) else {
                    throw Problem("输入内容或发送目标无法确认。")
                }
                try verify(submit)
                try verifyInput(input)
                guard input.matches(question), submit.enabled, ready.hasGroup(group),
                      Composer.canSend(label: submit.label, classes: submit.classes) else {
                    throw Problem("发送前界面发生变化。")
                }
                try verifyWindow()
                do { try verifyGroup() } catch { throw Problem(error.localizedDescription) }
                try verifyInput(input)
                guard input.matches(question), submit.enabled, ready.hasGroup(group),
                      Composer.canSend(label: submit.label, classes: submit.classes) else {
                    throw Problem("提交前原题或工作窗口已变化，未发送。")
                }
                try check()
                try submission.once {
                    delivery = .uncertain
                    return submit.press() == .success
                }
            } catch {
                if delivery == .drafted { throw Problem("已尝试填写原题，未点击发送。请核对应用、模式和输入内容后手动处理。") }
                throw error
            }
            delivery = .sent
            return Target(pid: pid, window: win, identity: identity, group: group, baselineMode: baselineMode)
        }

        private func confirmedComposer(wanted: String, request: String, before: Page, group: String) throws
            -> (page: Page, identity: Identity, input: AXUIElement) {
            var stability = Scene.Stability(wanted)
            var pass = 0
            while pass < 12 {
                pass += 1
                if pass > 1 { try wait(0.14) }
                let page = try inspect()
                let safe = page.home && page.idle && page.apps == before.apps && page.webAreas == 1 &&
                    page.general == before.general && page.models == before.models && page.hasGroup(group)
                switch try stability.observe(try? page.selectedScene(), safe: safe) {
                case .sample: continue
                case .choose:
                    try selectScene(wanted, on: page, group: group)
                    continue
                case .ready: break
                }
                let identity = try page.identity(request)
                guard identity.mode == wanted, let input = page.editors.first else {
                    throw Problem("未能核对分组内的工作模式和输入框。")
                }
                try verify(input)
                guard input.bool("AXFocused") == true || input.set("AXFocused", kCFBooleanTrue) == .success else {
                    throw Problem("无法聚焦 WorkBuddy 输入框，请手动填入题目。")
                }
                try wait(0.16)
                let focused = try inspect()
                guard focused.home, focused.hasGroup(group), focused.idle,
                      focused.apps == page.apps, focused.models == page.models, focused.general == page.general,
                      let current = focused.editors.first, CFEqual(current, input) else {
                    throw Problem("工作窗口、分组或草稿有变化，未填写题目。")
                }
                if (try? focused.selectedScene()) != wanted { continue }
                guard try focused.identity(request) == identity else {
                    throw Problem("聚焦后未核实指定模式，未填写题目。")
                }
                try verifyInput(input)
                return (focused,identity,input)
            }
            throw Problem("无法确认分组内的工作模式已稳定，请核对后继续。")
        }

        private func selectScene(_ wanted: String, on page: Page, group: String) throws {
            let candidates = page.scenes.filter { $0.label == wanted }
            guard page.homeSlot, page.idle, page.hasGroup(group), candidates.count == 1, let tab = candidates.first,
                  tab.enabled, tab.string("AXRole") == "AXRadioButton",
                  tab.classes.contains("wb-scene-tabs__pill") else {
                throw Problem("未找到可切换的工作模式，未发题。")
            }
            try verify(tab)
            var point = CGPoint.zero
            var size = CGSize.zero
            guard let pos = tab.attribute("AXPosition"), let dim = tab.attribute("AXSize"),
                  CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(dim) == AXValueGetTypeID(),
                  AXValueGetValue(pos as! AXValue, .cgPoint, &point),
                  AXValueGetValue(dim as! AXValue, .cgSize, &size), size.width > 0, size.height > 0 else {
                throw Problem("无法核实模式选项的位置，未发题。")
            }
            let center = CGPoint(x: point.x + size.width / 2, y: point.y + size.height / 2)
            var hit: AXUIElement?
            guard center.x.isFinite, center.y.isFinite,
                  AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(center.x), Float(center.y), &hit) == .success else {
                throw Problem("请确保工作模式选项未被遮挡。")
            }
            for _ in 0..<7 {
                guard let current = hit, !CFEqual(current, tab) else { break }
                hit = current.element("AXParent")
            }
            guard hit.map({ CFEqual($0,tab) }) == true, page.idle, tab.label == wanted,
                  tab.classes.contains("wb-scene-tabs__pill"), tab.enabled,
                  let down = CGEvent(mouseEventSource:nil,mouseType:.leftMouseDown,mouseCursorPosition:center,mouseButton:.left),
                  let up = CGEvent(mouseEventSource:nil,mouseType:.leftMouseUp,mouseCursorPosition:center,mouseButton:.left) else {
                throw Problem("前台控件与工作模式不符，未点击。")
            }
            // A PID-directed mouse event does not change the active pill here.
            // Post a single pair only after validating the foreground hit test.
            try verify(tab)
            down.flags = []; up.flags = []
            down.post(tap:.cghidEventTap)
            up.post(tap:.cghidEventTap)
            for _ in 0..<12 {
                try wait(0.14)
                let after = try inspect()
                guard after.homeSlot, after.apps == page.apps, after.models == page.models,
                      after.general == page.general, after.hasGroup(group), after.idle else {
                    throw Problem("切换模式时应用、模型或输入框发生变化，未发题。")
                }
                if (try? after.selectedScene()) == wanted { return }
            }
            throw Problem("未能选中「\(wanted)」，本题没有发送。请检查当前工作模式。")
        }

        private func press(_ node: AXUIElement, message: String) throws {
            try verify(node)
            guard node.enabled else { throw Problem(message) }
            try check()
            guard node.press() == .success else { throw Problem(message) }
            try wait(0.23)
        }

        private func prepareGroup(_ name: String, existing: Bool, page: Page) throws {
            guard page.pickers.count == 1, let picker = page.pickers.first, !picker.label.isEmpty else {
                throw Problem("未找到分组选择器。请检查 WorkBuddy 是否支持任务分组。")
            }
            if page.hasGroup(name) {
                guard existing else { throw Problem("已有同名分组，请重新选择评测批次。") }
                return
            }
            try press(picker, message: "未能打开分组列表。")
            let menu = try inspect(allowing: .menu)
            guard menu.overlayCount == 1 else { throw Problem("未能核对分组列表。") }
            let index = try Grouping.choice(name, existing: existing, labels: menu.items.map { $0.label })
            let item = menu.items[index]
            guard item.label == (existing ? name : Grouping.create),
                  !existing || item.classes.contains("cr-workspace-picker-popover__item") else {
                throw Problem("分组列表已变化，未自动选择。")
            }
            try press(item, message: "无法选择评测分组，请核对分组列表。")
            if existing { return }

            let dialog = try inspect(allowing: .editor)
            let input = try dialog.groupField()
            try verify(input)
            guard input.enabled, input.string("AXValue") == "",
                  input.bool("AXFocused") == true || input.set("AXFocused", kCFBooleanTrue) == .success else {
                throw Problem("新建分组的名称栏不为空或不可编辑。")
            }
            try wait(0.16)
            try verifyInput(input)
            guard input.string("AXValue") == "" else { throw Problem("分组名称已变化。") }
            try type(name, into: input, question: false)
            try wait(0.20)
            let ready = try inspect(allowing: .editor)
            guard try CFEqual(ready.groupField(), input), input.string("AXValue") == name,
                  let save = ready.saves.first, save.label == "保存" else {
                throw Problem("分组名称或保存按钮未能核实，未保存。")
            }
            try verifyInput(input)
            try press(save, message: "无法核实保存结果，请先检查分组，避免重复创建。")
        }

        private enum Overlay { case menu, editor }

        private func inspect(allowing overlay: Overlay? = nil, readOnly: Bool = false) throws -> Page {
            if !readOnly { try verifyWindow() }
            var page = Page()
            var pending = [(window!, false)]
            var visited = 0
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while let (node, inside) = pending.popLast() {
                try check()
                visited += 1
                guard visited <= 4500, ProcessInfo.processInfo.systemUptime < deadline else {
                    throw Problem("界面内容较多，无法完整核对，请先手动打开新任务。")
                }
                let role = node.string("AXRole") ?? ""
                let classes = node.classes
                // Only the exact picker or its own group editor may be open.
                // Controls outside the verified subtree are never considered.
                var inOverlay = inside
                if role == "AXMenu" || classes.contains("space-editor-modal") {
                    let menu = overlay == .menu && role == "AXMenu" && classes.contains("cr-workspace-picker-dropdown")
                    let editor = overlay == .editor && role == "AXGroup" &&
                        classes.contains("space-editor-modal") && node.label == Grouping.create
                    guard !inside, menu || editor else { throw Problem("请先关闭 WorkBuddy 的其他弹窗。") }
                    page.overlayCount += 1
                    inOverlay = true
                } else if ["AXSheet","AXDialog","AXPopover"].contains(role) || node.bool("AXModal") == true {
                    throw Problem("检测到弹窗，请先在 WorkBuddy 中处理。")
                }
                if role == "AXPopUpButton", classes.contains("cr-workspace-picker") {
                    page.pickers.append(node)
                }
                if inside && overlay == .menu && role == "AXMenuItem" {
                    page.items.append(node)
                }
                if inside && overlay == .editor {
                    if role == "AXTextField" { page.fields.append(node) }
                    if role == "AXButton" && node.label == "保存" { page.saves.append(node) }
                    if role == "AXButton" && node.label == "关联电脑上的文件夹" { page.linkButtons += 1 }
                    if ["AXCheckBox", "AXSwitch"].contains(role) && node.bool("AXValue") != false {
                        throw Problem("分组选项已变化，未保存。")
                    }
                }
                if classes.contains(where: { $0.hasPrefix("cr-permission-confirm") }) {
                    throw Problem("WorkBuddy 正在等待本人确认，请先处理。")
                }
                if classes.contains(where: Composer.attachmentClasses.contains) {
                    throw Problem("输入框中有附件或引用，未自动操作。请保留草稿并打开空白新任务。")
                }
                if classes.contains("wb-home-composer__input-slot") { page.homeSlot = true }
                if classes.contains("industry-template-switcher__trigger-label") {
                    if !node.label.isEmpty {
                        page.appLabels.insert(node.label)
                    } else {
                        let names = (node.attribute("AXChildren") as? [AXUIElement] ?? []).map { $0.label }.filter { !$0.isEmpty }
                        if names.count == 1 { page.appLabels.insert(names[0]) }
                    }
                }
                if classes.contains("industry-template-switcher__trigger--general") { page.general = true }
                if classes.contains("cr-model-selector__trigger"), !node.label.isEmpty {
                    page.models.insert(node.label)
                }
                if role == "AXRadioButton" && classes.contains("wb-scene-tabs__pill") {
                    page.scenes.append(node)
                    if node.bool("AXValue") == true { page.values.append(node.label) }
                    if classes.contains("wb-segmented__item--active") { page.styled.append(node.label) }
                }
                // WorkBuddy 5.14 renders the sidebar's New Task as role=tab.
                // Ignore workspace-specific + buttons with the same accessible name.
                if classes.contains("conversation-list-tab-button") &&
                    ["AXButton", "AXRadioButton", "AXTabButton"].contains(role) {
                    page.tabs.append(node)
                }
                if role == "AXButton" {
                    let label = node.label
                    if label.hasPrefix("Select model: ") { page.models.insert(label) }
                    if classes.contains("cr-send-button") {
                        if Composer.canSend(label: label, classes: classes) { page.send.append(node) }
                        else { page.otherControls.append(node) }
                    }
                    if classes.contains("collapsible-section-header") {
                        page.lastHeader = label
                        page.headers.append(label)
                    }
                    if classes.contains("conversation-agent-card"),
                       classes.contains(where: { $0.hasPrefix("_selected_") }) {
                        page.selectedGroups.append(classes.contains("conversation-agent-card--group-child") ? page.lastHeader : "")
                    }
                    if (classes.contains("industry-template-switcher__trigger--general") ||
                        classes.contains("industry-template-switcher__application-button")) && !label.isEmpty {
                        page.appButtons.insert(label)
                    }
                }
                if role == "AXTextArea" || (role == "AXTextField" && node.bool("AXMultiline") == true) {
                    page.editors.append(node)
                }
                // Never inspect embedded webviews or controls inside an editor.
                if role == "AXTextArea" || role == "AXTextField" { continue }
                if role == "AXWebArea" {
                    page.webAreas += 1
                    guard page.webAreas == 1 else { throw Problem("发现多个网页区域，请关闭预览或手动核对。") }
                }
                let children = node.attribute("AXChildren") as? [AXUIElement] ?? []
                pending.append(contentsOf: children.reversed().map { ($0, inOverlay) })
            }
            if !readOnly { try verifyWindow() }
            return page
        }
    }

    private struct Page {
        static let newTaskNames: Set<String> = ["新建任务","新任务","New Task","New task"]
        var pickers = [AXUIElement]()
        var overlayCount = 0
        var items = [AXUIElement]()
        var fields = [AXUIElement]()
        var saves = [AXUIElement]()
        var linkButtons = 0

        func hasGroup(_ name: String) -> Bool {
            Grouping.matches(name, pickers: pickers.map { $0.label })
        }

        func groupField() throws -> AXUIElement {
            guard overlayCount == 1, fields.count == 1, let input = fields.first,
                  input.string("AXPlaceholderValue") == "输入分组名称", linkButtons == 1, saves.count == 1 else {
                throw Problem("未能确认空白分组窗口，请检查是否关联了文件夹。")
            }
            return input
        }

        var tabs = [AXUIElement]()
        var create: [AXUIElement] { tabs.filter(isNewTask) }
        func isNewTask(_ tab: AXUIElement) -> Bool {
            guard tab.classes.contains("conversation-list-tab-button") else { return false }
            let label = tab.label
            return Self.newTaskNames.contains { title in
                label == title || (!application.isEmpty &&
                    (label == title + " " + application || label == title + application))
            }
        }
        var headers = [String]()
        var lastHeader = ""
        var selectedGroups = [String]()
        var otherControls = [AXUIElement]()
        var send = [AXUIElement]()
        func canNavigate(_ group: String, previous: String?) -> Bool {
            if idle { return true }
            guard !home, editors.count == 1, editors[0].enabled, send.isEmpty,
                  otherControls.count == 1, let control = otherControls.first,
                  headers.filter({ $0 == group }).count == 1 else { return false }
            return Composer.canLeaveBusy(group, previous: previous, selectedGroups: selectedGroups,
                                         blank: editors[0].blank, label: control.label, classes: control.classes)
        }
        var editors = [AXUIElement]()
        var idle: Bool {
            editors.count == 1 && editors[0].blank && editors[0].enabled &&
                otherControls.isEmpty && send.count == 1 && send[0].bool("AXEnabled") == false
        }
        var webAreas = 0
        var homeSlot = false
        var home: Bool {
            let known = create
            guard known.count == 1 else { return false }
            // The dedicated new-task composer can be exposed without
            // AXSelected on the tab in WorkBuddy 5.14.
            return homeSlot || (!values.isEmpty && (known[0].classes.contains("active") ||
                known[0].bool("AXSelected") == true || known[0].bool("AXValue") == true))
        }
        var general = false
        var appLabels = Set<String>()
        var appButtons = Set<String>()
        var apps: Set<String> { appLabels.isEmpty ? appButtons : appLabels }
        var scenes = [AXUIElement]()
        var values = [String]()
        var styled = [String]()
        func selectedScene() throws -> String {
            try Scene.selected(values: values, styled: styled, general: general)
        }
        var models = Set<String>()
        var application: String { apps.first ?? "" }

        func identity(_ requested: String) throws -> Identity {
            let selected = try selectedScene()
            return try Identity.verified(home: home, webAreas: webAreas, editors: editors.count, buttons: send.count + otherControls.count,
                                 apps: apps, modes: selected.isEmpty ? [] : [selected], models: models, general: general, requested: requested)
        }
    }
}

private extension AXUIElement {
    func attribute(_ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, key as CFString, &result) == .success else { return nil }
        return result
    }

    func element(_ key: String) -> AXUIElement? {
        guard let result = attribute(key), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    func bool(_ key: String) -> Bool? { (attribute(key) as? NSNumber)?.boolValue }
    func string(_ key: String) -> String? { attribute(key) as? String }
    var classes: [String] { attribute("AXDOMClassList") as? [String] ?? [] }
    var label: String {
        for key in ["AXTitle","AXDescription","AXValue"] {
            if let text = string(key)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
        }
        return ""
    }
    var blank: Bool {
        Driver.Composer.blank(value: string("AXValue"), count: (attribute("AXNumberOfCharacters") as? NSNumber)?.intValue,
                              placeholder: string("AXPlaceholderValue"))
    }
    func matches(_ original: String) -> Bool {
        Driver.Composer.matches(original, value: string("AXValue"))
    }
    var enabled: Bool { bool("AXEnabled") == true }
    func set(_ key: String, _ value: CFTypeRef) -> AXError {
        AXUIElementSetAttributeValue(self, key as CFString, value)
    }
    func press() -> AXError { AXUIElementPerformAction(self, kAXPressAction as CFString) }
}
