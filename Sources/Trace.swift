import Foundation
import SQLite3
import Darwin

/// Read-only adapter for the local WorkBuddy transcript. Only a matching first
/// request can reach the result builder. Never copy arbitrary log objects into it.
enum Trace {
    typealias Row = [String: Any]
    // WorkBuddy writes one transcript per session. Each scan owns its
    // read-only SQLite connection and Turn. The UI and the atomic run writer
    // never share mutable state with these readers.
    final class Readers {
        private let operations = OperationQueue()
        init() {
            operations.name = "local.buddybench.receipts"
            operations.maxConcurrentOperationCount = 3
            operations.qualityOfService = .userInitiated
        }

        func submit(firstReceipt: Bool, _ read: @escaping () -> Void) {
            let item = BlockOperation { autoreleasepool(invoking: read) }
            item.queuePriority = firstReceipt ? .high : .normal
            operations.addOperation(item)
        }
    }

    // A live poll can revisit the same large append-only log before the next
    // tool result. Cache just the parsed running row for one authorized run.
    // Check bindings and enumerate duplicate paths on every scan. Expire
    // promptly even if a tool-result side file changes without a log append.
    final class LiveRows {
        private struct FileStamp: Equatable {
            let device:dev_t, inode:ino_t, bytes:off_t
            let modification:Int, modificationNs:Int, change:Int, changeNs:Int
            init?(_ file:URL) {
                var info=stat()
                guard lstat(file.path,&info)==0,(info.st_mode & S_IFMT)==S_IFREG else {return nil}
                device=info.st_dev;inode=info.st_ino;bytes=info.st_size
                modification=info.st_mtimespec.tv_sec;modificationNs=info.st_mtimespec.tv_nsec
                change=info.st_ctimespec.tv_sec;changeNs=info.st_ctimespec.tv_nsec
            }
        }
        private struct Entry {
            let file:URL, stamp:FileStamp, question:String, since:Int64, snapshot:String?, time:TimeInterval, row:Row
        }
        private let lock=NSLock()
        private let clock:()->TimeInterval
        private var entries=[String:Entry]()
        private var hits=0
        var reused:Int {lock.lock();defer{lock.unlock()};return hits}

        init(clock:@escaping ()->TimeInterval = {ProcessInfo.processInfo.systemUptime}) {self.clock=clock}
        fileprivate func read(_ file:URL,_ id:String,_ question:String,_ since:Int64,snapshot:String?) throws -> Row? {
            guard let stamp=FileStamp(file) else {return nil}
            let time=clock()
            lock.lock()
            if let existing=entries[id],existing.file==file,existing.stamp==stamp,
               existing.question.utf8.elementsEqual(question.utf8),existing.since==since,
               existing.snapshot==snapshot,time>=existing.time,time-existing.time<6 {
                hits+=1
                lock.unlock()
                return existing.row
            }
            entries[id]=nil
            lock.unlock()
            // Never hold the lock during file reads, decoding or redaction.
            let row=try Trace.read(file,id,question,since,snapshot:snapshot)
            if let row,row["state"] as? String=="running",row["writeSuspected"] as? Bool != true,
               row["hasSubtasks"] as? Bool != true,FileStamp(file)==stamp {
                let entry=Entry(file:file,stamp:stamp,question:question,since:since,snapshot:snapshot,time:time,row:row)
                lock.lock()
                if entries.count>=100,let first=entries.min(by:{$0.value.time<$1.value.time}) {entries[first.key]=nil}
                entries[id]=entry
                lock.unlock()
            }
            return row
        }
    }

    private static let files = FileManager.default
    private static var home: URL { files.homeDirectoryForCurrentUser.appendingPathComponent(".workbuddy") }

    static func scan(question: String, since: Int64, session: String, excluding: Set<String> = [], live: LiveRows? = nil) throws -> [Row] {
        try scan(question: question, since: since, session: session, root: home, excluding: excluding, live: live)
    }

    private static func problem(_ message: String) -> Error {
        NSError(domain: "BuddyBench.Trace", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // Only enumerate Project/<UUID>.jsonl. Never expand user input into paths.
    static func scan(question: String, since: Int64, session: String, root: URL, excluding: Set<String> = [], live: LiveRows? = nil) throws -> [Row] {
        // Another row's verified session cannot be used for a new question,
        // even when two spreadsheet rows carry the exact same text.
        let occupied=Set(excluding.map { $0.lowercased() })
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
                // For a pinned session, enumerate names (including duplicate
                // files in other projects) but stat only the matching file.
                let candidates:[URL]
                if session.isEmpty {
                    candidates=try files.contentsOfDirectory(at:folder,includingPropertiesForKeys:Array(fileKeys))
                } else {
                    let expected=session.lowercased()+".jsonl"
                    candidates=try files.contentsOfDirectory(atPath:folder.path)
                        .filter { $0.lowercased()==expected }
                        .map { folder.appendingPathComponent($0,isDirectory:false) }
                }
                for file in candidates where file.pathExtension == "jsonl" {
                    let id = file.deletingPathExtension().lastPathComponent
                    guard !occupied.contains(id.lowercased()), UUID(uuidString: id)?.uuidString == id.uppercased(),
                          session.isEmpty || session.lowercased() == id.lowercased(),
                          let attrs = try? file.resourceValues(forKeys: fileKeys),
                          attrs.isRegularFile == true, attrs.isSymbolicLink == false,
                          let modified = attrs.contentModificationDate,
                          modified.timeIntervalSince1970 * 1000 >= Double(since) - 1000 else { continue }
                    guard let (metadata,snapshot) = try sessionBinding(binding, id: id) else {continue}
                    let parsed:Row?
                    if let live,!session.isEmpty {
                        parsed=try live.read(file,id,question,since,snapshot:snapshot)
                    } else {
                        parsed=try read(file,id,question,since,snapshot:snapshot)
                    }
                    guard var row=parsed,let started=row["startedAt"] as? Int64,started>=since else {continue}
                    guard seen.insert(id.lowercased()).inserted else {
                        throw problem("同一会话有多份记录，请在 WorkBuddy 核对原会话。")
                    }
                    row.merge(metadata) { current, _ in current }
                    row["account"] = accountAlias(conn, id)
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

    private static func accountAlias(_ db: OpaquePointer, _ id: String) -> String? {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db,"SELECT user_id FROM sessions WHERE id = ? COLLATE NOCASE",-1,&statement,nil) == SQLITE_OK else { return nil }
        return id.withCString { ptr in
            guard sqlite3_bind_text(statement,1,ptr,-1,nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW,
                  let s = sqlite3_column_text(statement,0) else { return nil }
            return Evidence.alias("账号",String(cString:s))
        }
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

    // Only a provisional admission signal. It cannot produce a turn, an
    // answer or a metric. A missing field, concurrent creation or an auto-
    // generated title falls back to waiting for the original transcript.
    static func allocation(question:String, submitted:Int64, group:String, root:URL?=nil) throws -> Row? {
        guard submitted>0, UUID(uuidString:group) != nil, !question.isEmpty else {return nil}
        let db=try openDatabase(root ?? home)
        var stmt:OpaquePointer?,binding:OpaquePointer?
        defer { sqlite3_finalize(binding);sqlite3_finalize(stmt);sqlite3_close(db) }
        let sql="""
            SELECT id,title,status FROM sessions
            WHERE space_id=? AND created_at>=? AND deleted_at IS NULL
              AND COALESCE(is_background_automation,0)=0 LIMIT 2
            """
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK else{return nil}
        let key:String?=group.withCString { p -> String? in
            guard sqlite3_bind_text(stmt,1,p,-1,nil)==SQLITE_OK,
                  sqlite3_bind_int64(stmt,2,submitted)==SQLITE_OK,
                  sqlite3_step(stmt)==SQLITE_ROW,let rawID=sqlite3_column_text(stmt,0),
                  let title=sqlite3_column_text(stmt,1),let status=sqlite3_column_text(stmt,2),
                  ["active","working"].contains(String(cString:status)),
                  sqlite3_column_bytes(stmt,1)==question.utf8.count,
                  String(cString:title).utf8.elementsEqual(question.utf8) else {return nil}
            let id=String(cString:rawID)
            guard UUID(uuidString:id) != nil,sqlite3_step(stmt)==SQLITE_DONE else{return nil}
            return id
        }
        guard let id=key,let verified=try verifiedGroup(db,key:id,bySession:true),verified.id==group,
              sqlite3_prepare_v2(db,bindingSQL,-1,&binding,nil)==SQLITE_OK,
              let (env,snapshot)=try sessionBinding(binding,id:id),snapshot?.isEmpty==false,
              let alias=accountAlias(db,id) else{return nil}
        var proof=env
        proof["session"]=id
        proof["groupVerified"]=true
        proof["groupID"]=verified.id
        proof["groupName"]=verified.name
        proof["account"]=alias
        return proof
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
               json_extract(s.buddy_binding_json,'$.runtime.industryMode.applicationId') AS app_id,
               json_extract(s.buddy_binding_json,'$.runtime.availableSkills') AS available
          FROM sessions s
         WHERE s.id = ? COLLATE NOCASE AND s.deleted_at IS NULL
           AND COALESCE(s.is_background_automation, 0) = 0
      )
      SELECT c.model, c.permission_mode, c.mode_id, COALESCE(c.app_id,b.application_id),
             COALESCE(json_extract(b.config_json,'$.i18n.source."zh-CN"."brand.title"'),c.brand),
             (SELECT title.value FROM json_each(b.config_json,'$.i18n.source."zh-CN"') AS title
               WHERE title.key = 'home.modes.' || c.mode_id || '.title'), c.available, b.snapshot_id
        FROM current c LEFT JOIN buddy_snapshots b
          ON b.snapshot_id = c.buddy_snapshot_id AND (c.app_id IS NULL OR b.application_id = c.app_id)
      """

    private static func sessionBinding(_ stmt: OpaquePointer?, id: String) throws -> (Row,String?)? {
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
            // Availability is descriptive only. It does not increment load or execution counts.
            if let raw = sqlite3_column_text(stmt,6), sqlite3_column_bytes(stmt,6) <= 65536,
               let entries = try? JSONSerialization.jsonObject(with:Data(String(cString:raw).utf8)) as? [Any] {
                let names = entries.compactMap { item in
                    identifier((item as? Row)?["name"] ?? item)
                }
                if !names.isEmpty || entries.isEmpty { metadata["availableSkills"] = Array(Set(names)).sorted() }
            }
            // Keep the snapshot ID internal. The report receives only the verified version.
            let snapshot = sqlite3_column_text(stmt,7).map { String(cString:$0) }
            return (metadata,snapshot)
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

    private static func read(_ file: URL, _ id: String, _ question: String, _ since: Int64, snapshot: String?) throws -> Row? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var data = Data()
        var run: Turn?
        var terminal: Row?, terminalProvider: Row = [:]
        // WorkBuddy persists automatic context summaries as role=user, even
        // though the initial merchant request is still in progress. Never
        // inspect summary text or treat a second real prompt as internal.
        var boundRequest: String?
        var summaryID: String?
        func isContinuation(_ row: Row, _ meta: Row, _ turn: Turn) -> Bool {
            guard meta["isCompactInternal"] as? Bool == true,
                  meta["startsNewUserRequest"] as? Bool != true,
                  let request=boundRequest, !request.isEmpty,
                  meta["conversationRequestId"] as? String == request,
                  meta["rootRequestId"] == nil || meta["rootRequestId"] as? String == request,
                  let at=time(row["timestamp"]), at>=turn.sent else { return false }
            if meta["isSummary"] as? Bool == true, meta["isCompacted"] as? Bool == true,
               meta["isCompactContinue"] as? Bool != true,
               let key=row["id"] as? String, !key.isEmpty {
                summaryID=key
                turn.lastReply=""
                return true
            }
            guard meta["isCompactContinue"] as? Bool == true, let summary=summaryID,
                  row["logicalParentId"] as? String == summary else { return false }
            summaryID=nil
            turn.notices.append(["kind":"context","name":"上下文压缩后继续","at":at,
                                 "source":"同一轮的客户端续接记录","status":"done"])
            return true
        }
        func finish() -> Row? {
            guard let run else {return nil}
            run.absorbChildren(rootRequest:boundRequest,until:time(terminal?["timestamp"]))
            return run.result(terminal ?? [:], terminalProvider)
        }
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
                if terminal != nil {
                    // Some receipts are flushed just after the terminal summary.
                    // Stop at any later user turn and accept only already-bound calls.
                    if type == "function_call_result", let key = Evidence.scalar(row["callId"]), run?.calls[key] != nil {
                        run?.consume(row,provider)
                    } else if type == "message" || type == "function_call" || type == "acp-terminal-state" {
                        return finish()
                    }
                    continue
                }
                if type == "message", row["role"] as? String == "user" {
                    if let run, isContinuation(row,provider,run) { continue }
                    if provider["startsNewUserRequest"] as? Bool == false,
                       provider["isCompactInternal"] as? Bool != true { continue }
                    if let run {
                        var partial = run.result()
                        partial["state"] = "waiting"
                        partial["error"] = "本题尚无结束记录，会话已出现新问题，请在 WorkBuddy 核对。"
                        return partial
                    }
                    guard let time = time(row["timestamp"]), time >= since, matches(row, question) else { return nil }
                    guard provider["isCompactInternal"] as? Bool != true else { return nil }
                    boundRequest=provider["conversationRequestId"] as? String
                    run = Turn(id:id,sent:time,snapshot:snapshot,project:file.deletingLastPathComponent())
                } else if let run {
                    if type == "acp-terminal-state" { terminal = row; terminalProvider = provider; continue }
                    run.consume(row, provider)
                } else if type == "acp-terminal-state" || type == "message" || type == "function_call" {
                    return nil
                }
            }
            if chunk.isEmpty { return finish() }
            if data.count > 32 * 1024 * 1024 { throw problem("单条任务记录过大，请在 WorkBuddy 核对结果。") }
        }
    }

    private static func time(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite, n.doubleValue >= 0,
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
    private static func clean(_ text: String) -> String { Evidence.redact(text) }

    private static func union(_ intervals: [(Int64,Int64)]) -> Int64? {
        guard !intervals.isEmpty else { return nil }
        var total: Int64 = 0, right: Int64 = 0
        for (a,b) in intervals.sorted(by: { $0.0 < $1.0 }) {
            total += max(0, b - max(a, right))
            right = max(right,b)
        }
        return total
    }

    private static func object(_ value: Any?) -> Row? { Evidence.object(value) }

    private static func identifier(_ value: Any?) -> String? {
        guard let text = name(value), text.range(of: #"^[\p{L}\p{N}_.:-]+$"#, options: .regularExpression) != nil else { return nil }
        return text
    }

    private static func connector(_ label: String) -> String? {
        let parts = label.components(separatedBy: "__")
        guard parts.count >= 3, parts.first == "mcp", !parts[2].isEmpty else { return nil }
        return identifier(parts[1])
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

    // A requested version or the current install manifest is not a receipt.
    // Accept only an exact body match against this call's local, immutable
    // WorkBuddy snapshot. Never export the path, file content or user name.
    static func loadedVersion(_ text: String, skill: String, root: URL, snapshot: String) -> String? {
        let prefix = "Base directory for this skill: "
        guard skill.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9._-]{0,126}$"#, options:.regularExpression) != nil,
              text.hasPrefix(prefix), let newline = text.firstIndex(of:"\n") else { return nil }
        let path=String(text[..<newline].dropFirst(prefix.count)).trimmingCharacters(in:.whitespacesAndNewlines)
        // macOS can spell the same local root as /private/tmp or /tmp.
        // Validate the raw suffix before resolving any aliases in the receipt.
        let folders=[root,root.standardizedFileURL].map { $0.appendingPathComponent("buddy-snapshots").path+"/" }
        guard path.utf8.count<2048,let folder=folders.first(where:{path.hasPrefix($0)}) else {return nil}
        let parts=path.dropFirst(folder.count).split(separator:"/",omittingEmptySubsequences:false).map(String.init)
        guard (parts.count==3 || (parts.count==6 && parts[2]==".capabilities" && parts[4]=="skills")),
              parts[0].hasPrefix("bs_"),parts[0]==snapshot,parts[1]=="skills",parts.last==skill,
              parts.allSatisfy({$0.range(of:#"^[A-Za-z0-9_.-]+$"#,options:.regularExpression) != nil && $0 != "." && $0 != ".."}) else {return nil}
        let url=URL(fileURLWithPath:path).appendingPathComponent("SKILL.md")
        // WorkBuddy maps .capabilities/<id>/skills to the same snapshot's
        // mode--<id> directory. Permit this internal alias, never an escape.
        let resolved=url.resolvingSymlinksInPath()
        let scope=root.resolvingSymlinksInPath().path+"/buddy-snapshots/"+parts[0]+"/skills/"
        guard resolved.path.hasPrefix(scope),resolved.lastPathComponent=="SKILL.md",
              resolved.deletingLastPathComponent().lastPathComponent==skill,
              let info=try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey]),
              info.isRegularFile==true, info.isSymbolicLink==false, (info.fileSize ?? .max)<=1024*1024,
              let file=try? String(contentsOf:url,encoding:.utf8).replacingOccurrences(of:"\r\n",with:"\n"),
              file.hasPrefix("---\n"), let end=file.range(of:"\n---\n"),
              !normalized(String(text[newline...])).isEmpty,
              normalized(String(file[end.upperBound...])).utf8.elementsEqual(normalized(String(text[newline...])).utf8)
        else {return nil}
        let headers=file[..<end.lowerBound].split(separator:"\n")
        let names=headers.filter{$0.hasPrefix("name:")}
        let versions=headers.filter{$0.hasPrefix("version:")}
        guard names.count==1,normalized(String(names[0].dropFirst(5)))==skill,versions.count==1 else {return nil}
        let version=normalized(String(versions[0].dropFirst(8)))
        return version.range(of:#"^[0-9]{1,6}(\.[0-9]{1,6}){1,3}([-+][A-Za-z0-9.-]{1,32})?$"#,options:.regularExpression) == nil ? nil : version
    }

    // WorkBuddy sometimes puts a large MCP result in this session's own
    // tool-results directory. Never open a path supplied by the model. Only
    // the exact receipt for a completed call can name a single local result.
    static func savedResult(_ text:String, project:URL, session:String, start:Int64, end:Int64) -> Row? {
        let message=" characters) exceeds maximum allowed tokens. Output has been saved to "
        let head="Error: result ("
        guard end>=start, start>0, UUID(uuidString:session) != nil, text.utf8.count<16384,
              text.hasPrefix(head), let first=text.split(separator:"\n",maxSplits:2).first,
              let split=first.range(of:message), split.lowerBound>=first.index(first.startIndex,offsetBy:head.count),
              first.last==".", text.hasPrefix(String(first)+"\nFormat: Plain text\n") else {return nil}
        let count=String(first[..<split.lowerBound].dropFirst(head.count))
        guard count.range(of:#"^(?:[1-9][0-9]{0,7}|[1-9][0-9]{0,2}(?:,[0-9]{3}){1,2})$"#,options:.regularExpression) != nil,
              let expected=Int(count.replacingOccurrences(of:",",with:"")),expected<=8*1024*1024 else {return nil}
        let path=String(first[split.upperBound...].dropLast())
        let file=String(path.split(separator:"/").last ?? "")
        let prefix="mcp-minishop-connector-CommApiCall-"
        guard file.range(of:#"^mcp-minishop-connector-CommApiCall-[0-9]{13}-[a-f0-9]{6}\.txt$"#,options:.regularExpression) != nil,
              let stamp=Int64(file.dropFirst(prefix.count).prefix(13)),stamp>=start,stamp<=end,
              [project,project.standardizedFileURL].contains(where:{
                $0.appendingPathComponent(session).appendingPathComponent("tool-results").appendingPathComponent(file).path==path
              }) else {return nil}
        let flags=O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK
        let homeFD=open(project.path,flags|O_DIRECTORY)
        guard homeFD>=0 else {return nil}
        defer {close(homeFD)}
        let taskFD=openat(homeFD,session,flags|O_DIRECTORY)
        guard taskFD>=0 else {return nil}
        defer {close(taskFD)}
        let folderFD=openat(taskFD,"tool-results",flags|O_DIRECTORY)
        guard folderFD>=0 else {return nil}
        defer {close(folderFD)}
        let fd=openat(folderFD,file,flags)
        guard fd>=0 else {return nil}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? handle.close()}
        var fileInfo=stat()
        guard fstat(fd,&fileInfo)==0, fileInfo.st_mode & S_IFMT == S_IFREG,
              fileInfo.st_uid==geteuid(),fileInfo.st_nlink==1,
              fileInfo.st_size>0,fileInfo.st_size<=8*1024*1024,
              let bytes=try? handle.read(upToCount:Int(fileInfo.st_size)+1),
              bytes.count==fileInfo.st_size,let body=String(data:bytes,encoding:.utf8),
              body.utf16.count==expected,let envelope=object(body),
              object(envelope["resp_data"]) != nil else {return nil}
        return envelope
    }

    private struct Call {
        var label: String
        var start: Int64?
        var finish: Int64?
        var skill: String?
        var status = "running"
        var api: Row?
        var extra = Row()
        var received = false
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
        var unmatched = Set<String>()
        var partialSkills = false
        var skillStarts = [String:Int64]()
        var incompleteTools = false
        var indirectAPI = false
        var hasDelegation = false
        private var delegations=[String:(request:String,agent:String,prompt:String)]()
        var skillEvents = [Row]()
        var notices = [Row]()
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

        let root: URL
        let snapshot:String?
        let project:URL
        init(id: String, sent: Int64, snapshot:String?, project:URL) {
            self.id = id; self.sent = sent; self.snapshot=snapshot; self.project=project
            self.root=project.deletingLastPathComponent().deletingLastPathComponent()
        }

        // Open only this parent session's own single-link agent logs. Neither
        // the parent tool arguments nor the returned text may specify a path.
        private func childRows(_ store:String, directory:Int32) -> [Row]? {
            let fd=openat(directory,store+".jsonl",O_RDONLY|O_CLOEXEC|O_NONBLOCK|O_NOFOLLOW)
            guard fd>=0 else {return nil}
            let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            defer {try? handle.close()}
            var info=stat()
            guard fstat(fd,&info)==0,info.st_mode & S_IFMT == S_IFREG,info.st_uid==geteuid(),
                  info.st_nlink==1,info.st_size>0,info.st_size<=64*1024*1024,
                  let bytes=try? handle.read(upToCount:Int(info.st_size)+1),bytes.count==info.st_size else {return nil}
            var rows=[Row]()
            for line in bytes.split(separator:10) {
                guard let row=try? JSONSerialization.jsonObject(with:line) as? Row else {
                    if line.endIndex==bytes.endIndex && bytes.last != 10 {break}
                    return nil
                }
                rows.append(row)
            }
            return rows
        }

        // Bind by the original request, exact delegated text, agent type and
        // the child's own store/session metadata. Child prose, follow-up turns
        // and model timing never replace the parent answer or its timestamps.
        func absorbChildren(rootRequest:String?,until:Int64?) {
            guard hasDelegation,let rootRequest,!rootRequest.isEmpty,!delegations.isEmpty else {return}
            let flags=O_DIRECTORY|O_RDONLY|O_CLOEXEC|O_NONBLOCK|O_NOFOLLOW
            let homeFD=open(project.path,flags)
            guard homeFD>=0 else {return}
            defer {close(homeFD)}
            let taskFD=openat(homeFD,id,flags)
            guard taskFD>=0 else {return}
            defer {close(taskFD)}
            let folderFD=openat(taskFD,"subagents",flags)
            guard folderFD>=0 else {return}
            defer {close(folderFD)}
            let dir=project.appendingPathComponent(id).appendingPathComponent("subagents")
            guard let names=try? files.contentsOfDirectory(atPath:dir.path),names.count<=512 else {return}
            var found=[(parent:String,request:String,turn:Turn)]()
            for name in names.sorted() where name.hasPrefix("agent-") && name.hasSuffix(".jsonl") {
                let store=String(name.dropLast(6))
                let token=String(store.dropFirst(6))
                guard UUID(uuidString:token)?.uuidString==token.uppercased(),
                      let rows=childRows(store,directory:folderFD),let header=rows.first,
                      header["type"] as? String=="message",header["role"] as? String=="user",
                      let sid=header["sessionId"] as? String,UUID(uuidString:sid)?.uuidString==sid.uppercased(),
                      sid.lowercased() != id.lowercased(),let at=time(header["timestamp"]),at>=sent,at<=(until ?? .max),
                      let meta=header["providerData"] as? Row,meta["rootRequestId"] as? String==rootRequest,
                      let request=meta["conversationRequestId"] as? String,!request.isEmpty,request != rootRequest,
                      let agent=meta["agent"] as? String,
                      rows.contains(where:{$0["type"] as? String=="session-meta" && $0["sessionId"] as? String==sid && $0["storeId"] as? String==store})
                else {continue}
                let candidates=delegations.filter { _,v in
                    v.request==rootRequest && v.agent==agent && matches(header,v.prompt)
                }
                guard candidates.count==1,let parent=candidates.first?.key else {continue}
                let child=Turn(id:sid,sent:at,snapshot:snapshot,project:project)
                for row in rows.dropFirst() {
                    let type=row["type"] as? String
                    if type=="acp-terminal-state" || (type=="message" && row["role"] as? String=="user") {break}
                    guard type=="function_call" || type=="function_call_result" else {continue}
                    guard row["sessionId"] as? String==sid,let provider=row["providerData"] as? Row,
                          provider["isSubAgent"] as? Bool==true,
                          provider["conversationRequestId"] as? String==request,
                          provider["rootRequestId"]==nil || provider["rootRequestId"] as? String==rootRequest,
                          let ms=time(row["timestamp"]),ms>=at,ms<=(until ?? .max),
                          let key=Evidence.scalar(row["callId"]),!key.isEmpty else {continue}
                    child.consume(row,provider)
                }
                found.append((parent,request,child))
            }
            var copies=[String:Int]()
            for item in found {for key in item.turn.order {copies[key,default:0]+=1}}
            for item in found {
                let child=item.turn
                guard found.filter({$0.parent==item.parent || $0.request==item.request || $0.turn.id==child.id}).count==1 else {continue}
                for key in child.order {
                    guard var call=child.calls[key],calls[key]==nil,copies[key]==1 else {continue}
                    call.extra["parentCallID"]=Evidence.alias("调用",item.parent)
                    calls[key]=call
                    order.append(key)
                }
                indirectAPI = indirectAPI || child.indirectAPI
                limited = limited || child.limited
                retryMs = max(retryMs,child.retryMs)
            }
        }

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
            if type == "skill_execution" || type == "skill-execution" {
                if let skill = identifier(row["skill"] ?? row["name"]),
                   let key = Evidence.alias("执行",row["executionId"] ?? row["id"]) {
                    let state = status(row["status"])
                    var entry: Row = ["kind":"skill","name":skill,"id":key,"status":state,"source":"明确执行记录"]
                    if let supplied = time(row["startedAt"]) { skillStarts[key] = supplied }
                    else if state == "running", skillStarts[key] == nil { skillStarts[key] = timestamp }
                    entry["at"] = skillStarts[key]
                    if let ms = time(row["durationMs"]) { entry["ms"] = ms }
                    else if let at = skillStarts[key], let end = time(row["endedAt"]) ?? timestamp,
                            end >= at, ["done","failed"].contains(state) { entry["ms"] = end - at }
                    entry["sourceSkill"] = identifier(row["sourceSkill"])
                    entry["version"] = identifier(row["version"])
                    entry["errorCode"] = Evidence.code(row["errorCode"])
                    entry["error"] = Evidence.diagnostic(row["errorMessage"])
                    if let index = skillEvents.firstIndex(where:{ $0["id"] as? String == key }) {
                        skillEvents[index].merge(entry) { _,new in new }
                    } else { skillEvents.append(entry) }
                } else { partialSkills = true }
            }
            if ["error","acp-error","model-error","request-error"].contains(type ?? "") {
                let err = object(row["error"] ?? provider["error"]) ?? [:]
                var entry: Row = ["kind":"notice","name":"请求异常","status":"failed"]
                entry["at"] = timestamp
                entry["errorCode"] = Evidence.code(err["code"] ?? row["errorCode"] ?? provider["errorCode"] ?? err["statusCode"])
                entry["error"] = Evidence.diagnostic(err["message"] ?? row["errorMessage"] ?? provider["errorMessage"])
                notices.append(entry)
            }
            guard type == "function_call" || type == "function_call_result" else { return }
            var key = Evidence.scalar(row["callId"]) ?? ""
            if key.isEmpty {
                incompleteTools = true
                guard type == "function_call" else { return }
                // Count a visible start, never infer which unkeyed return belongs to it.
                key = "\u{0}unpaired-" + String(order.count)
            }
            if type == "function_call" {
                // Summary and transcript describe one invocation. Never pair by proximity.
                if let existing = calls[key] {
                    if existing.start != timestamp { incompleteTools = true }
                    return
                }
                lastReply = ""
                var label = identifier(row["name"]) ?? "工具"
                let args = object(row["arguments"]) ?? [:]
                if label == "DeferExecuteTool" { label = identifier(args["toolName"]) ?? label }
                if label == "DeferExecuteTool" || label == "工具" { incompleteTools = true }
                let params = object(args["params"]) ?? args
                if label=="Agent" {
                    hasDelegation=true
                    if let prompt=params["prompt"] as? String,!normalized(prompt).isEmpty,
                       let agent=params["subagent_type"] as? String,!agent.isEmpty,
                       let request=provider["conversationRequestId"] as? String,!request.isEmpty,
                       Evidence.scalar(row["callId"])==key {
                        delegations[key]=(request,agent,prompt)
                    }
                }
                let skill = label == "Skill" ? identifier(params["skill"]) : nil
                var call = Call(label:label, start:timestamp, skill:skill)
                call.extra["toolName"] = label
                // A shell task can issue many connector requests without a
                // separate start/receipt per API. Never infer counts from code.
                if ["Bash","Shell","ExecuteCommand","RunCommand"].contains(label),
                   let cmd=params["command"] as? String,
                   (cmd.contains("CommApiCall") || cmd.contains("cgi_path") && cmd.contains("minishop")),
                   (cmd.contains("tools/call") || cmd.contains("call_tool(") || cmd.contains("callTool(")) {
                    indirectAPI=true
                    call.extra["indirectAPI"]=true
                }
                call.extra["connector"] = connector(label)
                call.extra["sourceSkill"] = identifier(provider["sourceSkill"] ?? row["sourceSkill"])
                call.extra["requestID"] = Evidence.alias("请求", provider["modelRequestId"] ?? row["modelRequestId"])
                call.extra["executionID"] = Evidence.alias("执行",provider["skillExecutionId"] ?? row["skillExecutionId"])
                call.extra["retryOf"] = Evidence.alias("调用", row["retryOf"] ?? provider["retryOf"])
                if let skill {
                    call.label += " · " + skill
                    call.extra["skill"] = skill
                    call.extra["parameters"] = "Skill=" + skill
                    call.extra["requestedVersion"] = identifier(params["version"])
                }
                if businessCall(label) {
                    var api = Evidence.arguments(params)
                    let path = params["cgi_path"] as? String ?? ""
                    call.writeSuspected = !readPaths.contains(path)
                    api["status"] = "unknown"
                    api["reason"] = "未取得业务回执"
                    api["connector"] = connector(label) ?? "连接器未识别"
                    if path.range(of:#"^/[A-Za-z0-9_/-]{1,160}$"#,options:.regularExpression) != nil, clean(path) == path {
                        call.label += " · " + path
                        api["path"] = path
                    }
                    call.api = api
                } else if label.hasSuffix("GetApiInfo") || label.hasSuffix("GetApiList") {
                    call.extra["parameters"] = Evidence.diagnostic(params["cgi_path"] ?? params["keyword"])
                }
                order.append(key)
                calls[key] = call
            } else if var call = calls[key] {
                let wrapper = object(row["output"]) ?? [:]
                let text = wrapper["text"] as? String ?? ""
                let transport = object(row["error"]) ?? object(wrapper["error"]) ?? [:]
                let issue = !transport.isEmpty || wrapper["isError"] as? Bool == true || text.hasPrefix("An error occurred while running the tool")
                let reported = issue ? "failed" : status(row["status"])
                if let skill=call.skill,reported=="done",let snapshot,
                   let version=loadedVersion(text,skill:skill,root:root,snapshot:snapshot) {
                    if let previous=call.extra["version"] as? String,previous != version {
                        call.extra["version"]=nil
                        call.extra["versionSource"]="回执版本冲突"
                    } else if call.extra["versionSource"] as? String != "回执版本冲突" {
                        call.extra["version"]=version
                        call.extra["versionSource"]="回执正文与运行快照一致"
                    }
                }
                if call.finish == nil || !call.received { call.finish = timestamp }
                if reported != "unknown" || !call.received { call.status = reported }
                call.extra["httpStatus"] = Evidence.code(row["httpStatus"] ?? wrapper["httpStatus"] ?? transport["statusCode"])
                let connectorCode = Evidence.code(wrapper["error_code"] ?? wrapper["code"])
                call.extra["errorCode"] = Evidence.code(row["errorCode"] ?? transport["code"]) ?? (call.api == nil ? connectorCode : nil)
                if issue || call.api == nil || wrapper["resp_data"] != nil { call.extra["connectorCode"] = connectorCode }
                if call.api == nil && (call.label.hasSuffix("GetApiInfo") || call.label.hasSuffix("GetApiList")) {
                    call.extra["response"] = Evidence.catalog(wrapper)
                }
                if issue || call.status == "failed" {
                    call.extra["error"] = Evidence.diagnostic(transport["message"] ?? row["errorMessage"] ?? wrapper["errorMessage"])
                    throttle(wrapper, host:false)
                    if text.hasPrefix("An error occurred while running the tool") || text.hasPrefix("HTTP ") {
                        throttle(["errorMessage":text],host:false)
                    }
                }
                if var api = call.api {
                    let path=api["path"] as? String
                    var receipt = Evidence.receipt(row["output"], path:path)
                    if text.hasPrefix("Error: result ("),text.contains("Output has been saved to ") {
                        if reported=="done",wrapper["type"] as? String=="text",
                           call.extra["toolName"] as? String=="mcp__minishop-connector__CommApiCall",
                           let start=call.start,let end=timestamp,let path,
                           let saved=savedResult(text,project:project,session:id,start:start,end:end) {
                            receipt=Evidence.receipt(saved,path:path)
                            receipt["receiptSource"]="本次会话的工具返回文件"
                        } else if receipt["status"] as? String=="unknown" {
                            receipt["reason"]="返回过大，未能核实本次调用的返回文件"
                        }
                    } else if text.hasPrefix("MCP response is too large."),receipt["status"] as? String=="unknown" {
                        receipt["reason"]="返回过大，客户端未提供可核实的业务回执"
                    }
                    let old = api["status"] as? String, new = receipt["status"] as? String
                    if call.received && old != "unknown" && new != "unknown" &&
                        (old != new || api["code"] as? String != receipt["code"] as? String) {
                        let codes = [api["code"] as? String, receipt["code"] as? String].compactMap { $0 }
                        api["status"] = "unknown"
                        api["codes"] = codes
                        api["reason"] = "同次调用有冲突回执" + (codes.isEmpty ? "" : " · " + codes.joined(separator:" / "))
                        api["conflict"] = true
                        api["code"] = nil
                    } else if api["conflict"] == nil && (old == "unknown" || new != "unknown") {
                        api.merge(receipt) { _,next in next }
                    }
                    call.api = api
                }
                call.received = true
                calls[key] = call
            } else {
                unmatched.insert(key)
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
            if let first, first >= start, end == nil || first <= end! { output["firstMs"] = first-start }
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

            output["evidenceVersion"] = 1
            output["questionAt"] = sent
            output["endedAt"] = end
            output["finishReason"] = identifier(reason.isEmpty ? finish : reason)
            output["firstAt"] = first
            output["requestID"] = Evidence.alias("轮次",stats["requestId"])
            let failedInfo = object(provider["error"]) ?? object(terminal["error"]) ?? [:]
            output["errorCode"] = Evidence.code(failedInfo["code"] ?? provider["errorCode"] ?? terminal["errorCode"])
            if output["state"] as? String == "failed" {
                output["errorDetail"] = Evidence.diagnostic(failedInfo["message"] ?? provider["errorMessage"] ?? terminal["errorMessage"])
            }
            var skills = [String](), connectors = [String](), models = [String](), events = [Row]()
            var modelRanges = [(Int64, Int64)](), toolRanges = [(Int64, Int64)]()
            var waits = [(Int64, Int64)]()
            var recorded = Set<String>()
            var writeSuspected = false
            let tools = stats["tools"] as? [Row]
            var complete = !terminal.isEmpty && tools != nil && unmatched.isEmpty && !incompleteTools && !hasDelegation
            let unkeyed = order.filter { $0.hasPrefix("\u{0}unpaired-") }
            var omittedSummaries = 0
            func add(_ input: Row, at: Int64?, ms: Int64?) {
                var event = input
                event["sequence"] = events.count + 1
                if let at { event["at"] = at }
                if let ms { event["ms"] = ms }
                if let at, at >= start {
                    event["offsetMs"] = at-start
                    if let ms {
                        let range = (at,at+ms)
                        if event["kind"] as? String == "model" { modelRanges.append(range) }
                        if event["kind"] as? String == "tool" { toolRanges.append(range) }
                        if event["kind"] as? String == "wait" { waits.append(range) }
                    }
                }
                events.append(event)
            }
            func addTool(_ key:String, _ summary:Row, _ call:Call?) {
                let label = call?.label ?? identifier(summary["toolName"]) ?? "工具"
                var event = call?.extra ?? [:]
                var state = status(summary["status"])
                if state == "unknown" || call?.status == "failed" || call?.status == "waiting" { state = call?.status ?? state }
                if state == "running" && !terminal.isEmpty { state = "unknown" }
                event["kind"] = "tool"
                if let execution = event["executionID"] as? String,
                   let linked = skillEvents.first(where:{ $0["id"] as? String == execution }) {
                    event["sourceSkill"] = linked["name"]
                }
                event["name"] = label
                event["id"] = Evidence.alias("调用",key)
                event["status"] = state
                event["source"] = call == nil ? "首轮统计" : (summary.isEmpty ? "调用记录" : "调用记录与首轮统计")
                if event["parentCallID"] != nil {
                    event["source"]=summary.isEmpty ? "子任务调用记录" : "子任务调用记录与首轮统计"
                }
                if let api = call?.api {
                    event["api"] = api
                    event["businessCode"] = api["code"]
                } else if businessCall(label) {
                    event["api"] = ["status":"unknown","reason":"只有发起记录","connector":connector(label) ?? "连接器未识别"]
                }
                if call?.writeSuspected ?? businessCall(label) {
                    event["writeSuspected"] = true
                    writeSuspected = true
                }
                if let skill = call?.skill, state == "done" {
                    event["response"] = "已加载 " + skill
                    if !skills.contains(skill) { skills.append(skill) }
                }
                if let id = connector(label), !connectors.contains(id) { connectors.append(id) }
                let at = time(summary["startedAt"]) ?? call?.start
                var duration = time(summary["durationMs"])
                if duration == nil, let a = call?.start, let b = call?.finish, b >= a { duration = b-a }
                // JSONL flush timestamps can arrive in reverse order. A separate,
                // measured nonnegative duration in the first-turn summary is valid.
                if let a = call?.start, let b = call?.finish, b < a {
                    event["clockNote"] = duration == nil ? "时间倒置，未取得耗时" : "写入时刻倒置，耗时取自首轮统计"
                }
                event["receiptAt"] = call?.finish
                add(event,at:at,ms:duration)
            }
            for tool in tools ?? [] {
                var key = Evidence.scalar(tool["toolCallId"]) ?? ""
                if key.isEmpty {
                    complete = false
                    if !calls.isEmpty { omittedSummaries += 1; continue }
                    key = "\u{0}summary-" + String(events.count)
                } else if !recorded.insert(key).inserted { continue }
                if calls[key] == nil && !unkeyed.isEmpty { omittedSummaries += 1; continue }
                let call = calls[key]
                if call == nil && (tool["toolName"] == nil || tool["toolName"] as? String == "DeferExecuteTool") { complete = false }
                addTool(key,tool,call)
            }
            for key in order where !recorded.contains(key) {
                complete = false
                if let call = calls[key] { addTool(key,[:],call) }
            }
            var modelIDs = Set<String>()
            for model in stats["modelRequests"] as? [Row] ?? [] {
                let reported = name(model["model"])
                if let reported, reported != "auto", !models.contains(reported) { models.append(reported) }
                let label = reported == "auto" ? "自动选择" : reported ?? "模型请求"
                let modelID = Evidence.alias("请求",model["modelRequestId"])
                if let modelID, !modelIDs.insert(modelID).inserted { continue }
                let error = object(model["error"]) ?? [:]
                var event: Row = ["kind":"model","name":label,"source":"首轮模型统计",
                                  "status":error.isEmpty ? status(model["status"]) : "failed"]
                event["id"] = modelID ?? "model-" + String(events.filter { $0["kind"] as? String == "model" }.count+1)
                event["errorCode"] = Evidence.code(error["code"] ?? model["errorCode"] ?? error["statusCode"])
                event["error"] = Evidence.diagnostic(error["message"] ?? model["errorMessage"])
                for key in ["inputTokens","outputTokens","ttftMs","cacheReadTokens","cacheWriteTokens"] {
                    event[key] = time(model[key])
                }
                add(event,at:time(model["startedAt"]),ms:time(model["elapsedMs"]))
            }
            for phase in stats["phases"] as? [Row] ?? [] {
                guard let label = phase["name"] as? String, ["user_wait","approval_wait","cli.run.user_wait","cli.run.approval_wait"].contains(label) else { continue }
                add(["kind":"wait","name":label.contains("approval") ? "等待审批" : "等待本人",
                     "status":status(phase["status"])],at:time(phase["startedAt"]),ms:time(phase["durationMs"]))
            }
            for event in skillEvents + notices {
                add(event,at:event["at"] as? Int64,ms:event["ms"] as? Int64)
            }
            output["coverage"] = ["model":!hasDelegation && !terminal.isEmpty && stats["modelRequests"] as? [Row] != nil,
                                  "tool":complete,"api":complete && !indirectAPI,"skillLoad":complete,
                                  "skill":!hasDelegation && !terminal.isEmpty && !partialSkills && stats["skillExecutionsComplete"] as? Bool == true]
            if omittedSummaries > 0 { output["unverifiedStarts"] = omittedSummaries }
            if !complete && !terminal.isEmpty { output["gap"] = "发起明细与首轮统计无法完整核对" }
            if indirectAPI {
                output["gap"]="检测到脚本中有电商接口调用逻辑，缺少独立发起和回执，接口统计仅含可逐次核对的调用。"
            }
            if hasDelegation {
                output["hasSubtasks"]=true
                let note="本题有子任务。仅计入能与原委派逐次核实的调用，子任务总量无法独立核全。"
                output["gap"]=(indirectAPI ? (output["gap"] as? String ?? "") : "")+note
            }
            if !unmatched.isEmpty { output["unpaired"] = unmatched.count }
            if !unkeyed.isEmpty { output["unkeyed"] = unkeyed.count }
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
