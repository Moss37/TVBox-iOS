import Foundation

/// 按 PLAY_TYPE_VOD / PLAY_TYPE_LIVE 读 PlayerEngine,过滤掉 `.ijk`(tvOS 无 IJK,退 system)。
enum TVPlaybackEngineFactory {
    /// 创建播放引擎。isLive: 直播类源(虎牙直播 js 等),内核应跟随「直播播放器」设置。
    static func make(for live: Bool) -> TVPlaybackEngine {
        var selected = PlayerEngine(rawValue: UserDefaults.standard.integer(forKey: live ? HawkConfig.PLAY_TYPE_LIVE : HawkConfig.PLAY_TYPE_VOD)) ?? .system
        // AVPlayer 无法播放 FLV 直播流:直播源默认内核若落在 system,退回 VLC(与 iOS 一致)
        if live && selected == .system { selected = .vlc }
        switch selected {
        case .system: return TVSystemPlaybackEngine()
        case .vlc: return TVVLCPlaybackEngine()
        case .ijk: return TVSystemPlaybackEngine()
        }
    }

    /// 需要自定义 HTTP header 的流(网盘 CDN 的 Video-Auth cookie / Referer)AVPlayer 无法稳定携带,
    /// 若当前引擎是 system 且有 header,切 VLC 承载(与 iOS ensureEngineForHeaders 一致)。
    static func fallback(toVLCIfNeeded current: TVPlaybackEngine, headers: [String: String]) -> TVPlaybackEngine {
        guard !headers.isEmpty, current is TVSystemPlaybackEngine else { return current }
        return TVVLCPlaybackEngine()
    }
}
