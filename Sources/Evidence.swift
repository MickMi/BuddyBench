import Foundation
import CryptoKit

/// Project only the fields needed to compare a question with a call. Do not
/// forward raw tool arguments, headers, internal messages, or an entire response.
enum Evidence {
    typealias Row = [String: Any]

    static func object(_ value: Any?) -> Row? {
        if let row = value as? Row { return row }
        guard let text = value as? String, text.utf8.count <= 8 * 1024 * 1024 else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Row
    }

    static func scalar(_ v: Any?) -> String? {
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.stringValue }
        guard let s = v as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    static func alias(_ label: String, _ value: Any?) -> String? {
        guard let s = scalar(value) else { return nil }
        let hash = SHA256.hash(data: Data(("BuddyBench/" + label + "/" + s).utf8))
        return label + " " + hash.prefix(6).map { String(format:"%02X",$0) }.joined()
    }

    static func redact(_ text: String) -> String {
        let patterns = [
            #"(?is)-----BEGIN [^-]+-----.*?(?:-----END [^-]+-----|\z)"#,
            #"(?i)(?:client[_-]?secret|private[_-]?key|access[_-]?key|credential|signature|(?:access|refresh|auth|id)?[_-]?token|api[_-]?key|password)["']?\s*[:=：]\s*(?:"[^"]*"|'[^']*'|[^\s,"'&]+)"#,
            #"(?im)^\s*(?:set-cookie|cookie|authorization)\s*:[^\r\n]+"#,
            #"(?i)\b(?:bearer|basic)\s+[A-Za-z0-9_.+/=-]+"#,
            #"(?i)\b(?:authorization|access[_-]?token|refresh[_-]?token|api[_-]?key|password|secret|token|cookie|session[_-]?id|client[_-]?secret|app[_-]?secret|private[_-]?key)["']?\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^\s"'&]+)"#,
            #"\b(?:sk-[A-Za-z0-9_-]{12,}|eyJ[\w-]+\.[\w-]+\.[\w-]+)\b"#,
            #"(?i)(?:密钥|凭据|口令|令牌|密码)\s*[:=：]\s*[^，。\s]+"#
        ]
        return patterns.reduce(text) { $0.replacingOccurrences(of: $1, with: "[凭据已隐藏]", options: .regularExpression) }
    }

    static func scrub(_ text: String) -> String {
        let patterns = [
            #"(?i)(?:https?://|file://|/Users/)[^\s，。]+"#,
            #"(?i)(?:\bwx[a-f0-9]{12,}\b|[a-z0-9_.+-]+@[a-z0-9.-]+\.[a-z]{2,})"#,
            #"(?i)(?:(?:order|shop|store|merchant|user|customer|open|union|app)[_-]?id|订单号?|手机号?|收货人|联系人|地址|店铺名|商家名称)["']?\s*[:=：]\s*["']?[^"'\s,，。]+"#,
            #"(?<!\d)(?:\+?86[- ]?)?1[3-9]\d{9}(?!\d)|(?<!\d)\d{12,}[Xx]?(?!\d)"#
        ]
        return patterns.reduce(redact(text)) { $0.replacingOccurrences(of: $1, with: "[已遮蔽]", options: .regularExpression) }
    }

    static func code(_ value: Any?) -> String? {
        guard let s = scalar(value), s.range(of: #"^[A-Za-z0-9_.-]{1,48}$"#,options:.regularExpression) != nil,
              redact(s) == s else { return nil }
        return s
    }

    static func diagnostic(_ raw: Any?) -> String? {
        guard let s = scalar(raw), !s.hasPrefix("{"), !s.hasPrefix("[") else { return nil }
        return String(scrub(String(s.prefix(1200))).prefix(240))
    }

    private static let requestFields: Set<String> = [
        "query","keyword","date","ds","begin_date","start_date","end_date","start_time","end_time","begin_time",
        "time_range","time_type","time_unit","interval","range","type","order_by","order_type","order","sort",
        "sort_by","sort_type","sort_order","sort_field","order_field","order_direction","direction","dimension",
        "dimensions","dimension_type","metric","metrics","metric_type","indicator","field","fields","filters",
        "filter","filter_type","category","category_id","status","product_status","order_status","scene","page",
        "page_no","page_num","page_size","offset","limit","top","top_n","size","unit","currency","start","end",
        "product_id","product_ids","sku_id","sku_ids","order_id","shop_id","store_id","appid","id","value",
        "key","name","desc","asc","sort_key","data_type","granularity","date_type","channel"
    ]
    private static let responseFields: Set<String> = [
        "product_name","product_title","title","name","unit","currency","amount","price","sale_price","pay_amount",
        "pay_amt","pay_num","pay_cnt","pay_gmv","total_amount","transaction_amount","gmv","quantity","value","sales",
        "sale_num","sales_count","count","total","total_count","total_results","stock","stock_num","sku_stock",
        "available_stock","rank","metric","axis","key","date","ds","dimension","dimensions","data_status","status",
        "product_id","sku_id","start_date","end_date","begin_date","day","product","stat_date","metric_name","metric_value",
        "metric_id","sales_amount","transaction_count","order_count","pay_order_cnt","pay_product_cnt","product_cnt",
        "product_info","product_data","sale_count","amount_cent","amount_fen","成交金额","成交件数",
        "data","dim","pay_uv","create_gmv","refund_gmv","pay_gmv_after_refund","pure_pay_gmv","pay_refund_gmv",
        "pay_refund_cnt","pay_refund_order_cnt","product_click_cnt","product_click_uv","total_sold_num","stock_status",
        "total_stock_num","normal_stock_num","total_sku_stock","exclusive_num","sku_count","min_price","yesterday_ready"
    ]
    private static let lists = ["product_list","dimension_list","store_list","items","list","rows","records","results",
                                "sku_list","order_list","stock_list","spu_stock_list","data_list","metrics","data"]
    private static let secretKey = #"(?i)token|secret|credential|authorization|session|cookie|password|signature|private|phone|address|email|mobile|auth_key|api_key|reasoning|prompt|headers?|trace_id|nickname|buyer|receiver|open_id|unionid"#

    private static func shortValue(_ key: String, _ value: Any, request: Bool, depth: Int) -> String? {
        guard depth < 4, key.range(of:secretKey,options:.regularExpression) == nil else { return nil }
        if let list = value as? [Any] {
            let values = list.prefix(4).compactMap { shortValue(key, $0, request:request, depth:depth+1) }
            return values.isEmpty ? (list.isEmpty ? "[]" : nil) : "[" + values.joined(separator:", ") + (list.count > 4 ? ", …]" : "]")
        }
        if let map = value as? Row {
            let fields = describe(map,request:request,depth:depth+1)
            return fields.isEmpty ? nil : "{" + fields.joined(separator:", ") + "}"
        }
        if key.hasSuffix("_id") || key.hasSuffix("_ids") || ["id","appid"].contains(key) {
            return alias("标识",value)
        }
        if let n = value as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue }
        guard let s = scalar(value) else { return nil }
        guard !s.hasPrefix("{"), !s.hasPrefix("["), !s.contains("-----BEGIN") else { return "[已遮蔽]" }
        return String(scrub(String(s.prefix(512))).prefix(96)) + (s.count > 96 ? "…" : "")
    }

    private static func describe(_ row: Row, request: Bool, depth: Int = 0) -> [String] {
        let allowed = request ? requestFields : responseFields
        return row.keys.sorted().filter { allowed.contains($0) }.prefix(18).compactMap { k in
            guard let v = row[k], let label = shortValue(k,v,request:request,depth:depth) else { return nil }
            return k + "=" + String(label.prefix(240))
        }
    }

    static func arguments(_ params: Row) -> Row {
        var summary: Row = [:]
        let data = object(params["req_data"]) ?? object(params["data"])
        let inputs = data ?? params.filter { !["cgi_path","appid","req_data","data","toolName"].contains($0.key) }
        summary["shop"] = alias("业务店铺",params["appid"] ?? inputs["appid"] ?? inputs["shop_id"] ?? inputs["store_id"])
        if params["req_data"] != nil && data == nil {
            summary["parameters"] = "参数未解析"
        } else if inputs.isEmpty {
            summary["parameters"] = data != nil ? "空参数" : "未取得"
        } else {
            let fields = describe(inputs, request:true)
            // Only group parameters whose original names are on the display allowlist.
            var values = [String:String]()
            for k in inputs.keys.sorted().filter({ requestFields.contains($0) }).prefix(18) {
                if let value = inputs[k], let v = shortValue(k,value,request:true,depth:0) {
                    values[k] = String(v.prefix(128))
                }
            }
            if !values.isEmpty { summary["values"] = values }
            let extra = fields.count < inputs.count ? ["部分字段已遮蔽"] : []
            summary["parameters"] = String((fields + extra).joined(separator:" · ").prefix(1200))
            if let sort = ["sort_field","sort_by","order_field","order_by","sort_key","sort"].first(where:{ inputs[$0] != nil }),
               let v = shortValue(sort,inputs[sort]!,request:true,depth:0) {
                summary["sort"] = String(v.prefix(96))
            }
        }
        return summary
    }

    private static func resultSummary(_ row: Row) -> Row {
        var info = Row()
        let payload = object(row["data"]) ?? row
        let visible = payload.keys.sorted().filter {
            (responseFields.contains($0) || lists.contains($0)) &&
            $0.range(of: #"^[\p{L}_][\p{L}\p{N}_]{0,50}$"#,options:.regularExpression) != nil &&
            $0.range(of:secretKey,options:.regularExpression) == nil &&
            !["errcode","errmsg","error_code","error_message","message","retcode"].contains($0)
        }
        var snippets = describe(payload,request:false)
        var fieldNames = visible
        for key in lists {
            guard let entries = payload[key] as? [Any] else { continue }
            info["count"] = entries.count
            info["collection"] = key
            if entries.isEmpty { snippets.append("空列表") }
            for (index,entry) in entries.prefix(3).enumerated() {
                guard let item = entry as? Row else { continue }
                let parts = describe(item,request:false)
                for field in item.keys.sorted() where responseFields.contains(field) {
                    if !fieldNames.contains(field) { fieldNames.append(field) }
                    if let metrics = item[field] as? Row, ["data","metric"].contains(field) {
                        for nested in metrics.keys.sorted() where responseFields.contains(nested) {
                            if !fieldNames.contains(nested) { fieldNames.append(nested) }
                        }
                    }
                }
                if !parts.isEmpty { snippets.append("#\(index+1) " + parts.joined(separator:" · ")) }
                if parts.count < item.count { info["masked"] = true }
            }
            if entries.count > 3 { info["truncated"] = true }
            break
        }
        if !fieldNames.isEmpty { info["fields"] = Array(fieldNames.prefix(24)) }
        let sample = snippets.joined(separator:"\n")
        if sample.count > 1400 || fieldNames.count > 24 || sample.contains("…") || payload["truncated"] as? Bool == true { info["truncated"] = true }
        if !sample.isEmpty { info["response"] = String(sample.prefix(1400)) }
        let nonReceipt = payload.keys.filter { !["errcode","errmsg","error_code","error_message","retcode","message","success"].contains($0) }
        if visible.count < nonReceipt.count || snippets.isEmpty && !visible.isEmpty || sample.contains("已遮蔽") { info["masked"] = true }
        return info
    }

    /// Only return catalogue paths and counts. Documentation examples, headers
    /// and nested sample responses are not evidence of a business request.
    static func catalog(_ wrapper: Row) -> String? {
        let envelope = object(wrapper["text"]) ?? wrapper
        let body = object(envelope["data"]) ?? envelope
        let items = (body["api_list"] ?? body["apis"]) as? [Row]
        let paths = (items ?? [body]).compactMap { item -> String? in
            guard let path = scalar(item["cgi_path"] ?? item["path"]),
                  path.range(of:#"^/[A-Za-z0-9_/-]{1,160}$"#,options:.regularExpression) != nil,
                  scrub(path) == path else { return nil }
            return path
        }
        guard items != nil || !paths.isEmpty else { return nil }
        let prefix = items.map { "接口说明 " + String($0.count) + " 条" } ?? "接口说明"
        return ([prefix] + Array(paths.prefix(3))).joined(separator:" · ") + (paths.count > 3 ? " …" : "")
    }

    /// A transport status, an MCP tool status and an API receipt are three
    /// distinct observations. Do not inspect nested product rows for error codes.
    static func receipt(_ output: Any?, path: String?) -> Row {
        var info: Row = ["status":"unknown","reason":"未取得业务回执"]
        guard let wrapper = object(output) else { return info }
        let envelope = object(wrapper["text"]) ?? wrapper
        let data = object(envelope["resp_data"])
        let body = data ?? envelope
        if wrapper["isError"] as? Bool == true && data == nil {
            info["reason"] = "仅取得连接器异常，业务结果未知"
            return info
        }
        // data_status describes data availability. It is not a second
        // invocation or a replacement for the endpoint's business result.
        if let availability = body["data_status"] as? Row {
            info["dataCode"] = code(availability["errcode"])
            info["dataMessage"] = diagnostic(availability["errmsg"])
            for (key, field) in [("checked","dataChecked"),("yesterday_ready","yesterdayReady")] {
                if let flag=availability[key] as? NSNumber, CFGetTypeID(flag)==CFBooleanGetTypeID() {
                    info[field]=flag.boolValue
                }
            }
        }
        let knowledge = path == "/channels/ec/mcp/sellerknowledgesearch"
        let stores = path == "/channels/ec/mcp/getstorelist"
        var codes = [String](), errors = [String](), reasons = [String]()
        var positive = false, negative = false, invalid = false
        // When resp_data exists, an acknowledgement on its wrapper is not the business outcome.
        do {
            let row = body
            for key in ["errcode","error_code"] + (knowledge ? ["retcode"] : []) where row[key] != nil {
                guard let code = code(row[key]) else { invalid = true; continue }
                guard let number = Int64(code) else { invalid = true; reasons.append(key+"="+code); info["code"] = code; continue }
                if !codes.contains(code) { codes.append(code) }
                if number == 0 { positive = true }
                else { negative = true }
                reasons.append(key+"="+code)
            }
            if let flag = row["success"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() {
                if flag.boolValue { positive = true } else { negative = true }
                reasons.append(flag.boolValue ? "success=true" : "success=false")
            }
            if negative, let msg = diagnostic(row["errmsg"] ?? row["error_message"] ?? row["message"]) {
                errors.append(msg)
            }
        }
        if stores, let accounts = body["store_list"] as? [Row], !accounts.isEmpty,
           accounts.allSatisfy({ scalar($0["appid"]) != nil }) {
            positive = true
            reasons.append("返回有效店铺列表")
        }
        if let code = codes.first(where: { Int64($0) != 0 }) ?? codes.first { info["code"] = code }
        if !codes.isEmpty { info["codes"] = codes }
        if !errors.isEmpty { info["message"] = errors.joined(separator:" · ") }
        let evidence = reasons.joined(separator:"、")
        if invalid || (positive && negative) || Set(codes.filter { Int64($0) != 0 }).count > 1 {
            info["reason"] = "回执冲突或编码无法识别 " + evidence
        } else if negative {
            info["status"] = "failed"
            info["reason"] = evidence
        } else if positive && !(envelope["resp_data"] != nil && data == nil) {
            info["status"] = "success"
            info["reason"] = evidence
        } else {
            info["reason"] = "未取得可判定的业务结果"
        }
        info.merge(resultSummary(body)) { current,_ in current }
        return info
    }
}
