import UIKit

/// tvOS 文件查看器公共基类(音频/电子书/图片/下载):自定义头部(返回 + 标题)。
/// 对齐 iOS `FileBaseViewController`;tvOS 导航栏隐藏,头部即唯一返回入口。
/// 阅读器等亮色子类可覆盖 `headerForeground` / `backButtonFill` 换黑字。
class TVFileBaseViewController: UIViewController {
    let source: SourceBean
    let video: Movie.Video

    /// 头部文字颜色,子类按自身明暗主题覆盖(默认深色背景下的白色)
    var headerForeground: UIColor { .white }
    /// 返回按钮底色,子类可覆盖(亮色主题换成暗色)
    var backButtonFill: UIColor { UIColor.white.withAlphaComponent(0.1) }

    private let backButton: UIButton = {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        b.setTitle(" 返回", for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        b.layer.cornerRadius = 10
        b.contentEdgeInsets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 16)
        b.addTarget(nil, action: #selector(goBack), for: .primaryActionTriggered)
        return b
    }()

    /// 头部标题,子类可读;需要随内容切换(图片翻页等)时调用 setHeaderTitle(_:)
    private(set) var headerTitleLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 22, weight: .bold)
        l.lineBreakMode = .byTruncatingMiddle
        return l
    }()

    init(source: SourceBean, video: Movie.Video) {
        self.source = source
        self.video = video
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        LogManager.lifecycle(String(describing: Self.self), #function)
        super.viewDidLoad()
        view.backgroundColor = UIColor(hex: "0d0d1a")
        backButton.tintColor = headerForeground
        backButton.setTitleColor(headerForeground, for: .normal)
        backButton.backgroundColor = backButtonFill
        backButton.addTarget(self, action: #selector(goBack), for: .primaryActionTriggered)
        headerTitleLabel.text = video.name
        headerTitleLabel.textColor = headerForeground
        [backButton, headerTitleLabel].forEach { view.addSubview($0) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        backButton.frame = CGRect(x: 24, y: 16, width: 118, height: 46)
        headerTitleLabel.frame = CGRect(x: backButton.frame.maxX + 20, y: 16,
                                        width: max(0, view.bounds.width - backButton.frame.maxX - 60),
                                        height: 46)
    }

    /// 内容区起始 Y(头部返回栏之下)
    var contentTop: CGFloat { 80 }

    /// 更新头部标题(图片浏览翻页显示当前文件名等)
    func setHeaderTitle(_ text: String) {
        headerTitleLabel.text = text
    }

    @objc private func goBack() {
        LogManager.action(String(describing: Self.self), "返回")
        navigationController?.popViewController(animated: true)
    }
}
