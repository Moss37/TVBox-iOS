import Foundation

// MARK: - Persistence Models

struct VodCollect: Codable {
    var vodId: String; var vodName: String; var vodPic: String
    var sourceKey: String; var updateTime: Date = Date()
    var bizKey: String { "\(sourceKey)::\(vodId)" }
}
struct VodRecord: Codable {
    var vodId: String; var vodName: String; var vodPic: String
    var sourceKey: String; var playNote: String = ""
    var dataJson: String = ""; var updateTime: Date = Date()
    var bizKey: String { "\(sourceKey)::\(vodId)" }
}
struct VodPlaybackState: Codable {
    var flag: String; var episodeIndex: Int; var progressSeconds: Double
}

// MARK: - DataStore

actor DataStore {
    static let shared = DataStore()
    private let fm = FileManager.default
    private var collects: [VodCollect] = []
    private var records: [VodRecord] = []
    private var collectsLoaded = false, recordsLoaded = false

    private var collectsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("collects.json")
    }
    private var recordsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("records.json")
    }

    /// 冷启动前置加载。
    ///
    /// 只有 `allCollects()` / `allRecords()` 会懒加载,`addCollect` / `isCollected` / `addRecord` /
    /// `getPlaybackState` 都直接读写内存数组。所以在还没读过盘的进程里:
    /// - 读(`isCollected` / `getPlaybackState`)恒返回空 → 收藏态显示错、续播恢复不了;
    /// - 写(`addCollect` / `addRecord`)会以空数组为基础 `saveCollects()` → **把 json 覆盖掉**。
    ///
    /// 因此凡是在「进过收藏页/历史页之前」就要读写这两个集合的页面(如详情页),必须先调本方法。
    /// 手机端目前无调用点(其详情页依赖首页 HOME_REC=2 顺带触发的 `allRecords()`,HOME_REC≠2 时
    /// 同样有上述隐患,见 PORT_PARITY_PLAN §3),故本方法对基准端行为无影响。
    func ensureLoaded() {
        if !collectsLoaded { loadCollects() }
        if !recordsLoaded { loadRecords() }
    }

    // MARK: - Collects

    func addCollect(_ video: Movie.Video) {
        let c = VodCollect(vodId: video.id, vodName: video.name, vodPic: video.pic, sourceKey: video.sourceKey)
        if let idx = collects.firstIndex(where: { $0.bizKey == c.bizKey }) {
            collects[idx].updateTime = Date()
        } else {
            collects.insert(c, at: 0)
        }
        saveCollects()
    }

    func removeCollect(vodId: String, sourceKey: String) {
        let key = "\(sourceKey)::\(vodId)"
        collects.removeAll { $0.bizKey == key }
        saveCollects()
    }

    func isCollected(vodId: String, sourceKey: String) -> Bool {
        let key = "\(sourceKey)::\(vodId)"
        return collects.contains { $0.bizKey == key }
    }

    func allCollects() -> [VodCollect] {
        if !collectsLoaded { loadCollects() }
        return collects.sorted { $0.updateTime > $1.updateTime }
    }

    // MARK: - Records

    func addRecord(_ video: Movie.Video, playNote: String, state: VodPlaybackState?) {
        let key = "\(video.sourceKey)::\(video.id)"
        var record = VodRecord(vodId: video.id, vodName: video.name, vodPic: video.pic, sourceKey: video.sourceKey, playNote: playNote)
        if let s = state, let d = try? JSONEncoder().encode(s) {
            record.dataJson = String(data: d, encoding: .utf8) ?? ""
        }
        if let idx = records.firstIndex(where: { $0.bizKey == key }) {
            records[idx] = record; records[idx].updateTime = Date()
        } else {
            records.insert(record, at: 0)
        }
        if records.count > 200 { records = Array(records.prefix(200)) }
        saveRecords()
    }

    func getPlaybackState(vodId: String, sourceKey: String) -> VodPlaybackState? {
        let key = "\(sourceKey)::\(vodId)"
        guard let r = records.first(where: { $0.bizKey == key }), !r.dataJson.isEmpty,
              let d = r.dataJson.data(using: .utf8),
              let s = try? JSONDecoder().decode(VodPlaybackState.self, from: d) else { return nil }
        return s
    }

    func allRecords() -> [VodRecord] {
        if !recordsLoaded { loadRecords() }
        return records.sorted { $0.updateTime > $1.updateTime }
    }

    func clearHistory() { records.removeAll(); saveRecords() }

    /// 删除单条历史记录(iOS 的滑动删除只清了内存数组没落盘,tvOS 补齐持久化删除)。
    func removeRecord(vodId: String, sourceKey: String) {
        records.removeAll { $0.vodId == vodId && $0.sourceKey == sourceKey }
        saveRecords()
    }

    // MARK: - Persist

    private func saveCollects() {
        guard let d = try? JSONEncoder().encode(collects) else { return }
        try? d.write(to: collectsURL)
    }
    private func saveRecords() {
        guard let d = try? JSONEncoder().encode(records) else { return }
        try? d.write(to: recordsURL)
    }
    private func loadCollects() {
        guard let d = try? Data(contentsOf: collectsURL), let c = try? JSONDecoder().decode([VodCollect].self, from: d) else { return }
        collects = c; collectsLoaded = true
    }
    private func loadRecords() {
        guard let d = try? Data(contentsOf: recordsURL), let r = try? JSONDecoder().decode([VodRecord].self, from: d) else { return }
        records = r; recordsLoaded = true
    }
}
