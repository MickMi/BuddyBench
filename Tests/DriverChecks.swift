import AppKit

/// Decisions only. These checks never launch, inspect or type into WorkBuddy.
@main
struct DriverChecks {
    typealias Composer = Driver.Composer

    static func main() throws {
        // A covered window has the same owner, frame and window number.
        // Identical windows or a changed owner must block input.
        typealias Path = Driver.PromptPath
        let list=Path.outside.child(["cr-message-list"])
        let right=list.child(["cr-frame","cr-frame--right"])
        let field=["_editableReadOnly_layout"]
        precondition(right.child([]).child(field) == .userText)
        precondition(Path.outside.child(["cr-frame--right"]).child(field) == .outside)
        precondition(list.child(["cr-frame--left"]).child(field) == .list)
        precondition(right.child(["cr-frame--left"]).child(field) == .list)
        precondition(right.child(["_editable_draft"]) != .userText)
        typealias Background = Driver.Background
        precondition(!Background.ownsFocus(clientFront:true,local:false,foreground:false))
        precondition(Background.ownsFocus(clientFront:true,local:true,foreground:false))
        precondition(Background.ownsFocus(clientFront:true,local:false,foreground:true))
        precondition(!Background.ownsFocus(clientFront:false,local:true,foreground:false))
        precondition(Background.retryWindowRead(.cannotComplete,attempt:0,pinned:true))
        precondition(!Background.retryWindowRead(.cannotComplete,attempt:2,pinned:true))
        precondition(!Background.retryWindowRead(.cannotComplete,attempt:0,pinned:false))
        for status:AXError in [.noValue,.invalidUIElement,.notImplemented,.failure,.success] {
            precondition(!Background.retryWindowRead(status,attempt:0,pinned:true))
        }
        let console=kCGSessionOnConsoleKey as String
        let locked="CGSSessionScreenIsLocked"
        precondition(Background.desktopIssue([console:true]) == nil)
        precondition(Background.desktopIssue([console:true,locked:false]) == nil)
        precondition(Background.desktopIssue([console:true,locked:true])?.contains("锁屏") == true)
        precondition(Background.desktopIssue([console:true,locked:"?"]) != nil)
        precondition(Background.desktopIssue([console:false,locked:false]) != nil)
        precondition(Background.desktopIssue([:]) != nil && Background.desktopIssue(nil) != nil)
        print("Locked, missing and off-console desktops block input, regular active console accepted")
        typealias Focus=Composer.SendFocus
        func decision(_ button:Bool=true,_ editor:Bool=false,_ responder:Bool?=true,
                      wasEditor:Bool=false,local:Bool=true,unchanged:Bool=true,elapsed:TimeInterval=0.45,
                      delivery:Driver.Delivery = .drafted,sent:Int64?=nil,hit:Driver.Scene.HitGate.Hit = .target) -> Focus.Step {
            Focus.step(unchanged:unchanged,delivery:delivery,sentAt:sent,elapsed:elapsed,button:button,editor:editor,
                       responderIsButton:responder,responderIsEditor:wasEditor,localFocus:local,hit:hit)
        }
        precondition(decision() == .ready)
        precondition(decision(false,true,false,wasEditor:true) == .observe)
        precondition(decision(true,false,false,wasEditor:true) == .observe)
        precondition(decision(true,true) == .observe)
        precondition(decision(true,false,nil,local:true) == .ready)
        precondition(decision(true,false,nil,local:false) == .observe)
        precondition(decision(true,false,false) == .stop)
        precondition(decision(elapsed:2.01) == .stop)
        precondition(decision(unchanged:false) == .stop)
        precondition(decision(sent:1) == .stop)
        precondition(decision(hit:.transient) == .observe)
        precondition(decision(hit:.blocked) == .stop)
        for delivery:Driver.Delivery in [.blocked,.sent,.uncertain] { precondition(decision(delivery:delivery) == .stop) }
        print("Delayed focused responder can settle before a single send. Other controls, changes, prior send and deadline fail closed.")
        var retry=Driver.Scene.FocusRetry()
        precondition(!retry.allow(background:false,sameEditor:true,tabFocused:false))
        precondition(!retry.allow(background:true,sameEditor:false,tabFocused:false))
        precondition(!retry.allow(background:true,sameEditor:true,tabFocused:nil))
        precondition(!retry.allow(background:true,sameEditor:true,tabFocused:true))
        precondition(retry.used==0)
        precondition(retry.allow(background:true,sameEditor:true,tabFocused:false))
        precondition(retry.allow(background:true,sameEditor:true,tabFocused:false))
        precondition(!retry.allow(background:true,sameEditor:true,tabFocused:false))
        let frame = CGRect(x: -900, y: 78, width: 860, height: 700)
        func window(_ pid: Int = 10, _ id: Int = 1, _ layer: Int = 0, _ box: CGRect? = nil) -> [String:Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowNumber as String: id,
             kCGWindowLayer as String: layer, kCGWindowBounds as String: (box ?? frame).dictionaryRepresentation]
        }
        func match(_ candidates: [[String:Any]]) -> Background.Window? {
            Background.match(frame, pid: 10, windows: candidates)
        }
        var onscreen=window()
        onscreen[kCGWindowIsOnscreen as String]=true
        let here=match([onscreen])!, away=match([window()])!
        precondition(here.onScreen && !away.onScreen)
        precondition(Background.presence(original:here,current:here,listed:true,empty:false,elapsed:0) == .ready)
        precondition(Background.presence(original:here,current:away,listed:false,empty:true,elapsed:7) == .wait)
        precondition(Background.presence(original:away,current:here,listed:true,empty:false,elapsed:50) == .ready)
        precondition(Background.presence(original:away,current:away,listed:false,empty:true,elapsed:1800) == .blocked)
        precondition(Background.presence(original:away,current:here,listed:false,empty:false,elapsed:0) == .blocked)
        precondition(Background.presence(original:away,current:match([window(10,12)])!,listed:true,empty:false,elapsed:1) == .blocked)
        precondition(Background.presence(original:here,current:match([window(10,1,0,frame.offsetBy(dx:1,dy:0))])!,listed:true,empty:false,elapsed:1) == .blocked)
        print("Off-Space wait before input, covered window, exact restoration, changed number/frame and timeout checked")
        func eligible(_ window:Background.Window, match:Bool=true, existing:Bool=true,
                      app:String="微信小店", model:String="Select model: Hy4.1 flash",
                      general:Bool=false,name:String="评测-A5A5A5A5A5", empty:Bool=true, inactive:Bool=true) -> Bool {
            Background.canUseOtherSpace(existing:existing,pinned:match,application:app,model:model,
                general:general,group:name,previous:away,current:window,empty:empty,inactive:inactive)
        }
        precondition(eligible(away) && !eligible(here))
        precondition(!eligible(away,match:false) && !eligible(away,existing:false))
        precondition(!eligible(away,app:"其他") && !eligible(away,model:"Select model: other"))
        precondition(!eligible(away,general:true) && !eligible(away,name:"") && !eligible(away,name:"新建分组"))
        precondition(!eligible(away,empty:false) && !eligible(away,inactive:false))
        let otherID=match([window(10,2)])!
        precondition(!eligible(otherID))
        precondition(Background.sameWindow(away,away,listed:false,empty:true,inactive:true))
        precondition(Background.sameWindow(away,here,listed:true,empty:false,inactive:true))
        precondition(!Background.sameWindow(here,away,listed:false,empty:true,inactive:true))
        precondition(!Background.sameWindow(away,otherID,listed:false,empty:true,inactive:true))
        precondition(!Background.sameWindow(away,here,listed:false,empty:true,inactive:true))
        precondition(!Background.sameWindow(away,away,listed:false,empty:true,inactive:false))
        precondition(!Background.sameWindow(away,away,listed:true,empty:false,inactive:true))
        print("Off-Space requires the exact existing group, app, model and inactive pinned window. New window or focus changes block input.")
        precondition(match([window(44, 13), window(10, 17, 1), window()])?.number == 1)
        precondition(match([window(10, 11, 0, frame.offsetBy(dx: 1, dy: 0))])?.number == 11)
        precondition(match([window(), window(10, 12)]) == nil)
        precondition(match([window(17)]) == nil && match([window(10, 0)]) == nil)
        precondition(match([window(10, 11, 0, frame.offsetBy(dx: 2, dy: 0))]) == nil)
        precondition(match([[:]]) == nil && match([]) == nil)
        precondition(Background.match(.zero, pid: 10, windows: [window()]) == nil)
        precondition(Background.match(frame, pid: 0, windows: [window(0)]) == nil)
        precondition(Composer.blank(value: "", count: 0, placeholder: nil))
        precondition(Composer.blank(value: "\u{FEFF}\n", count: 2, placeholder: "输入问题"))
        precondition(!Composer.blank(value: "\u{FEFF}\n", count: 2, placeholder: nil))
        precondition(!Composer.blank(value: "", count: 3, placeholder: "输入问题"))
        for draft: String? in [nil, " ", "\n", "未提交", "\u{FEFF}", "输入问题", "\u{FEFF}\n\n"] {
            precondition(!Composer.blank(value: draft, count: nil, placeholder: "输入问题"))
        }
        let examples = [
            "请计算 17 加 25 的结果，只回复数字。",
            "请从“红色有 3 件，蓝色有 5 件”中列出数量最多的颜色，只回复颜色。",
            "查询示例小店昨日成交件数最多的商品",
            "中文👩🏽‍🔬\n第二行  SKU 123"
        ]
        for q in examples {
            for visible in [q, q + "\n", "\u{FEFF}" + q, "\u{FEFF}" + q + "\n", q + "\u{FEFF}\n"] {
                precondition(Composer.matches(q, value: visible))
            }
            for mismatch: String? in [nil, "", String(q.dropLast()), " " + q, q + " ", q + "\n\n", q + q] {
                precondition(!Composer.matches(q, value: mismatch))
            }
        }

        precondition(Composer.canType(authorized: true, enabled: true, focused: true, sameFocus: true))
        precondition(!Composer.canType(authorized: false, enabled: true, focused: true, sameFocus: true))
        precondition(!Composer.canType(authorized: true, enabled: false, focused: true, sameFocus: true))
        precondition(!Composer.canType(authorized: true, enabled: true, focused: nil, sameFocus: true))
        precondition(!Composer.canType(authorized: true, enabled: true, focused: false, sameFocus: true))
        precondition(!Composer.canType(authorized: true, enabled: true, focused: true, sameFocus: false))
        precondition(Composer.canSend(label: "发送", classes: ["cr-send-button"]))
        precondition(!Composer.canSend(label: "发送", classes: ["cr-permission-confirm"]))
        precondition(!Composer.canSend(label: "发送", classes: ["cr-send-button", "cr-send-button--stop"]))
        precondition(!Composer.canSend(label: "发送", classes: ["cr-send-button", "cr-send-button--sending"]))
        for label in ["同意", "确认允许完全访问", "停止", "继续", "重新发送", ""] {
            precondition(!Composer.canSend(label: label, classes: ["cr-send-button"]))
        }

        func target(home: Bool = true, areas: Int = 1, editors: Int = 1, buttons: Int = 1,
                    apps: Set<String> = ["微信小店"], modes: Set<String> = ["经营分析"],
                    models: Set<String> = ["Select model: Hy4.1 flash"], requested: String = "") -> Driver.Identity? {
            try? Driver.Identity.verified(home: home, webAreas: areas, editors: editors, buttons: buttons,
                                          apps: apps, modes: modes, models: models, general: false, requested: requested)
        }
        let verified = target()!
        precondition(target(requested: "微信小店 · 经营分析") == verified)
        precondition(target(requested: "商品管理") == nil && target(requested: "微信支付 / 经营分析") == nil)
        precondition(target(home: false) == nil && target(areas: 2) == nil)
        for count in [0, 2] {
            precondition(target(editors: count) == nil && target(buttons: count) == nil)
        }
        precondition(target(modes: []) == nil && target(models: []) == nil && target(apps: []) == nil)
        precondition(target(apps: ["微信小店","微信支付"]) == nil && target(models: ["A","B"]) == nil)
        for (app, mode, model) in [("其他应用",verified.mode,verified.model),
                                   (verified.application,"其他模式",verified.model),
                                   (verified.application,verified.mode,"其他模型")] {
            let changed = target(apps: [app], modes: [mode], models: [model])!
            // Reject a change during navigation and between questions.
            precondition(!verified.matches(previous: nil, application: app, general: false,
                                           modes: [mode], models: [model]))
            precondition(!changed.matches(previous: verified, application: app, general: false,
                                          modes: [mode], models: [model]))
        }
        precondition(verified.matches(previous: verified, application: verified.application,
                                      general: false, modes: [], models: [verified.model]))

        typealias Scene = Driver.Scene
        let modes = ["经营分析","商品管理","订单与售后","素材生成"]
        // WorkBuddy 5.14.1 can return its notification host for one sample
        // after the group changes. Nothing except a stable target may click.
        let rect = CGRect(x:546,y:193,width:101,height:32)
        var transient = Scene.HitGate()
        precondition(transient.observe(.transient,frame:rect,sameControl:false) == .wait)
        precondition(transient.observe(.target,frame:rect,sameControl:true) == .wait)
        precondition(transient.observe(.target,frame:rect,sameControl:true) == .click)
        precondition(transient.observe(.target,frame:rect,sameControl:true) == .stop)
        var moving = Scene.HitGate()
        precondition(moving.observe(.target,frame:rect,sameControl:false) == .wait)
        precondition(moving.observe(.target,frame:rect.offsetBy(dx:1,dy:0),sameControl:true) == .wait)
        precondition(moving.observe(.target,frame:rect,sameControl:false) == .wait)
        precondition(moving.observe(.transient,frame:rect,sameControl:true) == .wait)
        precondition(moving.observe(.target,frame:rect,sameControl:true) == .wait)
        precondition(moving.observe(.blocked,frame:rect,sameControl:true) == .stop)
        precondition(moving.observe(.target,frame:rect,sameControl:true) == .stop)
        var pinned = Scene.HitGate()
        for i in 1...9 {
            precondition(pinned.observe(.transient,frame:rect,sameControl:true) == (i < 8 ? .wait : .stop))
        }
        var invalid = Scene.HitGate()
        precondition(invalid.observe(.target,frame:.zero,sameControl:true) == .stop)
        let requests = ["商品管理","经营分析","", "微信小店 · 订单与售后", "未启用","未启用","另一个应用/商品管理"]
        precondition(Scene.unsupported(requests,application:"微信小店",fallback:"经营分析",labels:modes,general:false)
                     == ["未启用","另一个应用/商品管理"])
        precondition(Scene.unsupported(["","商品管理"],application:"微信小店",fallback:"经营分析",labels:["商品管理"],general:false) == [""])
        precondition(Scene.unsupported(["","商品管理"],application:"通用",fallback:"",labels:[],general:true) == ["商品管理"])
        print("Transient notification, fresh consecutive hits, no blind clicks, stale controls, bounded wait and per-row preflight OK")
        // #5 in a real five-row batch returned to 经营分析 after the picker.
        func missing(_ prev:Bool=true,_ app:Bool=true,_ group:Bool=true,_ views:Int=1,
                     _ editors:Int=0,_ models:Int=0,_ controls:Int=0,_ home:Bool=false,_ elapsed:Double=0) -> Bool {
            Composer.mayAwaitEditor(previous:prev,sameApp:app,sameGroup:group,views:views,editors:editors,
                                    models:models,controls:controls,home:home,elapsed:elapsed)
        }
        precondition(missing() && missing(true,true,true,1,0,0,0,false,149.9))
        precondition(!missing(false) && !missing(true,false) && !missing(true,true,false))
        precondition(!missing(true,true,true,2) && !missing(true,true,true,1,1))
        precondition(!missing(true,true,true,1,0,1) && !missing(true,true,true,1,0,0,1))
        precondition(!missing(true,true,true,1,0,0,0,true) && !missing(true,true,true,1,0,0,0,false,150))
        print("Missing previous editor: bounded read-only wait, no other group, model, draft or dialog")
        precondition(Composer.ownedFocus(reported:nil,locallyFocused:true,frontInClient:true,editorFocused:true,oneWindow:true))
        precondition(!Composer.ownedFocus(reported:false,locallyFocused:true,frontInClient:true,editorFocused:true,oneWindow:true))
        for i in 0..<4 {
            precondition(!Composer.ownedFocus(reported:nil,locallyFocused:i != 0,frontInClient:i != 1,
                                             editorFocused:i != 2,oneWindow:i != 3))
        }
        let ownText="本次完整原题 🧪"
        func owned(_ value:String?,_ selection:String?,_ delivery:Driver.Delivery = .drafted,
                   _ sentAt:Int64?=nil,_ background:Bool=true) -> Bool {
            Composer.ownedText(ownText,value:value,selection:selection,delivery:delivery,sentAt:sentAt,background:background)
        }
        func returned(_ text:String? = ownText, _ selection:String? = ownText, _ receipt:Bool = true,
                      _ background:Bool = true, _ action:Driver.Delivery = .blocked,_ timestamp:Int64? = nil)->Bool {
            Composer.returnedText(ownText,value:text,selection:selection,recorded:receipt,background:background,delivery:action,sentAt:timestamp)
        }
        precondition(returned())
        precondition(!returned(ownText,ownText,false) && !returned(ownText,ownText,true,false))
        precondition(!returned(ownText,ownText,true,true,.blocked,1))
        for action:Driver.Delivery in [.drafted,.sent,.uncertain] {precondition(!returned(ownText,ownText,true,true,action))}
        for different:String? in [nil,"","已有内容",ownText+" ",ownText+"\n"] {
            precondition(!returned(different) && !returned(ownText,different))
        }
        precondition(owned(ownText,ownText))
        for changed:String? in [nil,"","本次","已有 "+ownText,ownText+" ",ownText+"\n"] {
            precondition(!owned(changed,ownText) && !owned(ownText,changed))
        }
        for delivery:Driver.Delivery in [.blocked,.sent,.uncertain] {
            precondition(!owned(ownText,ownText,delivery))
        }
        precondition(!owned(ownText,ownText,.drafted,1))
        precondition(!owned(ownText,ownText,.drafted,nil,false))
        precondition(!Composer.ownedText("é",value:"e\u{301}",selection:"é",delivery:.drafted,sentAt:nil,background:true))
        print("Only exact same-attempt input with complete selection, background and no submission allowed")
        // Group selection may take longer than loading the new page.
        // Require fresh stability observations after it has ended.
        var overlapping = Scene.HomeReadiness()
        for mark in [3.7,3.9,4.1] {
            let ready=try overlapping.ready("订单与售后",elapsed:mark,safe:true)
            precondition(!ready)
        }
        let settledAfterSelection=try overlapping.ready("订单与售后",elapsed:4.4,safe:true)
        precondition(settledAfterSelection)
        let partial="这周订单变化？"
        precondition(Composer.mayStillRender(partial,value:"这周订单"))
        precondition(Composer.mayStillRender(partial,value:"\u{FEFF}这周\n"))
        precondition(Composer.mayStillRender(partial,value:partial+"\u{FEFF}\n"))
        precondition(!Composer.mayStillRender(partial,value:"这周商品"))
        precondition(!Composer.mayStillRender(partial,value:"\u{FEFF}\n"))
        precondition(!Composer.matches(partial,value:"这周订单"))
        print("Off-Space editor prefixes can wait but never submit or append")
        var late = Scene.HomeReadiness()
        for pair:(String?,Double) in [("商品管理",0),("商品管理",0.16),("商品管理",0.35),
                                      ("商品管理",1.3),("经营分析",2.54),("经营分析",2.91)] {
            let safe=try late.ready(pair.0,elapsed:pair.1,safe:true)
            precondition(!safe)
        }
        let settled=try late.ready("经营分析",elapsed:3.21,safe:true)
        precondition(settled)
        let lost=try late.ready(nil,elapsed:3.4,safe:true)
        precondition(!lost)
        precondition((try? late.ready("经营分析",elapsed:4.4,safe:false))==nil)
        var slower = Scene.HomeReadiness()
        for sample in [0.0,3.0] {
            let enough=try slower.ready("素材生成",elapsed:sample,safe:true)
            precondition(!enough)
        }
        let stable=try slower.ready("素材生成",elapsed:3.3,safe:true)
        precondition(stable)
        print("Fresh task before delayed default, same-mode samples, ambiguity and unexpected draft protection OK")
        let options = ["经营分析","商品管理","订单与售后","素材生成"]
        for scene in options {
            precondition(Scene.needsFreshSelection(current:scene,wanted:scene,baseline:options[0],labels:options) == (scene != options[0]))
            precondition(!Scene.needsFreshSelection(current:options[0],wanted:scene,baseline:options[0],labels:options))
        }
        precondition(!Scene.needsFreshSelection(current:options[1],wanted:options[1],baseline:options[0],labels:Array(options.prefix(2))))
        var scene = Scene.Stability("商品管理")
        for (observed,expected): (String?,Scene.Stability.Step) in [
            ("经营分析", .choose),("商品管理", .sample),("经营分析", .choose),
            (nil, .sample),("商品管理", .sample),("商品管理", .ready)] {
            let actual = try scene.observe(observed, safe:true)
            precondition(actual == expected)
        }
        precondition((try? scene.observe("经营分析",safe:true)) == nil)
        for mode in ["经营分析","商品管理"] {
            var blocked = Scene.Stability("商品管理")
            precondition((try? blocked.observe(mode,safe:false)) == nil)
        }
        print("Post-group reset, stable selection after focus, bounded retry and unsafe target rejection OK")
        for key in modes {
            for request in [key, "微信小店 · " + key, "微信小店/" + key] {
                let wanted = try Scene.target(request, application:"微信小店", fallback:modes[0], labels:modes, general:false)
                precondition(wanted == key)
            }
        }
        for bad in ["微信支付 · 商品管理","商品","商品管理 · 经营分析"," · ","商品管理/商品管理"] {
            precondition((try? Scene.target(bad,application:"微信小店",fallback:modes[0],labels:modes,general:false)) == nil)
        }
        precondition((try? Scene.target("",application:"微信小店",fallback:modes[1],labels:modes,general:false)) == modes[1])
        precondition((try? Scene.target(modes[0],application:"微信小店",fallback:modes[0],labels:modes+modes,general:false)) == nil)
        precondition((try? Scene.selected(values:[modes[1]],styled:[modes[1]],general:false)) == modes[1])
        precondition((try? Scene.selected(values:[modes[0],modes[1]],styled:[modes[1]],general:false)) == nil)
        precondition((try? Scene.selected(values:[modes[0]],styled:[modes[1]],general:false)) == nil)
        precondition((try? Scene.selected(values:[],styled:[],general:false)) == nil)
        precondition((try? Scene.selected(values:[],styled:[],general:true)) == "")
        func navigable(_ name: String? = "评测-X", _ selected: [String] = ["评测-X"],
                       _ blank: Bool = true, _ label: String = "停止",
                       _ classes: [String] = ["cr-send-button","cr-send-button--sending"]) -> Bool {
            Composer.canLeaveBusy("评测-X",previous:name,selectedGroups:selected,blank:blank,label:label,classes:classes)
        }
        precondition(navigable() && !navigable(nil) && !navigable("评测-Y"))
        precondition(!navigable("评测-X",["评测-Y"]) && !navigable("评测-X",["评测-X","评测-X"]))
        precondition(!navigable("评测-X",["评测-X"],false) && !navigable("评测-X",["评测-X"],true,"确认"))
        precondition(!navigable("评测-X",["评测-X"],true,"停止",["cr-send-button"]))
        print("Scene restoration, conflicting mode indicators, and verified group navigation OK")
        typealias Group = Driver.Grouping
        let name = "BB-030-F25D"
        precondition(Group.valid(name))
        precondition(Group.valid("小店 · 昨日销量"))
        for invalid in ["新建分组", "选择分组", "  ", "测\n试", "末尾 ", "评\u{0}测"] {
            precondition(!Group.valid(invalid))
        }
        precondition(Group.matches("", pickers: []))
        precondition(Group.matches("", pickers: ["选择分组"]))
        precondition(!Group.matches("", pickers: [name]))
        precondition(Group.matches(name, pickers: [name]))
        for invalid in [[], ["选择分组"], [name,name], ["BB-030-F25D-2"]] {
            precondition(!Group.matches(name, pickers: invalid))
        }
        let menu = ["其他批次", "新建分组", name]
        precondition((try? Group.choice(name, existing: true, labels: menu)) == 2)
        precondition((try? Group.choice(name, existing: false, labels: menu)) == nil)
        precondition((try? Group.choice(name, existing: true, labels: menu + [name])) == nil)
        precondition((try? Group.choice(name, existing: true, labels: ["新建分组"])) == nil)
        precondition((try? Group.choice(name, existing: false, labels: ["新建分组"])) == 0)
        precondition((try? Group.choice(name, existing: false, labels: ["新建分组","新建分组"])) == nil)
        precondition((try? Group.choice(name, existing: false, labels: ["其他批次"])) == nil)

        for succeeded in [true, false] {
            let attempt = Driver.Submission()
            var presses = 0
            let result: Void? = try? attempt.once { presses += 1; return succeeded }
            precondition((result != nil) == succeeded)
            precondition((try? attempt.once { presses += 1; return true }) == nil && presses == 1)
        }
        let cancelled = Driver.Submission()
        try cancelled.check()
        cancelled.stop()
        precondition((try? cancelled.check()) == nil)
        precondition((try? cancelled.once { fatalError("Cancelled send ran") }) == nil)
        print("Offline driver checks passed — window binding, drafts, focus, Unicode, send controls, group selection and collisions, environment, cancellation and no retries")
    }
}
