import Foundation

// 配置加载成功通知(首页、直播页监听此通知自动刷新)
extension Notification.Name {
    static let configDidReload = Notification.Name("tvbox.configDidReload")
    /// 直播频道解析完成:parseLives 在配置加载后异步执行,完成后 broadcast,
    /// 直播页(读 liveChannelGroupList)据此刷新——否则 configDidReload 发出时
    /// 直播列表还是空的,parseLives 完成后再更新就没有通知可刷新了。
    static let liveChannelsDidLoad = Notification.Name("tvbox.liveChannelsDidLoad")
    /// 内置 Android 虚拟机状态变更通知（设置页、状态栏据此刷新）。
    static let spiderVMStateDidChange = Notification.Name("tvbox.spiderVMStateDidChange")
}
