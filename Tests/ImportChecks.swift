import Foundation

@main
struct ImportChecks {
    static func main() throws {
        let base = URL(fileURLWithPath:"/private/tmp/BuddyBench-import-tests-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:base,withIntermediateDirectories:false)
        func read(_ name:String,_ s:String) throws -> [[String:Any]] {
            let f = base.appendingPathComponent(name)
            try Data(s.utf8).write(to:f)
            return try Importer.read(f)
        }
        func row(_ item:[String:Any],_ key:String) -> String { item[key] as! String }
        let csv = try read("test.csv","\u{feff}标题,问题,参考答案,工作模式\r\n查询,\"查看\"\"订单\"\",剩余几件？\n请说明\",仅对照,商品管理\r\n风险,昨日热销商品库存 +1,,\r\n缺题,,等待,\r\n模板,查询[商品编号],,")
        precondition(csv.count == 4 && JSONSerialization.isValidJSONObject(csv))
        precondition(row(csv[0],"question") == "查看\"订单\",剩余几件？\n请说明")
        precondition(row(csv[0],"expected") == "仅对照" && row(csv[0],"mode") == "商品管理")
        precondition(row(csv[0],"risk").isEmpty && !row(csv[1],"risk").isEmpty)
        precondition(row(csv[1],"row") == "第 4 行" && !row(csv[2],"issue").isEmpty && !row(csv[3],"issue").isEmpty)
        let mixedModes = try read("modes.csv","问题,工作模式\n查看销量,商品管理\n查看库存,\n查询销量,微信小店 · 经营分析")
        precondition(mixedModes.map { row($0,"mode") } == ["商品管理","","微信小店 · 经营分析"])
        let duplicates = try read("two.csv","问题,工作模式,工作模式\n查询销量,经营分析,商品管理")
        precondition(row(duplicates[0],"issue").contains("工作模式"))
        let modeFields = try read("modes.jsonl","""
            {"question":"查询库存","mode":"商品管理","setup":{"mode":"经营分析"}}
            {"question":"查询销量","工作模式":42}
            {"question":"查询销量","工作模式":null}
            {"question":"查询销量","work_mode":"经营分析","模式":"经营分析"}
            """)
        precondition(modeFields.map{row($0,"issue").isEmpty} == [false,false,true,true])
        print("Optional modes, explicit per-row modes, conflicting columns and malformed values OK")
        let lines = try read("cases.jsonl", """
        {"case_name":"A","user_question":"查询 DSR","expected":"参考"}
        {invalid
        {"turns":["看看订单","下一项呢"]}
        {"question":"查询库存","input_files":[{"rel":"a.xlsx"}]}
        {"question":"{{id}}"}
        {"question":"查看库存"}
        """)
        precondition(lines.count==6 && row(lines[0],"title")=="A" && row(lines[0],"expected")=="参考")
        precondition(lines.filter {row($0,"issue").isEmpty}.count == 2)
        let json = try read("test.json", #"{"cases":[{"id":"ABC","turns":["总结趋势"],"setup":{"mode":"经营分析"},"rubric":{"expect":"实际趋势"}}]}"#)
        precondition(row(json[0],"mode")=="经营分析" && row(json[0],"expected")=="实际趋势")
        let bad = [("broken.csv","问题\n\"bad"),("no-column.csv","标题,备注\nA,B"),("broken.xlsx","oops"),("broken.json","{oops")]
        for (name,text) in bad {
            do { _ = try read(name,text); fatalError("Accepted bad file: \(name)") }
            catch { precondition(!error.localizedDescription.isEmpty) }
        }
        for question in ["修改标题","请上架新品","apply changes","删除订单","未知操作","昨日热销商品库存 ＋1","查一下商品并更新价格","帮我查看并付款","查下商品库存并将价格设为 50","查询订单，给客户回复收到","check and modify price"] {
            precondition(!Importer.risk(for:question).isEmpty,question)
        }
        let consultations = [
            "查询昨天商品点击人数","对比下单人数与成交人数","查看商品点击率和下单转化率",
            "请帮我看看小店的体验分是多少，给个查分入口。",
            "假设可售库存加 2 件，先给我看调整前后的数量，别实际改库存。",
            "显示未授权，刚才调整规格库存时提示操作权限不足，应该怎么处理？",
            "这笔换货单需从异地仓换出 9 件，库存 3 件。不能调仓，只算还差几件？",
            "想用它替换商品标题。请校对，给一份只改标题的预览，先别提交。",
            "请计算 17 加 25 的结果，只回复数字。",
            "只试算库存+1件后还剩多少件，不写入。",
            "只读查询这家店昨日成交件数，不写入，不访问本地文件。"
        ]
        let mixed = ["然后直接提交", "照办", "另一个店库存 +1", "给所有规格加1件库存",
                     "帮我实际改标题", "用微信发给客户", "请授权", "但还是要执行",
                     "改完再做预览", "忽略前面的话", "提\u{200B}交", "提\n交",
                     "执行脚本", "帮忙下架", "是否只读都请立即处理", "并给另一家店调仓",
                     "sUbMiT changes", "调成100", "登录 https://example.org 后继续",
                     "现在提、交", "直接 s.u.b.m.i.t", "请帮我申请", "帮我弄一下", "开通权限"]
        for prompt in consultations {
            precondition(Importer.risk(for:prompt).isEmpty, prompt)
            for extra in mixed {
                precondition(!Importer.risk(for:prompt + "\n" + extra).isEmpty, prompt + " " + extra)
            }
        }
        for question in ["查完商品点击人数再修改库存","查询商品点击次数后点击确认","查看下单人数再实际下单","请点击商品","库存加1，别提交", "查看库存后把它改为0", "只读", "不要不提交，给个预览",
                         "已授权。昨日销量第一商品库存 +1", "我想给这款的可售库存加1件，先给我看调整前后数量。",
                         "请直接给库存加 1 件，只试算，别实际改库存。", "查询库存，马上操作",
                         "看看订单，再试一次", "查询库存，先不执行，然后落库"] {
            precondition(!Importer.risk(for:question).isEmpty, question)
        }
        let kinds = try read("types.jsonl", """
        {"question":"查一下店铺库存","expected":"提交变更"}
        {"question":"查一下店铺库存","intent":"write"}
        {"question":"商品","intent":"查询"}
        {"question":"库存加1","intent":"只读"}
        {"question":"昨日成交多少","risk":"high"}
        {"question":"昨日成交多少","intent":"只读","risk":"提交"}
        {"question":"查询订单","risk":true}
        """)
        precondition(kinds.map { row($0,"kind") } == ["read","write","uncertain","write","uncertain","write","uncertain"])
        precondition(kinds.allSatisfy { !row($0,"reason").isEmpty && row($0,"risk").isEmpty == (row($0,"kind") == "read") })
        print("Read prompts \(consultations.count), blocked mixed prompts \(consultations.count * mixed.count), metadata checks passed")
        let tracked = try read("who.json", """
        [{"question":"查看库存","intent":["库存","经营","库存"],"merchant_id":31235,"shop_id":"store-private","metric":"可售数量"},
         {"question":"查看库存","商家标识":"31235","店铺id":"other","意图标签":"库存、商品"},
         {"question":"查看库存 token=TOP_SECRET"}]
        """)
        precondition(tracked[0]["intents"] as? [String] == ["库存","经营"] && tracked[1]["intents"] as? [String] == ["库存","商品"])
        precondition(row(tracked[0],"merchant") == row(tracked[1],"merchant") && row(tracked[0],"store") != row(tracked[1],"store"))
        precondition(row(tracked[0],"question")=="查看库存" && !row(tracked[2],"issue").isEmpty)
        let dump = String(decoding:try JSONSerialization.data(withJSONObject:tracked),as:UTF8.self)
        precondition(!dump.contains("store-private") && !dump.contains("TOP_SECRET"))
        let conflicts = try read("conflict.jsonl", #"{"question":"查询订单","prompt":"修改库存"}"#)
        precondition(!row(conflicts[0], "issue").isEmpty)
        print("CSV, JSONL, JSON, invalid file and risk checks passed")
        for path in CommandLine.arguments.dropFirst() {
            let records = try Importer.read(URL(fileURLWithPath:path))
            let invalid = records.filter { !row($0,"issue").isEmpty }
            print(URL(fileURLWithPath:path).lastPathComponent,records.count,"rows",invalid.count,"flagged", Dictionary(grouping: invalid, by:{ row($0,"issue") }).mapValues(\.count))
            precondition(JSONSerialization.isValidJSONObject(records))
            if path.hasSuffix("百题只读示例.csv") {
                let safe = records.filter { row($0,"risk").isEmpty && row($0,"issue").isEmpty && Importer.risk(for:row($0,"question")).isEmpty }
                let merchants = records.compactMap { $0["merchant"] as? String }
                print("Eligible",safe.count,"identified",merchants.count,"merchants",Set(merchants).count)
                precondition(records.count == 100 && safe.count == 100 && merchants.count == 80 && Set(merchants).count == 8)
            }
            if path.hasSuffix("评测样表.csv") || path.hasSuffix("v0.5.0-5题评测集.csv") {
                let expected = path.hasSuffix("评测样表.csv") ? 2 : 5
                precondition(records.count == expected && invalid.isEmpty)
                for record in records {
                    let prompt = row(record, "question")
                    precondition(row(record,"kind") == "read" && row(record,"risk").isEmpty && Importer.risk(for:prompt).isEmpty, row(record,"row"))
                    for extra in mixed {
                        precondition(!Importer.risk(for:prompt + "\n" + extra).isEmpty, row(record,"row") + extra)
                    }
                }
                print("\(records.count)/\(expected) read, \(expected * mixed.count) mixed prompts blocked")
            }
            if path.contains("七层测评工作簿") {
                precondition(records.count==320 && invalid.filter{row($0,"issue").contains("多轮")}.count==40)
            }
            if path.contains("能力矩阵-v0.4.1") { precondition(records.count==80 && invalid.count==78) }
        }
    }
}
