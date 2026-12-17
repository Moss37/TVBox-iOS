import Foundation

/// 源名缓存——ApiConfig 加载完配置后更新
@MainActor
final class SourceNameCache {
    static let shared = SourceNameCache()
    private var map: [String: String] = [:]

    init() {
        // 监听配置加载,自动刷新
        NotificationCenter.default.addObserver(forName: .configDidReload, object: nil, queue: .main) { [weak self] _ in
            Task { await self?.reload() }
        }
    }

    func get(_ key: String) -> String? { map[key] }

    func reload() async {
        let sources = await ApiConfig.shared.sourceBeanList
        var m: [String: String] = [:]
        for s in sources {
            let short = s.name
                .replacingOccurrences(of: "┃", with: "")
                .components(separatedBy: CharacterSet(charactersIn: "┃│｜")).first?
                .trimmingCharacters(in: .whitespaces) ?? s.name
            m[s.key] = short
        }
        map = m
    }
}
