// Compiled only by native-smoke.sh --queue, in place of the desktop driver.
// The actual WebKit bridge, run store and read-only Trace parser stay in use.
import Foundation
import SQLite3

final class Driver {
    enum Delivery: String { case sent, blocked }
    static let root = URL(fileURLWithPath:CommandLine.arguments[1])
    let environment = ["application":"示例小店", "mode":"经营分析", "model":"Hy4.1 flash"]
    private var count = 0
    private(set) var sentAt: Int64?
    let sceneEvents = [[String:Any]]()
    private let groupID = UUID().uuidString
    private var outstanding = Set<Int>()
    private var pending = [Int:()->Void]()
    private var peak = 0
    private var deferredReceipt: (() -> Void)?
    private var opening = [() -> Void]()
    func visiblePrompt(_ question:String, group:String, sent:Int64) -> (() -> Bool)? {
        guard sent==sentAt,group.hasPrefix("评测-"),!question.isEmpty else {return nil}
        let isVisible=(71...85).contains(count)
        return {isVisible}
    }
    #if QUEUE_100
    func releaseLateReceipt(){
        precondition(peak==100 && outstanding.isEmpty && deferredReceipt != nil)
        deferredReceipt?()
        deferredReceipt=nil
    }
    #endif
    init() {
        var db: OpaquePointer?
        precondition(sqlite3_open(Self.root.appendingPathComponent("workbuddy.db").path,&db)==SQLITE_OK)
        sqlite3_busy_timeout(db, 8000)
        sqlite3_exec(db,"PRAGMA journal_mode=WAL;",nil,nil,nil)
        defer { sqlite3_close(db) }
        let schema = """
          CREATE TABLE spaces(id TEXT PRIMARY KEY, name TEXT, user_id TEXT, status TEXT, deleted_at INTEGER,
            primary_folder_path TEXT, primary_library_node_id TEXT, created_at INTEGER);
          CREATE TABLE space_folders(space_id TEXT);
          CREATE TABLE space_library_folders(space_id TEXT);
          CREATE TABLE sessions(id TEXT PRIMARY KEY, deleted_at INTEGER, is_background_automation INTEGER,
            model TEXT, permission_mode TEXT, buddy_snapshot_id TEXT, buddy_binding_json TEXT, space_id TEXT, user_id TEXT, title TEXT, status TEXT, created_at INTEGER);
          """
        precondition(sqlite3_exec(db,schema,nil,nil,nil)==SQLITE_OK)
    }

    func status() -> [String:Any] { ["installed":true, "running":true, "ax":true, "version":"fixture"] }
    func previewTarget(modes: [String], baseline: String?, _ callback: @escaping ([String:Any]) -> Void) {
        callback(["id":"probe","application":"示例小店","model":"Hy4.1 flash","mode":"经营分析",
                  "availableModes":["经营分析"],"unavailable":modes.filter { !["经营分析",""].contains($0) }])
    }
    func confirmPreview(_ id: String, modes:[String], baseline:String?) -> Bool {
        id == "probe" && modes.allSatisfy { ["经营分析",""].contains($0) }
    }
    func cancel() {}
    func open() { fatalError("unexpected open") }
    func settings() { fatalError("unexpected settings") }

    func send(question: String, mode: String, group: String = "", existing: Bool = false,
              verifyPrevious: @escaping (String,String) throws -> Bool? = {_,_ in false},
              verifyGroup: @escaping () throws -> Void = {}, completion: @escaping (String, Delivery) -> Void) {
        count += 1
        precondition(count <= 100 && mode.isEmpty && !question.contains("参考") && !question.contains("虚构商家"))
        let start = Int64(Date().timeIntervalSince1970 * 1000)
        sentAt = start
        let session = UUID().uuidString
        let dir = Self.root.appendingPathComponent("projects/fixture")
        try! FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        var db: OpaquePointer?
        precondition(sqlite3_open(Self.root.appendingPathComponent("workbuddy.db").path,&db)==SQLITE_OK)
        sqlite3_busy_timeout(db, 8000)
        defer { sqlite3_close(db) }
        precondition(existing == (count > 1) && group.hasPrefix("评测-"))
        if !existing {
            precondition(group.range(of:"^评测-[A-F0-9]{10}$",options:.regularExpression) != nil)
            let insert="INSERT INTO spaces VALUES ('\(groupID)','\(group)','owner','active',-1,NULL,NULL,\(start));"
            precondition(sqlite3_exec(db,insert,nil,nil,nil)==SQLITE_OK)
        }
        do { try verifyGroup() } catch { completion(error.localizedDescription,.blocked);return }
        let sql = """
            CREATE TABLE IF NOT EXISTS buddy_snapshots(snapshot_id TEXT PRIMARY KEY, application_id TEXT, config_json TEXT);
            INSERT OR IGNORE INTO buddy_snapshots VALUES ('v1','demo','{"i18n":{"source":{"zh-CN":{"brand.title":"示例小店","home.modes.a.title":"经营分析"}}}}');
            INSERT INTO sessions VALUES
              ('\(session)',NULL,0,'hy4.1-flash','default','v1','{"selection":{"modeId":"a"},"runtime":{"industryMode":{"applicationId":"demo"}}}','\(groupID)','owner','\(question.replacingOccurrences(of:"'",with:"''"))','active',\(start));
            """
        let fixtureSQL = sqlite3_exec(db,sql,nil,nil,nil)
        if fixtureSQL != SQLITE_OK {
            print("Fixture SQL failed (\(fixtureSQL)): \(String(cString: sqlite3_errmsg(db)))")
            fflush(stdout)
        }
        precondition(fixtureSQL == SQLITE_OK)
        typealias Row = [String:Any]
        let failed = [37,63,81,97].contains(count)
        var rows: [Row] = [["type":"message","role":"user","timestamp":start,"content":question]]
        var summary = [Row]()
        var late: Row?
        for (index,path) in ["/channels/ec/product/list/get","/channels/ec/compass/shop/product/analysis"].enumerated() {
            let key = "call-\(index)"
            let code = count <= 12 || (count == 37 && index == 1) ? 10001 : 0
            let at = start + Int64(index*10)
            let input: Row = ["cgi_path":path,"appid":"PRIVATE_APP_ID","req_data":["limit":3,"sort_by":"pay_product_cnt"]]
            rows.append(["type":"function_call","callId":key,"timestamp":at,"name":"mcp__minishop-connector__CommApiCall",
                         "arguments":input])
            let result: Row = ["type":"function_call_result","callId":key,"timestamp":at+9,"status":"completed",
                               "output":["resp_data":["errcode":code,"errmsg":code==0 ? "ok" : "日期范围错误"]]]
            if index==0 && (13...18).contains(count) {
                if count==18 { late=result }
            } else { rows.append(result) }
            summary.append(["toolCallId":key,"toolName":"CommApiCall","status":"completed","startedAt":at,"durationMs":9])
        }
        if !failed {
            rows.append(["type":"message","role":"assistant","timestamp":start+20,"content":"中间进度"])
            rows.append(["type":"message","role":"assistant","timestamp":start+21,"content":"结果 \(count)"])
        }
        let stats: Row = ["startedAt":start,"endedAt":start+30,"tools":summary,
                          "modelRequests":[["model":"hy4.1-flash","startedAt":start+19,"elapsedMs":11,
                                            "inputTokens":120,"outputTokens":20,"ttftMs":1]]]
        rows.append(["type":"acp-terminal-state","timestamp":start+30,"stopReason":failed ? "error" : "end_turn",
                     "providerData":["turnStats":stats]])
        var data = Data()
        for row in rows {
            data.append(try! JSONSerialization.data(withJSONObject:row))
            data.append(10)
        }
        let url = dir.appendingPathComponent(session+".jsonl")
        if let late {
            let final = data + (try! JSONSerialization.data(withJSONObject:late)) + Data([10])
            deferredReceipt = { try! final.write(to:url, options:.atomic) }
        }
        let sequence = count
        outstanding.insert(sequence)
        #if QUEUE_100
        precondition(outstanding.count <= 100)
        peak=max(peak,outstanding.count)
        let first = try! JSONSerialization.data(withJSONObject:rows[0])
        if (71...85).contains(sequence) {
            // Fifteen independently verified creations. None can be counted
            // as running until a later send releases their first messages.
            opening.append {try! (first + Data([10])).write(to:url)}
        } else {
            try! (first + Data([10])).write(to:url)
            if sequence==86 {
                precondition(opening.count==15)
                for release in opening.reversed() { release() }
                opening.removeAll()
            }
        }
        let complete=data
        pending[sequence] = { [weak self] in
            try! complete.write(to:url,options:.atomic)
            self?.outstanding.remove(sequence)
        }
        if sequence==100 {
            precondition(peak==100 && pending.count==100)
            print("Fixture verified 100 independent open turns")
            DispatchQueue.main.asyncAfter(deadline:.now()+1.0) { [self] in
                for i in (1...100).reversed(){pending.removeValue(forKey:i)?()}
                precondition(outstanding.isEmpty)
            }
        }
        #else
        precondition(outstanding.count <= 8)
        peak = max(peak, outstanding.count)
        if sequence <= 8 {
            // Exercise the real JS scheduler against eight nonterminal local
            // records. Finish #5 first and require #9 to take its place.
            let sent = try! JSONSerialization.data(withJSONObject:rows[0])
            try! (sent + Data([10])).write(to:url)
            let complete = data
            pending[sequence] = { [weak self] in
                try! complete.write(to:url, options:.atomic)
                self?.outstanding.remove(sequence)
            }
            if sequence == 8 { pending.removeValue(forKey:5)?() }
        } else {
            if sequence == 9 {
                precondition(!outstanding.contains(5) && outstanding.contains(1) && peak == 8)
                for i in [7,2,6,4,1,3,8] { pending.removeValue(forKey:i)?() }
            }
            try! data.write(to:url)
            outstanding.remove(sequence)
        }
        if sequence == 100 {
            precondition(peak == 8 && pending.isEmpty && outstanding.isEmpty)
            deferredReceipt?()
        }
        #endif
        completion("", .sent)
    }
}
