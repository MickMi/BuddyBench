// Compiled only by native-smoke.sh --queue, in place of the desktop driver.
// The actual WebKit bridge, run store and read-only Trace parser stay in use.
import Foundation
import SQLite3

final class Driver {
    enum Delivery: String { case sent, blocked }
    static let root = URL(fileURLWithPath:CommandLine.arguments[1])
    let environment = ["application":"示例小店", "mode":"经营分析", "model":"Hy4.1 flash"]
    private var count = 0
    private let groupID = UUID().uuidString
    private var outstanding = Set<Int>()
    private var pending = [Int:()->Void]()
    private var peak = 0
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
            model TEXT, permission_mode TEXT, buddy_snapshot_id TEXT, buddy_binding_json TEXT, space_id TEXT, user_id TEXT);
          """
        precondition(sqlite3_exec(db,schema,nil,nil,nil)==SQLITE_OK)
    }

    func status() -> [String:Any] { ["installed":true, "running":true, "ax":true, "version":"fixture"] }
    func previewTarget(_ callback: @escaping ([String:String]) -> Void) {
        callback(["id":"probe","application":"示例小店","model":"Hy4.1 flash","mode":"经营分析"])
    }
    func confirmPreview(_ id: String) -> Bool { id.isEmpty || id == "probe" }
    func cancel() {}
    func open() { fatalError("unexpected open") }
    func settings() { fatalError("unexpected settings") }

    func send(question: String, mode: String, group: String = "", existing: Bool = false,
              verifyGroup: @escaping () throws -> Void = {}, completion: @escaping (String, Delivery) -> Void) {
        count += 1
        precondition(count <= 100 && mode == "经营分析" && !question.contains("参考"))
        let start = Int64(Date().timeIntervalSince1970 * 1000)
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
              ('\(session)',NULL,0,'hy4.1-flash','default','v1','{"selection":{"modeId":"a"},"runtime":{"industryMode":{"applicationId":"demo"}}}','\(groupID)','owner');
            """
        let fixtureSQL = sqlite3_exec(db,sql,nil,nil,nil)
        if fixtureSQL != SQLITE_OK {
            print("Fixture SQL failed (\(fixtureSQL)): \(String(cString: sqlite3_errmsg(db)))")
            fflush(stdout)
        }
        precondition(fixtureSQL == SQLITE_OK)
        let rows: [[String:Any]] = [
            ["type":"message","role":"user","timestamp":start,"content":question],
            ["type":"message","role":"assistant","timestamp":start+1,"content":"中间进度"],
            ["type":"message","role":"assistant","timestamp":start+2,"content":"结果 \(count)"],
            ["type":"acp-terminal-state","timestamp":start+3,"stopReason":"end_turn","providerData":
                ["turnStats":["startedAt":start,"endedAt":start+3,
                 "modelRequests":[["model":"hy4.1-flash","startedAt":start,"elapsedMs":2]]]]]
        ]
        var data = Data()
        for row in rows {
            data.append(try! JSONSerialization.data(withJSONObject:row))
            data.append(10)
        }
        let url = dir.appendingPathComponent(session+".jsonl")
        let sequence = count
        outstanding.insert(sequence)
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
        if sequence == 100 { precondition(peak == 8 && pending.isEmpty && outstanding.isEmpty) }
        completion("", .sent)
    }
}
