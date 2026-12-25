import Foundation

/// Decisions only. These checks never launch, inspect or type into WorkBuddy.
@main
struct DriverChecks {
    typealias Composer = Driver.Composer

    static func main() throws {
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
        // #5 in a real five-row batch returned to 经营分析 after the picker.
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
        print("Offline driver checks passed — drafts, focus, Unicode, send controls, group selection and collisions, environment, cancellation and no retries")
    }
}
