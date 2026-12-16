import UIKit
import UniformTypeIdentifiers

/// 内置 Android 虚拟机（Kernarium）管理与 Spider 代理模式设置页（与设置页同款影视仓纯黑磁贴网格 + 统一居中白色浮层弹窗）。
final class SpiderVMSettingsViewController: UIViewController {

    private struct TileItem {
        let id: String
        let title: String
        let value: String
        let titleColor: UIColor
        let valueColor: UIColor
        let isWide: Bool
    }

    private let vm = LocalSpiderVMManager.shared
    private let titleLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let scrollView = UIScrollView()
    private let contentContainer = UIView()
    private var tileViews: [TVBoxSettingTileButton] = []
    private var items: [TileItem] = []
    private var stateObserver: NSObjectProtocol?

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = .black
        installWallpaperBackground()
        setupUI()
        rebuildItems()
        stateObserver = NotificationCenter.default.addObserver(
            forName: .spiderVMStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.rebuildItems()
        }
    }

    deinit {
        if let obs = stateObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        rebuildItems()
    }

    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    // MARK: - UI 搭建

    private func setupUI() {
        scrollView.backgroundColor = .clear
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceVertical = true
        scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(scrollView)
        scrollView.addSubview(contentContainer)

        titleLabel.text = "内置 Android 虚拟机"
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        view.addSubview(titleLabel)

        TVBoxCloseButtonHelper.style(closeButton)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(closeButton)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        let padX = max(16, max(safe.left, safe.right) + 8)
        let topPad = max(12, safe.top + 8)
        let bottomPad = max(12, safe.bottom + 8)
        let headerH: CGFloat = 44
        let contentW = max(320, view.bounds.width - padX * 2)

        titleLabel.frame = CGRect(x: padX, y: topPad, width: contentW - 52, height: headerH)
        closeButton.frame = CGRect(x: view.bounds.width - padX - 44, y: topPad, width: 44, height: 44)
        view.bringSubviewToFront(closeButton)

        let scrollY = topPad + headerH + 6
        scrollView.frame = CGRect(x: 0, y: scrollY, width: view.bounds.width, height: max(100, view.bounds.height - scrollY))

        let gapX: CGFloat = 6
        let gapY: CGFloat = 6
        let rowH: CGFloat = 40
        var y: CGFloat = 0

        let wideTiles = tileViews.filter { $0.isWide }
        let normalTiles = tileViews.filter { !$0.isWide }

        // 上部 2 行 2 列宽条
        let wideW = floor((contentW - gapX) / 2)
        for (idx, btn) in wideTiles.enumerated() {
            let col = idx % 2
            let row = idx / 2
            let x = padX + CGFloat(col) * (wideW + gapX)
            let by = y + CGFloat(row) * (rowH + gapY)
            btn.frame = CGRect(x: x, y: by, width: col == 1 ? (contentW - wideW - gapX) : wideW, height: rowH)
        }
        let wideRows = (wideTiles.count + 1) / 2
        if wideRows > 0 { y += CGFloat(wideRows) * (rowH + gapY) + 4 }

        // 下部 4 列紧凑功能网格
        let cols = view.bounds.width >= 560 ? 4 : 2
        let cellW = floor((contentW - gapX * CGFloat(cols - 1)) / CGFloat(cols))
        for (idx, btn) in normalTiles.enumerated() {
            let col = idx % cols
            let row = idx / cols
            let x = padX + CGFloat(col) * (cellW + gapX)
            let by = y + CGFloat(row) * (rowH + gapY)
            let w = (col == cols - 1) ? (contentW - CGFloat(cols - 1) * (cellW + gapX)) : cellW
            btn.frame = CGRect(x: x, y: by, width: w, height: rowH)
        }
        let normalRows = (normalTiles.count + cols - 1) / cols
        if normalRows > 0 { y += CGFloat(normalRows) * (rowH + gapY) }

        let totalH = max(scrollView.bounds.height, y + bottomPad)
        contentContainer.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: totalH)
        scrollView.contentSize = CGSize(width: view.bounds.width, height: totalH)
    }

    // MARK: - 数据与磁贴构建

    private func rebuildItems() {
        let gray = UIColor.white.withAlphaComponent(0.75)
        let green = UIColor(hex: "4CD964")
        let orange = UIColor(hex: "F5A623")
        let red = UIColor(hex: "FF5252")
        let cyan = UIColor(hex: "38BDF8")

        let modeText = LocalSpiderVMManager.currentMode.displayName
        let modeColor = LocalSpiderVMManager.currentMode == .embeddedVM ? green : gray

        let stateText = vm.state.displayText
        let stateColor: UIColor = {
            switch vm.state {
            case .running: return green
            case .failed: return red
            case .downloading: return orange
            default: return gray
            }
        }()

        let imgUrlText = LocalSpiderVMManager.isUsingDefaultImageURL
            ? "默认 (andarium-1.3)"
            : String(LocalSpiderVMManager.imageDownloadURLString.prefix(24))

        let dlTitle: String
        let dlValue: String
        let dlTitleColor: UIColor
        let dlValueColor: UIColor
        if case .downloading(let p, let written, let total) = vm.state {
            dlTitle = "取消下载镜像"
            dlTitleColor = orange
            let wStr = ByteCountFormatter.string(fromByteCount: max(0, written), countStyle: .file)
            if total > 0 {
                let tStr = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                dlValue = String(format: "%.0f%% (%@ / %@)", max(0, min(1, p)) * 100, wStr, tStr)
            } else {
                dlValue = wStr
            }
            dlValueColor = orange
        } else {
            dlTitle = vm.isImageInstalled ? "重新下载镜像" : "下载无头镜像"
            dlTitleColor = .white
            dlValue = vm.isImageInstalled ? "已安装 (\(vm.formattedImageSize))" : "未安装"
            dlValueColor = vm.isImageInstalled ? green : orange
        }

        items = [
            // 上部 2 行 2 列宽条
            TileItem(id: "mode", title: "Spider 运行模式", value: modeText, titleColor: .white, valueColor: modeColor, isWide: true),
            TileItem(id: "state", title: "虚拟机状态", value: stateText, titleColor: .white, valueColor: stateColor, isWide: true),
            TileItem(id: "image_url", title: "镜像下载地址", value: imgUrlText, titleColor: .white, valueColor: gray, isWide: true),
            TileItem(id: "download", title: dlTitle, value: dlValue, titleColor: dlTitleColor, valueColor: dlValueColor, isWide: true),

            // 下部 3 行 4 列功能网格
            TileItem(id: "start", title: "启动虚拟机", value: vm.state.isRunning ? "已运行" : "启动", titleColor: vm.state.isRunning ? gray : green, valueColor: vm.state.isRunning ? green : gray, isWide: false),
            TileItem(id: "stop", title: "停止虚拟机", value: vm.state.isRunning ? "停止" : "未运行", titleColor: vm.state.isRunning ? orange : gray, valueColor: gray, isWide: false),
            TileItem(id: "ram", title: "内存上限", value: "\(LocalSpiderVMManager.configuredRAMMB)MB", titleColor: .white, valueColor: gray, isWide: false),
            TileItem(id: "diag", title: "自检诊断", value: "框架/端口", titleColor: cyan, valueColor: gray, isWide: false),

            TileItem(id: "import", title: "导入镜像目录", value: vm.isImageInstalled ? "已就绪" : "选择目录", titleColor: .white, valueColor: vm.isImageInstalled ? green : gray, isWide: false),
            TileItem(id: "delete", title: "删除本地镜像", value: vm.formattedImageSize, titleColor: vm.isImageInstalled ? red : gray, valueColor: gray, isWide: false),
            TileItem(id: "clear_spider", title: "清理Spider缓存", value: "清空", titleColor: .white, valueColor: gray, isWide: false),
            TileItem(id: "backend", title: "运行时后端", value: vm.backendName, titleColor: .white, valueColor: vm.isRuntimeAvailable ? green : orange, isWide: false),

            TileItem(id: "listen", title: "本地代理监听", value: "127.0.0.1:9090", titleColor: .white, valueColor: gray, isWide: false),
            TileItem(id: "adb", title: "ADB 调试转发", value: ":15555→5555", titleColor: .white, valueColor: gray, isWide: false),
            TileItem(id: "rec_ram", title: "推荐内存", value: "\(LocalSpiderVMManager.recommendedRAMMB)MB·\(LocalSpiderVMManager.deviceProfile.tierName)", titleColor: .white, valueColor: gray, isWide: false),
            TileItem(id: "autostart", title: "启动策略", value: "就绪自启", titleColor: .white, valueColor: green, isWide: false),
        ]

        tileViews.forEach { $0.removeFromSuperview() }
        tileViews = items.enumerated().map { idx, item in
            let btn = TVBoxSettingTileButton(isWide: item.isWide)
            btn.configure(title: item.title, value: item.value, titleColor: item.titleColor, valueColor: item.valueColor)
            btn.tag = idx
            btn.addTarget(self, action: #selector(tileTapped(_:)), for: .touchUpInside)
            contentContainer.addSubview(btn)
            return btn
        }
        view.setNeedsLayout()
    }

    // MARK: - 交互动作

    @objc private func closeTapped() {
        if let nav = navigationController, nav.viewControllers.count > 1 {
            nav.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    @objc private func tileTapped(_ sender: UIButton) {
        guard items.indices.contains(sender.tag) else { return }
        switch items[sender.tag].id {
        case "mode":
            let modes = SpiderProxyMode.allCases
            let curIdx = modes.firstIndex(of: LocalSpiderVMManager.currentMode) ?? 0
            let dlg = TVBoxOptionDialog(title: "Spider 运行模式", options: modes.map(\.displayName), selectedIndex: curIdx) { [weak self] idx in
                LocalSpiderVMManager.currentMode = modes[idx]
                LogManager.action(String(describing: Self.self), "切换 Spider 代理模式: \(modes[idx].rawValue)")
                self?.rebuildItems()
                self?.showToast("已切换至 \(modes[idx].displayName)")
            }
            present(dlg, animated: false)

        case "image_url":
            let dlg = TVBoxInputDialog(
                title: "配置 Android 镜像下载地址",
                placeholder: HawkConfig.SPIDER_VM_IMAGE_DEFAULT,
                initialText: LocalSpiderVMManager.imageDownloadURLString,
                showClear: true,
                clearTitle: "恢复默认"
            ) { [weak self] text in
                LocalSpiderVMManager.imageDownloadURLString = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self?.rebuildItems()
                self?.showToast(text.isEmpty ? "已恢复默认镜像地址" : "已保存镜像下载地址")
            }
            present(dlg, animated: false)

        case "download":
            if case .downloading = vm.state {
                vm.cancelDownload()
                showToast("已取消镜像下载")
            } else {
                startImageDownload()
            }

        case "start":
            Task { [weak self] in
                do {
                    try await LocalSpiderVMManager.shared.ensureRunning()
                    await MainActor.run { self?.showToast("内置 Android 虚拟机已启动就绪") }
                } catch {
                    await MainActor.run { self?.presentInfoDialog(title: "启动失败", message: error.localizedDescription) }
                }
            }

        case "stop":
            vm.stop()
            showToast("已停止内置虚拟机")

        case "ram":
            let options: [(String, Int)] = [
                ("自动推荐 (\(LocalSpiderVMManager.recommendedRAMMB) MB · \(LocalSpiderVMManager.deviceProfile.tierName))", 0),
                ("640 MB（旧机型极限省内存 + 无头裁剪）", 640),
                ("768 MB（4GB 内存推荐 + 无头裁剪）", 768),
                ("1024 MB（均衡省内存 + 无头裁剪）", 1024),
                ("1536 MB（6GB+ 标准推荐）", 1536),
                ("2048 MB（8GB+ 高配设备）", 2048),
            ]
            let cur = LocalSpiderVMManager.configuredRAMMB
            let curIdx = options.firstIndex(where: { $0.1 == cur }) ?? 0
            let dlg = TVBoxOptionDialog(title: "虚拟机内存上限", options: options.map(\.0), selectedIndex: curIdx) { [weak self] idx in
                LocalSpiderVMManager.configuredRAMMB = options[idx].1
                self?.rebuildItems()
                self?.showToast("内存上限已设为 \(LocalSpiderVMManager.configuredRAMMB) MB")
            }
            present(dlg, animated: false)

        case "diag":
            Task { [weak self] in
                let report = await LocalSpiderVMManager.shared.runDiagnostics()
                await MainActor.run { self?.presentInfoDialog(title: "运行环境自检诊断", message: report) }
            }

        case "import":
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
            picker.delegate = self
            picker.allowsMultipleSelection = false
            present(picker, animated: true)

        case "delete":
            guard vm.isImageInstalled else { showToast("当前未安装本地镜像"); return }
            let dlg = TVBoxConfirmDialog(
                title: "删除本地镜像",
                message: "将移除 android-release 与 userdata.img，释放 \(vm.formattedImageSize) 空间。",
                confirmTitle: "确认删除",
                isDestructive: true
            ) { [weak self] in
                self?.vm.deleteImage()
                self?.rebuildItems()
                self?.showToast("已删除本地镜像")
            }
            present(dlg, animated: false)

        case "clear_spider":
            SourceService.clearSpiderCache()
            showToast("已发送 Spider 缓存清理请求")

        case "listen":
            UIPasteboard.general.string = LocalSpiderVMManager.localBaseURL
            showToast("已复制监听地址：\(LocalSpiderVMManager.localBaseURL)")

        default: break
        }
    }

    private func startImageDownload() {
        Task { [weak self] in
            do {
                try await LocalSpiderVMManager.shared.downloadImage()
                if LocalSpiderVMManager.currentMode == .embeddedVM, LocalSpiderVMManager.shared.isImageInstalled {
                    await MainActor.run { self?.showToast("镜像下载完成，正在启动虚拟机…") }
                    try await LocalSpiderVMManager.shared.ensureRunning()
                } else {
                    await MainActor.run { self?.showToast("镜像下载完成") }
                }
            } catch {
                await MainActor.run { self?.presentInfoDialog(title: "下载异常", message: error.localizedDescription) }
            }
        }
    }

    private func presentInfoDialog(title: String, message: String) {
        let dlg = TVBoxInfoDialog(title: title, message: message)
        present(dlg, animated: false)
    }

    private func showToast(_ msg: String) {
        let lbl = UILabel()
        lbl.text = "  \(msg)  "
        lbl.textColor = .white
        lbl.font = .systemFont(ofSize: 13, weight: .medium)
        lbl.textAlignment = .center
        lbl.backgroundColor = UIColor.black.withAlphaComponent(0.86)
        lbl.layer.cornerRadius = 14
        lbl.layer.borderWidth = 0.6
        lbl.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        lbl.clipsToBounds = true
        lbl.sizeToFit()
        let w = min(view.bounds.width - 60, lbl.bounds.width + 24)
        lbl.frame = CGRect(x: (view.bounds.width - w) / 2, y: view.bounds.height - 60, width: w, height: 32)
        lbl.alpha = 0
        view.addSubview(lbl)
        UIView.animate(withDuration: 0.2) { lbl.alpha = 1 }
        UIView.animate(withDuration: 0.25, delay: 1.8) { lbl.alpha = 0 } completion: { _ in lbl.removeFromSuperview() }
    }
}

extension SpiderVMSettingsViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let folderURL = urls.first else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try LocalSpiderVMManager.shared.importAndroidRelease(from: folderURL)
                DispatchQueue.main.async {
                    self?.rebuildItems()
                    self?.showToast("Android 镜像目录导入成功")
                }
            } catch {
                DispatchQueue.main.async {
                    self?.presentInfoDialog(title: "导入失败", message: error.localizedDescription)
                }
            }
        }
    }
}

// MARK: - 共享：大热区圆形关闭按钮样式（44x44pt 热区，内部 32x32 视觉圆）

enum TVBoxCloseButtonHelper {
    static func style(_ button: UIButton) {
        button.backgroundColor = .clear
        let circle = UIView(frame: CGRect(x: 6, y: 6, width: 32, height: 32))
        circle.backgroundColor = UIColor(hex: "24262B")
        circle.layer.cornerRadius = 16
        circle.layer.borderWidth = 0.8
        circle.layer.borderColor = UIColor.white.withAlphaComponent(0.2).cgColor
        circle.isUserInteractionEnabled = false
        button.addSubview(circle)

        let cfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        let icon = UIImageView(image: UIImage(systemName: "xmark", withConfiguration: cfg))
        icon.tintColor = .white
        icon.contentMode = .center
        icon.frame = circle.bounds
        icon.isUserInteractionEnabled = false
        circle.addSubview(icon)
    }
}

// MARK: - 共享：影视仓风格设置磁贴按钮（左标题 + 右取值 + > 箭头）

final class TVBoxSettingTileButton: UIButton {
    let isWide: Bool
    private let titleLbl = UILabel()
    private let valueLbl = UILabel()
    private let arrowLbl = UILabel()

    init(isWide: Bool) {
        self.isWide = isWide
        super.init(frame: .zero)
        backgroundColor = UIColor(hex: "17181B")
        layer.cornerRadius = 5
        layer.borderWidth = 0.6
        layer.borderColor = UIColor.white.withAlphaComponent(0.08).cgColor
        clipsToBounds = true

        titleLbl.textColor = .white
        titleLbl.font = .systemFont(ofSize: 13, weight: .regular)
        titleLbl.isUserInteractionEnabled = false
        addSubview(titleLbl)

        valueLbl.font = .systemFont(ofSize: 12.5, weight: .regular)
        valueLbl.textAlignment = .right
        valueLbl.lineBreakMode = .byTruncatingTail
        valueLbl.isUserInteractionEnabled = false
        addSubview(valueLbl)

        arrowLbl.text = ">"
        arrowLbl.textColor = UIColor.white.withAlphaComponent(0.55)
        arrowLbl.font = .systemFont(ofSize: 13, weight: .medium)
        arrowLbl.textAlignment = .right
        arrowLbl.isUserInteractionEnabled = false
        addSubview(arrowLbl)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, value: String, titleColor: UIColor = .white, valueColor: UIColor) {
        titleLbl.text = title
        titleLbl.textColor = titleColor
        valueLbl.text = value
        valueLbl.textColor = valueColor
        setNeedsLayout()
    }

    override var isHighlighted: Bool {
        didSet {
            backgroundColor = isHighlighted ? UIColor(hex: "262930") : UIColor(hex: "17181B")
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let padX: CGFloat = 10
        let h = bounds.height
        let arrowW: CGFloat = 12
        arrowLbl.frame = CGRect(x: bounds.width - padX - arrowW, y: 0, width: arrowW, height: h)

        let titleSize = titleLbl.sizeThatFits(CGSize(width: bounds.width * 0.58, height: h))
        let titleW = min(bounds.width * 0.58, ceil(titleSize.width) + 2)
        titleLbl.frame = CGRect(x: padX, y: 0, width: titleW, height: h)

        let valX = titleLbl.frame.maxX + 6
        let valW = max(0, arrowLbl.frame.minX - valX - 4)
        valueLbl.frame = CGRect(x: valX, y: 0, width: valW, height: h)
    }
}

// MARK: - 共享：统一影视仓居中白色浮层弹窗组件（单选 / 输入 / 确认 / 诊断信息）

final class TVBoxOptionDialog: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let dialogTitle: String
    private let options: [String]
    private let selectedIndex: Int
    private let extraActionTitle: String?
    private let onExtraAction: (() -> Void)?
    private let onSelect: (Int) -> Void

    private let dimView = UIView()
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let extraButton = UIButton(type: .system)

    init(title: String,
         options: [String],
         selectedIndex: Int,
         extraActionTitle: String? = nil,
         onExtraAction: (() -> Void)? = nil,
         onSelect: @escaping (Int) -> Void) {
        self.dialogTitle = title
        self.options = options
        self.selectedIndex = selectedIndex
        self.extraActionTitle = extraActionTitle
        self.onExtraAction = onExtraAction
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.56)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 10
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        titleLabel.text = dialogTitle
        titleLabel.textColor = UIColor(hex: "222222")
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textAlignment = .center
        cardView.addSubview(titleLabel)

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.insetsContentViewsToSafeArea = false
        tableView.rowHeight = 42
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(TVBoxOptionRowCell.self, forCellReuseIdentifier: "opt")
        cardView.addSubview(tableView)

        if let extra = extraActionTitle {
            extraButton.setTitle(extra, for: .normal)
            extraButton.setTitleColor(UIColor(hex: "1890FF"), for: .normal)
            extraButton.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .medium)
            extraButton.layer.cornerRadius = 5
            extraButton.layer.borderWidth = 1
            extraButton.layer.borderColor = UIColor(hex: "1890FF").cgColor
            extraButton.addTarget(self, action: #selector(extraTapped), for: .touchUpInside)
            cardView.addSubview(extraButton)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds
        let pad: CGFloat = 16
        let titleH: CGFloat = 24
        let extraH: CGFloat = extraActionTitle == nil ? 0 : 38
        let extraGap: CGFloat = extraActionTitle == nil ? 0 : 10
        let maxListH = max(120, view.bounds.height - 140 - extraH)
        let listH = min(maxListH, CGFloat(options.count) * 42)
        let cardW = min(380, view.bounds.width - 120)
        let cardH = pad + titleH + 12 + listH + extraGap + extraH + pad
        cardView.frame = CGRect(x: (view.bounds.width - cardW) / 2,
                                y: (view.bounds.height - cardH) / 2,
                                width: cardW, height: cardH)
        titleLabel.frame = CGRect(x: pad, y: pad, width: cardW - pad * 2, height: titleH)
        tableView.frame = CGRect(x: pad, y: titleLabel.frame.maxY + 12, width: cardW - pad * 2, height: listH)
        if extraActionTitle != nil {
            extraButton.frame = CGRect(x: pad, y: tableView.frame.maxY + extraGap, width: cardW - pad * 2, height: extraH)
        }
    }

    @objc private func dismissSelf() { dismiss(animated: false) }
    @objc private func extraTapped() { dismiss(animated: false) { [weak self] in self?.onExtraAction?() } }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { options.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "opt", for: indexPath) as! TVBoxOptionRowCell
        cell.configure(title: options[indexPath.row], isSelected: indexPath.row == selectedIndex)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        dismiss(animated: false) { [weak self] in self?.onSelect(indexPath.row) }
    }
}

private final class TVBoxOptionRowCell: UITableViewCell {
    private let bgBox = UIView()
    private let titleLabel = UILabel()
    private let checkIcon = UIImageView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        bgBox.layer.cornerRadius = 5
        bgBox.clipsToBounds = true
        contentView.addSubview(bgBox)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        titleLabel.textAlignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        bgBox.addSubview(titleLabel)

        let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        checkIcon.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: cfg)
        checkIcon.tintColor = UIColor(hex: "FF9500")
        bgBox.addSubview(checkIcon)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, isSelected: Bool) {
        titleLabel.text = title
        bgBox.backgroundColor = isSelected ? UIColor(hex: "1890FF") : UIColor(hex: "666A70")
        checkIcon.isHidden = !isSelected
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        bgBox.alpha = highlighted ? 0.72 : 1.0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        bgBox.frame = contentView.bounds.insetBy(dx: 0, dy: 3)
        let iconSide: CGFloat = 18
        checkIcon.frame = CGRect(x: bgBox.bounds.width - iconSide - 10,
                                 y: (bgBox.bounds.height - iconSide) / 2,
                                 width: iconSide, height: iconSide)
        titleLabel.frame = bgBox.bounds.insetBy(dx: 28, dy: 0)
    }
}

final class TVBoxInputDialog: UIViewController {
    private let dialogTitle: String
    private let placeholder: String
    private let initialText: String
    private let showClear: Bool
    private let clearTitle: String
    private let onConfirm: (String) -> Void

    private let dimView = UIView()
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let textField = UITextField()
    private let pasteButton = UIButton(type: .system)
    private let clearButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let confirmButton = UIButton(type: .system)

    init(title: String,
         placeholder: String,
         initialText: String,
         showClear: Bool,
         clearTitle: String = "清除",
         onConfirm: @escaping (String) -> Void) {
        self.dialogTitle = title
        self.placeholder = placeholder
        self.initialText = initialText
        self.showClear = showClear
        self.clearTitle = clearTitle
        self.onConfirm = onConfirm
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.56)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 10
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        titleLabel.text = dialogTitle
        titleLabel.textColor = UIColor(hex: "222222")
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textAlignment = .center
        cardView.addSubview(titleLabel)

        textField.text = initialText
        textField.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: UIColor(hex: "8E8E93")]
        )
        textField.textColor = UIColor(hex: "222222")
        textField.font = .systemFont(ofSize: 13.5)
        textField.backgroundColor = UIColor(hex: "F2F3F5")
        textField.layer.cornerRadius = 6
        textField.layer.borderWidth = 1
        textField.layer.borderColor = UIColor(hex: "DCDCE0").cgColor
        textField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        textField.leftViewMode = .always
        textField.clearButtonMode = .whileEditing
        textField.autocapitalizationType = .none
        textField.autocorrectionType = .no
        cardView.addSubview(textField)

        styleBtn(pasteButton, title: "粘贴", bg: UIColor(hex: "666A70"))
        pasteButton.addTarget(self, action: #selector(pasteTapped), for: .touchUpInside)
        cardView.addSubview(pasteButton)

        if showClear {
            styleBtn(clearButton, title: clearTitle, bg: UIColor(hex: "D9534F"))
            clearButton.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
            cardView.addSubview(clearButton)
        }

        styleBtn(cancelButton, title: "取消", bg: UIColor(hex: "8E8E93"))
        cancelButton.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)
        cardView.addSubview(cancelButton)

        styleBtn(confirmButton, title: "确定", bg: UIColor(hex: "1890FF"))
        confirmButton.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)
        cardView.addSubview(confirmButton)
    }

    private func styleBtn(_ b: UIButton, title: String, bg: UIColor) {
        b.setTitle(title, for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .medium)
        b.backgroundColor = bg
        b.layer.cornerRadius = 5
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds
        let cardW = min(440, view.bounds.width - 100)
        let cardH: CGFloat = 166
        cardView.frame = CGRect(x: (view.bounds.width - cardW) / 2,
                                y: (view.bounds.height - cardH) / 2,
                                width: cardW, height: cardH)
        let pad: CGFloat = 18
        titleLabel.frame = CGRect(x: pad, y: 16, width: cardW - pad * 2, height: 24)
        textField.frame = CGRect(x: pad, y: 54, width: cardW - pad * 2, height: 40)

        let btns: [UIButton] = showClear ? [pasteButton, clearButton, cancelButton, confirmButton] : [pasteButton, cancelButton, confirmButton]
        let gap: CGFloat = 10
        let btnW = floor((cardW - pad * 2 - gap * CGFloat(btns.count - 1)) / CGFloat(btns.count))
        for (i, b) in btns.enumerated() {
            b.frame = CGRect(x: pad + CGFloat(i) * (btnW + gap), y: 112, width: btnW, height: 36)
        }
    }

    @objc private func pasteTapped() { if let s = UIPasteboard.general.string { textField.text = s } }
    @objc private func clearTapped() {
        textField.text = ""
        dismiss(animated: false) { [weak self] in self?.onConfirm("") }
    }
    @objc private func confirmTapped() {
        let text = textField.text ?? ""
        dismiss(animated: false) { [weak self] in self?.onConfirm(text) }
    }
    @objc private func dismissSelf() { dismiss(animated: false) }
}

final class TVBoxConfirmDialog: UIViewController {
    private let dialogTitle: String
    private let message: String
    private let confirmTitle: String
    private let isDestructive: Bool
    private let onConfirm: () -> Void

    private let dimView = UIView()
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let cancelButton = UIButton(type: .system)
    private let confirmButton = UIButton(type: .system)

    init(title: String, message: String, confirmTitle: String, isDestructive: Bool, onConfirm: @escaping () -> Void) {
        self.dialogTitle = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.isDestructive = isDestructive
        self.onConfirm = onConfirm
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.56)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 10
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        titleLabel.text = dialogTitle
        titleLabel.textColor = UIColor(hex: "222222")
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textAlignment = .center
        cardView.addSubview(titleLabel)

        messageLabel.text = message
        messageLabel.textColor = UIColor(hex: "555555")
        messageLabel.font = .systemFont(ofSize: 13.5)
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        cardView.addSubview(messageLabel)

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.setTitleColor(.white, for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        cancelButton.backgroundColor = UIColor(hex: "666A70")
        cancelButton.layer.cornerRadius = 5
        cancelButton.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)
        cardView.addSubview(cancelButton)

        confirmButton.setTitle(confirmTitle, for: .normal)
        confirmButton.setTitleColor(.white, for: .normal)
        confirmButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        confirmButton.backgroundColor = isDestructive ? UIColor(hex: "E53935") : UIColor(hex: "1890FF")
        confirmButton.layer.cornerRadius = 5
        confirmButton.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)
        cardView.addSubview(confirmButton)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds
        let cardW = min(360, view.bounds.width - 120)
        let cardH: CGFloat = 156
        cardView.frame = CGRect(x: (view.bounds.width - cardW) / 2,
                                y: (view.bounds.height - cardH) / 2,
                                width: cardW, height: cardH)
        let pad: CGFloat = 18
        titleLabel.frame = CGRect(x: pad, y: 18, width: cardW - pad * 2, height: 24)
        messageLabel.frame = CGRect(x: pad, y: 50, width: cardW - pad * 2, height: 42)
        let btnW = (cardW - pad * 2 - 12) / 2
        cancelButton.frame = CGRect(x: pad, y: 104, width: btnW, height: 36)
        confirmButton.frame = CGRect(x: cancelButton.frame.maxX + 12, y: 104, width: btnW, height: 36)
    }

    @objc private func confirmTapped() { dismiss(animated: false) { [weak self] in self?.onConfirm() } }
    @objc private func dismissSelf() { dismiss(animated: false) }
}

final class TVBoxInfoDialog: UIViewController {
    private let dialogTitle: String
    private let message: String

    private let dimView = UIView()
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let textView = UITextView()
    private let okButton = UIButton(type: .system)

    init(title: String, message: String) {
        self.dialogTitle = title
        self.message = message
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.56)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 10
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        titleLabel.text = dialogTitle
        titleLabel.textColor = UIColor(hex: "222222")
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textAlignment = .center
        cardView.addSubview(titleLabel)

        textView.text = message
        textView.textColor = UIColor(hex: "333333")
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.backgroundColor = UIColor(hex: "F5F6F8")
        textView.layer.cornerRadius = 6
        textView.isEditable = false
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        cardView.addSubview(textView)

        okButton.setTitle("确定", for: .normal)
        okButton.setTitleColor(.white, for: .normal)
        okButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        okButton.backgroundColor = UIColor(hex: "1890FF")
        okButton.layer.cornerRadius = 5
        okButton.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)
        cardView.addSubview(okButton)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dimView.frame = view.bounds
        let cardW = min(480, view.bounds.width - 100)
        let cardH = min(300, view.bounds.height - 70)
        cardView.frame = CGRect(x: (view.bounds.width - cardW) / 2,
                                y: (view.bounds.height - cardH) / 2,
                                width: cardW, height: cardH)
        let pad: CGFloat = 16
        titleLabel.frame = CGRect(x: pad, y: 14, width: cardW - pad * 2, height: 24)
        okButton.frame = CGRect(x: (cardW - 120) / 2, y: cardH - 14 - 36, width: 120, height: 36)
        textView.frame = CGRect(x: pad, y: 46, width: cardW - pad * 2, height: max(60, okButton.frame.minY - 56))
    }

    @objc private func dismissSelf() { dismiss(animated: false) }
}
