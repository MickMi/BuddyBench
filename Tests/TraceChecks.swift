import Foundation
import SQLite3

@main struct TraceChecks {
    typealias Row = Trace.Row

    // Lock the first three readers behind a barrier. A fourth may only
    // enter after a slot is released. The remaining reads must run once.
    private static func readerCapacity() {
        final class Counter {
            let lock=NSLock()
            var live=0, maximum=0, completed=[Int]()
            func enter() {
                lock.lock(); defer {lock.unlock()}
                live+=1
                maximum=max(live,maximum)
            }
            func leave(_ n:Int) {
                lock.lock(); defer {lock.unlock()}
                live-=1
                completed.append(n)
            }
        }
        let readers=Trace.Readers(), counter=Counter(), done=DispatchGroup()
        let started=DispatchSemaphore(value:0), gate=DispatchSemaphore(value:0)
        for i in 0..<100 {
            done.enter()
            readers.submit(firstReceipt:i%5==0) {
                counter.enter()
                started.signal()
                precondition(gate.wait(timeout:.now()+12) == .success)
                counter.leave(i)
                done.leave()
            }
        }
        for _ in 0..<3 {precondition(started.wait(timeout:.now()+5) == .success)}
        precondition(started.wait(timeout:.now()+0.1) == .timedOut)
        for _ in 0..<100 {gate.signal()}
        precondition(done.wait(timeout:.now()+12) == .success)
        precondition(counter.live==0 && counter.maximum==3 && counter.completed.sorted()==Array(0..<100))
        print("Concurrent receipt reads: 100 isolated jobs, peak 3, no duplicate completions")
    }

    private static func nestedCalls(_ root:URL,_ folder:URL,_ session:String,_ question:String,_ time:Int64,
                                    _ source:Row,_ assistant:Row,_ request:(String,Int64)->Row,
                                    _ receipt:(String,Int,Int64)->Row) throws {
        let fm=FileManager.default
        let sub=folder.appendingPathComponent(session).appendingPathComponent("subagents")
        try fm.createDirectory(at:sub,withIntermediateDirectories:true)
        let store="agent-"+UUID().uuidString
        let child=sub.appendingPathComponent(store+".jsonl")
        let parent=folder.appendingPathComponent(session+".jsonl")
        let sid=UUID().uuidString
        let cache=Trace.LiveRows()
        func write(_ rows:[Row],_ file:URL) throws {
            var bytes=Data()
            for row in rows {bytes.append(try JSONSerialization.data(withJSONObject:row));bytes.append(10)}
            try bytes.write(to:file,options:.atomic)
        }
        func read() throws -> Row {
            try Trace.scan(question:question,since:time,session:session,root:root,live:cache)[0]
        }
        func subevents(_ r:Row) -> [Row] {
            (r["events"] as! [Row]).filter{$0["parentCallID"] != nil}
        }
        let provider:Row=["conversationRequestId":"parent"]
        var first=source;first["providerData"]=provider
        let delegation:Row=["type":"function_call","name":"Agent","timestamp":time+4,
                            "callId":"delegate","providerData":provider,
                            "arguments":["prompt":"NEVER_OUT","subagent_type":"analyst"]]
        let initial=[first,delegation,request("direct",5),receipt("direct",0,8)]
        let terminal:Row=["type":"acp-terminal-state","timestamp":time+100,"stopReason":"end_turn",
                          "providerData":["turnStats":["startedAt":time,"tools":[["toolCallId":"child-call","status":"completed"]]]]]
        let meta:Row=["conversationRequestId":"sub","rootRequestId":"parent","agent":"analyst"]
        let hdr:Row=["type":"message","role":"user","sessionId":sid,"providerData":meta,
                     "content":"NEVER_OUT","timestamp":time+3]
        let stamp:Row=["type":"session-meta","storeId":store,"sessionId":sid]
        func bound(_ raw:Row) -> Row {
            var r=raw;r["sessionId"]=sid
            r["providerData"]=["conversationRequestId":"sub","isSubAgent":true] as Row
            return r
        }
        let begin=bound(request("child-call",7)),ok=bound(receipt("child-call",0,10))
        let error=bound(request("child-error",9)),fail=bound(receipt("child-error",10001,12))
        try write(initial,parent)
        try write([hdr,stamp,begin],child)
        let pending=try read()
        precondition(pending["hasSubtasks"] as? Bool==true && subevents(pending).count==1)
        precondition((subevents(pending)[0]["api"] as? Row)?["status"] as? String=="unknown")
        let wrongID=bound(request("other",18)).merging(["sessionId":"unrelated"]){_,n in n}
        let logs=[hdr,stamp,begin,ok,ok,error,fail,wrongID,bound(request("direct",12)),bound(request("unknown",13)),
                  ["type":"message","role":"assistant","content":"NEVER_OUT"],hdr,bound(request("stop",16))]
        try write(logs,child)
        let updated=try read()
        precondition(cache.reused==0 && subevents(updated).count==3)
        try write(initial+[assistant,terminal],parent)
        let final=try read()
        let parentID=(final["events"] as! [Row]).first{$0["name"] as? String=="Agent"}!["id"] as! String
        let entries=subevents(final)
        precondition(entries.count==3 && entries.allSatisfy{$0["parentCallID"] as? String==parentID})
        precondition(entries.compactMap{($0["api"] as? Row)?["status"] as? String}==["success","failed","unknown"])
        precondition((final["events"] as! [Row]).filter{$0["api"] != nil}.count==4)
        precondition((final["coverage"] as? [String:Bool])?["api"]==false)
        let encoded=String(decoding:try JSONSerialization.data(withJSONObject:final),as:UTF8.self)
        precondition(final["answer"] as? String=="已核对。" && !encoded.contains("NEVER_OUT") && !encoded.contains(sid))
        for change:Row in [["rootRequestId":"wrong"],["agent":"wrong"],["conversationRequestId":"parent"]] {
            var altered=hdr;altered["providerData"]=meta.merging(change){_,new in new}
            try write([altered,stamp,begin,ok],child)
            let skipped=try read();precondition(subevents(skipped).isEmpty)
        }
        var changed=hdr;changed["content"]="other"
        var bad=stamp;bad["storeId"]="agent-"+UUID().uuidString
        for invalid in [[hdr,bad,begin],[changed,stamp,begin],[hdr,stamp,bound(request("late",108))]] {
            try write(invalid,child)
            let skipped=try read();precondition(subevents(skipped).isEmpty)
        }
        let moved=sub.appendingPathComponent("unrelated")
        try write(logs,child)
        try fm.moveItem(at:child,to:moved)
        try fm.createSymbolicLink(at:child,withDestinationURL:moved)
        let linked=try read();precondition(subevents(linked).isEmpty)
        print("Child tool provenance, duplicates, conflict isolation, append while live, coverage, symlinks and privacy OK")
    }

    static func main() throws {
        readerCapacity()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("projects/unit")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let snapshot=root.appendingPathComponent("buddy-snapshots/bs_fixture/skills")
        let target=snapshot.appendingPathComponent("mode--local/demo-skill")
        let mapped=snapshot.appendingPathComponent(".capabilities/local")
        try fm.createDirectory(at:target,withIntermediateDirectories:true)
        try fm.createDirectory(at:mapped,withIntermediateDirectories:true)
        try fm.createSymbolicLink(at:mapped.appendingPathComponent("skills"),withDestinationURL:target.deletingLastPathComponent())
        try "---\nname: demo-skill\nversion: 0.4.1\n---\n测试技能正文\n".write(to:target.appendingPathComponent("SKILL.md"),atomically:true,encoding:.utf8)
        let skillBody="Base directory for this skill: "+mapped.appendingPathComponent("skills/demo-skill").path+"\n测试技能正文"
        precondition(Trace.loadedVersion(skillBody,skill:"demo-skill",root:root,snapshot:"bs_fixture")=="0.4.1")
        precondition(Trace.loadedVersion(skillBody+"已更新",skill:"demo-skill",root:root,snapshot:"bs_fixture")==nil)
        precondition(Trace.loadedVersion(skillBody,skill:"wrong-skill",root:root,snapshot:"bs_fixture")==nil)
        precondition(Trace.loadedVersion("Base directory for this skill: /tmp/demo-skill\n测试技能正文",skill:"demo-skill",root:root,snapshot:"bs_fixture")==nil)
        precondition(Trace.loadedVersion(skillBody,skill:"demo-skill",root:root,snapshot:"bs_another")==nil)
        let other=root.appendingPathComponent("outside/demo-skill")
        try fm.createDirectory(at:other,withIntermediateDirectories:true)
        try fm.copyItem(at:target.appendingPathComponent("SKILL.md"),to:other.appendingPathComponent("SKILL.md"))
        let unsafe=snapshot.appendingPathComponent(".capabilities/unsafe")
        try fm.createDirectory(at:unsafe,withIntermediateDirectories:true)
        try fm.createSymbolicLink(at:unsafe.appendingPathComponent("skills"),withDestinationURL:other.deletingLastPathComponent())
        precondition(Trace.loadedVersion(skillBody.replacingOccurrences(of:"/local/",with:"/unsafe/"),skill:"demo-skill",root:root,snapshot:"bs_fixture")==nil)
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
              ('\(id)',NULL,NULL,'hy4.1-flash','fullAccess','v1','{"selection":{"modeId":"a"},"runtime":{"industryMode":{"applicationId":"shop"},"availableSkills":["available-only"]}}'),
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
        let free = try Trace.scan(question: question, since: time, session: "", root: root, excluding:[id.uppercased()])
        let unavailable = try Trace.scan(question: question, since: time, session: "", root: root, excluding:[id,id2])
        precondition(free.count == 1 && (free.first?["session"] as? String)?.lowercased() == id2.lowercased() && unavailable.isEmpty)
        precondition(both.count == 2 && recent.isEmpty && one.count == 1 && one[0]["state"] as? String == "running")
        precondition(one.first?["answer"] == nil && one.first?["mode"] == nil && one.first?["modeID"] as? String == "a")
        do {
            // The same file can have an updated database binding. Only the parsed
            // row is reused, and an on-disk change must be reflected immediately.
            var tick:TimeInterval=0
            let cache=Trace.LiveRows {tick}
            func poll(_ text:String=question, _ sid:String=id2, _ from:Int64=time) throws -> [Row] {
                try Trace.scan(question:text,since:from,session:sid,root:root,live:cache)
            }
            let initial=try poll(), repeated=try poll()
            precondition(initial.count==1 && repeated.count==1 && cache.reused==1)
            sql("UPDATE sessions SET permission_mode='review' WHERE id='\(id2.lowercased())'")
            let rebound=try poll()
            precondition(rebound.first?["permissionMode"] as? String=="review" && cache.reused==2)
            sql("UPDATE sessions SET deleted_at=1 WHERE id='\(id2.lowercased())'")
            let noSession=try poll()
            precondition(noSession.isEmpty)
            sql("UPDATE sessions SET deleted_at=NULL,permission_mode=NULL WHERE id='\(id2.lowercased())'")
            tick=6
            let refresh=try poll()
            precondition(refresh.count==1 && cache.reused==2)
            let wrongQuestion=try poll("不同题目"),wrongSince=try poll(question,id2,time+2)
            precondition(wrongQuestion.isEmpty && wrongSince.isEmpty && cache.reused==2)
            let pinnedAgain=try poll(),allAgain=try poll(question,"")
            precondition(pinnedAgain.count==1 && allAgain.count==2 && cache.reused==2)
            try save([source,["type":"function_call","name":"AskUserQuestion","callId":"q"]],to:id2)
            let review=try poll()
            precondition(review.first?["state"] as? String=="waiting" && cache.reused==2)
            try save([source,assistant],to:id2)
            let back=try poll()
            try save([source,assistant,terminal],to:id2)
            let closed=try poll(),again=try poll()
            precondition(back.first?["state"] as? String=="running" && closed.first?["state"] as? String=="done" &&
                         again.first?["state"] as? String=="done" && cache.reused==2)
            print("Live reads refresh on file, time, question, database change and final state. First receipts always parsed.")
        }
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

        // Automatic compaction has two role=user entries, neither a new
        // merchant turn. Keep both tool histories and omit all summary text.
        let questionMeta:Row=["startsNewUserRequest":true,"conversationRequestId":"original"]
        let bound=source.merging(["providerData":questionMeta]){_,v in v}
        let compactMeta:Row=["isCompactInternal":true,"isSummary":true,"isCompacted":true,
                             "conversationRequestId":"original","rootRequestId":"original"]
        let continueMeta:Row=["isCompactInternal":true,"isCompactContinue":true,"conversationRequestId":"original"]
        let compact:Row=["type":"message","role":"user","id":"S","timestamp":time+18,
                         "content":"NEVER_OUT","providerData":compactMeta]
        let resume:Row=["type":"message","role":"user","timestamp":time+19,"logicalParentId":"S",
                        "content":"NEVER_OUT","providerData":continueMeta]
        let before:Row=["type":"function_call","name":"Read","callId":"before","timestamp":time+8]
        let after:Row=["type":"function_call","name":"Read","callId":"after","timestamp":time+24]
        let stop:Row=["type":"acp-terminal-state","timestamp":time+100,"stopReason":"end_turn"]
        try save([bound,before,compact,resume,after,assistant,stop],to:id2)
        let continued=try scan(id2)[0]
        let kept=continued["events"] as! [Row]
        precondition(continued["state"] as? String=="done" && continued["totalMs"] as? Int64==99)
        precondition(kept.filter{$0["kind"]as? String=="tool"}.count==2)
        precondition(kept.filter{$0["kind"]as? String=="context" && $0["offsetMs"]as? Int64==18 && $0["ms"]==nil}.count==1)
        let compactJSON=try JSONSerialization.data(withJSONObject:continued)
        precondition(!String(decoding:compactJSON,as:UTF8.self).contains("NEVER_OUT"))
        try save([bound,assistant,compact,resume,stop],to:id2)
        let unfinished=try scan(id2)[0]
        precondition(unfinished["answer"]==nil && unfinished["state"]as? String=="failed")
        for alteration:Row in [["conversationRequestId":"another"],["rootRequestId":"other"],
                               ["startsNewUserRequest":true],["isCompactInternal":false],["isCompacted":false]] {
            var changed=compact
            changed["providerData"]=compactMeta.merging(alteration){_,v in v}
            try save([bound,changed,resume,assistant,stop],to:id2)
            let held=try scan(id2)
            precondition(held.first?["state"]as? String=="waiting")
        }
        var cross=resume
        cross["logicalParentId"]="wrong"
        for records in [[bound,compact,cross],[bound,resume],[source,compact,resume],
                        [bound,compact,resume,source],[bound,compact,resume,resume]] {
            try save(records+[assistant,stop],to:id2)
            let held=try scan(id2)
            precondition(held.first?["state"]as? String=="waiting")
        }
        print("Same-turn compaction, complete tool history, no leaked summaries and real follow-up protection OK")

        // Never infer a rate limit from the merchant's question, the final
        // answer, a product count or a shop permission error.
        let innocent: Row = ["type":"message","role":"assistant","content":"HTTP 429 不是 6000，出现请求过于频繁"]
        try save([source,innocent,terminal],to:id2)
        let normal = try scan(id2)[0]
        precondition(normal["rateLimited"] == nil && normal["state"] as? String == "done")
        for signal: Row in [["error":["statusCode":429,"retryAfter":12,"message":"token=NEVER_OUT"]],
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
               ["type":"text","text":#"{"resp_data":"{\"errcode\":10001,\"errmsg\":\"日期无效，token=NEVER_OUT\"}"}"#]],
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
        precondition(events.count == 6 && events.filter { $0["status"] as? String == "failed" }.count == 1)
        let business = events.compactMap { $0["api"] as? Row }
        precondition(business.count == 2 && business.compactMap { $0["code"] as? String } == ["10001","0"])
        precondition(business[0]["status"] as? String == "failed" && business[1]["status"] as? String == "success")
        precondition(events.contains { $0["errorCode"] as? String == "40263" && $0["api"] == nil })
        precondition(events.first { $0["kind"] as? String == "model" }?["status"] as? String == "unknown")
        precondition(events.contains { ($0["name"] as? String)?.hasSuffix(" · /channels/ec/foo") == true })
        let serialized = try JSONSerialization.data(withJSONObject: observed)
        precondition(!String(decoding:serialized,as:UTF8.self).contains("NEVER_OUT"))

        precondition(observed["writeSuspected"] as? Bool == true)
        precondition(events.filter { $0["writeSuspected"] as? Bool == true }.count == 2)
        precondition(observed["groupVerified"] as? Bool == false && observed["groupID"] == nil)

        sql("INSERT INTO buddy_snapshots VALUES ('bs_fixture','shop','{}'); UPDATE sessions SET buddy_snapshot_id='bs_fixture' WHERE id='\(id2.lowercased())'")
        // Only confirm actual versions from successfully returned content.
        let loadSkill:Row = ["type":"function_call","name":"Skill","timestamp":time+2,"callId":"load",
                             "arguments":["skill":"demo-skill","version":"0.5.2"]]
        for (body,status,verified) in [(skillBody,"completed",true),(skillBody+" other","completed",false),(skillBody,"failed",false)] {
            let reply:Row = ["type":"function_call_result","name":"Skill","callId":"load","timestamp":time+3,
                             "status":status,"output":["text":body]]
            try save([source,loadSkill,reply],to:id2)
            let row = try scan(id2)[0]
            let skillEvent = (row["events"] as! [Row]).first { $0["skill"] as? String == "demo-skill" }!
            precondition(skillEvent["requestedVersion"] as? String == "0.5.2")
            precondition(skillEvent["version"] as? String == (verified ? "0.4.1":nil))
            precondition((skillEvent["versionSource"] != nil) == verified)
            let encoded = try JSONSerialization.data(withJSONObject:row)
            precondition(!String(decoding:encoded,as:UTF8.self).contains("buddy-snapshots"))
        }

        sql("UPDATE sessions SET buddy_snapshot_id='v2' WHERE id='\(id2.lowercased())'")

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

        // One business request, one failure, a distinct retry and a late receipt.
        let apiPath="/channels/ec/compass/shop/product/analysis"
        func request(_ key:String,_ start:Int64) -> Row {
            ["type":"function_call","callId":key,"timestamp":time+start,
             "name":"DeferExecuteTool","arguments":["toolName":"mcp__shop__CommApiCall",
                "params":["cgi_path":apiPath,"appid":"NEVER_OUT","req_data":#"{"sort_by":"pay_num","limit":3,"api_key":"NEVER_OUT"}"#]]]
        }
        func receipt(_ key:String,_ code:Int,_ end:Int64) -> Row {
            ["type":"function_call_result","callId":key,"timestamp":time+end,"status":"completed","output":
                ["resp_data":["errcode":code,"errmsg":"参数有误 token=NEVER_OUT",
                             "product_list":[["product_name":"杯子","pay_num":38,"receiver":"NEVER_OUT"]]]]]
        }
        try nestedCalls(root,folder,id2,question,time,source,assistant,request,receipt)
        let measured: Row = ["type":"acp-terminal-state","stopReason":"end_turn","timestamp":time+100,"providerData":["turnStats":[
            "startedAt":time,"tools":[["toolCallId":"r1","startedAt":time+2,"durationMs":10,"status":"completed"],
                           ["toolCallId":"r2","startedAt":time+7,"durationMs":10,"status":"completed"]],
            "modelRequests":[["startedAt":time+20,"modelRequestId":"m","elapsedMs":7,"ttftMs":3,"inputTokens":50,"outputTokens":7]]]]]
        let late: [Row] = [source,request("r1",5),request("r1",5),receipt("r1",10001,3),request("r2",7),assistant,measured]
        try save(late,to:id2)
        let pending = try scan(id2)[0]
        let initial = (pending["events"] as! [Row]).compactMap { $0["api"] as? Row }
        precondition(initial.count==2 && initial[0]["status"] as? String=="failed" && initial[1]["status"] as? String=="unknown")
        precondition(pending["toolMs"] as? Int64 == 15 && (pending["coverage"] as! [String:Bool])["api"] == true)
        try save(late+[receipt("r2",0,18),receipt("r2",0,18),source,receipt("r1",0,30)],to:id2)
        let supplemented = try scan(id2)[0]
        let records = supplemented["events"] as! [Row]
        let apis = records.compactMap { $0["api"] as? Row }
        precondition(apis.count==2 && apis[0]["status"] as? String=="failed" && apis[1]["status"] as? String=="success")
        precondition(apis[1]["count"] as? Int == 1 && apis[1]["sort"] as? String == "pay_num")
        precondition((apis[1]["response"] as? String)?.contains("38")==true && records.last?["ttftMs"] as? Int64 == 3)
        precondition(records.last?["inputTokens"] as? Int64 == 50 && records.last?["outputTokens"] as? Int64 == 7)
        let sanitized=String(decoding:try JSONSerialization.data(withJSONObject:supplemented),as:UTF8.self)
        precondition(!sanitized.contains("NEVER_OUT"))
        func classify(_ data:Row,_ path:String?=nil) -> String {
            Evidence.receipt(["resp_data":data],path:path)["status"] as! String
        }
        precondition(classify(["errcode":0,"error_code":10001])=="unknown")
        precondition(classify(["isError":true])=="unknown" && classify(["httpStatus":200])=="unknown")
        precondition(classify(["success":false])=="failed" && classify(["errcode":true])=="unknown")
        precondition(classify(["store_list":[["appid":"store"]]],"/channels/ec/mcp/getstorelist")=="success")
        precondition(classify(["store_list":[]],"/channels/ec/mcp/getstorelist")=="unknown")
        precondition(classify(["retcode":"0"],"/channels/ec/mcp/sellerknowledgesearch")=="success" && classify(["retcode":"0"])=="unknown")
        // A receipt must point to its own regular file in the current
        // session, identify the connector and agree on time and length.
        let outputDir=folder.appendingPathComponent(id2).appendingPathComponent("tool-results")
        try fm.createDirectory(at:outputDir,withIntermediateDirectories:true)
        let savedFile=outputDir.appendingPathComponent("mcp-minishop-connector-CommApiCall-1798300000123-00ffaa.txt")
        let bigBody=#"{"resp_data":{"errcode":0,"data_status":{"checked":true,"yesterday_ready":false,"errcode":20024001,"errmsg":"yesterday data not ready"},"private":"NEVER_OUT","label":"测试📦"}}"#
        try bigBody.write(to:savedFile,atomically:true,encoding:.utf8)
        func reference(_ url:URL)->String {
            "Error: result (\(bigBody.utf16.count) characters) exceeds maximum allowed tokens. Output has been saved to \(url.path).\nFormat: Plain text\nRead parts of the file."
        }
        func readBack(_ msg:String,session:String=id2,from:Int64=1798300000000) -> Row? {
            Trace.savedResult(msg,project:folder,session:session,start:from,end:1798300000500)
        }
        let pointer=reference(savedFile)
        let savedObject=readBack(pointer)!
        let loaded=Evidence.receipt(savedObject,path:apiPath)
        precondition(loaded["code"] as? String=="0" && loaded["status"] as? String=="success")
        precondition(loaded["dataCode"] as? String=="20024001" && loaded["yesterdayReady"] as? Bool==false)
        precondition(loaded["dataChecked"] as? Bool==true && loaded["dataMessage"] as? String=="yesterday data not ready")
        precondition(readBack(pointer,session:id)==nil && readBack(pointer,from:1798300000124)==nil)
        precondition(readBack(pointer.replacingOccurrences(of:"\(bigBody.utf16.count) characters",with:"1 characters"))==nil)
        precondition(readBack(pointer.replacingOccurrences(of:"tool-results/",with:"tool-results/../tool-results/"))==nil)
        let aliasFile=outputDir.appendingPathComponent("mcp-minishop-connector-CommApiCall-1798300000123-111aaa.txt")
        try fm.createSymbolicLink(at:aliasFile,withDestinationURL:savedFile)
        precondition(readBack(reference(aliasFile))==nil)
        let wrappedStart:Row=["type":"function_call","name":"DeferExecuteTool","callId":"big","timestamp":1798300000000 as Int64,
                              "arguments":["toolName":"mcp__minishop-connector__CommApiCall","params":["cgi_path":apiPath]]]
        let wrappedEnd:Row=["type":"function_call_result","name":"DeferExecuteTool","status":"completed","callId":"big",
                            "timestamp":1798300000500 as Int64,"output":["type":"text","text":pointer]]
        try save([source,wrappedStart,wrappedEnd],to:id2)
        let readResult=try scan(id2)[0]
        let largeEvents=(readResult["events"] as! [Row]).compactMap{$0["api"] as? Row}
        precondition(largeEvents.count==1 && largeEvents[0]["receiptSource"] != nil && largeEvents[0]["dataCode"] as? String=="20024001")
        let rendered=String(decoding:try JSONSerialization.data(withJSONObject:readResult),as:UTF8.self)
        precondition(!rendered.contains("NEVER_OUT") && !rendered.contains("tool-results"))
        let shell:Row=["type":"function_call","name":"Bash","callId":"shell","timestamp":time+1,
                       "arguments":["command":"tools/call … CommApiCall … NEVER_OUT"]]
        try save([source,shell],to:id2)
        let scriptResult=try scan(id2)[0]
        let scriptEvents=scriptResult["events"] as! [Row]
        precondition(scriptResult["gap"] != nil && scriptEvents.first?["indirectAPI"] as? Bool==true && scriptEvents.first?["api"]==nil)
        let toolRead:Row=["type":"function_call","name":"Bash","callId":"r","timestamp":time+1,
                          "arguments":["command":"read tool-results/mcp-minishop-connector-CommApiCall.txt"]]
        try save([source,toolRead],to:id2)
        let localRead=try scan(id2)[0]
        precondition(localRead["gap"]==nil)
        print("Bound oversized receipt, nested availability, directory traversal, file aliases and indirect call coverage OK")

        let wrapped = Evidence.receipt(["success":true,"resp_data":["errcode":10001]],path:apiPath)
        precondition(wrapped["status"] as? String == "failed")
        let connectorOnly = Evidence.receipt(["isError":true,"error_code":10001],path:apiPath)
        precondition(connectorOnly["status"] as? String == "unknown")
        let catalog = Evidence.receipt(["resp_data":["errcode":0,"product_list":[
            ["product_id":"NEVER_OUT","data":["pay_gmv":"5800","pay_product_cnt":"9","private":"NEVER_OUT"]]
        ]]],path:apiPath)
        let sample = catalog["response"] as! String
        precondition(sample.contains("pay_gmv=5800") && sample.contains("pay_product_cnt=9") && !sample.contains("NEVER_OUT"))
        let stock = Evidence.receipt(["resp_data":["errcode":0,"data":["spu_stock_list":[
            ["product_id":"NEVER_OUT","sku_stock":[["sku_id":"NEVER_OUT","normal_stock_num":48,"total_stock_num":67]]]
        ]]]],path:"/channels/ec/product/stock/batchget")
        precondition((stock["response"] as? String)?.contains("total_stock_num=67")==true && stock["count"] as? Int==1)
        let done: Row = ["type":"acp-terminal-state","stopReason":"end_turn","timestamp":time+60]
        var unidentified = request("r",1)
        unidentified["callId"] = nil
        try save([source,unidentified,unidentified,receipt("r",0,16),assistant,done],to:id2)
        let ambiguous = try scan(id2)[0]
        let anonymous = (ambiguous["events"] as! [Row]).compactMap { $0["api"] as? Row }
        precondition(anonymous.count==2 && anonymous.allSatisfy { $0["status"] as? String=="unknown" })
        precondition(ambiguous["unkeyed"] as? Int == 2 && ambiguous["unpaired"] as? Int == 1)
        try save([source,request("r1",1),receipt("r1",0,11),receipt("r1",10001,13),assistant,done],to:id2)
        let conflicted = try scan(id2)[0]["events"] as! [Row]
        let conflict = conflicted[0]["api"] as! Row
        precondition(conflicted.count==1 && conflict["status"] as? String == "unknown" && conflict["codes"] as? [String] == ["0","10001"])
        var skillRequest=request("sku",4)
        skillRequest["skillExecutionId"]="s1"
        let skillStart: Row=["type":"skill_execution","skill":"catalog","executionId":"s1","status":"running","timestamp":time+1]
        let skillEnd: Row=["type":"skill_execution","skill":"catalog","executionId":"s1","status":"completed","timestamp":time+30]
        try save([source,skillStart,skillRequest,receipt("sku",0,15),skillEnd,assistant,done],to:id2)
        let skill = try scan(id2)[0]["events"] as! [Row]
        precondition(skill.count==2 && skill[0]["kind"] as? String=="skill" && skill[0]["ms"] as? Int64 == 29)
        precondition(skill[1]["sourceSkill"] as? String=="catalog")
        print("Call pairing, missing IDs, linked skill execution, nested returns, supplemental and conflicting receipts, aliases, timing, tokens and business contracts OK")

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
        // A title alone, a generated title and two simultaneous creations
        // cannot authorize a result or identify a distinct original turn.
        sql("""
            ALTER TABLE sessions ADD COLUMN created_at INTEGER;
            ALTER TABLE sessions ADD COLUMN status TEXT;
            ALTER TABLE sessions ADD COLUMN title TEXT;
            UPDATE sessions SET created_at=\(time),status='active',title='\(question)' WHERE id='\(id)';
            """)
        func allocation(_ text:String,_ submitted:Int64,_ key:String) throws -> Row? {
            try Trace.allocation(question:text,submitted:submitted,group:key,root:root)
        }
        let good=try allocation(question,time,groupID),differentPrompt=try allocation(question+"。",time,groupID)
        let stale=try allocation(question,time+1,groupID),different=try allocation(question,time,UUID().uuidString)
        precondition(good?["session"] as? String==id && good?["groupVerified"] as? Bool==true &&
                     good?["startedAt"]==nil && good?["state"]==nil && good?["answer"]==nil && good?["events"]==nil)
        precondition(differentPrompt==nil && stale==nil && different==nil)
        sql("UPDATE sessions SET created_at=\(time),space_id='\(groupID)',title='其他',status='working' WHERE id='\(id2.lowercased())'")
        let ambiguousCreation=try allocation(question,time,groupID)
        precondition(ambiguousCreation==nil)
        sql("UPDATE sessions SET created_at=NULL,space_id=NULL,status=NULL WHERE id='\(id2.lowercased())'")
        let grouped = try scan(id)[0]
        precondition(grouped["groupVerified"] as? Bool == true && grouped["groupID"] as? String == groupID)
        precondition(grouped["groupName"] as? String == groupName && grouped["writeSuspected"] as? Bool == false)
        precondition(grouped["availableSkills"] as? [String] == ["available-only"])
        precondition(!(grouped["skills"] as? [String] ?? []).contains("available-only"))
        let docs = Evidence.catalog(["api_list":[["cgi_path":apiPath,"example":"NEVER_OUT"]]])
        precondition(docs?.contains(apiPath) == true && docs?.contains("NEVER_OUT") == false)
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
                  "business failures",events.filter { ($0["api"] as? Row)?["status"] as? String == "failed" }.count,
                  "paths",events.filter { ($0["name"] as? String)?.contains(" · /") == true }.count)
        }
    }
}
