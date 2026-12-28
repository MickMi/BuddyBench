import AppKit
import ApplicationServices

/// Only the pinned WorkBuddy process and one verified window receive input.
/// No global keyboard/mouse, clipboard or foreground switching in a batch.
final class Driver {
    private let bundleID = "com.tencent.workbuddy.mac"
    private let worker = DispatchQueue(label: "BuddyBench.WorkBuddyAX", qos: .userInitiated)
    private var active: Attempt?
    private(set) var sentAt: Int64?
    private(set) var sceneEvents = [[String:Any]]()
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
        var mode: String
        let labels: [String]

        func unsupported(_ requests: [String], baseline: String?) -> [String] {
            Scene.unsupported(requests, application:application, fallback:baseline ?? mode,
                              labels:labels, general:general)
        }
    }

    // Read the displayed target without activating WorkBuddy or sending events.
    // During the review the user can still return to WorkBuddy to change it.
    func previewTarget(modes: [String], baseline: String?, _ callback: @escaping ([String:Any]) -> Void) {
        preview = nil
        guard active == nil, let host = running, AXIsProcessTrusted() else { callback([:]); return }
        let pid = host.processIdentifier
        worker.async {
            let details = try? Attempt().readPreview(pid: pid)
            DispatchQueue.main.async {
                self.preview = details
                guard let details else { callback([:]); return }
                callback(["id":details.id,"application":details.application,"mode":details.mode,"general":String(details.general),
                          "availableModes":details.labels, "unavailable":details.unsupported(modes,baseline:baseline),
                          "model":details.model.replacingOccurrences(of:"Select model: ",with:"")])
            }
        }
    }

    func confirmPreview(_ id: String, modes: [String], baseline: String?) -> Bool {
        confirmed = nil
        guard !id.isEmpty else { return false }
        guard var preview, preview.id == id, preview.unsupported(modes,baseline:baseline).isEmpty else { return false }
        if let baseline { preview.mode = baseline }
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
                "version": version ?? "", "desktopIssue": Background.desktopIssue ?? ""]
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

    // Read-only proof for the last submission. Capture on main and perform
    // the actual AX traversal on the I/O worker before the next send.
    func visiblePrompt(_ question:String, group:String, sent:Int64) -> (() -> Bool)? {
        guard let target=bound,active==nil,sentAt==sent,target.group==group,
              running?.processIdentifier==target.pid else{return nil}
        return { (try? Attempt().verifyUserMessage(target, question)) == true }
    }

    func send(question: String, mode: String, group: String = "", existing: Bool = false,
              verifyPrevious: @escaping (String,String) throws -> Bool? = {_,_ in false},
              verifyGroup: @escaping () throws -> Void = {},
              completion: @escaping (String, Delivery) -> Void) {
        sentAt = nil
        sceneEvents = []
        func refuse(_ reason: String) {
            DispatchQueue.main.async { completion(reason, .blocked) }
        }
        if let issue=Background.desktopIssue {return refuse(issue)}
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
        attempt.verifyPrevious=verifyPrevious
        pendingReply = completion
        let previous = bound
        let expected = confirmed
        let pid = app.processIdentifier
        let bundle = bundleID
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
                self.sceneEvents = attempt.sceneEvents
                if let target = result.0 { self.bound = target; self.sentAt = attempt.sentAt }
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
        let submittedText:String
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
        struct FocusRetry {
            private(set) var used = 0
            mutating func allow(background:Bool,sameEditor:Bool,tabFocused:Bool?) -> Bool {
                guard background, sameEditor, tabFocused == false, used < 2 else { return false }
                used += 1
                return true
            }
        }

        // A newly created task can briefly show the previous conversation's
        // scene while loading another per-scene draft. Never type while that
        // mode and the corresponding blank editor are still settling.
        struct HomeReadiness {
            private var observed: String?
            private var lastChange: TimeInterval = 0
            private var samples = 0
            mutating func ready(_ mode: String?, elapsed: TimeInterval, safe: Bool) throws -> Bool {
                guard safe, elapsed >= 0 else {
                    throw Problem("新任务载入时分组、应用、模型或空白输入框发生变化，未填写题目。")
                }
                if observed != mode || mode == nil {
                    observed = mode
                    lastChange = elapsed
                    samples = 0
                }
                samples += 1
                return mode != nil && elapsed >= 2.7 && elapsed - lastChange >= 0.6 && samples >= 3
            }
        }

        // A selected class can be left over from the previous session.
        // Re-pressing the same option need not update the new task's mode.
        static func needsFreshSelection(current:String, wanted:String, baseline:String, labels:[String]) -> Bool {
            current==wanted && wanted != baseline && baseline=="经营分析" &&
                labels==["经营分析","商品管理","订单与售后","素材生成"] && labels.contains(wanted)
        }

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

        // Electron can return its notification stack on the first hit at a
        // new position. Only two consecutive hits on the very same control
        // and rectangle may yield ONE click. Waiting never repeats a click.
        struct HitGate {
            enum Hit { case target, transient, blocked }
            enum Decision { case wait, click, stop }
            private var previous: CGRect?
            private var remaining = 8
            mutating func observe(_ hit: Hit, frame: CGRect, sameControl: Bool) -> Decision {
                guard remaining > 0, hit != .blocked, !frame.isEmpty,
                      frame.midX.isFinite, frame.midY.isFinite else { remaining = 0; return .stop }
                remaining -= 1
                if hit == .target, sameControl, previous == frame {
                    remaining = 0
                    return .click
                }
                previous = hit == .target ? frame : nil
                return remaining == 0 ? .stop : .wait
            }
        }

        static func selected(values: [String], styled: [String], general: Bool) throws -> String {
            if general, values.isEmpty, styled.isEmpty { return "" }
            guard values.count == 1, values == styled, let label = values.first, !label.isEmpty else {
                throw Problem("工作模式的选中状态不一致，未填写题目。请重新打开空白任务。")
            }
            return label
        }

        // Use the same exact matching rules at review, authorization and on
        // each new task. A different selected mode alone is never an error.
        static func unsupported(_ requests: [String], application: String, fallback: String,
                                labels: [String], general: Bool) -> [String] {
            var seen = Set<String>()
            return requests.filter { request in
                seen.insert(request).inserted && (try? target(request, application:application,
                    fallback:fallback, labels:labels, general:general)) == nil
            }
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

    // Only the read-only text of a right-hand user bubble in the message
    // list is evidence. A title, a draft or matching assistant text is not.
    enum PromptPath {
        case outside, list, right, userText
        func child(_ classes:[String]) -> PromptPath {
            if classes.contains("cr-message-list") {return .list}
            if self == .outside {return .outside}
            if classes.contains("cr-frame--left") {return .list}
            if classes.contains("cr-frame--right") {return .right}
            if classes.contains("cr-frame") {return .list}
            if self == .right && classes.contains(where:{$0.hasPrefix("_editableReadOnly_")}) {return .userText}
            return self
        }
    }

    enum Composer {
        static let attachmentClasses: Set<String> = ["cr-input-ref", "cr-input-quote-card", "cr-chip-close-btn"]

        // When WorkBuddy temporarily replaces the preceding task's composer,
        // there can be no model selector and no text field. Observe only that
        // previously verified conversation, never a dialog, another app,
        // another model, a draft, a permission or an ambiguous control.
        static func mayAwaitEditor(previous:Bool, sameApp:Bool, sameGroup:Bool,
                                  views:Int, editors:Int, models:Int, controls:Int,
                                  home:Bool, elapsed:TimeInterval) -> Bool {
            previous && sameApp && sameGroup && views == 1 && editors == 0 && models == 0 &&
                controls == 0 && !home && elapsed >= 0 && elapsed < 150
        }

        static func canType(authorized: Bool, enabled: Bool, focused: Bool?, sameFocus: Bool) -> Bool {
            authorized && enabled && focused == true && sameFocus
        }

        static func ownedFocus(reported:Bool?, locallyFocused:Bool, frontInClient:Bool, editorFocused:Bool, oneWindow:Bool) -> Bool {
            // A different focused element overrides every fallback signal.
            guard editorFocused else {return false}
            if let reported {return reported}
            return locallyFocused && frontInClient && oneWindow
        }

        static func ownedText(_ text:String, value:String?, selection:String?, delivery:Delivery,
                              sentAt:Int64?, background:Bool) -> Bool {
            guard background, sentAt == nil, delivery == .drafted, !text.isEmpty,
                  let value, let selection else { return false }
            return value.utf16.elementsEqual(text.utf16) && selection.utf16.elementsEqual(text.utf16)
        }

        // Never treat a pre-existing draft or a partial prefix as disposable.
        // This separate case requires an independently recorded prior turn.
        static func returnedText(_ text:String, value:String?, selection:String?, recorded:Bool,
                                 background:Bool, delivery:Delivery, sentAt:Int64?) -> Bool {
            guard delivery == .blocked,sentAt==nil,recorded,background,!text.isEmpty,
                  text.rangeOfCharacter(from:.newlines)==nil,let value,let selection else {return false}
            return text.utf16.elementsEqual(value.utf16) && text.utf16.elementsEqual(selection.utf16)
        }

        // The button can report focus before AXFocusedUIElement leaves the
        // editor. Only the original local editor-to-button transition may wait.
        enum SendFocus {
            enum Step { case ready, observe, stop }
            static func step(unchanged:Bool, delivery:Delivery, sentAt:Int64?, elapsed:TimeInterval,
                             button:Bool, editor:Bool, responderIsButton:Bool?, responderIsEditor:Bool,
                             localFocus:Bool, hit:Scene.HitGate.Hit) -> Step {
                guard unchanged, delivery == .drafted, sentAt==nil, elapsed>=0, elapsed<=2,
                      hit != .blocked, responderIsButton != false || responderIsEditor else {return .stop}
                if button && !editor && (responderIsButton ?? localFocus) && !responderIsEditor && hit == .target {
                    return .ready
                }
                return .observe
            }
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

        // Only a read-back predicate. Never submit a prefix or retype it.
        static func mayStillRender(_ original:String, value:String) -> Bool {
            guard !original.isEmpty else {return false}
            if matches(original,value:value) {return true}
            var partial=value[...]
            if partial.first=="\u{FEFF}" {partial=partial.dropFirst()}
            if partial.hasSuffix("\u{FEFF}\n"){partial=partial.dropLast(2)}
            else if partial.last=="\n" {partial=partial.dropLast()}
            return !partial.isEmpty && original.utf8.starts(with:partial.utf8)
        }

        static func matches(_ original: String, value: String?) -> Bool {
            guard let text = value, !original.isEmpty else { return false }
            return text == original || text == original + "\n" || text == "\u{FEFF}" + original ||
                text == "\u{FEFF}" + original + "\n" || text == original + "\u{FEFF}\n"
        }
    }

    /// Resolve the one AX window without capturing screen content. Target
    /// only its process. A hidden or minimized editor has no usable key view.
    enum Background {
        // On lock macOS can temporarily return the application itself for
        // AXFocusedWindow. Reject that state before inspecting or touching AX.
        static func desktopIssue(_ info: [String:Any]?) -> String? {
            guard let info, (info[kCGSessionOnConsoleKey as String] as? Bool) == true else {
                return "无法核实当前 Mac 桌面。请切回原登录用户并核对任务窗口。"
            }
            if let value=info["CGSSessionScreenIsLocked"], (value as? Bool) != false {
                return "Mac 已锁屏，发题已暂停。请解锁后核对原任务窗口、草稿和会话，再继续发题。"
            }
            return nil
        }
        static var desktopIssue: String? {
            desktopIssue(CGSessionCopyCurrentDictionary() as? [String:Any])
        }
        static func requireDesktop() throws {
            if let issue=desktopIssue {throw Problem(issue)}
        }
        struct Window:Equatable {
            let number:Int
            let frame:CGRect
            let onScreen:Bool
        }
        enum Presence { case ready, wait, blocked }
        static func presence(original:Window, current:Window, listed:Bool, empty:Bool,
                             elapsed:TimeInterval) -> Presence {
            guard elapsed>=0,elapsed<1800,original.number==current.number,original.frame==current.frame
            else {return .blocked}
            if current.onScreen && listed && !empty {return .ready}
            if empty && !listed && !current.onScreen {return .wait}
            // AX and WindowServer can report a Space transition a frame apart.
            if empty != listed {return .wait}
            return .blocked
        }
        // Other Spaces can hide a window from AXWindows without hiding the
        // application. Bind both the AX object and a unique WindowServer id.
        static func canUseOtherSpace(existing:Bool, pinned:Bool, application:String, model:String,
                                     general:Bool, group:String, previous:Window, current:Window,
                                     empty:Bool, inactive:Bool) -> Bool {
            existing && pinned && !general && application=="微信小店" && model=="Select model: Hy4.1 flash" &&
            Grouping.valid(group) && !group.isEmpty && previous==current && !current.onScreen && empty && inactive
        }
        // AXFrontmost can survive a window refresh in the background. That
        // flag alone is not evidence that this attempt owns the local focus.
        static func ownsFocus(clientFront: Bool, local: Bool, foreground: Bool) -> Bool {
            clientFront && (local || foreground)
        }
        static func retryWindowRead(_ status: AXError, attempt:Int, pinned:Bool) -> Bool {
            status == .cannotComplete && pinned && attempt < 2
        }
        static func sameWindow(_ pinned:Window, _ current:Window, listed:Bool, empty:Bool, inactive:Bool) -> Bool {
            guard inactive,pinned.number==current.number,pinned.frame==current.frame else {return false}
            return current.onScreen ? (listed && !empty) : (!pinned.onScreen && !listed && empty)
        }
        static func match(_ rect:CGRect,pid:pid_t,windows:[[String:Any]]) -> Window? {
            guard pid>0, !rect.isEmpty, rect.minX.isFinite,rect.minY.isFinite else {return nil}
            let hits=windows.compactMap { item -> Window? in
                guard (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value==pid,
                      (item[kCGWindowLayer as String] as? NSNumber)?.intValue==0,
                      let bounds=item[kCGWindowBounds as String] as? NSDictionary, let box=CGRect(dictionaryRepresentation:bounds),
                      abs(box.minX-rect.minX)<2, abs(box.minY-rect.minY)<2,
                      abs(box.width-rect.width)<2, abs(box.height-rect.height)<2,
                      let number=(item[kCGWindowNumber as String] as? NSNumber)?.intValue, number>0 else {return nil}
                return Window(number:number,frame:box,onScreen:(item[kCGWindowIsOnscreen as String] as? Bool)==true)
            }
            return hits.count==1 ? hits.first : nil
        }
        static func window(_ element:AXUIElement,pid:pid_t) throws -> Window {
            guard let rect=element.sceneFrame,
                  let windows=CGWindowListCopyWindowInfo([.optionAll,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]],
                  let result=match(rect,pid:pid,windows:windows)
            else {throw Problem("未能唯一核实 WorkBuddy 工作窗口。请保留原窗口后继续。")}
            return result
        }
        static func focusEvent(_ type:NSEvent.EventSubtype,window:Int,pid:pid_t) -> Bool {
            guard desktopIssue==nil, let event=NSEvent.otherEvent(with:.appKitDefined,location:.zero,modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window,context:nil,
                subtype:type.rawValue,data1:0,data2:0)?.cgEvent else {return false}
            event.postToPid(pid)
            return true
        }

    }

    private final class Attempt {
        var verifyPrevious:(String,String) throws -> Bool? = {_,_ in false}
        private let submission = Submission()
        private var pid: pid_t = 0
        private var app: AXUIElement!
        private var window: AXUIElement!
        private(set) var delivery: Delivery = .blocked
        private(set) var sentAt: Int64?
        private(set) var sceneEvents = [[String:Any]]()

        func stop() { submission.stop() }
        private func check() throws { try submission.check() }

        private var native:Background.Window?
        // A complete editor update took over three minutes in a real
        // off-Space window. Bound the wait, never repeat the underlying action.
        private static let refreshBudget:TimeInterval=420
        private var otherSpace:Background.Window?
        private var onOtherSpace:Bool {otherSpace != nil}
        private var localFocus=false
        private var focusCount=0

        // Only wait before touching this task. A window covered by another
        // application remains on this Space. An off-Space window may instead
        // report the menu bar for every hit test, even with AXFocusedWindow set.
        private func awaitOriginalSpace(existing:Bool, group:String, previous:Target?, expected:Preview?) throws {
            try verifyWindow()
            let original=try Background.window(window,pid:pid)
            let mark=ProcessInfo.processInfo.systemUptime
            let at=Int64(Date().timeIntervalSince1970*1000)
            var held=false, matches=0
            defer {
                if held && !onOtherSpace {
                    sceneEvents.append(["kind":"editorWait","label":"等待原任务窗口回到当前桌面","at":at,
                        "end":Int64(Date().timeIntervalSince1970*1000),"reason":"只读核对原窗口，期间未输入或发送"])
                }
            }
            while true {
                try verifyWindow()
                let elapsed=ProcessInfo.processInfo.systemUptime-mark
                guard let visible=app.attribute("AXWindows") as? [AXUIElement],
                      let owner=NSRunningApplication(processIdentifier:pid),!owner.isHidden,
                      let front=NSWorkspace.shared.frontmostApplication?.processIdentifier else {
                    throw Problem("无法确认 WorkBuddy 所在桌面，请核对原窗口。")
                }
                let current=try Background.window(window,pid:pid)
                let present=visible.contains(where:{CFEqual($0,window)})
                let state=Background.presence(original:original,current:current,listed:present,
                                              empty:visible.isEmpty,elapsed:elapsed)
                if state == .wait && elapsed>=0.6 && elapsed<1800,
                   Background.canUseOtherSpace(existing:existing,
                      pinned:previous.map({$0.pid==pid && $0.group==group && CFEqual($0.window,window)}) ??
                        expected.map({$0.pid==pid && CFEqual($0.window,window)}) ?? false,
                      application:previous?.identity.application ?? expected?.application ?? "",
                      model:previous?.identity.model ?? expected?.model ?? "",
                      general:previous?.identity.general ?? expected?.general ?? true,group:group,
                      previous:original,current:current,empty:visible.isEmpty,inactive:front != pid && !owner.isActive) {
                    otherSpace=current
                    return
                }
                switch state {
                case .ready:
                    if !held {return}
                    // If the user switched into WorkBuddy, do not take over the editor.
                    matches = front != pid && !owner.isActive ? matches+1 : 0
                    if matches>=2 {return}
                case .wait:
                    matches=0
                case .blocked:
                    throw Problem("无法确认原任务窗口仍在当前桌面。请切回原桌面，检查分组和输入框后再继续。")
                }
                held=true
                try wait(elapsed<4 ? 0.35 : 1.5)
            }
        }

        private func beginWindow() throws {
            try verifyWindow()
            native=try Background.window(window,pid:pid)
            guard native?.onScreen==true || (otherSpace != nil && otherSpace==native) else {throw Problem("WorkBuddy 已离开当前桌面，未输入。请切回原桌面再继续。")}
            if !onOtherSpace {try focusLocally()}
        }
        // Post only to the verified WorkBuddy process. Do not call activate,
        // raise the window, manipulate the pointer or restore another app.
        private func focusLocally() throws {
            guard let target=native else {throw Problem("未建立工作窗口绑定。")}
            try verifyWindow()
            let clientFront=app.bool("AXFrontmost")==true
            let actual=NSWorkspace.shared.frontmostApplication?.processIdentifier
            if Background.ownsFocus(clientFront:clientFront,local:localFocus,foreground:actual==pid) {return}
            guard let actual,actual != pid,focusCount<4,
                  NSRunningApplication(processIdentifier:pid)?.isActive==false,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier==actual,
                  try Background.window(window,pid:pid)==target,
                  Background.focusEvent(.applicationActivated,window:target.number,pid:pid)
            else {throw Problem("无法保持 WorkBuddy 后台输入。请保留原任务窗口后继续。")}
            localFocus=true
            focusCount+=1
            for _ in 0..<12 {
                try wait(0.04)
                try verifyWindow()
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier==actual,
                      NSRunningApplication(processIdentifier:pid)?.isActive==false else {
                    throw Problem("建立局部焦点时前台窗口有变化。")
                }
                if app.bool("AXFrontmost")==true {return}
            }
            throw Problem("WorkBuddy 没有接受后台焦点。请展开原任务窗口后继续。")
        }
        private func endWindow() {
            guard localFocus,Background.desktopIssue==nil,let target=native,let current=app.element("AXFocusedWindow"),CFEqual(current,window),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier != pid,
                  NSRunningApplication(processIdentifier:pid)?.isActive==false else {return}
            _=Background.focusEvent(.applicationDeactivated,window:target.number,pid:pid)
            localFocus=false
        }
        private func readWindowField(_ node:AXUIElement, _ key:String) throws -> CFTypeRef? {
            for attempt in 0...2 {
                var value:CFTypeRef?
                let status=AXUIElementCopyAttributeValue(node,key as CFString,&value)
                if status == .success {return value}
                guard Background.retryWindowRead(status,attempt:attempt,pinned:native != nil),
                      let pin=native,pin.onScreen,!onOtherSpace,
                      let host=NSRunningApplication(processIdentifier:pid),!host.isHidden,!host.isTerminated,!host.isActive,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier != pid,
                      try Background.window(window,pid:pid)==pin else{return nil}
                try wait(0.10)
                try Background.requireDesktop()
            }
            return nil
        }
        private func verifyWindow() throws {
            try check()
            try Background.requireDesktop()
            guard AXIsProcessTrusted(),let host=NSRunningApplication(processIdentifier:pid),!host.isTerminated,
                  host.bundleIdentifier=="com.tencent.workbuddy.mac",
                  let current=try readWindowField(app,"AXFocusedWindow"),CFEqual(current,window),
                  try readWindowField(window,"AXRole") as? String=="AXWindow",
                  window.bool("AXMinimized") != true,window.bool("AXModal") != true,
                  !host.isHidden,app.bool("AXHidden") != true else {
                throw Problem("WorkBuddy 窗口已隐藏、最小化或变化。请恢复原窗口后再继续。")
            }
            if let pin=native {
                guard let wins=app.attribute("AXWindows") as? [AXUIElement] else {
                    throw Problem("无法核实原任务窗口。")
                }
                let listed=wins.contains(where:{CFEqual($0,window)})
                if onOtherSpace {
                    guard let front=NSWorkspace.shared.frontmostApplication?.processIdentifier,
                          !host.isHidden,host.bundleIdentifier=="com.tencent.workbuddy.mac",
                          Background.sameWindow(pin,try Background.window(window,pid:pid),
                            listed:listed,empty:wins.isEmpty,inactive:front != pid && !host.isActive) else {
                        throw Problem("原窗口或前台状态已变，请核实分组、草稿与会话。")
                    }
                } else if !listed {
                    throw Problem("WorkBuddy 已离开当前桌面。请回到原桌面核对草稿和会话。")
                }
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
            try focusLocally()
            try verify(input)
            let focus=app.element("AXFocusedUIElement")
            // AppKit can return nil globally while the editor retains local
            // focus. Never accept a different responder or any other window.
            let local=localFocus && app.bool("AXFrontmost")==true &&
                      NSWorkspace.shared.frontmostApplication?.processIdentifier != pid
            guard Composer.canType(authorized:AXIsProcessTrusted(),enabled:input.enabled,focused:input.bool("AXFocused"),
                                   sameFocus:focus.map{CFEqual($0,input)} ?? local) else {
                throw Problem("WorkBuddy 的输入位置已变化。")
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
                try Background.requireDesktop()
                if question { delivery = .drafted }
                down.postToPid(pid)
                up.postToPid(pid)
                Thread.sleep(forTimeInterval: 0.006)
            }
        }

        func verifyUserMessage(_ target:Target, _ question:String) throws -> Bool {
            try Background.requireDesktop()
            self.pid=target.pid
            app=AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app,0.4)
            window=target.window
            try verifyWindow()
            let page=try inspect(readOnly:true, matching:question)
            try verifyWindow()
            return !page.home && page.webAreas==1 && page.application==target.identity.application &&
                page.models==[target.identity.model] && page.selectedGroups==[target.group] &&
                page.headers.filter({$0==target.group}).count==1 && page.userMessages==1 && page.matchedPrompt
        }

        func readPreview(pid: pid_t) throws -> Preview {
            try Background.requireDesktop()
            self.pid = pid
            app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.4)
            guard let w = app.element("AXFocusedWindow") ?? (app.attribute("AXWindows") as? [AXUIElement])?.first,
                  w.string("AXRole") == "AXWindow", w.bool("AXMinimized") != true else {
                throw Problem("无法预览当前应用。")
            }
            window = w
            try verifyWindow()
            _=try Background.window(window,pid:pid)
            let page = try inspect(readOnly:true)
            guard page.apps.count == 1, page.models.count == 1, let model = page.models.first,
                  !page.application.isEmpty, page.webAreas == 1, page.home, page.idle,
                  let mode = try? page.selectedScene() else {
                throw Problem("无法预览当前环境。")
            }
            return Preview(id:UUID().uuidString,pid:pid,window:w,application:page.application,model:model,
                           general:page.general,mode:mode,labels:page.scenes.map { $0.label })
        }

        func submit(pid: pid_t, bundle: String, previous: Target?, expected: Preview?, question: String, mode: String,
                    group: String, existing: Bool, verifyGroup: () throws -> Void) throws -> Target {
            try Background.requireDesktop()
            self.pid = pid
            app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.6)
            guard let owner=NSRunningApplication(processIdentifier:pid),owner.bundleIdentifier==bundle,!owner.isTerminated else {
                throw Problem("WorkBuddy 已退出，请重新打开。")
            }
            try check()
            guard let win=app.element("AXFocusedWindow"),win.string("AXRole")=="AXWindow" else {
                throw Problem("请保留原 WorkBuddy 窗口后继续。")
            }
            window=win
            defer {endWindow()}
            if let prev = previous, prev.pid != pid || !CFEqual(win, prev.window) {
                throw Problem("WorkBuddy 窗口已变化，请重新核对评测环境。")
            }
            try verifyWindow()
            if previous != nil || expected != nil {try awaitOriginalSpace(existing:existing,group:group,previous:previous,expected:expected)}
            if let off=otherSpace { native=off }
            var before = try inspect(matching:previous?.submittedText)
            // A verified receipt can precede the new conversation in an off-Space
            // accessibility tree. Never edit or resubmit a draft found on entry.
            if onOtherSpace,let previous,previous.group==group,!group.isEmpty,before.home,
               before.editors.count==1,before.editors[0].matches(previous.submittedText) {
                let start=Int64(Date().timeIntervalSince1970*1000)
                let mark=ProcessInfo.processInfo.systemUptime
                defer {
                    sceneEvents.append(["kind":"spaceRefresh","label":"等待上一题页面显示已提交记录","at":start,
                                         "end":Int64(Date().timeIntervalSince1970*1000),
                                         "reason":"原题已有回执，只读等待原窗口显示该条消息和空白输入框"])
                }
                while ProcessInfo.processInfo.systemUptime-mark<Self.refreshBudget {
                    guard before.webAreas==1,before.apps==[previous.identity.application],!before.general,
                          before.models==[previous.identity.model],before.overlayCount==0,
                          before.editors.count<=1,before.editors.allSatisfy({$0.blank || $0.matches(previous.submittedText)}),
                          before.headers.filter({$0==group}).count==1,
                          before.home ? before.hasGroup(group) : before.selectedGroups==[group] else {
                        throw Problem("上一题页面出现其他任务或输入，请保留现场核对。")
                    }
                    try wait(0.7)
                    before=try inspect(matching:previous.submittedText)
                    if !before.home && before.userMessages==1 && before.matchedPrompt &&
                       before.editors.count==1 && before.editors[0].blank {break}
                }
                guard !before.home,before.selectedGroups==[group],before.userMessages==1,before.matchedPrompt,
                      before.editors.count==1,before.editors[0].blank else {
                    throw Problem("原窗口仍未显示上一条已提交消息，未输入下一题。请核对原会话。")
                }
                try verifyGroup()
            }
            if let previous, !group.isEmpty, previous.group==group {
                let mark=ProcessInfo.processInfo.systemUptime
                let start=Int64(Date().timeIntervalSince1970 * 1000)
                var polls=0
                while Composer.mayAwaitEditor(previous:previous.pid==pid && CFEqual(previous.window,win),
                            sameApp:before.apps==[previous.identity.application] && before.general==previous.identity.general,
                            sameGroup:before.selectedGroups==[group] && before.headers.filter({$0==group}).count==1,
                            views:before.webAreas,editors:before.editors.count,models:before.models.count,
                            controls:before.send.count + before.otherControls.count,home:before.home,
                            elapsed:ProcessInfo.processInfo.systemUptime - mark) {
                    // No focus events, keystrokes or clicks while the editor is absent.
                    try wait(polls==0 ? 0.4 : polls<3 ? 1 : 3)
                    before=try inspect()
                    polls+=1
                }
                if polls > 0 {
                    sceneEvents.append(["kind":"editorWait","label":"等待上一题输入区恢复","at":start,
                                        "end":Int64(Date().timeIntervalSince1970 * 1000),
                                        "reason":"模型和输入框暂不可见 · 只读核对 \(polls) 次"])
                    guard before.selectedGroups==[group], before.headers.filter({$0==group}).count==1,
                          before.apps==[previous.identity.application],before.models==[previous.identity.model],
                          !before.home,before.canNavigate(group,previous:previous.group) else {
                        throw Problem("原分组的输入区尚未恢复或已有草稿，本题未输入。请核对 WorkBuddy 后继续。")
                    }
                    try verifyGroup()
                }
            }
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
            if onOtherSpace {
                guard existing,!group.isEmpty,before.apps==["微信小店"],before.models==["Select model: Hy4.1 flash"],!before.general else {
                    throw Problem("其他桌面的应用或原分组不匹配。")
                }
                try verifyGroup()
            }
            try beginWindow()
            var page = before
            let openedNew = !before.home
            let previousSeen = openedNew && !onOtherSpace && existing && before.userMessages==1 && before.matchedPrompt &&
                before.editors.count==1 && before.editors[0].blank && before.selectedGroups==[group] && previous?.group==group
            if openedNew && onOtherSpace {
                page=try navigate(.newTask,group:group,previous:previous,original:before,verifyGroup:verifyGroup)
            } else if openedNew {
                // The side bar may still be rendering the previous response.
                // Retry only the dedicated New Task tab, never the Send action.
                for pass in 0..<2 {
                    guard !page.home, page.application == before.application, page.models == before.models,
                          page.canNavigate(group, previous: previous?.group),
                          page.create.count == 1, let create = page.create.first, create.enabled else {
                        throw Problem("未能核对「新建任务」入口，请打开目标应用的空白任务。")
                    }
                    try verify(create)
                    try Background.requireDesktop()
                    if localControls(page),previous?.group==group,create.string("AXRole")=="AXRadioButton" {
                        guard page.isNewTask(create), previous?.group==group else {throw Problem("只能从原组打开新的任务。")}
                        let keys=try scopedKeys(create,expected:create.label,role:"AXRadioButton",before:page,group:group,action:"新建任务") {
                            try verifyGroup()
                            guard page.isNewTask(create),page.editors.first?.blank==true else {throw Problem("新建任务入口变化")}
                        }
                        try check()
                        try Background.requireDesktop()
                        tapLocal(keys)
                    } else {
                        guard page.isNewTask(create), create.press() == .success else {
                            throw Problem("无法确认已切到新任务，请核对 WorkBuddy。")
                        }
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
            // The new page is already loading while its group is selected.
            // The post-selection stability samples still start from zero.
            let loadedAt=ProcessInfo.processInfo.systemUptime
            let initial = try page.selectedScene()
            let baselineMode = previous?.baselineMode ?? expected.flatMap { $0.mode.isEmpty ? nil : $0.mode } ?? initial
            let wanted = try Scene.target(mode, application: page.application, fallback: baselineMode,
                                          labels: page.scenes.map { $0.label }, general: page.general)
            // Resolve the requested label now, but do not click a scene
            // until the group has been selected and its stable ID verified.
            if !group.isEmpty {
                try prepareGroup(group, existing: existing, page: page, verifyGroup: verifyGroup)
            }
            do { try verifyGroup() } catch { throw Problem(error.localizedDescription) }
            if (openedNew || page.values.isEmpty) && !page.general {
                try settleHome(initial,before:before,group:group,loadedAt:loadedAt,previous:previousSeen ? previous:nil,verifyGroup:verifyGroup)
                // A carried-over selected value can look stable before the
                // client applies its default. Bind the requested radio itself.
                if !mode.isEmpty, wanted != baselineMode {
                    let loaded=try inspect()
                    guard loaded.apps==before.apps,loaded.models==before.models,loaded.home,loaded.idle,
                          loaded.hasGroup(group),loaded.general==before.general else {
                        throw Problem("新任务、模式或草稿已变化，未输入题目。")
                    }
                    if (try? loaded.selectedScene())==wanted {
                        if existing, !group.isEmpty, loaded.application=="微信小店",
                           Scene.needsFreshSelection(current:try loaded.selectedScene(),wanted:wanted,
                                                     baseline:baselineMode,labels:loaded.scenes.map({$0.label})) {
                            try selectScene(baselineMode,on:loaded,group:group,verifyGroup:verifyGroup)
                            try wait(0.28)
                            let base=try inspect()
                            guard base.home,base.idle,base.homeSlot,base.webAreas==1,base.hasGroup(group),
                                  base.apps==loaded.apps,base.models==loaded.models,base.general==loaded.general,
                                  try base.selectedScene()==baselineMode,base.styled==[baselineMode] else {
                                throw Problem("未能核实新任务默认模式，未输入题目。")
                            }
                            try verifyGroup()
                            try selectScene(wanted,on:base,group:group,verifyGroup:verifyGroup)
                        } else {
                            try selectScene(wanted,on:loaded,group:group,verifyGroup:verifyGroup,reaffirm:true)
                        }
                    }
                }
            }
            let context = try confirmedComposer(wanted: wanted, request: mode, before: before, group: group, verifyGroup: verifyGroup)
            page = context.page
            let identity = context.identity
            var input = context.input
            func fillBlank() throws -> Page {
                do { try verifyGroup() } catch { throw Problem(error.localizedDescription) }
                try verifyInput(input)
                guard input.blank, page.idle, page.hasGroup(group) else {
                    throw Problem("输入焦点或草稿已变化，未填写题目。")
                }
                let start=Int64(Date().timeIntervalSince1970*1000)
                try type(question, into: input)
                if onOtherSpace {endWindow()}
                // Read back without ever repeating a partial input.
                let posted=ProcessInfo.processInfo.systemUptime
                for sample in 0..<(onOtherSpace ? 650:20) {
                    if ProcessInfo.processInfo.systemUptime-posted>=Self.refreshBudget {break}
                    try wait(sample<20 ? 0.08:0.70)
                    if onOtherSpace {try verify(input)} else {try verifyInput(input)}
                    if input.matches(question) && page.send.first?.enabled == true { break }
                    if onOtherSpace,let current=input.string("AXValue"),!current.isEmpty,!input.blank,
                       !Composer.mayStillRender(question,value:current) {throw Problem("等待更新时编辑区出现了其他内容。")}
                }
                if onOtherSpace {
                    sceneEvents.append(["kind":"spaceRefresh","label":"核对完整原题和发送控件","at":start,
                                        "end":Int64(Date().timeIntervalSince1970*1000),"reason":"其他桌面，只读等待输入区更新"])
                }
                return try inspect()
            }
            do {
                let front=NSWorkspace.shared.frontmostApplication?.processIdentifier
                var ready=try fillBlank()
                if !onOtherSpace,openedNew, !mode.isEmpty, let observed=try? ready.selectedScene(), observed != wanted {
                    try withdrawOwnInput(question,from:input,button:page.send[0],identity:identity,
                                         observed:observed,group:group,front:front,verifyGroup:verifyGroup)
                    let fresh=try confirmedComposer(wanted:wanted,request:mode,before:before,group:group,verifyGroup:verifyGroup)
                    guard fresh.identity==identity else {throw Problem("原模式或模型未恢复，未提交。")}
                    page=fresh.page
                    input=fresh.input
                    ready=try fillBlank()
                }
                guard try ready.identity(mode) == identity, ready.hasGroup(group),
                      let editor = ready.editors.first, CFEqual(input, editor),
                      let submit = ready.send.first, CFEqual(page.send[0], submit),
                      submit.enabled, Composer.canSend(label: submit.label, classes: submit.classes),
                      input.matches(question) else {
                    throw Problem("输入内容或发送目标无法确认。")
                }
                try verify(submit)
                if onOtherSpace {try verify(input)} else {try verifyInput(input)}
                guard input.matches(question), submit.enabled, ready.hasGroup(group),
                      Composer.canSend(label: submit.label, classes: submit.classes) else {
                    throw Problem("发送前界面发生变化。")
                }
                try verifyWindow()
                do { try verifyGroup() } catch { throw Problem(error.localizedDescription) }
                let finalPage=try inspect()
                guard try finalPage.identity(mode)==identity, finalPage.hasGroup(group),
                      let finalInput=finalPage.editors.first,CFEqual(input,finalInput),
                      let finalButton=finalPage.send.first,CFEqual(submit,finalButton) else {
                    throw Problem("提交前原题模式、分组或控件变化，未发送。")
                }
                if onOtherSpace {try verify(input)} else {try verifyInput(input)}
                guard input.matches(question), submit.enabled, finalPage.hasGroup(group),
                      Composer.canSend(label: submit.label, classes: submit.classes) else {
                    throw Problem("提交前原题或工作窗口已变化，未发送。")
                }
                try check()
                try Background.requireDesktop()
                let keys:(CGEvent,CGEvent)?
                let directLocal = !onOtherSpace && existing && !group.isEmpty && localControls(finalPage)
                if onOtherSpace || directLocal {
                    // The unique semantic Send action does not need a focus
                    // change. Perform two independent hit tests. No key fallback.
                    keys=nil
                    let unsafe=Problem("无法确认原窗口的原题、实际模式或唯一发送按钮，未提交。")
                    guard let front,front != pid,let rect=submit.sceneFrame else {throw unsafe}
                    var available:CFArray?
                    guard AXUIElementCopyActionNames(submit,&available) == .success,
                          (available as?[String])?.contains("AXPress")==true else {throw unsafe}
                    let point=CGPoint(x:rect.midX,y:rect.midY)
                    func exactSend(_ state:Page)throws {
                        try verifyGroup()
                        try verify(input)
                        try verify(submit)
                        guard delivery == .drafted,sentAt==nil,existing,!group.isEmpty,
                              state.home,state.homeSlot,state.webAreas==1,state.overlayCount==0,
                              !state.general,state.apps==["微信小店"],state.models==["Select model: Hy4.1 flash"],
                              state.headers.filter({$0==group}).count==1,state.pickers.count==1,
                              state.hasGroup(group),state.pickers[0].bool("AXExpanded") != true,
                              state.scenes.map({$0.label})==["经营分析","商品管理","订单与售后","素材生成"],
                              state.styled==[wanted],try state.selectedScene()==wanted,try state.identity(mode)==identity,
                              state.editors.count==1,CFEqual(state.editors[0],input),input.enabled,!input.blank,
                              ["AXTextArea","AXTextField"].contains(input.string("AXRole") ?? ""),
                              state.send.count==1,state.otherControls.isEmpty,CFEqual(state.send[0],submit),
                              submit.string("AXRole")=="AXButton",submit.enabled,submit.sceneFrame==rect,
                              Composer.canSend(label:submit.label,classes:submit.classes),
                              sceneHit(submit,at:point) == .target,input.matches(question),
                              NSWorkspace.shared.frontmostApplication?.processIdentifier==front else {throw unsafe}
                    }
                    try exactSend(finalPage)
                    try wait(wanted==baselineMode ? 0.24 : 0.62)
                    let refreshed=try inspect()
                    try exactSend(refreshed)
                    try verifyWindow()
                    guard submit.enabled,submit.sceneFrame==rect,input.matches(question),
                          sceneHit(submit,at:point) == .target,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier==front else {throw unsafe}
                    sceneEvents.append(["kind":"mode","label":"核对实际工作模式","at":Int64(Date().timeIntervalSince1970*1000),
                                        "otherSpace":onOtherSpace,"reason":"原分组、工作模式、完整原题与唯一发送按钮已两次核实，直接执行按钮"])
                } else if localControls(finalPage) {
                    keys=try scopedKeys(submit,expected:submit.label,role:"AXButton",before:finalPage,group:group,action:"发送"){
                        try verifyGroup()
                        guard input.matches(question),submit.enabled,Composer.canSend(label:submit.label,classes:submit.classes),
                            finalPage.hasGroup(group),try finalPage.identity(mode)==identity else {throw Problem("原题、模式或发送按钮有变化。")}
                    }
                    let state=try inspect()
                    guard state.home,state.hasGroup(group),try state.identity(mode)==identity,state.editors.count==1,CFEqual(state.editors[0],input),
                          state.send.count==1,CFEqual(state.send[0],submit),submit.enabled,submit.bool("AXFocused")==true,input.bool("AXFocused") != true,
                          Composer.canSend(label:submit.label,classes:submit.classes),input.matches(question),
                          NSWorkspace.shared.frontmostApplication?.processIdentifier != pid else {throw Problem("提交前校验状态变化")}
                    try verify(submit)
                    try verifyGroup()
                    guard submit.bool("AXFocused")==true,input.bool("AXFocused") != true,input.matches(question),submit.enabled else {throw Problem("焦点或原题有变化。")}
                    try Background.requireDesktop()
                    sceneEvents.append(["kind":"mode","label":"核对实际工作模式","at":Int64(Date().timeIntervalSince1970*1000),"reason":state.values.isEmpty ? "模式选中值为空。核实原组、四个选项及顺序、目标控件和选中样式，发题后核对会话。" : "选中值和样式已核实"])
                } else {
                    keys=nil
                }
                try check()
                try Background.requireDesktop()
                try submission.once {
                    delivery = .uncertain
                    // Timestamp of the verified local action, not an estimate of server receipt.
                    let at = Int64(Date().timeIntervalSince1970 * 1000)
                    if let keys {tapLocal(keys)}
                    else if submit.press() != .success {return false}
                    sentAt = at
                    return true
                }
            } catch {
                if delivery == .drafted {
                    throw Problem("已尝试后台填写，未点发送。"+((error as? Problem)?.message ?? "请核对原题、模式和草稿。"))
                }
                throw error
            }
            delivery = .sent
            return Target(pid: pid, window: win, identity: identity, group: group, baselineMode: baselineMode, submittedText:question)
        }

        // Only called immediately after this attempt wrote the entire prompt
        // to a previously blank editor. Never used for a draft found on entry,
        // a partial write, or any attempted submission.
        private func withdrawOwnInput(_ text: String, from input: AXUIElement, button: AXUIElement,
                                      identity: Identity, observed: String, group: String,
                                      front: pid_t?, verifyGroup: () throws -> Void) throws {
            let unsafe=Problem("填写后工作模式变化，无法安全恢复原题。请核对草稿。")
            guard let front, front != pid, identity.application=="微信小店", !group.isEmpty,
                  !identity.mode.isEmpty, !observed.isEmpty, observed != identity.mode,
                  !text.isEmpty, !text.contains("\n"), !text.contains("\r") else { throw unsafe }
            func checkDraft(_ selected: Bool) throws {
                try verifyGroup()
                let state=try inspect()
                let current=try state.identity("")
                try verify(button)
                try verifyInput(input)
                guard state.homeSlot, state.hasGroup(group), !current.general,
                      current.application==identity.application, current.model==identity.model, current.mode==observed,
                      state.scenes.filter({ $0.label==identity.mode }).count==1,
                      let editor=state.editors.first, CFEqual(editor,input),
                      let submit=state.send.first, CFEqual(submit,button), button.enabled,
                      Composer.canSend(label:button.label,classes:button.classes),
                      Composer.ownedFocus(reported:app.element("AXFocusedUIElement").map({CFEqual($0,input)}),
                                          locallyFocused:localFocus,frontInClient:app.bool("AXFrontmost")==true,
                                          editorFocused:input.bool("AXFocused")==true,
                                          oneWindow:(app.attribute("AXWindows") as? [AXUIElement])?.count==1),
                      Composer.ownedText(text,value:input.string("AXValue"),
                                         selection:selected ? input.string("AXSelectedText") : text,
                                         delivery:delivery,sentAt:sentAt,
                                         background:NSWorkspace.shared.frontmostApplication?.processIdentifier==front &&
                                                    NSRunningApplication(processIdentifier:pid)?.isActive==false)
                      else { throw unsafe }
                try check()
            }
            let start=Int64(Date().timeIntervalSince1970 * 1000)
            try deleteFullSelection(text,from:input,checkDraft:checkDraft)
            var stable=0
            for _ in 0..<10 {
                try wait(0.16)
                let state=try inspect()
                guard state.home, state.homeSlot, state.webAreas==1, state.apps==[identity.application],
                      state.models==[identity.model], state.hasGroup(group), !state.general,
                      try state.selectedScene()==observed, state.editors.count==1, CFEqual(state.editors[0],input),
                      NSWorkspace.shared.frontmostApplication?.processIdentifier==front else {throw unsafe}
                if state.idle { stable+=1 } else { stable=0 }
                if stable==2 {
                    try verifyGroup()
                    sceneEvents.append(["kind":"mode","label":"恢复本次未提交的原题","at":start,
                                        "end":Int64(Date().timeIntervalSince1970 * 1000),
                                        "reason":"填写时模式变为 \(observed) · 已核对并移走本次完整输入 · 未点击发送"])
                    return
                }
            }
            throw unsafe
        }

        private func deleteFullSelection(_ text:String, from input:AXUIElement, checkDraft:(Bool) throws -> Void) throws {
            let unsafe=Problem("原窗口的选区无法确认，请核对输入区。")
            try checkDraft(false)
            var range=CFRange(location:0,length:text.utf16.count)
            guard let exact=AXValueCreate(.cfRange,&range),
                  input.set("AXSelectedTextRange",exact) == .success else { throw unsafe }
            try wait(0.12)
            try checkDraft(true)
            // AXSelectedText="" can return success without updating the rich
            // editor. Send one backspace to this PID only for the full selection.
            guard let down=CGEvent(keyboardEventSource:nil,virtualKey:51,keyDown:true),
                  let up=CGEvent(keyboardEventSource:nil,virtualKey:51,keyDown:false) else { throw unsafe }
            down.flags=[];up.flags=[]
            try checkDraft(true)
            try Background.requireDesktop()
            down.postToPid(pid)
            up.postToPid(pid)
        }

        // A just-opened, initially blank home page can load a copy of this
        // driver's last submission after the group has settled. Only touch a
        // byte-identical copy of that one verified first turn, never on entry.
        private func clearReturnedCopy(_ prior:Target, page:Page, verifyGroup:() throws -> Void,
                                       recorded:() throws -> Bool?) throws {
            let old=prior.submittedText, id=prior.identity, group=prior.group
            let stop=Problem("保留载入的内容。只能处理已核实首轮、完整选区与原窗口均一致的上一题副本。")
            guard !onOtherSpace,native?.onScreen==true,prior.pid==pid,CFEqual(prior.window,window),
                  !group.isEmpty,id.application=="微信小店",id.model=="Select model: Hy4.1 flash",!id.general,
                  !id.mode.isEmpty,let front=NSWorkspace.shared.frontmostApplication?.processIdentifier,front != pid,
                  let input=page.editors.first,let button=page.send.first,
                  input.string("AXValue")?.utf16.elementsEqual(old.utf16)==true else{throw stop}
            let start=Int64(Date().timeIntervalSince1970*1000)
            func samePage(_ fresh:Page)throws {
                try verifyGroup()
                try verify(input)
                try verify(button)
                guard (app.attribute("AXWindows")as?[AXUIElement])?.count==1,
                      let w=native,try Background.window(window,pid:pid)==w,
                      fresh.overlayCount==0,fresh.homeSlot,fresh.home,fresh.hasGroup(group),
                      fresh.pickers.count==1,fresh.pickers[0].bool("AXExpanded") != true,
                      fresh.headers.filter({$0==group}).count==1,try fresh.identity(id.mode)==id,
                      fresh.styled==[id.mode],fresh.editors.count==1,CFEqual(input,fresh.editors[0]),
                      fresh.send.count==1,CFEqual(button,fresh.send[0]),fresh.otherControls.isEmpty,
                      Composer.canSend(label:button.label,classes:button.classes),
                      NSWorkspace.shared.frontmostApplication?.processIdentifier==front,
                      NSRunningApplication(processIdentifier:pid)?.isActive==false else {throw stop}
            }
            var proof=false
            func checkDraft(_ selected:Bool)throws {
                try samePage(inspect())
                try verifyInput(input)
                guard button.enabled,Composer.ownedFocus(reported:app.element("AXFocusedUIElement").map({CFEqual($0,input)}),
                          locallyFocused:localFocus,frontInClient:app.bool("AXFrontmost")==true,
                          editorFocused:input.bool("AXFocused")==true,oneWindow:true),
                      Composer.returnedText(old,value:input.string("AXValue"),
                          selection:selected ? input.string("AXSelectedText") : old,recorded:proof,
                          background:NSWorkspace.shared.frontmostApplication?.processIdentifier==front &&
                                     NSRunningApplication(processIdentifier:pid)?.isActive==false,
                          delivery:delivery,sentAt:sentAt) else {throw stop}
            }
            try samePage(page)
            try wait(0.28)
            try samePage(inspect())
            let deadline=ProcessInfo.processInfo.systemUptime+120
            while true {
                if let available=try recorded() {proof=available;break}
                guard ProcessInfo.processInfo.systemUptime < deadline else {throw stop}
                try wait(1.25)
                let fresh=try inspect()
                try samePage(fresh)
                if fresh.idle {return}
                guard input.string("AXValue")?.utf16.elementsEqual(old.utf16)==true else {throw stop}
            }
            guard proof else{throw stop}
            try deleteFullSelection(old,from:input,checkDraft:checkDraft)
            var stable=0
            for _ in 0..<18 {
                try wait(0.17)
                let fresh=try inspect()
                try samePage(fresh)
                guard input.blank || input.string("AXValue")?.utf16.elementsEqual(old.utf16)==true else{throw stop}
                stable=fresh.idle ? stable+1:0
                if stable>=3 {
                    sceneEvents.append(["kind":"editorWait","label":"核实并移走上一题回填副本","at":start,
                        "end":Int64(Date().timeIntervalSince1970*1000),"reason":"已核实首轮、原分组、原文及完整选区，未重新提交上一题"])
                    return
                }
            }
            throw stop
        }

        private func settleHome(_ initial: String, before: Page, group: String, loadedAt: TimeInterval, previous:Target?,
                                verifyGroup: () throws -> Void) throws {
            var gate=Scene.HomeReadiness()
            var mark=ProcessInfo.processInfo.systemUptime
            let stamp=Int64(Date().timeIntervalSince1970 * 1000)
            var prior=initial
            var changes=0
            var checkedCopy=false
            repeat {
                let fresh=try inspect()
                if !checkedCopy,let previous,!fresh.idle,previous.group==group,
                   fresh.editors.count==1,fresh.editors[0].string("AXValue")?.utf16.elementsEqual(previous.submittedText.utf16)==true {
                    checkedCopy=true
                    try clearReturnedCopy(previous,page:fresh,verifyGroup:verifyGroup) {
                        try self.verifyPrevious(previous.submittedText,previous.identity.mode)
                    }
                    gate=Scene.HomeReadiness()
                    mark=ProcessInfo.processInfo.systemUptime
                    continue
                }
                let mode=try? fresh.selectedScene()
                if let mode, prior != mode { changes += 1; prior=mode }
                let safe=fresh.home && fresh.idle && fresh.webAreas==1 && fresh.hasGroup(group)
                    && fresh.models==before.models && fresh.general==before.general && fresh.apps==before.apps
                let elapsed=ProcessInfo.processInfo.systemUptime - mark
                if try gate.ready(mode,elapsed:elapsed+max(0,mark-loadedAt),safe:safe) {
                    do { try verifyGroup() } catch { throw Problem(error.localizedDescription) }
                    sceneEvents.append(["kind":"mode","label":"核对新任务工作模式","at":stamp,
                                        "end":Int64(Date().timeIntervalSince1970 * 1000),
                                        "reason":changes==0 ? "空白编辑区与模式已稳定" : "加载中模式变化 \(changes) 次 · \(initial) → \(prior)"])
                    return
                }
                try wait(0.18)
            } while ProcessInfo.processInfo.systemUptime - mark < 7
            throw Problem("新任务的工作模式尚未稳定，未填写题目。请检查空白任务。")
        }

        // An off-Space WebArea may take time to publish a local focus change.
        // Request focus only once. Do not post keys until the caller has
        // verified the refreshed role, page, group, recipient and exact text.
        private func waitForLocalFocus(_ node:AXUIElement, on page:Page, group:String, label:String) throws {
            guard onOtherSpace,node.bool("AXFocused") != true else {return}
            guard page.home,page.editors.count==1,page.hasGroup(group),let editor=page.editors.first else {
                throw Problem("等待本地焦点时无法确认原输入区。")
            }
            let text=editor.string("AXValue")
            let empty=editor.blank
            let start=Int64(Date().timeIntervalSince1970*1000)
            let mark=ProcessInfo.processInfo.systemUptime
            defer {
                sceneEvents.append(["kind":"spaceRefresh","label":"等待"+label+"焦点","at":start,
                                    "end":Int64(Date().timeIntervalSince1970*1000),
                                    "reason":"在其他桌面核对原窗口、焦点和输入内容，期间未按键"])
            }
            while ProcessInfo.processInfo.systemUptime-mark<Self.refreshBudget {
                try wait(0.5)
                try verify(node)
                let fresh=try inspect()
                guard fresh.home,fresh.webAreas==1,fresh.hasGroup(group),
                      fresh.apps==page.apps,fresh.models==page.models,
                      fresh.editors.count==1,CFEqual(fresh.editors[0],editor),editor.enabled,
                      empty ? editor.blank : (text != nil && editor.string("AXValue")==text) else {
                    throw Problem("等待焦点时原窗口、分组或输入内容发生变化。")
                }
                if node.bool("AXFocused")==true {return}
            }
            throw Problem("等待其他桌面「"+label+"」焦点超时，未按键。")
        }

        private func confirmedComposer(wanted: String, request: String, before: Page, group: String,
                                       verifyGroup: () throws -> Void) throws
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
                    try selectScene(wanted, on: page, group: group, verifyGroup: verifyGroup)
                    continue
                case .ready: break
                }
                let identity = try page.identity(request)
                guard identity.mode == wanted, let input = page.editors.first else {
                    throw Problem("未能核对分组内的工作模式和输入框。")
                }
                if onOtherSpace {try focusLocally()}
                try verify(input)
                guard input.bool("AXFocused") == true || input.set("AXFocused", kCFBooleanTrue) == .success else {
                    throw Problem("无法聚焦 WorkBuddy 输入框，请手动填入题目。")
                }
                try wait(0.16)
                try waitForLocalFocus(input,on:page,group:group,label:"原输入区")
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

        // On another desktop the application-level hit test can return its
        // menu bar for every point. A window-scoped query is valid only for
        // the original, non-hidden off-screen window. Never reinterpret an
        // overlaid control, a different application or a missing AX response.
        private func elementAt(_ point:CGPoint, _ hit:inout AXUIElement?) -> AXError {
            let status=AXUIElementCopyElementAtPosition(app,Float(point.x),Float(point.y),&hit)
            guard onOtherSpace,status == .success,let base=hit,base.string("AXRole")=="AXMenuBar",
                  (try? verifyWindow()) != nil,let host=NSRunningApplication(processIdentifier:pid),
                  !host.isHidden,!host.isActive,let frame=window.sceneFrame,frame.contains(point),
                  let windows=app.attribute("AXWindows") as? [AXUIElement],
                  windows.isEmpty || (windows.count==1 && CFEqual(windows[0],window)),
                  let rows=CGWindowListCopyWindowInfo([.optionAll,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]],
                  let pin=Background.match(frame,pid:pid,windows:rows),
                  let record=rows.first(where:{($0[kCGWindowNumber as String] as? NSNumber)?.intValue==pin.number}),
                  (record[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue != true else {return status}
            var owner:pid_t=0
            guard AXUIElementGetPid(base,&owner) == .success,owner==pid else{return status}
            var candidate:AXUIElement?
            let result=AXUIElementCopyElementAtPosition(window,Float(point.x),Float(point.y),&candidate)
            guard result == .success,let child=candidate,AXUIElementGetPid(child,&owner) == .success,owner==pid,
                  let parent=child.element("AXWindow"),CFEqual(parent,window),
                  (try? verifyWindow()) != nil,window.sceneFrame==frame else{return status}
            hit=child
            return .success
        }

        private func sceneHit(_ tab: AXUIElement, at point: CGPoint) -> Scene.HitGate.Hit {
            var hit: AXUIElement?
            let result = elementAt(point,&hit)
            if result == .cannotComplete || result == .noValue { return .transient }
            guard result == .success else { return .blocked }
            for _ in 0..<8 {
                guard let node = hit else { return .blocked }
                var owner: pid_t = 0
                guard AXUIElementGetPid(node, &owner) == .success, owner == pid else { return .blocked }
                if CFEqual(node, tab) { return .target }
                let classes = node.classes
                if classes.contains("wb-notification-v2-stack") || classes.contains("msg-center-popup-host-v2") {
                    return .transient
                }
                // Labels/icons may be children of the tab. Never authorize
                // another interactive element, even if it is a descendant.
                guard ["AXStaticText","AXImage","AXGroup"].contains(node.string("AXRole") ?? "") else { return .blocked }
                hit = node.element("AXParent")
            }
            return .blocked
        }

        private func selectScene(_ wanted: String, on original: Page, group: String,
                                 verifyGroup: () throws -> Void, reaffirm:Bool = false) throws {
            let source = try original.selectedScene()
            let refresh=reaffirm && source==wanted
            var gate = Scene.HitGate()
            var previous: AXUIElement?
            var page = original
            var samples = 0
            var retry = Scene.FocusRetry()
            let start = Int64(Date().timeIntervalSince1970 * 1000)
            let deadline = ProcessInfo.processInfo.systemUptime + 6
            let covered = Problem("未能点选「\(wanted)」。请检查 WorkBuddy 内的通知或弹窗，恢复模式栏后点「继续发题」。")
            while true {
                if samples > 0 {
                    try wait(0.08)
                    page = try inspect()
                }
                guard page.home, page.homeSlot, page.idle, page.hasGroup(group), page.webAreas == 1,
                      page.apps == original.apps, page.models == original.models, page.general == original.general else {
                    throw Problem("切换「\(wanted)」时分组、应用、模型或输入框已变化。请核对后继续。")
                }
                let current = try page.selectedScene()
                if refresh ? current != wanted : current == wanted { return }
                let candidates = page.scenes.filter { $0.label == wanted }
                guard current == source, candidates.count == 1, let tab = candidates.first, tab.enabled,
                      tab.string("AXRole") == "AXRadioButton", tab.classes.contains("wb-scene-tabs__pill") else {
                    throw Problem("当前模式选项已变化，请核对「\(wanted)」后继续。")
                }
                try verify(tab)
                guard let rect = tab.sceneFrame else {
                    throw Problem("无法定位「\(wanted)」。请展开工作模式栏后继续。")
                }
                if ProcessInfo.processInfo.systemUptime >= deadline { throw covered }
                let center = CGPoint(x:rect.midX, y:rect.midY)
                let observation = sceneHit(tab, at:center)
                samples += 1
                switch gate.observe(observation, frame:rect, sameControl:previous.map { CFEqual($0, tab) } == true) {
                case .wait: previous = tab; continue
                case .stop: throw covered
                case .click: break
                }
                try focusLocally()
                guard let target=native,try Background.window(window,pid:pid)==target else {throw covered}
                do { try verifyGroup() } catch { throw Problem(error.localizedDescription) }
                try verify(tab)
                guard page.idle, page.hasGroup(group), tab.enabled, tab.label == wanted, tab.sceneFrame == rect,
                      tab.classes.contains("wb-scene-tabs__pill"), sceneHit(tab, at:center) == .target else { throw covered }
                try verifyWindow()
                // Pressing this radio through AX alone can leave the active
                // style unchanged. Space is scoped to its local key view.
                guard tab.set("AXFocused",kCFBooleanTrue) == .success else {
                    throw Problem("工作模式控件未获焦点，未切换。")
                }
                try wait(0.16)
                try waitForLocalFocus(tab,on:page,group:group,label:"工作模式")
                // A deferred autofocus may return to the editor after AX
                // first reports the tab as focused. Observe it before issuing
                // the key, while the existing safe refocus path is available.
                if !onOtherSpace, tab.bool("AXFocused")==true { try wait(0.14) }
                let state=try inspect()
                guard state.home, state.homeSlot, state.idle, state.webAreas==1,
                      state.hasGroup(group), state.models==page.models, state.apps==page.apps,
                      state.general==page.general, let editor=state.editors.first,
                      let initial=page.editors.first, CFEqual(editor,initial) else {
                    throw Problem("工作模式切换期间原任务或分组有变化，未输入题目。")
                }
                let selected = try state.selectedScene()
                if refresh && selected != wanted { return }
                if !refresh && selected == wanted { break }
                guard selected==source, state.scenes.filter({$0.label==wanted}).count==1,
                      state.scenes.contains(where:{CFEqual($0,tab)}), tab.label==wanted, tab.enabled,
                      tab.string("AXRole")=="AXRadioButton",tab.classes.contains("wb-scene-tabs__pill") else {
                    throw Problem("原工作模式选项已变化，未切换。")
                }
                try verify(tab)
                let focus=app.element("AXFocusedUIElement")
                // A newly opened task can autofocus its empty composer after the
                // picker closes. No key has been posted yet. Re-check the same
                // tab from scratch only when that exact empty editor took focus.
                if editor.bool("AXFocused")==true {
                    try verify(editor)
                    guard editor.blank,
                          retry.allow(background:NSWorkspace.shared.frontmostApplication.map{$0.processIdentifier != pid}==true,
                                      sameEditor:focus.map{CFEqual($0,editor)} ?? localFocus,
                                      tabFocused:tab.bool("AXFocused")) else {
                        throw Problem("焦点已回到编辑区，未按键。请核对原空白任务后继续。")
                    }
                    gate=Scene.HitGate()
                    previous=nil
                    try wait(0.28)
                    continue
                }
                guard (focus.map{CFEqual($0,tab)} ?? localFocus),tab.bool("AXFocused")==true,
                      app.bool("AXFrontmost")==true,tab.sceneFrame == rect,sceneHit(tab,at:center) == .target,
                      let down=CGEvent(keyboardEventSource:nil,virtualKey:49,keyDown:true),
                      let up=CGEvent(keyboardEventSource:nil,virtualKey:49,keyDown:false) else {
                    throw Problem("模式焦点已变化，未切换。")
                }
                try verifyWindow()
                down.flags=[];up.flags=[]
                try check()
                guard editor.blank, editor.bool("AXFocused") != true, tab.bool("AXFocused")==true,
                      app.element("AXFocusedUIElement").map({CFEqual($0,tab)}) ?? localFocus else {
                    throw Problem("模式焦点已变化，未按键。")
                }
                try Background.requireDesktop()
                down.postToPid(pid)
                up.postToPid(pid)
                if onOtherSpace {endWindow()}
                break
            }
            let refreshStart=ProcessInfo.processInfo.systemUptime
            for sample in 0..<(onOtherSpace ? 620:12) {
                if ProcessInfo.processInfo.systemUptime-refreshStart>=Self.refreshBudget {break}
                try wait(sample<12 ? 0.14:0.72)
                let after = try inspect()
                guard after.homeSlot, after.apps == page.apps, after.models == page.models,
                      after.general == page.general, after.hasGroup(group), after.idle else {
                    throw Problem("切换模式时应用、模型或输入框发生变化，未发题。")
                }
                if (try? after.selectedScene()) == wanted {
                    sceneEvents.append(["kind":"mode","label":refresh ? "重新确认工作模式" : "切换工作模式","at":start,"otherSpace":onOtherSpace,
                                        "end":Int64(Date().timeIntervalSince1970 * 1000),
                                        "reason":"\(source) → \(wanted) · 命中核对 \(samples + 1) 次 · 焦点恢复 \(retry.used) 次 · 已确认选中"])
                    return
                }
            }
            throw Problem("未能选中「\(wanted)」。请在 WorkBuddy 核对该模式，再点「继续发题」。")
        }

        private func press(_ node: AXUIElement, message: String) throws {
            try verify(node)
            guard node.enabled else { throw Problem(message) }
            try check()
            try Background.requireDesktop()
            guard node.press() == .success else { throw Problem(message) }
            try wait(0.23)
        }

        // Use process-local actions only on the observed WeChat Shop layout.
        // Select one dispatch method before acting. Do not fall back after a key.
        private func localControls(_ page:Page) -> Bool {
            page.apps==["微信小店"] && page.models==["Select model: Hy4.1 flash"] &&
                !page.general && app.bool("AXFrontmost")==true &&
                NSWorkspace.shared.frontmostApplication?.processIdentifier != pid
        }

        // Only the pinned local app, one unique control and the same window after focus.
        private func scopedKeys(_ node:AXUIElement, expected:String, role:String, before:Page, group:String, action:String, validate:() throws -> Void) throws -> (CGEvent,CGEvent) {
            let oldFront=NSWorkspace.shared.frontmostApplication?.processIdentifier
            var page=before
            for attempt in 0..<4 {
                do {
                    return try bindControl(node,expected:expected,role:role,before:page,group:group,action:action,validate:validate)
                } catch let e as Problem {
                    guard ["新建任务","展开分组","原分组"].contains(action),attempt<3,delivery == .blocked,sentAt==nil,
                          e.message.hasPrefix("无法确认原窗口「"+action+"」控件"),oldFront != nil,oldFront != pid,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier==oldFront else {throw e}
                    try check()
                    try verifyWindow()
                    try wait([0.45,1.2,3.0][attempt])
                    try verify(node)
                    let other=try inspect(allowing:action=="原分组" ? .menu:nil)
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier==oldFront,
                          other.apps==before.apps,other.models==before.models,other.general==before.general,
                          other.webAreas==1,other.editors.count==1,other.editors.first?.blank==true,
                          before.editors.count==1,CFEqual(other.editors[0],before.editors[0]),node.enabled,
                          node.label==expected,node.string("AXRole")==role,node.sceneFrame != nil else {throw e}
                    if action=="新建任务" {
                        guard !other.home,other.selectedGroups==[group],other.headers.filter({$0==group}).count==1,
                              other.canNavigate(group,previous:group),other.create.count==1,CFEqual(other.create[0],node),other.isNewTask(node) else {throw e}
                    } else {
                        guard other.home,other.idle,other.pickers.count==1,before.pickers.count==1,
                              CFEqual(before.pickers[0],other.pickers[0]),other.overlayCount==(action=="原分组" ? 1 : 0) else {throw e}
                        if action=="原分组" {
                            let ix=try Grouping.choice(group,existing:true,labels:other.items.map{$0.label})
                            guard CFEqual(other.items[ix],node),node.label==group else {throw e}
                        } else {
                            guard CFEqual(other.pickers[0],node),node.bool("AXExpanded") != true else {throw e}
                        }
                    }
                    try validate()
                    page=other
                    sceneEvents.append(["kind":"config","label":"重新核对"+action+"入口","at":Int64(Date().timeIntervalSince1970*1000),"reason":"尚未输入或提交，继续核对原窗口。"])
                }
            }
            throw Problem("未能稳定核实原分组新建任务入口。")
        }
        // Once AXFocused has been requested, observe only. The caller
        // independently rechecks the controls, content and group before sending.
        private func awaitSendButton(_ button:AXUIElement, on page:Page, box:CGRect, front:pid_t,
                                     group:String, validate:() throws -> Void) throws -> Page {
            guard !onOtherSpace,let editor=page.editors.first,page.editors.count==1,
                  page.send.count==1,CFEqual(button,page.send[0]),let text=editor.string("AXValue"),!editor.blank,
                  page.hasGroup(group),!group.isEmpty else {throw Problem("发送前无法核实原输入区。")}
            let mode=try page.selectedScene()
            let start=Int64(Date().timeIntervalSince1970*1000)
            let mark=ProcessInfo.processInfo.systemUptime
            let point=CGPoint(x:box.midX,y:box.midY)
            var polls=0
            var observed=false
            defer {
                if polls>0 {
                    sceneEvents.append(["kind":"config","label":"等待发送按钮就绪","at":start,
                                        "end":Int64(Date().timeIntervalSince1970*1000),
                                        "reason":observed ? "已确认原控件就绪，等待期间没有输入或提交。" : "未通过核对，已保留输入。"])
                }
            }
            while true {
                try verify(button)
                try verify(editor)
                try validate()
                let state=try inspect()
                let samePage=state.home && state.webAreas==1 && state.overlayCount==0 && state.hasGroup(group) &&
                    state.apps==page.apps && state.models==page.models && state.general==page.general &&
                    state.editors.count==1 && CFEqual(state.editors[0],editor) && state.send.count==1 &&
                    CFEqual(state.send[0],button) && state.otherControls.isEmpty && (try? state.selectedScene())==mode
                let sameTarget=button.sceneFrame==box && button.enabled && editor.enabled &&
                    button.string("AXRole")=="AXButton" && Composer.canSend(label:button.label,classes:button.classes) &&
                    editor.string("AXValue")?.utf16.elementsEqual(text.utf16)==true &&
                    NSWorkspace.shared.frontmostApplication?.processIdentifier==front && front != pid && localControls(state)
                let focus=app.element("AXFocusedUIElement")
                let next=Composer.SendFocus.step(unchanged:samePage && sameTarget,delivery:delivery,sentAt:sentAt,
                    elapsed:ProcessInfo.processInfo.systemUptime-mark,button:button.bool("AXFocused")==true,
                    editor:editor.bool("AXFocused")==true,responderIsButton:focus.map{CFEqual($0,button)},
                    responderIsEditor:focus.map{CFEqual($0,editor)} ?? false,localFocus:localFocus,hit:sceneHit(button,at:point))
                switch next {
                case .ready: observed=true; return state
                case .stop:
                    let reason: String
                    if !samePage { reason="页面、分组、模式或输入控件已变化" }
                    else if NSWorkspace.shared.frontmostApplication?.processIdentifier != front { reason="核对期间切换了前台应用" }
                    else if !sameTarget { reason="原文、发送按钮、位置或窗口状态已变化" }
                    else if delivery != .drafted || sentAt != nil { reason="草稿的提交状态无法核实" }
                    else if ProcessInfo.processInfo.systemUptime-mark > 2 { reason="两秒内未能确认发送按钮焦点" }
                    else { reason="发送按钮未获焦点或被遮挡" }
                    throw Problem(reason+"，保留原输入。")
                case .observe:
                    polls+=1
                    try wait(0.13)
                }
            }
        }

        private func bindControl(_ node:AXUIElement, expected:String, role:String, before:Page, group:String, action:String, validate:() throws -> Void) throws -> (CGEvent,CGEvent) {
            try verify(node)
            let issue=Problem("无法确认原窗口「"+action+"」控件，未执行。")
            guard let front=NSWorkspace.shared.frontmostApplication?.processIdentifier,front != pid,
                  let box=node.sceneFrame, node.enabled, node.label==expected,node.string("AXRole")==role,
                  before.apps==["微信小店"],before.models==["Select model: Hy4.1 flash"],before.webAreas==1 else {throw issue}
            let point=CGPoint(x:box.midX,y:box.midY)
            var consecutive=0
            for _ in 0..<5 {
               try verify(node)
               guard node.enabled,node.sceneFrame==box,node.label==expected,node.string("AXRole")==role else {throw issue}
               let hit=sceneHit(node,at:point)
               guard hit != .blocked else {throw issue}
               consecutive=hit == .target ? consecutive+1 : 0
               if consecutive==2 {break}
               try wait(0.12)
            }
            guard consecutive==2 else {throw issue}
            try focusLocally()
            try verify(node)
            try validate()
            guard node.set("AXFocused",kCFBooleanTrue) == .success else {throw issue}
            try wait(0.20)
            let fresh:Page
            if action=="发送" {
                try waitForLocalFocus(node,on:before,group:group,label:"发送按钮")
                fresh=try awaitSendButton(node,on:before,box:box,front:front,group:group,validate:validate)
            } else {
                fresh=try inspect(allowing:action=="原分组" ? .menu : nil)
            }
            let focus=app.element("AXFocusedUIElement")
            guard fresh.apps==before.apps, fresh.models==before.models,fresh.webAreas==1,fresh.general==before.general,
                  fresh.editors.count==1,let ed=fresh.editors.first,let old=before.editors.first,CFEqual(ed,old),ed.bool("AXFocused") != true,
                  focus.map({CFEqual($0,node)}) ?? localFocus,
                  node.bool("AXFocused")==true,app.bool("AXFrontmost")==true,node.sceneFrame==box,node.enabled,node.label==expected,
                  node.string("AXRole")==role,sceneHit(node,at:point) == .target else {throw issue}
            switch action {
            case "新建任务":
                guard !fresh.home,fresh.canNavigate(group,previous:group),ed.blank,fresh.selectedGroups==[group],
                      fresh.headers.filter({$0==group}).count==1,fresh.create.count==1,CFEqual(fresh.create[0],node),fresh.isNewTask(node) else {throw issue}
            case "展开分组":
                guard fresh.home,fresh.idle,fresh.pickers.count==1,CFEqual(fresh.pickers[0],node),node.classes.contains("cr-workspace-picker"),
                      node.bool("AXExpanded") != true else {throw issue}
            case "原分组":
                let idx=try Grouping.choice(group,existing:true,labels:fresh.items.map{$0.label})
                guard fresh.home,fresh.idle,fresh.pickers.count==1,before.pickers.count==1,CFEqual(before.pickers[0],fresh.pickers[0]),
                      fresh.overlayCount==1,CFEqual(fresh.items[idx],node),node.label==group,node.classes.contains("cr-workspace-picker-popover__item") else {throw issue}
            case "发送":
                guard fresh.home, fresh.hasGroup(group),fresh.send.count==1,CFEqual(fresh.send[0],node),fresh.otherControls.isEmpty,
                      Composer.canSend(label:node.label,classes:node.classes),try fresh.selectedScene()==before.selectedScene(),
                      try fresh.identity(fresh.selectedScene())==before.identity(before.selectedScene()) else {throw issue}
            default: throw issue
            }
            try validate()
            try verify(node)
            guard let down=CGEvent(keyboardEventSource:nil,virtualKey:49,keyDown:true),let up=CGEvent(keyboardEventSource:nil,virtualKey:49,keyDown:false),
                  front==NSWorkspace.shared.frontmostApplication?.processIdentifier,front != pid, node.enabled,node.bool("AXFocused")==true,
                  node.string("AXRole")==role,node.label==expected,node.sceneFrame==box,ed.bool("AXFocused") != true,
                  sceneHit(node,at:point) == .target else {throw issue}
            down.flags=[];up.flags=[]
            try Background.requireDesktop()
            return (down,up)
        }
        private func tapLocal(_ keys:(CGEvent,CGEvent)) {
            keys.0.postToPid(pid)
            keys.1.postToPid(pid)
        }
        // Do not synthesize a key for a navigation control in another
        // Space. The AX action can succeed long before the WebArea refreshes.
        // This function cannot address the editor or the send button.
        private enum Navigation { case newTask, menu, originalGroup }
        private func navigate(_ action:Navigation, group:String, previous:Target?,
                              original:Page, verifyGroup:() throws -> Void) throws -> Page {
            let start=Int64(Date().timeIntervalSince1970*1000)
            let problem=Problem("无法确认其他桌面的原窗口、空白输入区或分组控件，已停止。")
            let name:String
            switch action {
            case .newTask: name="新建空白任务"
            case .menu: name="展开原分组列表"
            case .originalGroup: name="选择原分组"
            }
            guard onOtherSpace,delivery == .blocked,sentAt==nil,original.apps==["微信小店"],
                  original.models==["Select model: Hy4.1 flash"],!original.general else {throw problem}
            func control(_ p:Page)throws -> AXUIElement {
                guard p.apps==original.apps,p.models==original.models,!p.general,p.webAreas==1,
                      p.headers.filter({$0==group}).count==1,p.editors.count==1,p.editors[0].blank else {throw problem}
                switch action {
                case .newTask:
                    guard let previous,previous.group==group,!p.home,p.selectedGroups==[group],
                          p.canNavigate(group,previous:group),p.overlayCount==0,p.create.count==1,
                          let node=p.create.first,node.string("AXRole")=="AXRadioButton",p.isNewTask(node) else {throw problem}
                    return node
                case .menu:
                    guard p.home,p.idle,!p.hasGroup(group),p.pickers.count==1,p.overlayCount==0,
                          let node=p.pickers.first,node.string("AXRole")=="AXPopUpButton",
                          node.classes.contains("cr-workspace-picker"),!node.label.isEmpty,node.bool("AXExpanded") != true else {throw problem}
                    return node
                case .originalGroup:
                    guard p.home,p.idle,p.pickers.count==1,p.overlayCount==1 else {throw problem}
                    let ix=try Grouping.choice(group,existing:true,labels:p.items.map{$0.label})
                    let node=p.items[ix]
                    guard node.string("AXRole")=="AXMenuItem",node.label==group,
                          node.classes.contains("cr-workspace-picker-popover__item") else {throw problem}
                    return node
                }
            }
            let node=try control(original)
            try verify(node)
            guard node.enabled,let rect=node.sceneFrame else {throw problem}
            let point=CGPoint(x:rect.midX,y:rect.midY)
            guard sceneHit(node,at:point) == .target else {throw problem}
            try wait(0.22)
            try verifyGroup()
            let second=try inspect(allowing:action == .originalGroup ? .menu : nil,
                                   matching:action == .newTask ? previous?.submittedText : nil)
            let same=try control(second)
            guard CFEqual(same,node),CFEqual(second.editors[0],original.editors[0]),
                  action == .newTask ? (second.userMessages==1 && second.matchedPrompt) :
                    CFEqual(second.pickers[0],original.pickers[0]) else {throw problem}
            try verify(node)
            try check()
            guard node.enabled,node.sceneFrame==rect,sceneHit(node,at:point) == .target,second.editors[0].blank else {throw problem}
            try verifyWindow()
            guard node.press() == .success else {throw problem}
            let mark=ProcessInfo.processInfo.systemUptime
            defer {
                sceneEvents.append(["kind":"spaceRefresh","label":name,"at":start,
                                     "end":Int64(Date().timeIntervalSince1970*1000),
                                     "reason":"其他桌面，单次控件操作后等待并核实窗口内容"])
            }
            while ProcessInfo.processInfo.systemUptime-mark<Self.refreshBudget {
                try wait(ProcessInfo.processInfo.systemUptime-mark<2 ? 0.16:0.65)
                let after=try inspect(allowing:action == .newTask ? nil:.menu)
                guard after.webAreas==1,after.apps==original.apps,after.models==original.models,!after.general,
                      after.editors.count==1,after.editors[0].blank else {throw problem}
                switch action {
                case .newTask:
                    if after.home && after.idle {return after}
                    guard after.home || after.selectedGroups==[group] else {throw problem}
                case .menu:
                    guard after.home,after.idle,after.pickers.count==1,
                          CFEqual(after.pickers[0],original.pickers[0]) else {throw problem}
                    if after.overlayCount==1 && !after.items.isEmpty {return after}
                case .originalGroup:
                    guard after.home,after.idle else {throw problem}
                    if after.overlayCount==0 && after.hasGroup(group) {try verifyGroup();return after}
                }
            }
            throw Problem("等待其他桌面「"+name+"」刷新超过 7 分钟，本题未输入。请核对原窗口。")
        }

        private func prepareGroup(_ name: String, existing: Bool, page: Page, verifyGroup: () throws -> Void) throws {
            guard page.pickers.count == 1, let picker = page.pickers.first, !picker.label.isEmpty else {
                throw Problem("未找到分组选择器。请检查 WorkBuddy 是否支持任务分组。")
            }
            if page.hasGroup(name) {
                guard existing else { throw Problem("已有同名分组，请重新选择评测批次。") }
                return
            }
            if onOtherSpace {
                guard existing,picker.bool("AXExpanded") != true else {throw Problem("请先核对原分组菜单。")}
                let menu=try navigate(.menu,group:name,previous:nil,original:page,verifyGroup:verifyGroup)
                _=try navigate(.originalGroup,group:name,previous:nil,original:menu,verifyGroup:verifyGroup)
                return
            }
            if picker.bool("AXExpanded") != true {
                if existing && localControls(page) {
                    try verifyGroup()
                    let keys=try scopedKeys(picker,expected:picker.label,role:"AXPopUpButton",before:page,group:name,action:"展开分组") {
                        try verifyGroup()
                        guard page.idle else {throw Problem("原输入区已变化。")}
                    }
                    try check()
                    try Background.requireDesktop()
                    tapLocal(keys)
                    try wait(0.42)
                } else {
                    try press(picker,message:"未能打开分组列表。")
                }
            }
            var menu=try inspect(allowing:.menu)
            for _ in 0..<6 {
                if menu.overlayCount==1 && !menu.items.isEmpty {break}
                try wait(0.12)
                menu=try inspect(allowing:.menu)
            }
            guard menu.overlayCount == 1,menu.home,menu.apps==page.apps,menu.models==page.models,
                  menu.pickers.count==1,CFEqual(menu.pickers[0],picker) else { throw Problem("未能核对分组列表。") }
            let index = try Grouping.choice(name, existing: existing, labels: menu.items.map { $0.label })
            let item = menu.items[index]
            guard item.label == (existing ? name : Grouping.create),
                  !existing || item.classes.contains("cr-workspace-picker-popover__item") else {
                throw Problem("分组列表已变化，未自动选择。")
            }
            if existing && localControls(menu) {
                try verifyGroup()
                let keys=try scopedKeys(item,expected:name,role:"AXMenuItem",before:menu,group:name,action:"原分组") {
                    try verifyGroup()
                    guard menu.idle else {throw Problem("分组选择时输入区已变化。")}
                }
                try check()
                try Background.requireDesktop()
                tapLocal(keys)
                try wait(0.47)
            } else {
                try press(item,message:"无法选择评测分组，请核对分组列表。")
            }
            if existing {
                for _ in 0..<8 {
                    let after=try inspect(allowing:.menu)
                    guard after.home,after.apps==page.apps,after.models==page.models else {throw Problem("分组选择时窗口变化。")}
                    if after.overlayCount==0,after.hasGroup(name),after.idle {return}
                    try wait(0.1)
                }
                throw Problem("分组选择尚未生效，未填写原题。")
            }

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

        // In a covered Electron window the picker popup is sometimes detached
        // from AXChildren. Resolve its own menu using application-scoped AX hit
        // tests. These points are read-only, never coordinates for clicking.
        private func pickerMenu(_ picker:AXUIElement) throws -> AXUIElement? {
            try verify(picker)
            guard picker.bool("AXExpanded")==true, let rect=picker.sceneFrame,
                  let frame=window.sceneFrame else {return nil}
            for distance:CGFloat in [28,48,76] {
                for y in [rect.minY-distance,rect.maxY+distance] {
                    let pt=CGPoint(x:rect.midX,y:y)
                    guard frame.contains(pt) else {continue}
                    for _ in 0..<2 {
                        try check()
                        var hit:AXUIElement?
                        guard elementAt(pt,&hit) == .success else {continue}
                        for _ in 0..<9 {
                            guard let node=hit else {break}
                            let role=node.string("AXRole") ?? ""
                            if role=="AXMenu" {
                                guard node.classes.contains("cr-workspace-picker-dropdown"),
                                      let menu=node.sceneFrame, menu.contains(pt),
                                      min(abs(menu.maxY-rect.minY),abs(menu.minY-rect.maxY))<22 else {break}
                                try verify(node)
                                return node
                            }
                            if ["AXWindow","AXWebArea","AXDialog","AXSheet"].contains(role) {break}
                            hit=node.element("AXParent")
                        }
                    }
                }
            }
            return nil
        }

        private enum Overlay { case menu, editor }

        // One signed WorkBuddy window can contain thousands of sidebar nodes.
        // Read structural attributes together, without pulling editor contents.
        private static let structure = ["AXRole","AXDOMClassList","AXModal","AXChildren"] as CFArray
        private func structureOf(_ node:AXUIElement) -> (String,[String],Bool,[AXUIElement]) {
            var response: CFArray?
            if AXUIElementCopyMultipleAttributeValues(node,Self.structure,[],&response) == .success,
               let fields=response as? [Any], fields.count==4,let role=fields[0] as? String {
                let classes=fields[1] as? [String] ?? []
                let modal=(fields[2] as? NSNumber)?.boolValue == true
                let children=fields[3] as? [AXUIElement] ?? []
                return (role,classes,modal,children)
            }
            return (node.string("AXRole") ?? "",node.classes,node.bool("AXModal")==true,
                    node.attribute("AXChildren") as? [AXUIElement] ?? [])
        }

        private func inspect(allowing overlay: Overlay? = nil, readOnly: Bool = false, matching prompt:String? = nil) throws -> Page {
            try Background.requireDesktop()
            if !readOnly { try verifyWindow() }
            var page = Page()
            var pending = [(window!, false, PromptPath.outside)]
            var visited = 0
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while let (node, inside, parentPath) = pending.popLast() {
                try check()
                visited += 1
                guard visited <= 4500, ProcessInfo.processInfo.systemUptime < deadline else {
                    throw Problem("界面内容较多，无法完整核对，请先手动打开新任务。")
                }
                let (role,classes,modal,children) = structureOf(node)
                let path=prompt==nil ? PromptPath.outside : parentPath.child(classes)
                if let prompt,role=="AXStaticText",path == .userText {
                    page.userMessages+=1
                    if let value=node.string("AXValue"),value.utf8.elementsEqual(prompt.utf8) {page.matchedPrompt=true}
                }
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
                } else if ["AXSheet","AXDialog","AXPopover"].contains(role) || modal {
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
                pending.append(contentsOf: children.reversed().map { ($0, inOverlay, path) })
            }
            if !readOnly,overlay == .menu,page.overlayCount==0,page.pickers.count==1,
               let popup=try pickerMenu(page.pickers[0]) {
                var menuNodes=[popup]
                while let node=menuNodes.popLast() {
                    try check()
                    visited+=1
                    guard visited<=4500,ProcessInfo.processInfo.systemUptime<deadline else {
                        throw Problem("菜单过长，未操作分组。")
                    }
                    let role=node.string("AXRole") ?? ""
                    if (role=="AXMenu" && !CFEqual(node,popup)) || ["AXDialog","AXSheet","AXWebArea"].contains(role) ||
                        node.bool("AXModal")==true || node.classes.contains(where:{$0.hasPrefix("cr-permission-confirm")}) {
                        throw Problem("检测到其他弹窗，未操作分组。")
                    }
                    if role=="AXMenuItem" {page.items.append(node)}
                    let children=node.attribute("AXChildren") as? [AXUIElement] ?? []
                    menuNodes.append(contentsOf:children.reversed())
                }
                page.overlayCount=1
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
        var userMessages=0, matchedPrompt=false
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
            if values.isEmpty, !general, styled.count==1, let selected=styled.first,
               application=="微信小店",models==["Select model: Hy4.1 flash"],homeSlot,home,
               scenes.map({$0.label})==["经营分析","商品管理","订单与售后","素材生成"],
               let parent=scenes.first?.element("AXParent"), parent.string("AXRole")=="AXRadioGroup",
               (parent.attribute("AXARIASetSize") as? NSNumber)?.intValue==4,
               scenes.enumerated().allSatisfy({ pos,tab in
                   tab.enabled && tab.string("AXRole")=="AXRadioButton" && tab.classes.contains("wb-scene-tabs__pill") &&
                   tab.element("AXParent").map({CFEqual($0,parent)})==true && tab.string("AXValue")=="" && tab.bool("AXSelected") != true &&
                   (tab.attribute("AXARIAPosInSet") as? NSNumber)?.intValue==pos+1 &&
                   (tab.attribute("AXARIASetSize") as? NSNumber)?.intValue==4 &&
                   tab.classes.contains("wb-segmented__item--active")==((tab.label)==selected)
               }) {return selected}
            return try Scene.selected(values: values, styled: styled, general: general)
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
    var sceneFrame: CGRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let pos = attribute("AXPosition"), let dim = attribute("AXSize"),
              CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(dim) == AXValueGetTypeID(),
              AXValueGetValue(pos as! AXValue, .cgPoint, &point),
              AXValueGetValue(dim as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0, point.x.isFinite, point.y.isFinite,
              size.width.isFinite, size.height.isFinite else { return nil }
        return CGRect(origin:point, size:size)
    }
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
