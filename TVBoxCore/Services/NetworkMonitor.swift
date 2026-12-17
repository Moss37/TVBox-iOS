import Foundation
import Network
import Combine

@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()
    @Published private(set) var isConnected = true
    @Published private(set) var connectionType = "未知"

    let networkRestoredPublisher = PassthroughSubject<Void, Never>()
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "tvbox.network", qos: .utility)
    private var wasDisconnected = false

    private init() { start() }
    private func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let connected = path.status == .satisfied
                let old = self.isConnected
                if connected && !self.isConnected { self.networkRestoredPublisher.send() }
                self.isConnected = connected
                if !connected { self.wasDisconnected = true }
                if connected != old {
                    LogManager.logInfo("网络状态: \(old ? "在线" : "离线") → \(connected ? "在线" : "离线")")
                }
            }
        }
        monitor.start(queue: queue)
    }
    deinit { monitor.cancel() }
}
