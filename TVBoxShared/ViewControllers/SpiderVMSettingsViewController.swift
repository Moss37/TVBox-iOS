import UIKit
import UniformTypeIdentifiers

/// 内置 Android 虚拟机（Kernarium）管理与 Spider 代理模式设置页（iPhone / iPad 共享）。
final class SpiderVMSettingsViewController: UIViewController {

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let vm = LocalSpiderVMManager.shared
    private var stateObserver: NSObjectProtocol?

    private enum Section: Int, CaseIterable {
        case mode, status, image, control
        var title: String {
            switch self {
            case .mode: return "Spider 代理模式"
            case .status: return "运行时状态"
            case .image: return "无头 Android 镜像"
            case .control: return "硬件与生命周期控制"
            }
        }
    }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")
        title = "内置 Android 虚拟机"

        tableView.frame = view.bounds
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.backgroundColor = .clear
        tableView.delegate = self
        tableView.dataSource = self
        view.addSubview(tableView)

        stateObserver = NotificationCenter.default.addObserver(
            forName: .spiderVMStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.tableView.reloadData()
        }
    }

    deinit {
        if let obs = stateObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func showToast(_ text: String) {
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default))
        present(alert, animated: true)
    }
}

// MARK: - UITableViewDataSource & UITableViewDelegate

extension SpiderVMSettingsViewController: UITableViewDelegate, UITableViewDataSource {
    func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section)?.title
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .mode: return SpiderProxyMode.allCases.count
        case .status: return 4
        case .image: return 4
        case .control: return 5
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.backgroundColor = UIColor(hex: "1a1a2e")
        cell.textLabel?.textColor = .white
        cell.detailTextLabel?.textColor = .lightGray
        cell.detailTextLabel?.numberOfLines = 1
        cell.accessoryType = .none

        switch Section(rawValue: indexPath.section)! {
        case .mode:
            let mode = SpiderProxyMode.allCases[indexPath.row]
            cell.textLabel?.text = mode.displayName
            let selected = (LocalSpiderVMManager.currentMode == mode)
            cell.accessoryType = selected ? .checkmark : .none
            cell.tintColor = .orange

        case .status:
            switch indexPath.row {
            case 0:
                cell.textLabel?.text = "运行时后端"
                cell.detailTextLabel?.text = vm.backendName
                cell.detailTextLabel?.textColor = vm.isRuntimeAvailable ? .systemGreen : .systemOrange
            case 1:
                cell.textLabel?.text = "虚拟机状态"
                cell.detailTextLabel?.text = vm.state.displayText
                if case .running = vm.state {
                    cell.detailTextLabel?.textColor = .systemGreen
                } else if case .failed = vm.state {
                    cell.detailTextLabel?.textColor = .systemRed
                }
            case 2:
                cell.textLabel?.text = "本地代理监听"
                cell.detailTextLabel?.text = LocalSpiderVMManager.localBaseURL
            default:
                cell.textLabel?.text = "ADB 调试转发"
                cell.detailTextLabel?.text = "127.0.0.1:15555 -> :5555"
            }

        case .image:
            switch indexPath.row {
            case 0:
                cell.textLabel?.text = "从「文件」App 导入目录"
                cell.detailTextLabel?.text = vm.isImageInstalled ? "已就绪 (\(vm.formattedImageSize))" : "选择 android-release"
                cell.accessoryType = .disclosureIndicator
            case 1:
                cell.textLabel?.text = "镜像下载地址"
                let url = LocalSpiderVMManager.imageDownloadURLString
                cell.detailTextLabel?.text = LocalSpiderVMManager.isUsingDefaultImageURL ? "默认 (andarium-1.3)" : String(url.prefix(26))
                cell.accessoryType = .disclosureIndicator
            case 2:
                if case .downloading(let p, let written, let total) = vm.state {
                    cell.textLabel?.text = "取消下载"
                    cell.textLabel?.textColor = .systemOrange
                    let wStr = ByteCountFormatter.string(fromByteCount: max(0, written), countStyle: .file)
                    if total > 0 {
                        let tStr = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                        cell.detailTextLabel?.text = String(format: "%.0f%% (%@ / %@)", max(0, min(1, p)) * 100, wStr, tStr)
                    } else {
                        cell.detailTextLabel?.text = wStr
                    }
                } else {
                    cell.textLabel?.text = vm.isImageInstalled ? "重新下载镜像" : "下载无头 Android 镜像"
                    cell.detailTextLabel?.text = vm.isImageInstalled ? "已安装 (\(vm.formattedImageSize))" : "未安装"
                }
            default:
                cell.textLabel?.text = "删除本地镜像"
                cell.textLabel?.textColor = vm.isImageInstalled ? .systemRed : .darkGray
                cell.detailTextLabel?.text = vm.formattedImageSize
            }

        case .control:
            switch indexPath.row {
            case 0:
                cell.textLabel?.text = "虚拟机内存上限"
                cell.detailTextLabel?.text = "\(LocalSpiderVMManager.configuredRAMMB) MB（推荐 \(LocalSpiderVMManager.recommendedRAMMB) MB）"
                cell.accessoryType = .disclosureIndicator
            case 1:
                cell.textLabel?.text = "启动内置虚拟机"
                cell.textLabel?.textColor = vm.state.isRunning ? .darkGray : .systemGreen
                cell.detailTextLabel?.text = vm.state.isRunning ? "已运行" : ""
            case 2:
                cell.textLabel?.text = "停止内置虚拟机"
                cell.textLabel?.textColor = vm.state.isRunning ? .systemOrange : .darkGray
            case 3:
                cell.textLabel?.text = "清理 Guest Spider 缓存"
                cell.detailTextLabel?.text = "/api/spider/clear"
            default:
                cell.textLabel?.text = "运行环境自检诊断"
                cell.textLabel?.textColor = .systemCyan
                cell.detailTextLabel?.text = "框架 / 镜像 / 端口"
            }
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        switch Section(rawValue: indexPath.section)! {
        case .mode:
            let mode = SpiderProxyMode.allCases[indexPath.row]
            LocalSpiderVMManager.currentMode = mode
            LogManager.action(String(describing: Self.self), "切换 Spider 代理模式: \(mode.rawValue)")
            tableView.reloadData()

        case .status:
            if indexPath.row == 2 {
                UIPasteboard.general.string = LocalSpiderVMManager.localBaseURL
                showToast("已复制本地监听地址：\(LocalSpiderVMManager.localBaseURL)")
            }

        case .image:
            switch indexPath.row {
            case 0:
                presentImageFolderPicker()
            case 1:
                promptImageURLInput()
            case 2:
                if case .downloading = vm.state {
                    vm.cancelDownload()
                } else {
                    startImageDownload()
                }
            default:
                guard vm.isImageInstalled else { return }
                let alert = UIAlertController(title: "删除本地镜像", message: "将移除 android-release 与 userdata.img，释放 \(vm.formattedImageSize) 空间。", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
                    self?.vm.deleteImage()
                })
                alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                present(alert, animated: true)
            }

        case .control:
            switch indexPath.row {
            case 0:
                promptRAMBudgetPicker(from: tableView.cellForRow(at: indexPath))
            case 1:
                Task { [weak self] in
                    do {
                        try await LocalSpiderVMManager.shared.ensureRunning()
                        await MainActor.run { self?.showToast("内置 Android 虚拟机已启动就绪") }
                    } catch {
                        await MainActor.run { self?.showToast(error.localizedDescription) }
                    }
                }
            case 2:
                vm.stop()
                showToast("已停止内置虚拟机")
            case 3:
                SourceService.clearSpiderCache()
                showToast("已发送 Spider 缓存清理请求")
            default:
                Task { [weak self] in
                    let report = await LocalSpiderVMManager.shared.runDiagnostics()
                    await MainActor.run { self?.showToast(report) }
                }
            }
        }
    }

    // MARK: - Actions

    private func presentImageFolderPicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    private func promptImageURLInput() {
        let alert = UIAlertController(
            title: "配置 Android 镜像下载地址",
            message: "默认使用官方 Kernarium andarium-1.3 镜像，可替换为自建镜像加速地址。",
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.text = LocalSpiderVMManager.imageDownloadURLString
            field.placeholder = HawkConfig.SPIDER_VM_IMAGE_DEFAULT
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "粘贴", style: .default) { _ in
            alert.textFields?.first?.text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        })
        alert.addAction(UIAlertAction(title: "恢复默认", style: .default) { [weak self] _ in
            LocalSpiderVMManager.imageDownloadURLString = ""
            self?.tableView.reloadData()
        })
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            let url = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            LocalSpiderVMManager.imageDownloadURLString = url
            self?.tableView.reloadData()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func startImageDownload() {
        guard !LocalSpiderVMManager.imageDownloadURLString.isEmpty else {
            promptImageURLInput()
            return
        }
        Task { [weak self] in
            do {
                try await LocalSpiderVMManager.shared.downloadImage()
                await MainActor.run { self?.showToast("镜像下载完成") }
            } catch {
                await MainActor.run { self?.showToast(error.localizedDescription) }
            }
        }
    }

    private func promptRAMBudgetPicker(from sourceView: UIView?) {
        let options: [(String, Int)] = [
            ("自动推荐 (\(LocalSpiderVMManager.recommendedRAMMB) MB)", 0),
            ("512 MB（适合 4GB 内存设备）", 512),
            ("640 MB（均衡）", 640),
            ("768 MB（适合 6GB+ 内存设备）", 768),
            ("1024 MB（高内存设备）", 1024),
        ]
        let sheet = UIAlertController(title: "虚拟机内存上限", message: "过高的内存分配可能在播放高清视频时触发 iOS 内存强杀", preferredStyle: .actionSheet)
        for (title, mb) in options {
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                LocalSpiderVMManager.configuredRAMMB = mb
                self?.tableView.reloadData()
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = sourceView ?? view
            pop.sourceRect = sourceView?.bounds ?? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(sheet, animated: true)
    }
}

// MARK: - UIDocumentPickerDelegate

extension SpiderVMSettingsViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let folderURL = urls.first else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try LocalSpiderVMManager.shared.importAndroidRelease(from: folderURL)
                DispatchQueue.main.async {
                    self?.tableView.reloadData()
                    self?.showToast("Android 镜像目录导入成功")
                }
            } catch {
                DispatchQueue.main.async {
                    self?.showToast(error.localizedDescription)
                }
            }
        }
    }
}
