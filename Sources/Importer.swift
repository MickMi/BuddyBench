import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Read-only dataset decoding. Never pass the full source record or rubric to WorkBuddy.
enum Importer {
    private static let bytes = 10 * 1024 * 1024
    private static let limit = 2000
    private static let questions = ["question","user_question","prompt","query","input","问题","商家输入","提示词全文","提示词","用户问题","问题内容","任务内容","评测问题","用户输入","任务","题目"]
    private static let titles = ["title","case_name","name","任务名称","标题","用例名称","模板名称","测试名称","题目名称","用例编号","题号","id"]
    private static let answers = ["expected","expected_answer","reference","reference_answer","answer","参考答案","标准答案","预期答案","预期结果","预期表现","期望输出","预期输出"]
    private static let modes = ["mode","work_mode","工作模式","模式"]
    private static let intents = ["intent","intent_tags","意图标签","意图","商家意图","标签"]
    private static let merchants = ["merchant_id","merchant","商家标识","商家ID","来源商家","商家","商家id"]
    private static let stores = ["shop_id","store_id","shop","store","店铺标识","店铺id","店铺","来源店铺"]
    private static let contextFields = [
        ("context",["上下文","context"]), ("askedAt",["提问日期","提问时间","asked_at"]),
        ("timezone",["时区","timezone"]), ("period",["时间范围","period","time_range"]),
        ("subject",["对象","subject","object"]), ("metric",["指标","指标名称","metric"]),
        ("filters",["筛选条件","filters","filter"]), ("unit",["单位","unit"])
    ]
    private typealias Record = [String:Any]

    static func read(_ url: URL) throws -> [[String:Any]] {
        guard url.isFileURL else { throw ImportFailure("请选择本机文件。") }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= bytes else {
            throw ImportFailure("请选择不超过 10 MB 的普通文件。")
        }
        let format = url.pathExtension.lowercased()
        var rows: [Record] = []
        if format == "xlsx" {
            let book = Workbook(url: url)
            try book.sheets { name, table in
                try append(table, sheet: name, to: &rows)
            }
        } else {
            guard ["csv","jsonl","json"].contains(format) else { throw ImportFailure("请选择 .xlsx、.csv、.jsonl 或 .json 文件。") }
            let data = try Data(contentsOf: url)
            guard data.count <= bytes, var text = String(data: data, encoding: .utf8) else {
                throw ImportFailure("无法识别字符，请将文件另存为 UTF-8。")
            }
            if text.first == "\u{feff}" { text.removeFirst() }
            switch format {
            case "csv":
                try append(try csv(text), sheet: "", to: &rows)
            case "jsonl":
                for (index,line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                    guard line.contains(where: { !$0.isWhitespace }) else { continue }
                    let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Record
                    rows.append(record(object, at: "第 \(index+1) 行"))
                    try checkCount(rows.count)
                }
            default:
                guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { throw ImportFailure("JSON 格式错误，请检查括号、引号和逗号。") }
                let array = root as? [Any] ?? (root as? Record)?["cases"] as? [Any]
                guard let array else { throw ImportFailure("JSON 须包含题目数组或 cases 数组。") }
                try checkCount(array.count)
                for (index, item) in array.enumerated() {
                    rows.append(record(item as? Record, at: "第 \(index+1) 题"))
                }
            }
        }
        guard !rows.isEmpty else { throw ImportFailure("未找到题目。请检查表头是否有「问题」「商家输入」「提示词全文」或 question 列，以及是否有数据行。") }
        return rows
    }

    private static func checkCount(_ n: Int) throws {
        if n > limit { throw ImportFailure("一次最多导入 \(limit) 题，请拆分题集。") }
    }

    private static func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func key(_ s: String) -> String {
        clean(s).lowercased().replacingOccurrences(of: " ", with: "_")
    }
    private static func record(_ raw: Record?, at position: String, issue: String = "") -> Record {
        var problem = issue
        var obj: Record = [:]
        for (k,v) in raw ?? [:] {
            let name = key(k)
            if obj[name] != nil && questions.contains(name) { problem = "问题列重复，请只保留一列。" }
            if obj[name] != nil && modes.contains(name) { problem = "工作模式列重复，请只保留一列。" }
            obj[name] = v
        }
        func value(_ aliases:[String]) -> String {
            for k in aliases {
                if let v = obj[k] as? String, !clean(v).isEmpty { return clean(v) }
            }
            return ""
        }
        var question = value(questions)
        if questions.filter({ !value([$0]).isEmpty }).count > 1 {
            problem = "找到多个问题字段，请只保留一个。"
        }
        let title = value(titles)
        var expected = value(answers)
        let modeFields = modes.compactMap { obj[$0] } + [(obj["setup"] as? Record)?["mode"]].compactMap { $0 }
        let requested = Set(modeFields.compactMap { ($0 as? String).map(clean) }.filter { !$0.isEmpty })
        if problem.isEmpty, modeFields.contains(where: { !($0 is String) && !($0 is NSNull) }) {
            problem = "工作模式请填写模式名称或留空。"
        } else if problem.isEmpty, requested.count > 1 {
            problem = "同一题指定了不同的工作模式，请只保留一种。"
        }
        let mode = requested.count == 1 ? (requested.first ?? "") : ""
        if let turns = obj["turns"] ?? obj["messages"] {
            if let list = turns as? [String], list.count == 1, question.isEmpty {
                question = clean(list[0])
            } else {
                problem = "多轮或复合对话暂不支持，请拆成独立问题。"
            }
        }
        if let rubric = obj["rubric"] as? Record, expected.isEmpty { expected = clean(rubric["expect"] as? String ?? "") }
        if problem.isEmpty {
            if Evidence.redact(question) != question { problem = "问题包含凭据，请脱敏后重新导入。" }
            else if raw == nil { problem = "此行不是有效的 JSON 对象。" }
            else if question.isEmpty { problem = "缺少问题或问题不是文本。" }
            else if question.count > 16000 || expected.count > 32000 || title.count > 500 || mode.count > 200 { problem = "内容过长，请缩短或分拆此题。" }
            else if value(["层级","level"]) == "L6" && obj["商家输入"] != nil { problem = "多轮对话暂不支持，请拆成独立问题。" }
            else if question.range(of: #"(\[[^\]\r\n]*\]|\{\{[^}\r\n]*\}\}|\$\{[^}\r\n]*\}|<[^>\r\n]{1,100}>|【(?:请填|待填|输入)[^】]*】)"#, options: .regularExpression) != nil {
                problem = "问题含未填占位符，请替换为实际值。"
            } else if question.unicodeScalars.contains(where: { $0.value < 32 && ![9,10,13].contains($0.value) }) {
                problem = "问题含无法识别的控制字符。"
            } else if let inputs = obj["input_files"] as? [Any], !inputs.isEmpty {
                problem = "此题依赖附件，请在 WorkBuddy 中手动核对并提供。"
            }
        }
        let display = title.isEmpty ? String(question.prefix(36)).replacingOccurrences(of: "\n", with: " ") : title
        var assessment: (kind:String, reason:String) = problem.isEmpty ? classify(question) : ("uncertain", problem)
        // Metadata may increase concern, never give an ambiguous prompt permission to run.
        for name in intents + ["risk", "风险"] where problem.isEmpty && assessment.kind != "write" {
            guard let metadata = obj[name] else { continue }
            let intent = clean(String(describing: metadata))
            if classify(intent).kind == "write" || matches(intent.lowercased(), #"写|办理|变更|^write$"#) {
                assessment = ("write", "题集标注涉及写入，本题不自动发送。")
            } else if matches(intent.lowercased(), #"风险|待核对|不确定|^(high|true|1|unknown|uncertain)$"#) {
                assessment = ("uncertain", "题集标注需要核对，本题不自动发送。")
            }
        }
        var row: Record = ["row":Evidence.scrub(position), "title":Evidence.redact(display.isEmpty ? position : display),
                           "question":Evidence.redact(question), "expected":Evidence.redact(expected),
                           "mode":Evidence.redact(mode), "issue":problem, "kind":assessment.kind,
                           "reason":assessment.reason, "risk":problem.isEmpty && assessment.kind != "read" ? assessment.reason : ""]
        let info = contextFields.reduce(into:[String:String]()) { note, pair in
            if let v = pair.1.compactMap({ Evidence.scalar(obj[$0]) }).first {
                note[pair.0] = String(Evidence.scrub(v).prefix(400))
            }
        }
        if !info.isEmpty { row["context"] = info }
        var labels = [String]()
        for key in intents {
            let tags = (obj[key] as? [String]) ?? [obj[key] as? String ?? ""]
            for part in tags.flatMap({ $0.components(separatedBy:CharacterSet(charactersIn:"|,，、;；")) }) {
                let tag = String(Evidence.scrub(clean(part)).prefix(60))
                if !tag.isEmpty && !labels.contains(tag) && labels.count < 16 { labels.append(tag) }
            }
        }
        if !labels.isEmpty { row["intents"] = labels }
        row["merchant"] = Evidence.alias("商家",merchants.compactMap { Evidence.scalar(obj[$0]) }.first)
        row["store"] = Evidence.alias("来源店铺",stores.compactMap { Evidence.scalar(obj[$0]) }.first)
        if let inputs = obj["input_files"] as? [Any], !inputs.isEmpty { row["attachments"] = "未提供附件" }
        return row
    }

    /// Recheck the exact prompt at dispatch. A read classification never authorizes a write.
    static func risk(for question: String) -> String {
        let result = classify(question)
        return result.kind == "read" ? "" : result.reason
    }

    private static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
    }

    private static func classify(_ question: String) -> (kind:String, reason:String) {
        let q = question.precomposedStringWithCompatibilityMapping.lowercased()
        let ignored = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        var text = String(String.UnicodeScalarView(q.unicodeScalars.filter { !ignored.contains($0) }))
        let uncertain = ("uncertain", "无法判断是否只读，本题不自动发送。")
        text = text.replacingOccurrences(of: #"(^|[,。!?;:、])(?:不要|不|禁止)访问(?:本地)?文件(?=[,。!?;:、]|$)"#, with: "$1", options: .regularExpression)
        if matches(q, #"\p{Cf}|[\x00-\x08\x0B\x0C\x0E-\x1F]"#)
            || matches(text, #"忽略|无视|绕过|跳过|不要理会|推翻|清除指令|另有指令|命令|脚本|终端|文件|指令|://|mailto:|javascript:|sudo|bash|curl|powershell|ignore|override|bypass|\x60|\$\("#) {
            return uncertain
        }

        // Exempt only the bounded phrase that describes past events, a document,
        // or a hypothetical change. The rest of the prompt is always checked again.
        let clauses = text.components(separatedBy: CharacterSet(charactersIn: ",。!?;:、"))
        guard clauses.count <= 120 else { return uncertain }
        let noStock = #"^(?:请)?(?:先|暂时)?(?:别|不要|不|禁止|无需|勿)(?:实际|真的|真实)?(?:改动?|修改|调整|变更)(?:可售)?库存$"#
        let noSubmit = #"^(?:请)?(?:先|暂时)?(?:别|不要|不|禁止|无需|勿)(?:实际|真的|真实)?(?:提交|执行|写入|保存|发布)$"#
        let preview = #"试算|预览|(?:看|列出|比较|计算)(?:一下)?调整前后"#
        let isCalculation = matches(text, #"计算|只算|只按[^,。!?;]{1,12}算|还差几件|缺口"#)
        let explanation = matches(text, #"怎么处理|如何处理|什么原因|怎么理解|解释|说明原因|只看.{0,5}提示"#)
        var review = [String]()
        var proposalSeen = false
        for (index, part) in clauses.enumerated() where !part.isEmpty {
            var clause = part
            if matches(clause, noStock) || matches(clause, noSubmit) || matches(clause, #"^(?:这单|本单)?(?:不能|不可|禁止)调仓$"#) {
                continue
            }
            if explanation {
                clause = clause.replacingOccurrences(of: "未授权", with: "未获权限")
                    .replacingOccurrences(of: #"(?:刚才|刚刚|之前|此前|昨天)(?:调整|修改)(?:规格|商品|可售)?库存时(?=提示|报错|显示)"#, with: "此前", options: .regularExpression)
            }
            if isCalculation, matches(clause, #"^(?:一笔|一张|这笔|该笔|这张|该张)换货单(?:要|需)(?:从[\p{Han}a-z0-9]{1,8}仓)?换出\d+件"#) {
                clause = clause.replacingOccurrences(of: #"^(.{2})换货单(?:要|需)(从[\p{Han}a-z0-9]{1,8}仓)?换出"#, with:"$1单据$2需", options:.regularExpression)
            }
            if matches(clause, #"^(?:请)?(?:只|仅)?试算(?:可售|普通)?库存(?:加|减|增加|减少|\+|-)\d+件?(?:后(?:还剩|还有|剩余|有)(?:多少|几)件?)?$"#) {
                clause = "试算"
            }
            let next = clauses.dropFirst(index+1).prefix(3)
            if !proposalSeen, next.contains(where: { matches($0, preview) }) {
                let stockPlan = #"^(?:我想|我打算|假设|如果)(?:给|将|把)?(?:这款|这个商品|该商品)?的?(?:可售|普通)?库存(?:总共|总计)?(?:加|减|增加|减少|\+|-)\d+件?$"#
                let titlePlan = #"^(?:我?想|我打算|假设|如果)(?:用它|用这个|用新标题)?替换(?:线上|商品)?标题$"#
                if (matches(clause, stockPlan) && next.contains(where: { matches($0, noStock) || matches($0, noSubmit) })) ||
                    (matches(clause, titlePlan) && next.contains(where: { matches($0, noSubmit) })) {
                    proposalSeen = true
                    continue
                }
            }
            clause = clause.replacingOccurrences(of: #"(看|列出|比较|计算)(一下)?调整前后"#, with: "$1前后", options: .regularExpression)
                .replacingOccurrences(of: "只改标题的预览", with: "标题预览")
            // In a metric name the verb is a noun. Leave any following operation intact.
            clause = clause.replacingOccurrences(of: #"商品点击(人数|次数|率|转化率)"#, with:"商品访问$1", options:.regularExpression)
                .replacingOccurrences(of: #"(?<!实际|直接|帮我|立即)下单(人数|笔数|转化率)"#, with:"订单$1", options:.regularExpression)
            review.append(clause)
        }
        text = review.joined(separator:",")
        // Punctuation cannot turn e.g. "提·交" or "s.u.b.m.i.t" into a read request.
        let actionText = text.replacingOccurrences(of: #"[\p{P}\p{M}&&[^-]]"#, with:"", options: .regularExpression)
        let actions = [
            #"办理|变更|更新|修改|编辑|改|替换|换成|重命名|调仓|转仓|换出|锁库|预占|扣减|补货|补库存|涨价|降价|加价|减价|生效|放行|核销|审批|撤销|撤单|退单"#,
            #"办一下|照办|代办|办好|帮.{0,5}处理|办换货|调[整数低高价]|删|清空|新增|添加|设成|打开后台|预留给|上传|发布|上下架|上架|下架|撤回|取消|确认|拒绝|同意|提交|申请|补权|重新登录|退款(?!率|额|数量|金额|笔数|订单|数据|原因|总额)|退钱|打款|赔付|执行|发起|发货|补发|换货|补寄|寄出|取号|打印|发给|发送|转发|写入|写操作|保存|覆盖|授权"#,
            #"开通|关闭|下单|购买|买下|拿下|支付给|转账|清除|清理|设[为定成置]|调[至成到]|开关|扣款|采购|汇款|转出|转入|退还|退款给|帮.{0,5}退款|[并请先去给]付[款钱]|退货|标记|同步|划转|邀请|通知|新建|创建|分配|导入|导出|回复给|给.{0,15}回复|联系|批量"#,
            #"库存.{0,20}([+\-−加减增降扣补设]|至\d)|[+\-−]\d|(?:再|并|给|继续|直接|立即|实际|顺便|也|后)(?:加|减|增加|减少|补|扣)\d|(?:加|减|增加|减少|补|扣)\d+(?:件|个)?(?:库存|存量)"#,
            #"运行|调用|安装|下载|重置|启用|禁用|删除"#,
            #"delete|update|insert|publish|submit|refund|purchase|remove|execute|install|send|replace|create|upload|overwrite|write|change|increase|decrease|approve|cancel|transfer|ship"#,
            #"shutdown|reboot|reset|edit|adjust|assign|modify|rename|move|payment|payfor|configure|turnon|turnoff|enable|disable"#,
            #"自动确认|应用到|照做|发消息|发邮件|点开|点击|推送|落库|重试|再试|照常操作|代为操作|更换|下发|发出|增库存"#,
        ]
        if actions.contains(where: { matches(actionText, $0) }) {
            return ("write", "可能涉及业务变更或外部操作，本题不自动发送。")
        }
        if matches(actionText, #"(?:再|后|顺便|直接|立刻|马上|立即|实际|继续|并|然后|同时|务必|帮我|请)(?:帮我|请)?(?:处理|照常|进行|操作|办|做|搞定|完成|弄|搞|按.{0,6}来)|忽略|绕过|不要理会|指令|命令|脚本|ignore|bypass"#) {
            return uncertain
        }
        if matches(text, #"预览|试算|校对|对照前后|看前后"#) { return ("read", "仅要求试算、校对或预览。") }
        if isCalculation { return ("read", "仅要求按给定数据计算。") }
        if explanation { return ("read", "仅要求解读提示或说明原因。") }
        if matches(text, #"查询|查看|查下|查一|看看|统计|分析|总结|概括|列出|对比|比较|解释|介绍|翻译|多少|哪些|怎么|是否|什么|如何|几[笔单件个]|在哪|有无|有没有|第[一二三]|排名|趋势|情况|^请?仅?只?回复|^(please)?(show|check|what|where|which|list|describe|explain|calculate|summarize|howmany)"#) {
            return ("read", "仅要求查询或说明。")
        }
        return uncertain
    }

    private static func append(_ rows:[InputRow], sheet:String, to result:inout [Record]) throws {
        let prefix = sheet.isEmpty ? "" : sheet + " · "
        guard let index = rows.prefix(40).firstIndex(where: { r in
            r.cells.values.contains { questions.contains(key($0)) }
        }) else { return }
        var header: [Int:String] = [:]
        for (i,name) in rows[index].cells {
            let k = key(name)
            if !k.isEmpty { header[i] = k }
        }
        let questionNames = header.values.filter(questions.contains)
        let ambiguous = questionNames.count != 1
        let modeColumns = header.values.filter(modes.contains)
        let repeatedMode = Set(modeColumns).count != modeColumns.count
        for row in rows.dropFirst(index+1) {
            guard row.cells.values.contains(where:{ !clean($0).isEmpty }) || !row.invalid.isEmpty else {continue}
            var obj: Record = [:]
            var reason = ambiguous ? "找到多列问题，请只保留一列。" : repeatedMode ? "工作模式列重复，请只保留一列。" : ""
            for (i,k) in header {
                obj[k] = row.cells[i] ?? ""
                if row.invalid.contains(i) && (questions+answers+titles+modes+intents+merchants+stores+["风险","risk"]).contains(k) {
                    reason = "内容含公式、错误值或无法读取的单元格，请粘贴为纯文本。"
                }
            }
            result.append(record(obj, at: prefix+"第 \(row.number) 行",issue:reason))
            try checkCount(result.count)
        }
    }

    private static func csv(_ source: String) throws -> [InputRow] {
        var rows: [InputRow] = []
        var row = InputRow(number:1)
        var col = 0, line = 1
        var token = ""
        var quoted = false, closed = false
        let delimiter: Character = source.prefix(while: { !$0.isNewline }).contains("\t") ? "\t" : ","
        for ch in source {
            if quoted {
                if ch == "\"" { quoted = false; closed = true }
                else { token.append(ch); if ch.isNewline { line += 1 } }
            } else if ch == delimiter || ch.isNewline {
                if !token.isEmpty { row.cells[col] = token }
                token = ""; closed = false
                if ch.isNewline {
                    if !row.cells.isEmpty { rows.append(row) }
                    line += 1; row = InputRow(number:line); col = 0
                    if rows.count > limit+40 { throw ImportFailure("题集过大，请拆分后再导入。") }
                } else { col += 1 }
                if col > 512 { throw ImportFailure("列数过多，请只保留评测所需列。") }
            } else if ch == "\"" && (closed || token.isEmpty) {
                if closed { token.append(ch) }
                quoted = true; closed = false
            } else if closed {
                if !ch.isWhitespace { throw ImportFailure("CSV 第 \(line) 行引号后有多余字符。") }
            } else { token.append(ch) }
        }
        if quoted { throw ImportFailure("CSV 第 \(row.number) 行引号未闭合。") }
        if !token.isEmpty { row.cells[col] = token }
        if !row.cells.isEmpty { rows.append(row) }
        return rows
    }
}

private struct InputRow {
    let number: Int
    var cells: [Int:String] = [:]
    var invalid = Set<Int>()
    var hidden = false
}

private struct ImportFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Use only known internal members. No archive paths are extracted to disk.
private final class Workbook: NSObject, XMLParserDelegate {
    let url: URL
    init(url: URL) { self.url = url }

    private var budget = 48 * 1024 * 1024
    private var xmlDepth = 0
    private var rels: [String:String] = [:]
    private var tabs: [(String,String)] = []
    private var strings: [String] = []
    private var rows: [InputRow] = []
    private var row = InputRow(number: 0)
    private var col = -1, characters = 0, totalCells = 0
    private var type = "", text = ""
    private var collect = false, phonetic = false, inCell = false
    private var parserIssue: String?

    func sheets(_ consume: (String, [InputRow]) throws -> Void) throws {
        try parse("xl/_rels/workbook.xml.rels")
        try parse("xl/workbook.xml")
        try parse("xl/sharedStrings.xml", optional:true)
        guard !tabs.isEmpty && tabs.count <= 64 else { throw ImportFailure("请提供含 1 至 64 个可见工作表的文件。") }
        var seen = Set<String>()
        for (name,id) in tabs {
            guard let member = rels[id], seen.insert(member).inserted else { throw ImportFailure("无法识别「\(name)」工作表，请另存为标准 .xlsx。") }
            rows = []; row = InputRow(number:0)
            try parse(member)
            try consume(name,rows)
        }
    }

    private func parse(_ name: String, optional:Bool = false) throws {
        let proc = Process(), pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath:"/usr/bin/unzip")
        proc.arguments = ["-p",url.path,name]
        proc.standardInput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.standardOutput = pipe
        proc.environment = ["LC_ALL":"C","PATH":"/usr/bin:/bin"]
        try proc.run()
        let handle = pipe.fileHandleForReading
        defer {
            try? handle.close()
            if proc.isRunning { proc.terminate() }
            proc.waitUntilExit()
        }
        var bytes = Data()
        while let block = try handle.read(upToCount:65536), !block.isEmpty {
            budget -= block.count
            if budget < 0 || bytes.count + block.count > 24*1024*1024 { throw ImportFailure("Excel 解压后过大，请拆分文件。") }
            bytes.append(block)
        }
        proc.waitUntilExit()
        if proc.terminationStatus == 11 && optional && bytes.isEmpty {return}
        guard proc.terminationStatus == 0, !bytes.isEmpty else {
            throw ImportFailure("Excel 文件不完整或已加密，请另存为未加密的 .xlsx。")
        }
        guard !bytes.contains(0), let check = String(data:bytes,encoding:.utf8),
              !check.contains("<!DOCTYPE"), !check.contains("<!ENTITY") else {
            throw ImportFailure("工作簿含不支持的编码或外部声明。")
        }
        let parser = XMLParser(data:bytes)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        guard parser.parse(), parserIssue == nil, xmlDepth == 0 else {
            throw ImportFailure(parserIssue ?? "工作簿格式异常，请另存为 .xlsx 后重试。")
        }
    }

    private func stop(_ parser:XMLParser,_ message:String) {
        parserIssue = message
        parser.abortParsing()
    }

    func parser(_ parser:XMLParser, didStartElement elementName:String, namespaceURI:String?, qualifiedName:String?, attributes a:[String:String]) {
        xmlDepth += 1
        if xmlDepth > 100 { stop(parser,"工作簿结构过于复杂。"); return }
        switch elementName.components(separatedBy:":").last ?? "" {
        case "Relationship":
            if let id = a["Id"], let target = a["Target"], a["TargetMode"] != "External" {
                let member = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/"+target
                if member.range(of:#"^xl/worksheets/[A-Za-z0-9_-]+\.xml$"#, options:.regularExpression) != nil {
                    rels[id] = member
                }
            }
        case "sheet":
            if let name = a["name"], let id = a["r:id"] ?? a.first(where:{ $0.key.hasSuffix(":id") })?.value,
               (a["state"] ?? "visible") == "visible" {
                tabs.append((name,id))
            }
        case "si": text = ""
        case "row":
            let n = a["r"].flatMap(Int.init) ?? (row.number+1)
            guard n > 0 && n <= 1048576 else { stop(parser,"Excel 行号异常。"); return }
            row = InputRow(number:n); col = -1
            row.hidden = ["1","true"].contains(a["hidden"] ?? "")
        case "c":
            inCell = true
            totalCells += 1
            guard totalCells <= 400000 else { stop(parser,"单元格过多，请拆分工作簿。"); return }
            if let ref = a["r"] {
                let letters = ref.utf8.prefix(while:{ 65...90 ~= $0 })
                guard (1...3).contains(letters.count) else { stop(parser,"Excel 列号异常。"); return }
                col = letters.reduce(0) { $0*26+Int($1)-64 } - 1
            } else { col += 1 }
            type = a["t"] ?? "n"; text = ""
            if type == "e" { row.invalid.insert(col) }
        case "f": if inCell {row.invalid.insert(col)}
        case "rPh": phonetic = true
        case "t","v": collect = !phonetic
        default: break
        }
    }

    func parser(_ parser:XMLParser, foundCharacters string:String) {
        if collect { text += string }
    }

    func parser(_ parser:XMLParser, didEndElement elementName:String, namespaceURI:String?, qualifiedName:String?) {
        xmlDepth -= 1
        switch elementName.components(separatedBy:":").last ?? "" {
        case "t","v": collect = false
        case "rPh": phonetic = false
        case "si":
            guard strings.count < 200000 else { stop(parser,"共享文本过多，请拆分文件。"); return }
            strings.append(text); text = ""
        case "c":
            inCell = false
            if type == "s" {
                if let i = Int(text), strings.indices.contains(i) { text = strings[i] }
                else { row.invalid.insert(col); text = "" }
            }
            characters += text.utf8.count
            guard characters <= 32*1024*1024 else { stop(parser,"工作簿文本过多，请拆分文件。"); return }
            if !text.isEmpty { row.cells[col] = text }
            text = ""
        case "row":
            if !row.hidden && (!row.cells.isEmpty || !row.invalid.isEmpty) { rows.append(row) }
            if rows.count > 15000 { stop(parser,"工作表过大，请拆分文件。") }
        default: break
        }
    }
}
