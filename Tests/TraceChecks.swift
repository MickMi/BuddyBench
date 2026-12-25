import Foundation
import SQLite3

@main struct TraceChecks {
    typealias Row = Trace.Row

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("projects/unit")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let id = UUID().uuidString.lowercased()
        let time: Int64 = 10000
        let question = "测试第一题"
        let source: Row = ["type":"message","role":"user","timestamp":time+1,
                           "content":[["type":"input_text","text":"<user_query>\(question)</user_query>"]]]
        let assistant: Row = ["type":"message","role":"assistant","timestamp":time+20,
                              "content":[["type":"output_text","text":"已核对。"],["type":"reasoning","text":"NEVER_OUT"]]]
        let terminal: Row = ["type":"acp-terminal-state","timestamp":time+100,"stopReason":"end_turn",
                             "providerData":["turnStats":["startedAt":time,"endedAt":time+100,
                              "tools":[["toolCallId":"s","startedAt":time+2,"durationMs":10,"status":"completed","toolName":"Skill"],
                                       ["toolCallId":"t","startedAt":time+7,"durationMs":10,"status":"failed","toolName":"Read"]],
                              "modelRequests":[["model":"auto","startedAt":time+30,"elapsedMs":20],
                                               ["model":"auto","startedAt":time+40,"elapsedMs":30]]]]]
        let base: [Row] = [source,
             ["type":"message","role":"user","timestamp":time+1,"content":"NEVER_OUT","providerData":["isMeta":true]],
             ["type":"function_call","name":"Skill","arguments":["skill":"test-skill","extra":"NEVER_OUT"],"callId":"s"],
             ["type":"reasoning","content":"NEVER_OUT"],
             assistant,
             ["type":"message","role":"assistant","timestamp":time+90,"content":"结果。 token=NEVER_OUT"]]
        func save(_ records: [Row], to session: String, tail: String = "") throws {
            var data = Data()
            for record in records {
                data.append(try JSONSerialization.data(withJSONObject: record))
                data.append(10)
            }
            data.append(Data(tail.utf8))
            try data.write(to: folder.appendingPathComponent(session + ".jsonl"))
        }
        func scan(_ filter: String = "", _ since: Int64 = time) throws -> [Row] {
            try Trace.scan(question: question, since: since, session: filter, root: root)
        }
        // The database and transcripts remain inside this fixture directory.
        let id2 = UUID().uuidString, background = UUID().uuidString, deleted = UUID().uuidString
        let linked = UUID().uuidString
        do { _ = try scan(); fatalError("Missing session database accepted") } catch {}
        var db: OpaquePointer?
        precondition(sqlite3_open(root.appendingPathComponent("workbuddy.db").path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func sql(_ query: String) {
            precondition(sqlite3_exec(db, query, nil, nil, nil) == SQLITE_OK)
        }
        sql("""
            CREATE TABLE sessions(id TEXT PRIMARY KEY, deleted_at INTEGER, is_background_automation INTEGER,
              model TEXT, permission_mode TEXT, buddy_snapshot_id TEXT, buddy_binding_json TEXT);
            CREATE TABLE buddy_snapshots(snapshot_id TEXT PRIMARY KEY, application_id TEXT, config_json TEXT);
            INSERT INTO buddy_snapshots VALUES ('v1','shop','{"i18n":{"source":{"zh-CN":{"brand.title":"小店","home.modes.a.title":"经营分析"}}}}');
            INSERT INTO buddy_snapshots VALUES ('v2','other','{"i18n":{"source":{"zh-CN":{"brand.title":"NEVER_OUT","home.modes.a.title":"NEVER_OUT"}}}}');
            INSERT INTO sessions VALUES
              ('\(id)',NULL,NULL,'hy4.1-flash','fullAccess','v1','{"selection":{"modeId":"a"},"runtime":{"industryMode":{"applicationId":"shop"}}}'),
              ('\(id2.lowercased())',NULL,0,'auto',NULL,'v2','{"runtime":{"industryMode":{"applicationId":"shop","id":"a"}}}'),
              ('\(linked)',NULL,NULL,NULL,NULL,NULL,NULL),
              ('\(background)',NULL,1,NULL,NULL,NULL,NULL),
              ('\(deleted)',1,NULL,NULL,NULL,NULL,NULL);
            """)
        for excluded in [background,deleted,UUID().uuidString] {
            try save(base + [terminal], to:excluded)
            let ignored = try scan(excluded)
            precondition(ignored.isEmpty)
        }
        try save(base + [terminal,source,["type":"message","role":"assistant","content":"NEVER_OUT"]], to:id)
        let results = try scan()
        precondition(results.count == 1)
        let row = results[0]
        precondition(row["state"] as? String == "done" && row["totalMs"] as? Int64 == 100)
        precondition(row["firstMs"] as? Int64 == 20 && row["modelMs"] as? Int64 == 40)
        precondition(row["toolMs"] as? Int64 == 15 && row["waitMs"] == nil)
        precondition(row["skills"] as? [String] == ["test-skill"])
        precondition((row["events"] as? [Row])?.count == 4)
        let json = try JSONSerialization.data(withJSONObject: results)
        precondition(!String(decoding:json,as:UTF8.self).contains("NEVER_OUT"))
        precondition(row["answer"] as? String == "结果。 [凭据已隐藏]")
        precondition(row["mode"] as? String == "小店 · 经营分析" && row["modeID"] as? String == "a")
        precondition(row["applicationID"] as? String == "shop" && row["permissionMode"] as? String == "fullAccess")
        precondition(row["configuredModel"] as? String == "hy4.1-flash" && row["model"] == nil)
        try save([source,assistant], to:id2,tail:"{\"type\":")
        let both = try scan(), recent = try scan("",time+2), one = try scan(id2)
        precondition(both.count == 2 && recent.isEmpty && one.count == 1 && one[0]["state"] as? String == "running")
        precondition(one.first?["answer"] == nil && one.first?["mode"] == nil && one.first?["modeID"] as? String == "a")
        do { _ = try scan("../anything"); fatalError("Unsafe path") } catch {}
        try save([source, ["type":"function_call","name":"AskUserQuestion","callId":"q"]], to:id2)
        let waiting = try scan(id2)
        precondition(waiting.first?["state"] as? String == "waiting")
        try save([source,["type":"acp-terminal-state","stopReason":"cancelled"]], to:id2)
        let failed = try scan(id2)
        precondition(failed.first?["state"] as? String == "failed")
        try save([["type":"message","role":"user","timestamp":time+1,"content":"其他问题"],source,terminal], to:id2)
        let wrong = try scan(id2)
        precondition(wrong.isEmpty)
        let incomplete: Row = ["type":"acp-terminal-state","stopReason":"end_turn",
            "providerData":["turnStats":["modelRequests":[["startedAt":time,"elapsedMs":2],["startedAt":time+3]],
            "phases":[["name":"user_wait","startedAt":time+4,"durationMs":12],["name":"approval_wait","startedAt":time+6,"durationMs":12]]]]]
        try save([source,assistant,incomplete],to:id2)
        let partial = try scan(id2)
        precondition(partial.first?["modelMs"] == nil && partial.first?["waitMs"] as? Int64 == 14)
        try save([source,assistant,["type":"function_call","name":"Read","callId":"final"],terminal], to:id2)
        let noAnswer = try scan(id2)
        precondition(noAnswer.first?["state"] as? String == "failed" && noAnswer.first?["answer"] == nil)
        try save([source,["type":"message","role":"assistant","sessionId":id,"content":"NEVER_OUT"],terminal], to:id2)
        let mismatch = try scan(id2)
        precondition(mismatch.isEmpty)

        // Never infer a rate limit from the merchant's question, the final
        // answer, a product count or a shop permission error.
        let innocent: Row = ["type":"message","role":"assistant","content":"HTTP 429 不是 6000，出现请求过于频繁"]
        try save([source,innocent,terminal],to:id2)
        let normal = try scan(id2)[0]
        precondition(normal["rateLimited"] == nil && normal["state"] as? String == "done")
        for signal: Row in [["error":["statusCode":429,"retryAfter":12,"message":"NEVER_OUT"]],
                            ["errorCode":"6000","retryAfter":12],
                            ["finishReason":"rate_limit_exceeded","retryAfterMs":"12000"],
                            ["turnStats":["modelRequests":[["status":"failed","error":["code":429,"retry_after":"12"]]]]],
                            ["errorMessage":"HTTP 429 Too Many Requests","retry_after_ms":12000]] {
            try save([source,["type":"acp-terminal-state","stopReason":"error","providerData":signal]],to:id2)
            let limited = try scan(id2)[0]
            precondition(limited["state"] as? String == "failed" && limited["rateLimited"] as? Bool == true && limited["rateFailure"] as? Bool == true)
            precondition(limited["retryAfterMs"] as? Int64 == 12000)
            let dump = try JSONSerialization.data(withJSONObject:limited)
            precondition(!String(decoding:dump,as:UTF8.self).contains("NEVER_OUT"))
        }
        let retry: Row = ["type":"request-error","error":["code":"too_many_requests"]]
        try save([source,retry,assistant,terminal],to:id2)
        let recovered = try scan(id2)[0]
        precondition(recovered["state"] as? String == "done" && recovered["rateLimited"] as? Bool == true)
        print("Structured throttling, delay, recovered host request, false positives and redaction OK")

        let tools: [Row] = [
            ["type":"function_call","callId":"a","name":"DeferExecuteTool","arguments":
               #"{"toolName":"mcp__minishop-connector__CommApiCall","params":{"cgi_path":"/channels/ec/foo","req_data":"NEVER_OUT"}}"#],
            ["type":"function_call_result","callId":"a","status":"completed","output":
               ["type":"text","text":#"{"resp_data":"{\"errcode\":10001,\"errmsg\":\"NEVER_OUT\"}"}"#]],
            ["type":"function_call","callId":"b","name":"mcp__minishop-connector__GetApiList"],
            ["type":"function_call_result","callId":"b","status":"completed","output":["error_code":"40263"]],
            ["type":"function_call","callId":"c","name":"mcp__minishop-connector__CommApiCall"],
            ["type":"function_call_result","callId":"c","status":"completed","output":
               ["resp_data":["errcode":0,"list":[["errcode":9]]]]],
            ["type":"function_call","callId":"d","name":"Bash","arguments":["command":"NEVER_OUT"]],
            ["type":"function_call_result","callId":"d","status":"completed","output":["text":"NEVER_OUT"]],
            ["type":"function_call","callId":"e","name":"Skill","arguments":#"{"skill":"test-skill"}"#],
            ["type":"function_call_result","callId":"e","status":"failed"]
        ]
        let stats: Row = ["modelRequests":[["model":"hy4.1-flash","startedAt":time,"elapsedMs":60]],
                          "tools":["a","b","c","d","e"].map { ["toolCallId":$0,"status":"completed"] }]
        let final: Row = ["type":"message","role":"assistant","timestamp":time+90,
                          "content":"<think>NEVER_OUT</think>库存未变。","providerData":["model":"hy4.1-flash-free"]]
        try save([source,assistant] + tools + [final,["type":"turn-stats","providerData":["stats":stats]],
                 ["type":"acp-terminal-state","stopReason":"end_turn","timestamp":time+100]], to:id2)
        let observed = try scan(id2)[0]
        let events = observed["events"] as! [Row]
        precondition(observed["answer"] as? String == "库存未变。" && observed["state"] as? String == "done")
        precondition(observed["model"] as? String == "hy4.1-flash" && observed["responseModel"] as? String == "hy4.1-flash-free")
        precondition(observed["rateLimited"] == nil)
        precondition(observed["skills"] == nil && observed["connectors"] as? [String] == ["minishop-connector"])
        precondition(events.count == 6 && events.filter { $0["status"] as? String == "failed" }.count == 3)
        precondition(events.compactMap { $0["businessCode"] as? String } == ["10001","40263"])
        precondition(events.contains { ($0["name"] as? String)?.hasSuffix(" · /channels/ec/foo") == true })
        let serialized = try JSONSerialization.data(withJSONObject: observed)
        precondition(!String(decoding:serialized,as:UTF8.self).contains("NEVER_OUT"))

        precondition(observed["writeSuspected"] as? Bool == true)
        precondition(events.filter { $0["writeSuspected"] as? Bool == true }.count == 2)
        precondition(observed["groupVerified"] as? Bool == false && observed["groupID"] == nil)

        // Tool metadata calls do not execute changes. Unknown or unparseable
        // execution attempts remain suspicious even with no successful result.
        let lookup: Row = ["type":"function_call","callId":"get","name":"mcp__minishop-connector__GetApiInfo",
                           "arguments":["cgi_path":"/channels/ec/product/stock/update"]]
        for (path,suspect) in [("/channels/ec/compass/shop/transaction/analysis",false),
                               ("/channels/ec/product/stock/batchgetv2",false),
                               ("/channels/ec/product/stock/update",true),
                               ("/channels/ec/product/listing",true),
                               ("/channels/ec/aftersale/refundpricediff",true),
                               ("/channels/ec/logistics/ewaybill/biz/order/print",true),
                               ("/channels/ec/unknown/get",true)] {
            let call: Row = ["type":"function_call","callId":"call","name":"DeferExecuteTool",
                             "arguments":["toolName":"mcp__minishop-connector__CommApiCall",
                                          "params":["cgi_path":path,"req_data":"NEVER_OUT"]]]
            try save([source,lookup,call],to:id2)
            let active = try scan(id2)[0]
            precondition(active["state"] as? String == "running" && active["writeSuspected"] as? Bool == suspect)
            let execution = (active["events"] as! [Row]).filter { $0["writeSuspected"] as? Bool == true }
            precondition(execution.count == (suspect ? 1 : 0))
        }
        try save([source,["type":"function_call","callId":"a","name":"RequestPermission"]],to:id2)
        let needsPermission = try scan(id2)[0]
        precondition(needsPermission["state"] as? String == "waiting")
        try save([source,["type":"acp-terminal-state","stopReason":"approval_required"]],to:id2)
        let needsApproval = try scan(id2)[0]
        precondition(needsApproval["state"] as? String == "waiting")

        let groupID = UUID().uuidString.lowercased(), groupName = "BB-分组 · 001"
        func expectGroupError(_ name: String) {
            do { _ = try Trace.groupID(named:name,root:root); fatalError("Unsafe group was accepted") } catch {}
        }
        expectGroupError(groupName) // pre-group schema
        sql("""
            ALTER TABLE sessions ADD COLUMN user_id TEXT;
            ALTER TABLE sessions ADD COLUMN space_id TEXT;
            CREATE TABLE spaces(id TEXT PRIMARY KEY, name TEXT, user_id TEXT, status TEXT, deleted_at INTEGER,
              primary_folder_path TEXT, primary_library_node_id TEXT, create_folder_path TEXT);
            CREATE TABLE space_folders(space_id TEXT, path TEXT);
            CREATE TABLE space_library_folders(space_id TEXT, node_id TEXT);
            UPDATE sessions SET user_id='NEVER_OUT',space_id='\(groupID)' WHERE id='\(id)';
            INSERT INTO spaces VALUES ('\(groupID)','\(groupName)','NEVER_OUT','active',-1,NULL,NULL,'NEVER_OUT');
            """)
        let absent = try Trace.groupID(named:"other",root:root)
        let resolved = try Trace.groupID(named:groupName,root:root)
        precondition(absent == nil && resolved == groupID)
        expectGroupError("")
        expectGroupError("BB-\n无效")
        expectGroupError("token=NEVER_OUT")
        let grouped = try scan(id)[0]
        precondition(grouped["groupVerified"] as? Bool == true && grouped["groupID"] as? String == groupID)
        precondition(grouped["groupName"] as? String == groupName && grouped["writeSuspected"] as? Bool == false)
        let groupedJSON = try JSONSerialization.data(withJSONObject:grouped)
        precondition(!String(decoding:groupedJSON,as:UTF8.self).contains("NEVER_OUT"))
        let ungrouped = try scan(id2)[0]
        precondition(ungrouped["groupVerified"] as? Bool == false && ungrouped["groupID"] == nil)
        func expectUnverified(_ mutation: String, invalidGroup: Bool = true) throws {
            // The reader opens a separate read-only connection, so each
            // fixture mutation must be committed before the scan.
            sql("""
                DELETE FROM space_folders;
                DELETE FROM space_library_folders;
                DELETE FROM spaces WHERE id != '\(groupID)';
                UPDATE sessions SET user_id='NEVER_OUT' WHERE id='\(id)';
                UPDATE spaces SET status='active',deleted_at=-1,user_id='NEVER_OUT',
                                  primary_folder_path=NULL,primary_library_node_id=NULL;
                \(mutation);
                """)
            if invalidGroup { expectGroupError(groupName) }
            let row = try scan(id)[0]
            precondition(row["groupVerified"] as? Bool == false && row["groupID"] == nil && row["groupName"] == nil)
        }
        try expectUnverified("UPDATE sessions SET user_id='other'",invalidGroup:false)
        try expectUnverified("UPDATE spaces SET user_id=NULL")
        try expectUnverified("UPDATE spaces SET deleted_at=42")
        try expectUnverified("UPDATE spaces SET status='archived'")
        try expectUnverified("UPDATE spaces SET primary_folder_path='/file'")
        try expectUnverified("UPDATE spaces SET primary_library_node_id='id'")
        try expectUnverified("INSERT INTO space_folders VALUES('\(groupID)','/file')")
        try expectUnverified("INSERT INTO space_library_folders VALUES('\(groupID)','id')")
        try expectUnverified("INSERT INTO spaces VALUES ('\(UUID().uuidString)','\(groupName)','other','active',-1,NULL,NULL,NULL)")

        try fm.createSymbolicLink(at:folder.appendingPathComponent(linked+".jsonl"),
                                  withDestinationURL:folder.appendingPathComponent(id+".jsonl"))
        let ignored = try scan(linked)
        precondition(ignored.isEmpty)
        sql("ALTER TABLE sessions RENAME COLUMN is_background_automation TO incompatible")
        do { _ = try scan(); fatalError("Incompatible database accepted") } catch {}
        print("Trace fixture checks passed: ordinary sessions, snapshot and group binding, rejected unsafe groups, write attempts, duplicates, final answers, redaction, events, business failures, timing, waiting and cancellation.")

        // Optional local check. Neither the prompt nor the answer is printed.
        if CommandLine.arguments.count == 4 {
            let args = CommandLine.arguments
            let actual = try Trace.scan(question:args[1],since:Int64(args[2])!,session:args[3])
            guard actual.count == 1 else { fatalError("Expected exactly one match") }
            let result = actual[0]
            for key in ["state","totalMs","firstMs","modelMs","toolMs","mode","model","responseModel","configuredModel","permissionMode","skills","connectors","groupVerified","writeSuspected"] {
                print(key, result[key] ?? "unavailable")
            }
            if let name = result["groupName"] as? String, let id = result["groupID"] as? String {
                let resolved = try Trace.groupID(named:name)
                precondition(resolved == id)
                print("group ID verified against name")
            }
            let events = result["events"] as? [Row] ?? []
            print("answer length",(result["answer"] as? String)?.count ?? 0,
                  "events",events.count,"model calls",events.filter { $0["kind"] as? String == "model" }.count,
                  "tool calls",events.filter { $0["kind"] as? String == "tool" }.count,
                  "business failures",events.filter { $0["businessCode"] != nil && $0["status"] as? String == "failed" }.count,
                  "paths",events.filter { ($0["name"] as? String)?.contains(" · /") == true }.count)
        }
    }
}
