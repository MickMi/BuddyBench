import Foundation
import SQLite3

/// Read-only adapter for the local WorkBuddy transcript. Only a matching first
/// request can reach the result builder. Never copy arbitrary log objects into it.
enum Trace {
    typealias Row = [String: Any]
    private static let files = FileManager.default
    private static var home: URL { files.homeDirectoryForCurrentUser.appendingPathComponent(".workbuddy") }

    static func scan(question: String, since: Int64, session: String) throws -> [Row] {
        try scan(question: question, since: since, session: session, root: home)
    }

    private static func problem(_ message: String) -> Error {
        NSError(domain: "BuddyBench.Trace", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // Only enumerate Project/<UUID>.jsonl. Never expand user input into paths.
    static func scan(question: String, since: Int64, session: String, root: URL) throws -> [Row] {
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              since > 0, session.isEmpty || UUID(uuidString: session)?.uuidString == session.uppercased()
        else { throw problem("请核对题目、发送时间和会话编号。") }
        // Prepare once per poll. A transcript alone cannot distinguish an ordinary
        // conversation from a scheduled run with the exact same prompt.
        let conn = try openDatabase(root)
        var binding: OpaquePointer?
        defer { sqlite3_finalize(binding); sqlite3_close(conn) }
        guard sqlite3_prepare_v2(conn, bindingSQL, -1, &binding, nil) == SQLITE_OK else {
            throw problem("无法核对 WorkBuddy 普通会话，请检查客户端版本或稍后重新核对。")
        }
        let projects = root.appendingPathComponent("projects")
        let directoryKeys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let fileKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        var matches: [Row] = []
        var seen = Set<String>()
        do {
            guard try projects.resourceValues(forKeys: directoryKeys).isSymbolicLink == false else {
                throw problem("请核对 WorkBuddy 记录目录。")
            }
            for folder in try files.contentsOfDirectory(at: projects, includingPropertiesForKeys: Array(directoryKeys)) {
                guard let info = try? folder.resourceValues(forKeys: directoryKeys),
                      info.isDirectory == true, info.isSymbolicLink == false else { continue }
                for file in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(fileKeys))
                    where file.pathExtension == "jsonl" {
                    let id = file.deletingPathExtension().lastPathComponent
                    guard UUID(uuidString: id)?.uuidString == id.uppercased(),
                          session.isEmpty || session.lowercased() == id.lowercased(),
                          let attrs = try? file.resourceValues(forKeys: fileKeys),
                          attrs.isRegularFile == true, attrs.isSymbolicLink == false,
                          let modified = attrs.contentModificationDate,
                          modified.timeIntervalSince1970 * 1000 >= Double(since) - 1000 else { continue }
                    guard var row = try read(file, id, question, since),
                          let started = row["startedAt"] as? Int64, started >= since,
                          let metadata = try sessionBinding(binding, id: id) else { continue }
                    guard seen.insert(id.lowercased()).inserted else {
                        throw problem("同一会话有多份记录，请在 WorkBuddy 核对原会话。")
                    }
                    row.merge(metadata) { current, _ in current }
                    // Legacy or unsafe groups cannot be certified. Keep the transcript
                    // available for manual review without exposing someone else's group.
                    let group = try? verifiedGroup(conn, key: id, bySession: true)
                    row["groupVerified"] = group != nil
                    row["groupName"] = group?.name
                    row["groupID"] = group?.id
                    matches.append(row)
                }
            }
        } catch let error as NSError where error.domain == "BuddyBench.Trace" {
            throw error
        } catch { throw problem("无法读取 WorkBuddy 的本机任务记录，请检查访问权限。") }
        return matches.sorted { ($0["startedAt"] as? Int64 ?? 0) < ($1["startedAt"] as? Int64 ?? 0) }
    }

    private static func openDatabase(_ root: URL) throws -> OpaquePointer {
        let db = root.appendingPathComponent("workbuddy.db")
        var handle: OpaquePointer?
        guard let attrs = try? db.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              attrs.isRegularFile == true, attrs.isSymbolicLink == false,
              sqlite3_open_v2(db.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            throw problem("无法读取 WorkBuddy 会话库，请核对登录状态和本机访问权限。")
        }
        sqlite3_busy_timeout(handle, 500)
        return handle
    }

    // Callers pin this ID when the batch creates its group. Never adopt an
    // existing group by title alone, even if the same title appears in the UI.
    static func groupID(named name: String, root: URL? = nil) throws -> String? {
        guard validGroupName(name) else { throw problem("请核对评测分组名称。") }
        let db = try openDatabase(root ?? home)
        defer { sqlite3_close(db) }
        return try verifiedGroup(db, key: name, bySession: false)?.id
    }

    private static func validGroupName(_ title: String) -> Bool {
        !title.isEmpty && title.count <= 120 && title == normalized(title) &&
        !title.contains("://") && clean(title) == title &&
        title.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }

    // In WorkBuddy 5.14, an empty group still has a generated create_folder_path.
    // Only explicit local or library folder bindings disqualify the group.
    private static let groupSQL = """
        SELECT p.id, p.name,
               p.status = 'active' AND p.deleted_at = -1 AND length(trim(p.user_id)) > 0
               AND nullif(p.primary_folder_path,'') IS NULL
               AND nullif(p.primary_library_node_id,'') IS NULL
               AND NOT EXISTS (SELECT 1 FROM space_folders f WHERE f.space_id = p.id)
               AND NOT EXISTS (SELECT 1 FROM space_library_folders f WHERE f.space_id = p.id)
               AND (?2 IS NULL OR EXISTS (
                  SELECT 1 FROM sessions s WHERE s.id = ?2 COLLATE NOCASE
                    AND s.space_id = p.id AND s.user_id = p.user_id
                    AND s.deleted_at IS NULL AND COALESCE(s.is_background_automation, 0) = 0))
          FROM spaces p
         WHERE p.name = COALESCE(?1, (
             SELECT g.name FROM sessions t JOIN spaces g ON g.id = t.space_id
              WHERE t.id = ?2 COLLATE NOCASE)) COLLATE NOCASE
         LIMIT 2
        """

    private static func verifiedGroup(_ db: OpaquePointer, key: String, bySession: Bool) throws -> (id: String, name: String)? {
        let unavailable = problem("无法核实 WorkBuddy 分组，请核对客户端版本和本机访问权限。")
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, groupSQL, -1, &stmt, nil) == SQLITE_OK else { throw unavailable }
        return try key.withCString { ptr in
            guard sqlite3_bind_text(stmt, bySession ? 2 : 1, ptr, -1, nil) == SQLITE_OK else { throw unavailable }
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return nil
            case SQLITE_ROW: break
            default: throw unavailable
            }
            guard sqlite3_column_int(stmt, 2) == 1, let rawID = sqlite3_column_text(stmt, 0),
                  let rawName = sqlite3_column_text(stmt, 1) else {
                throw problem("评测分组未启用、归属不明或已关联文件夹，已停止发题。")
            }
            let id = String(cString: rawID), title = String(cString: rawName)
            guard UUID(uuidString: id)?.uuidString == id.uppercased(), validGroupName(title),
                  bySession || key == title else { throw unavailable }
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return (id, title)
            case SQLITE_ROW: throw problem("发现同名分组，无法唯一确定评测分组。")
            default: throw unavailable
            }
        }
    }

    // Only the session's bound snapshot may resolve display names. Session settings
    // do not establish that a model, skill or connector was actually called.
    private static let bindingSQL = """
      WITH current AS (
        SELECT s.model, s.permission_mode, s.buddy_snapshot_id,
               json_extract(s.buddy_binding_json,'$.presentation.brandName') AS brand,
               COALESCE(json_extract(s.buddy_binding_json,'$.selection.modeId'),
                        json_extract(s.buddy_binding_json,'$.runtime.industryMode.id')) AS mode_id,
               json_extract(s.buddy_binding_json,'$.runtime.industryMode.applicationId') AS app_id
          FROM sessions s
         WHERE s.id = ? COLLATE NOCASE AND s.deleted_at IS NULL
           AND COALESCE(s.is_background_automation, 0) = 0
      )
      SELECT c.model, c.permission_mode, c.mode_id, COALESCE(c.app_id,b.application_id),
             COALESCE(json_extract(b.config_json,'$.i18n.source."zh-CN"."brand.title"'),c.brand),
             (SELECT title.value FROM json_each(b.config_json,'$.i18n.source."zh-CN"') AS title
               WHERE title.key = 'home.modes.' || c.mode_id || '.title')
        FROM current c LEFT JOIN buddy_snapshots b
          ON b.snapshot_id = c.buddy_snapshot_id AND (c.app_id IS NULL OR b.application_id = c.app_id)
      """

    private static func sessionBinding(_ stmt: OpaquePointer?, id: String) throws -> Row? {
        try id.withCString { ptr in
            defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
            guard sqlite3_bind_text(stmt, 1, ptr, -1, nil) == SQLITE_OK else {
                throw problem("无法核对本题的会话编号。")
            }
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return nil
            case SQLITE_ROW: break
            default: throw problem("无法读取本题的会话信息，请稍后重新核对。")
            }
            func label(_ index: Int32) -> String? {
                guard let raw = sqlite3_column_text(stmt, index) else { return nil }
                return name(String(cString: raw))
            }
            var metadata: Row = [:]
            for (i,key) in ["configuredModel","permissionMode","modeID","applicationID"].enumerated() {
                metadata[key] = label(Int32(i))
            }
            let mode = [label(4), label(5)].compactMap { $0 }.joined(separator: " · ")
            if !mode.isEmpty { metadata["mode"] = mode }
            return metadata
        }
    }

    private static func body(_ row: Row, user: Bool) -> String {
        if let text = row["content"] as? String { return text }
        return (row["content"] as? [Row] ?? []).compactMap { item -> String? in
            let type = item["type"] as? String
            guard type == (user ? "input_text" : "output_text") || type == "text" else { return nil }
            return item["text"] as? String
        }.joined()
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matches(_ row: Row, _ question: String) -> Bool {
        var text = normalized(body(row, user: true))
        if text.hasPrefix("<user_query>"), text.hasSuffix("</user_query>") {
            text = normalized(String(text.dropFirst(12).dropLast(13)))
        }
        return !text.isEmpty && text == normalized(question)
    }

    private static func read(_ file: URL, _ id: String, _ question: String, _ since: Int64) throws -> Row? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var data = Data()
        var run: Turn?
        while true {
            let chunk = try handle.read(upToCount: 32768) ?? Data()
            data.append(chunk)
            while !data.isEmpty {
                let newline = data.firstIndex(of: 10)
                if newline == nil && !chunk.isEmpty { break }
                let end = newline ?? data.endIndex
                let line = data[..<end]
                data.removeSubrange(..<(newline.map { $0 + 1 } ?? end))
                if line.isEmpty { continue }
                // The active writer may not have finished its last record yet.
                guard let row = try? JSONSerialization.jsonObject(with: line) as? Row else {
                    if newline == nil { break }
                    return nil
                }
                if let actual = row["sessionId"] as? String, actual.lowercased() != id.lowercased() { return nil }
                let provider = row["providerData"] as? Row ?? [:]
                if row["isMeta"] as? Bool == true || provider["isMeta"] as? Bool == true ||
                    provider["__codebuddyAttachedContext"] != nil { continue }
                let type = row["type"] as? String
                if type == "message", row["role"] as? String == "user" {
                    if provider["startsNewUserRequest"] as? Bool == false { continue }
                    if let run {
                        var partial = run.result()
                        partial["state"] = "waiting"
                        partial["error"] = "本题尚无结束记录，会话已出现新问题，请在 WorkBuddy 核对。"
                        return partial
                    }
                    guard let time = time(row["timestamp"]), time >= since, matches(row, question) else { return nil }
                    run = Turn(id: id, sent: time)
                } else if let run {
                    if type == "acp-terminal-state" { return run.result(row, provider) }
                    run.consume(row, provider)
                } else if type == "acp-terminal-state" || type == "message" || type == "function_call" {
                    return nil
                }
            }
            if chunk.isEmpty { return run?.result() }
            if data.count > 32 * 1024 * 1024 { throw problem("单条任务记录过大，请在 WorkBuddy 核对结果。") }
        }
    }

    private static func time(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber, n.doubleValue.isFinite, n.doubleValue >= 0,
              n.doubleValue < 100000000000000 else { return nil }
        return n.int64Value
    }

    private static func name(_ value: Any?) -> String? {
        guard let text = value as? String, text.count <= 120,
              text.range(of: #"^[\p{L}\p{N}_.+ /:@-]+$"#, options: .regularExpression) != nil,
              !text.contains("://"), !text.contains(".."), !text.hasPrefix("/"),
              !text.hasPrefix("sk-"), clean(text) == text else { return nil }
        return text
    }

    // Preserve visible prose. Never export known credential patterns, even if
    // WorkBuddy repeated them in a reply.
    private static func clean(_ text: String) -> String {
        let patterns = [
            #"(?im)^(?:set-cookie|cookie|authorization)\s*:[^\r\n]+"#,
            #"(?i)\b(?:bearer|basic)\s+[A-Za-z0-9_.+/=-]+"#,
            #"(?i)\b(?:authorization|access[_-]?token|refresh[_-]?token|api[_-]?key|password|secret|token|cookie|sessionid)["']?\s*[:=]\s*["']?[^\s"'&]+"#,
            #"\b(?:sk-[A-Za-z0-9_-]{12,}|eyJ[\w-]+\.[\w-]+\.[\w-]+)\b"#
        ]
        return patterns.reduce(text) { $0.replacingOccurrences(of: $1, with: "[凭据已隐藏]", options: .regularExpression) }
    }

    private static func union(_ intervals: [(Int64,Int64)]) -> Int64? {
        guard !intervals.isEmpty else { return nil }
        var total: Int64 = 0, right: Int64 = 0
        for (a,b) in intervals.sorted(by: { $0.0 < $1.0 }) {
            total += max(0, b - max(a, right))
            right = max(right,b)
        }
        return total
    }

    private static func object(_ value: Any?) -> Row? {
        if let row = value as? Row { return row }
        guard let text = value as? String else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Row
    }

    private static func identifier(_ value: Any?) -> String? {
        guard let text = name(value), text.range(of: #"^[\p{L}\p{N}_.:-]+$"#, options: .regularExpression) != nil else { return nil }
        return text
    }

    private static func connector(_ label: String) -> String? {
        let parts = label.components(separatedBy: "__")
        guard parts.count >= 3, parts.first == "mcp", !parts[2].isEmpty else { return nil }
        return identifier(parts[1])
    }

    // A completed connector invocation may contain a failed business response.
    // Read only the two documented envelopes. Never inspect arbitrary data rows.
    private static func failureCode(_ output: Any?) -> String? {
        guard let wrapper = object(output) else { return nil }
        let envelope = object(wrapper["text"]) ?? wrapper
        for row in [envelope, object(envelope["resp_data"]) ?? [:]] {
            for key in ["errcode", "error_code"] {
                guard let raw = row[key] else { continue }
                let text = (raw as? String) ?? (raw as? NSNumber)?.stringValue ?? ""
                if let code = Int64(text), code != 0 { return String(code) }
            }
        }
        return nil
    }

    // Weixin Store v0.5.0 read paths. Unknown operations require review even if
    // they failed. This detects attempts in a transcript, never grants permission.
    private static let readPaths: Set<String> = [
        "/channels/ec/mcp/sellerknowledgesearch", "/channels/ec/mcp/getstorelist", "/shop/ec/category/all",
        "/shop/ec/category/detail", "/channels/ec/order/deliverycompanylist/new/get",
        "/channels/ec/aftersale/reason/get", "/channels/ec/product/list/get", "/channels/ec/product/get",
        "/channels/ec/product/getproductrestrictedinfo", "/channels/ec/product/category/classify",
        "/channels/ec/product/categoryprecheck", "/channels/ec/product/getauditquota",
        "/channels/ec/product/productbrandrecommend", "/channels/ec/merchant/getfreighttemplatelist",
        "/channels/ec/product/stock/get", "/channels/ec/product/stock/batchget",
        "/channels/ec/product/stock/batchgetv2", "/channels/ec/product/stock/getflow",
        "/channels/ec/order/list/get", "/channels/ec/order/get", "/channels/ec/order/search",
        "/channels/ec/order/presentsuborder/get", "/channels/ec/order/preshipmentchangesku/get",
        "/channels/ec/order/sensitiveinfo/decode", "/channels/ec/order/deliverynegotiation/result/get",
        "/channels/ec/order/userbooking/list", "/channels/ec/logistics/ewaybill/biz/account/get",
        "/channels/ec/logistics/ewaybill/biz/delivery/get",
        "/channels/ec/logistics/ewaybill/biz/template/config",
        "/channels/ec/logistics/ewaybill/biz/template/get",
        "/channels/ec/logistics/ewaybill/biz/template/getbyid",
        "/channels/ec/logistics/ewaybill/biz/order/get", "/channels/ec/logistics/ewaybill/biz/print/get",
        "/channels/ec/logistics/ewaybill/service/get", "/channels/ec/aftersale/getaftersalelist",
        "/channels/ec/aftersale/getaftersaleorder", "/channels/ec/aftersale/reason/getbyorder",
        "/channels/ec/aftersale/rejectreason/get", "/channels/ec/aftersale/getexchangeableskulist",
        "/channels/ec/aftersale/getcomplaintorder", "/channels/ec/aftersale/searchguaranteeorder",
        "/channels/ec/aftersale/getguaranteeorder", "/channels/ec/compass/shop/overall/get",
        "/channels/ec/compass/shop/product/list/get", "/channels/ec/compass/shop/product/data/get",
        "/channels/ec/compass/shop/live/list/get", "/channels/ec/compass/shop/sale/profile/data/get",
        "/channels/ec/compass/shop/finder/authorization/list/get",
        "/channels/ec/compass/shop/finder/list/get", "/channels/ec/compass/shop/finder/overall/get",
        "/channels/ec/compass/shop/finder/product/list/get",
        "/channels/ec/compass/shop/finder/product/overall/get", "/channels/ec/basics/info/get",
        "/channels/ec/compass/shop/sale/profile", "/channels/ec/compass/shop/transaction/analysis",
        "/channels/ec/compass/shop/live/analysis/get_v2", "/channels/ec/compass/shop/live/detail",
        "/channels/ec/compass/shop/video/analysis", "/channels/ec/compass/shop/video/detail",
        "/channels/ec/compass/shop/product/analysis", "/channels/ec/compass/shop/product/detail",
        "/channels/ec/compass/shop/product/card/recommend",
        "/channels/ec/compass/shop/product/card/search",
        "/channels/ec/compass/shop/market/product/recommend",
        "/channels/ec/compass/shop/market/merchant/recommend",
        "/channels/ec/compass/shop/market/search/word",
        "/channels/ec/compass/shop/market/insight/category/list", "/channels/ec/compass/shop/live/insight",
        "/channels/ec/compass/shop/video/insight",
    ]

    private static func businessCall(_ label: String) -> Bool {
        label == "CommApiCall" || label.hasSuffix("__CommApiCall")
    }

    private struct Call {
        var label: String
        var start: Int64?
        var finish: Int64?
        var skill: String?
        var status = "running"
        var businessCode: String?
        var writeSuspected = false
    }

    private final class Turn {
        let id: String
        let sent: Int64
        var first: Int64?
        var lastReply = ""
        var statsFallback: Row = [:]
        var calls: [String: Call] = [:]
        var order: [String] = []
        var responseModels: [String] = []
        private var limited = false
        private var retryMs: Int64 = 0

        // Inspect only host/model error metadata or the transport envelope.
        // Neither the merchant's prompt nor normal response prose is a signal.
        private func throttle(_ row: Row, host: Bool = true) {
            let error = object(row["error"]) ?? [:]
            let details = [row,error]
            let codes = ["statusCode","httpStatus","http_status","status","code","errorCode",
                         "error_code","type","stopReason","finishReason"]
            let explicit = details.contains { entry in
                codes.contains { key in
                    let raw = (entry[key] as? String) ?? (entry[key] as? NSNumber)?.stringValue ?? ""
                    let value = raw.lowercased().replacingOccurrences(of: "-", with: "_")
                    return ["429","too_many_requests","rate_limit_exceeded","rate_limit","rate_limited",
                            "ratelimitexceeded","concurrency_limit_exceeded","too_many_concurrent_requests"].contains(value)
                        || (host && value == "6000")
                }
            }
            let messages = [error["message"],row["error"],row["errorMessage"],row["error_message"]]
            let diagnostic = messages.compactMap { $0 as? String }.contains {
                $0.range(of: #"(?i)\bHTTP(?:/\d(?:\.\d)?)?\s*429\b|\btoo many requests\b|\brate limit(?:ed| exceeded)\b|请求过于频繁|请求频率超限|并发数已达上限"#,
                         options:.regularExpression) != nil
            }
            guard explicit || diagnostic else { return }
            limited = true
            for entry in details {
                for (key,scale) in [("retryAfterMs",1),("retry_after_ms",1),("retryAfter",1000),("retry_after",1000)] {
                    let value = (entry[key] as? NSNumber)?.doubleValue ?? Double(entry[key] as? String ?? "") ?? 0
                    guard value > 0, value.isFinite else { continue }
                    retryMs = max(retryMs,Int64(min(86_400_000,(value * Double(scale)).rounded(.up))))
                }
            }
        }

        init(id: String, sent: Int64) { self.id = id; self.sent = sent }

        func consume(_ row: Row, _ provider: Row) {
            let timestamp = time(row["timestamp"])
            let type = row["type"] as? String
            if type == "turn-stats" { statsFallback = provider["stats"] as? Row ?? [:] }
            if ["error","acp-error","model-error","request-error"].contains(type ?? "") {
                throttle(row); throttle(provider)
            }
            if type == "message" || type == "function_call" {
                if let model = name(provider["model"]), model != "auto", !responseModels.contains(model) {
                    responseModels.append(model)
                }
            }
            if type == "message", row["role"] as? String == "assistant" {
                let visible = body(row, user: false).replacingOccurrences(
                    of: #"(?is)<(think|thinking|reasoning|analysis|tool_call|function_call)\b[^>]*>.*?(?:</\1\s*>|\z)"#,
                    with: "", options: .regularExpression)
                guard !normalized(visible).isEmpty else { return }
                if first == nil { first = timestamp }
                lastReply = visible
            }
            guard let key = row["callId"] as? String else { return }
            if type == "function_call" {
                // A note followed by more work is not the final answer.
                lastReply = ""
                var label = identifier(row["name"]) ?? "工具"
                let args = object(row["arguments"]) ?? [:]
                if label == "DeferExecuteTool" { label = identifier(args["toolName"]) ?? label }
                let params = object(args["params"]) ?? args
                let skill = label == "Skill" ? identifier(params["skill"]) : nil
                if let skill { label += " · \(skill)" }
                let suspect = businessCall(label) && !readPaths.contains(params["cgi_path"] as? String ?? "")
                if businessCall(label),
                   let path = params["cgi_path"] as? String,
                   path.range(of: #"^/[A-Za-z0-9_/-]{1,120}$"#,options: .regularExpression) != nil,
                   clean(path) == path {
                    label += " · \(path)"
                }
                if calls[key] == nil { order.append(key) }
                calls[key] = Call(label: label, start: timestamp, skill: skill, writeSuspected: suspect)
            } else if type == "function_call_result", var call = calls[key] {
                call.finish = timestamp
                call.status = status(row["status"])
                if connector(call.label) != nil || call.label.hasPrefix("CommApiCall") {
                    call.businessCode = failureCode(row["output"])
                    let wrapper = row["output"] as? Row
                    let text = wrapper?["text"] as? String ?? ""
                    if let wrapper, wrapper["isError"] as? Bool == true || call.status == "failed" {
                        throttle(wrapper, host:false)
                        if text.hasPrefix("An error occurred while running the tool") || text.hasPrefix("HTTP ") {
                            throttle(["errorMessage":text],host:false)
                        }
                    }
                    if call.businessCode != nil || wrapper?["isError"] as? Bool == true ||
                        text.hasPrefix("An error occurred while running the tool") {
                        call.status = "failed"
                    }
                }
                calls[key] = call
            }
        }

        func status(_ raw: Any?) -> String {
            switch raw as? String {
            case "success","completed","ok","done","stop": return "done"
            case "cancelled","canceled","error","failed","failure","rejected","aborted": return "failed"
            case "waiting","requires_action","awaiting_input","waiting_for_approval","approval_required",
                 "requires_approval","permission_required","awaiting_approval": return "waiting"
            case "pending","running","executing": return "running"
            default: return "unknown"
            }
        }

        func result(_ terminal: Row = [:], _ provider: Row = [:]) -> Row {
            let stats = (provider["turnStats"] as? Row ?? [:]).merging(statsFallback) { primary, _ in primary }
            let start = time(stats["startedAt"]) ?? sent
            let end = terminal.isEmpty ? nil : time(stats["endedAt"]) ?? time(terminal["timestamp"])
            var output: Row = ["session":id, "startedAt":start, "state":"running"]
            let answer = terminal.isEmpty ? "" : clean(lastReply)
            if !answer.isEmpty { output["answer"] = answer }
            if let first, first >= start { output["firstMs"] = first-start }
            if let end, end >= start { output["totalMs"] = end-start }
            throttle(terminal); throttle(provider); throttle(stats)
            for request in stats["modelRequests"] as? [Row] ?? [] { throttle(request) }
            if limited {
                output["rateLimited"] = true
                if retryMs > 0 { output["retryAfterMs"] = retryMs }
            }
            let reason = terminal["stopReason"] as? String ?? ""
            let finish = provider["finishReason"] as? String ?? ""
            if !terminal.isEmpty {
                if status(reason) == "waiting" || status(finish) == "waiting" {
                    output["state"] = "waiting"
                } else if limited && (answer.isEmpty || status(reason) == "failed" || status(finish) == "failed" ||
                                      !["end_turn","completed","stop",""].contains(reason)) &&
                            !["cancelled","canceled","aborted"].contains(reason) {
                    output["state"] = "failed"
                    output["rateFailure"] = true
                    output["error"] = "WorkBuddy 限制了请求频率，本题未完成。已降低发题速度，不会自动重发。"
                } else if status(reason) == "failed" || status(finish) == "failed" ||
                            ["max_tokens","max_turn_requests","length","refusal"].contains(reason) ||
                            ["max_tokens","length","refusal"].contains(finish) {
                    output["state"] = "failed"
                    output["error"] = reason.contains("cancel") ? "本题已在 WorkBuddy 取消。" : "WorkBuddy 未正常完成本题，请打开原会话核对。"
                } else if answer.isEmpty {
                    output["state"] = "failed"
                    output["error"] = "本次任务已结束，未取得可见回答。"
                } else if ["end_turn","stop","completed"].contains(reason) || (reason.isEmpty && finish == "stop") {
                    output["state"] = "done"
                } else {
                    output["state"] = "waiting"
                    output["error"] = "请在 WorkBuddy 核对本题的结束状态。"
                }
            } else if calls.values.contains(where: {
                $0.status == "waiting" || ($0.status == "running" && ["AskUserQuestion","RequestUserInput",
                    "RequestPermission","RequestApproval","AskForApproval"].contains($0.label))
            }) {
                output["state"] = "waiting"
            }

            var skills = [String](), connectors = [String](), models = [String](), events = [Row]()
            var modelRanges = [(Int64, Int64)](), toolRanges = [(Int64, Int64)]()
            var waits = [(Int64, Int64)]()
            var recorded = Set<String>()
            var writeSuspected = false
            func add(_ kind: String, _ label: String, _ at: Int64?, _ duration: Int64?, _ state: String, _ call: Call? = nil) {
                let resolved = call?.status == "failed" ? "failed" : state
                var item: Row = ["kind":kind,"name":label,"status":resolved]
                if let code = call?.businessCode { item["businessCode"] = code }
                if kind == "tool" && (call?.writeSuspected ?? businessCall(label)) {
                    item["writeSuspected"] = true
                    writeSuspected = true
                }
                if let skill = call?.skill, resolved == "done", !skills.contains(skill) { skills.append(skill) }
                if kind == "tool", let id = connector(label), !connectors.contains(id) { connectors.append(id) }
                if let duration { item["ms"] = duration }
                if let at, at >= start {
                    item["offsetMs"] = at-start
                    if let duration {
                        if kind == "model" { modelRanges.append((at,at+duration)) }
                        else { toolRanges.append((at,at+duration)) }
                    }
                }
                events.append(item)
            }
            for tool in stats["tools"] as? [Row] ?? [] {
                let key = tool["toolCallId"] as? String ?? ""
                let call = calls[key]
                if !key.isEmpty && !recorded.insert(key).inserted { continue }
                let label = call?.label ?? identifier(tool["toolName"]) ?? "工具"
                let recordedStatus = status(tool["status"])
                let state = recordedStatus == "unknown" ? call?.status ?? "unknown" : recordedStatus
                add("tool",label,time(tool["startedAt"]),time(tool["durationMs"]),state,call)
            }
            for key in order where !recorded.contains(key) {
                guard let call = calls[key] else { continue }
                var duration: Int64?
                if let a = call.start, let b = call.finish, b >= a { duration = b-a }
                add("tool", call.label, call.start, duration, call.status, call)
            }
            for model in stats["modelRequests"] as? [Row] ?? [] {
                let reported = name(model["model"])
                if let reported, reported != "auto", !models.contains(reported) { models.append(reported) }
                let label = reported == "auto" ? "自动选择" : reported ?? "模型请求"
                let elapsed = time(model["elapsedMs"])
                add("model",label,time(model["startedAt"]),elapsed,status(model["status"] ?? (elapsed == nil ? "unknown" : "completed")))
            }
            for phase in stats["phases"] as? [Row] ?? [] {
                guard let label = phase["name"] as? String, ["user_wait","approval_wait","cli.run.user_wait","cli.run.approval_wait"].contains(label),
                      let at = time(phase["startedAt"]), let ms = time(phase["durationMs"]) else { continue }
                waits.append((at,at+ms))
            }
            if !responseModels.isEmpty { output["responseModel"] = responseModels.joined(separator:" / ") }
            if !models.isEmpty { output["model"] = models.joined(separator:" / ") }
            else { output["model"] = output["responseModel"] }
            if !skills.isEmpty { output["skills"] = skills }
            if !connectors.isEmpty { output["connectors"] = connectors }
            if toolRanges.count == events.filter({ $0["kind"] as? String == "tool" }).count {
                output["toolMs"] = union(toolRanges)
            }
            if modelRanges.count == events.filter({ $0["kind"] as? String == "model" }).count {
                output["modelMs"] = union(modelRanges)
            }
            output["writeSuspected"] = writeSuspected
            output["waitMs"] = union(waits)
            output["events"] = events.sorted { ($0["offsetMs"] as? Int64 ?? .max) < ($1["offsetMs"] as? Int64 ?? .max) }
            return output
        }
    }
}
