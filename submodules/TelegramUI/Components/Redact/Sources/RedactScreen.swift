import Foundation
import UIKit
import AsyncDisplayKit
import Display

/// The screen's colours, taken from the user's Telegram theme by the chat controller.
public struct RedactChrome {
    public let isDark: Bool
    public let background: UIColor
    public let surface: UIColor
    public let text: UIColor
    public let secondary: UIColor
    public let accent: UIColor
    public let onAccent: UIColor
    public let separator: UIColor
    public let dim: UIColor
    public let switchOn: UIColor
    public let sectionHeader: UIColor
    public let placeholder: UIColor

    public init(isDark: Bool, background: UIColor, surface: UIColor, text: UIColor, secondary: UIColor, accent: UIColor, onAccent: UIColor, separator: UIColor, dim: UIColor, switchOn: UIColor, sectionHeader: UIColor, placeholder: UIColor) {
        self.switchOn = switchOn
        self.sectionHeader = sectionHeader
        self.placeholder = placeholder
        self.isDark = isDark
        self.background = background
        self.surface = surface
        self.text = text
        self.secondary = secondary
        self.accent = accent
        self.onAccent = onAccent
        self.separator = separator
        self.dim = dim
    }
}

/// Short texture ticks while brushing, a firmer one for a held message.
final class RedactHaptics {
    private let light = UIImpactFeedbackGenerator(style: .light)
    private let medium = UIImpactFeedbackGenerator(style: .medium)
    private let soft = UIImpactFeedbackGenerator(style: .soft)
    private let selection = UISelectionFeedbackGenerator()
    private var lastTick: CFTimeInterval = 0.0

    func prepare() {
        self.light.prepare()
        self.selection.prepare()
    }

    /// Throttled, so a fast stroke reads as texture rather than a buzz.
    func tick() {
        let now = CACurrentMediaTime()
        guard now - self.lastTick > 0.04 else {
            return
        }
        self.lastTick = now
        self.light.impactOccurred(intensity: 0.65)
        self.light.prepare()
    }

    func hold() {
        self.medium.impactOccurred(intensity: 0.85)
    }

    func soften() {
        self.soft.impactOccurred(intensity: 0.5)
    }

    func select() {
        self.selection.selectionChanged()
        self.selection.prepare()
    }
}

/// Redact: share selected messages as an image of the chat, with people renamed
/// "Person 1", "Person 2"… and contact details under Telegram's spoiler.
public final class RedactScreen: ViewController {
    private let editor: RedactEditor
    private let preview: RedactPreview
    private let chrome: RedactChrome
    private let themes: [RedactThemeOption]
    private let share: (Int) -> Void
    private var screenView: RedactScreenView?
    private var didAppear = false

    /// - Parameters:
    ///   - preview: draws the conversation with Telegram's renderer.
    ///   - themes: the looks offered for the image; the first is the chat's own.
    ///   - share: called with the number of images when Share is tapped. The images themselves are drawn
    ///     later, with `renderPages`, once the user has picked where they go.
    public init(editor: RedactEditor, preview: RedactPreview, chrome: RedactChrome, themes: [RedactThemeOption], share: @escaping (Int) -> Void) {
        self.editor = editor
        self.preview = preview
        self.chrome = chrome
        self.themes = themes
        self.share = share
        super.init(navigationBarPresentationData: nil)
        self.statusBar.statusBarStyle = .Ignore
        self.blocksBackgroundWhenInOverlay = true
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override public func loadDisplayNode() {
        let editor = self.editor
        let preview = self.preview
        let chrome = self.chrome
        let themes = self.themes
        self.displayNode = ASDisplayNode(viewBlock: {
            return RedactScreenView(editor: editor, preview: preview, chrome: chrome, themes: themes)
        }, didLoad: nil)
        self.displayNodeDidLoad()
        self.screenView = self.displayNode.view as? RedactScreenView
        self.screenView?.close = { [weak self] in
            self?.dismissAnimated()
        }
        self.screenView?.nightModeChanged = self.nightModeChanged
        self.screenView?.setNightModeButton(self.isNightMode)
        self.screenView?.shareTapped = { [weak self] count in
            self?.share(count)
        }
    }

    override public func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let top = max(layout.statusBarHeight ?? 0.0, layout.safeInsets.top)
        let bottom = max(layout.intrinsicInsets.bottom, layout.safeInsets.bottom)
        self.screenView?.update(size: layout.size, top: top, bottom: bottom, sideInsets: layout.safeInsets.left)
    }

    override public func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !self.didAppear {
            self.didAppear = true
            self.screenView?.animateIn()
        }
    }

    /// Replaces a theme's thumbnail once Telegram has drawn its preview.
    public func updateThemeThumbnail(index: Int, image: UIImage) {
        self.screenView?.updateThemeThumbnail(index: index, image: image)
    }

    /// Swaps the offered looks (day and night sets), keeping the same position selected.
    public func setThemes(_ themes: [RedactThemeOption]) {
        self.screenView?.setThemes(themes)
    }

    /// Called when the moon button switches every theme to its night or day version.
    public var nightModeChanged: ((Bool) -> Void)? {
        didSet {
            self.screenView?.nightModeChanged = self.nightModeChanged
        }
    }

    public var isNightMode: Bool = false

    /// Closes the sheet once the image has been sent or saved.
    public func finish() {
        self.dismissAnimated()
    }

    /// Steps out of sight at once (the user is back in the chat) while the images are drawn behind it.
    public func hideForSending() {
        self.screenView?.hideForSending()
    }

    /// Draws the final images, one per page, then calls back on the main queue.
    public func renderPages(completion: @escaping ([UIImage]) -> Void) {
        guard let screenView = self.screenView else {
            completion([])
            return
        }
        screenView.renderPages(completion: completion)
    }

    /// Removes the screen with no animation, after `hideForSending`.
    public func finishImmediately() {
        self.presentingViewController?.dismiss(animated: false, completion: nil)
        self.dismiss()
    }

    private func dismissAnimated() {
        self.screenView?.animateOut { [weak self] in
            self?.presentingViewController?.dismiss(animated: false, completion: nil)
            self?.dismiss()
        }
    }
}

// MARK: - Theme carousel

/// One theme in the carousel, drawn like a card in Telegram's Chat Themes.
private final class RedactThemeItem: UIControl {
    let imageView = UIImageView()
    private let ring = CAShapeLayer()
    private let label = UILabel()
    private let emojiLabel = UILabel()
    private let chrome: RedactChrome
    static let iconSize = CGSize(width: 82.0, height: 108.0)

    init(option: RedactThemeOption, chrome: RedactChrome) {
        self.chrome = chrome
        super.init(frame: .zero)
        self.imageView.contentMode = .scaleAspectFill
        self.imageView.layer.cornerRadius = 15.0
        self.imageView.layer.cornerCurve = .continuous
        self.imageView.clipsToBounds = true
        self.imageView.isUserInteractionEnabled = false
        self.addSubview(self.imageView)
        self.emojiLabel.font = UIFont.systemFont(ofSize: 26.0)
        self.emojiLabel.textAlignment = .center
        self.emojiLabel.isUserInteractionEnabled = false
        self.emojiLabel.layer.shadowColor = UIColor.black.cgColor
        self.emojiLabel.layer.shadowOpacity = 0.15
        self.emojiLabel.layer.shadowRadius = 3.0
        self.emojiLabel.layer.shadowOffset = CGSize(width: 0.0, height: 1.0)
        self.addSubview(self.emojiLabel)
        self.ring.fillColor = nil
        self.ring.strokeColor = chrome.accent.cgColor
        self.ring.lineWidth = 2.5
        self.ring.opacity = 0.0
        self.layer.addSublayer(self.ring)
        self.label.font = UIFont.systemFont(ofSize: 13.0)
        self.label.textColor = chrome.text
        self.label.textAlignment = .center
        self.label.adjustsFontSizeToFitWidth = true
        self.label.minimumScaleFactor = 0.75
        self.label.isUserInteractionEnabled = false
        self.addSubview(self.label)
        self.isAccessibilityElement = true
        self.update(option: option)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(option: RedactThemeOption) {
        self.imageView.image = option.thumbnail
        self.emojiLabel.text = option.emoji
        self.label.text = option.emoji == nil ? option.name : nil
        self.accessibilityLabel = option.emoji.map { "\($0) theme" } ?? option.name
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: self.isHighlighted ? 0.1 : 0.35, delay: 0.0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0.0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
            }
        }
    }

    func setSelected(_ selected: Bool, animated: Bool) {
        self.accessibilityTraits = selected ? [.button, .selected] : .button
        let changes = {
            self.label.textColor = selected ? self.chrome.accent : self.chrome.text
            self.label.font = selected ? UIFont.systemFont(ofSize: 13.0, weight: .semibold) : UIFont.systemFont(ofSize: 13.0)
            // The selected card sits inside its ring, as in Telegram.
            self.imageView.transform = selected ? CGAffineTransform(scaleX: 0.9, y: 0.92) : .identity
        }
        if animated {
            UIView.animate(withDuration: 0.45, delay: 0.0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0.0, options: [.beginFromCurrentState], animations: changes)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = self.ring.presentation()?.opacity ?? self.ring.opacity
            fade.toValue = selected ? 1.0 : 0.0
            fade.duration = 0.2
            self.ring.add(fade, forKey: "opacity")
            if selected && !UIAccessibility.isReduceMotionEnabled {
                // The theme's emoji hops, as when picking a chat theme.
                self.emojiLabel.transform = CGAffineTransform(translationX: 0.0, y: -10.0).scaledBy(x: 1.35, y: 1.35)
                UIView.animate(withDuration: 0.6, delay: 0.0, usingSpringWithDamping: 0.45, initialSpringVelocity: 0.0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                    self.emojiLabel.transform = .identity
                })
            }
        } else {
            changes()
        }
        self.ring.opacity = selected ? 1.0 : 0.0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = RedactThemeItem.iconSize
        self.imageView.bounds = CGRect(origin: .zero, size: size)
        self.imageView.center = CGPoint(x: self.bounds.midX, y: size.height / 2.0)
        self.ring.frame = CGRect(x: self.bounds.midX - size.width / 2.0, y: 0.0, width: size.width, height: size.height)
        self.ring.path = UIBezierPath(roundedRect: CGRect(x: 0.0, y: 0.0, width: size.width, height: size.height), cornerRadius: 15.0).cgPath
        self.emojiLabel.frame = CGRect(x: 0.0, y: size.height - 38.0, width: self.bounds.width, height: 30.0)
        self.label.frame = CGRect(x: -4.0, y: size.height + 6.0, width: self.bounds.width + 8.0, height: 16.0)
    }
}

// MARK: - List rows (Telegram's grouped list style)

private final class RedactSection: UIView {
    let header = UILabel()
    let footer = UILabel()
    let card = UIView()
    private(set) var rows: [UIView] = []
    private var separators: [UIView] = []
    private let chrome: RedactChrome

    init(header: String?, footer: String?, chrome: RedactChrome) {
        self.chrome = chrome
        super.init(frame: .zero)
        self.header.text = header?.uppercased()
        self.header.font = UIFont.systemFont(ofSize: 13.0)
        self.header.textColor = chrome.sectionHeader
        self.header.isHidden = header == nil
        self.addSubview(self.header)
        self.card.backgroundColor = chrome.surface
        self.card.layer.cornerRadius = 26.0
        self.card.layer.cornerCurve = .continuous
        self.card.clipsToBounds = true
        self.addSubview(self.card)
        self.footer.text = footer
        self.footer.numberOfLines = 0
        self.footer.font = UIFont.systemFont(ofSize: 13.0)
        self.footer.textColor = chrome.sectionHeader
        self.footer.isHidden = footer == nil
        self.addSubview(self.footer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setRows(_ rows: [UIView]) {
        self.rows.forEach { $0.removeFromSuperview() }
        self.separators.forEach { $0.removeFromSuperview() }
        self.separators.removeAll()
        self.rows = rows
        for (index, row) in rows.enumerated() {
            self.card.addSubview(row)
            if index > 0 {
                let separator = UIView()
                separator.backgroundColor = self.chrome.separator
                self.card.addSubview(separator)
                self.separators.append(separator)
            }
        }
    }

    /// Lays the section out at a width and returns its height.
    func layout(width: CGFloat) -> CGFloat {
        var y: CGFloat = 0.0
        if !self.header.isHidden {
            self.header.frame = CGRect(x: 16.0, y: 0.0, width: width - 32.0, height: 18.0)
            y += 25.0
        }
        var rowY: CGFloat = 0.0
        for (index, row) in self.rows.enumerated() {
            let height: CGFloat = 44.0
            row.frame = CGRect(x: 0.0, y: rowY, width: width, height: height)
            if index > 0 {
                let inset: CGFloat = (row is RedactPersonRow) ? 58.0 : 16.0
                self.separators[index - 1].frame = CGRect(x: inset, y: rowY, width: width - inset, height: 1.0 / UIScreen.main.scale)
            }
            rowY += height
        }
        self.card.frame = CGRect(x: 0.0, y: y, width: width, height: rowY)
        y += rowY
        if !self.footer.isHidden {
            let size = self.footer.sizeThatFits(CGSize(width: width - 32.0, height: .greatestFiniteMagnitude))
            self.footer.frame = CGRect(x: 16.0, y: y + 7.0, width: width - 32.0, height: ceil(size.height))
            y += 7.0 + ceil(size.height)
        }
        return y
    }
}

/// A row with a title and a switch, as in Telegram's settings.
private final class RedactSwitchRow: UIView {
    let titleLabel = UILabel()
    let toggle = UISwitch()
    var changed: ((Bool) -> Void)?

    init(title: String, isOn: Bool, chrome: RedactChrome) {
        super.init(frame: .zero)
        self.titleLabel.text = title
        self.titleLabel.font = UIFont.systemFont(ofSize: 17.0)
        self.titleLabel.textColor = chrome.text
        self.addSubview(self.titleLabel)
        self.toggle.isOn = isOn
        self.toggle.onTintColor = chrome.switchOn
        self.toggle.addTarget(self, action: #selector(self.switched), for: .valueChanged)
        self.addSubview(self.toggle)
        self.isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func switched() {
        self.changed?(self.toggle.isOn)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let switchSize = self.toggle.intrinsicContentSize
        self.toggle.frame = CGRect(x: self.bounds.width - 16.0 - switchSize.width, y: (self.bounds.height - switchSize.height) / 2.0, width: switchSize.width, height: switchSize.height)
        self.titleLabel.frame = CGRect(x: 16.0, y: 0.0, width: self.toggle.frame.minX - 24.0, height: self.bounds.height)
    }
}

/// Telegram's liquid glass (iOS 26), or a material blur on older systems.
enum RedactGlass {
    static func make(tint: UIColor?, interactive: Bool, fallback: UIColor) -> UIVisualEffectView {
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect(style: .regular)
            effect.tintColor = tint
            effect.isInteractive = interactive
            let view = UIVisualEffectView(effect: effect)
            view.isUserInteractionEnabled = false
            return view
        }
        let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        view.backgroundColor = tint ?? fallback
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        return view
    }
}

/// A person in the selection: Telegram's coloured initial, their name, and whether the image hides them.
private final class RedactPersonRow: UIView {
    let personId: String
    let toggle = UISwitch()
    private let avatar = UILabel()
    private let titleLabel = UILabel()
    var changed: ((Bool) -> Void)?

    init(personId: String, name: String, colorIndex: Int, chrome: RedactChrome) {
        self.personId = personId
        super.init(frame: .zero)
        let colors: [UInt32] = [0xFF516A, 0xFFA85C, 0x665FFF, 0x54CB68, 0x28C9B7, 0x2A9EF1, 0xD669ED]
        self.avatar.backgroundColor = UIColor(rgb: colors[colorIndex % colors.count])
        self.avatar.text = name.split(separator: " ").prefix(2).compactMap { $0.first }.map(String.init).joined().uppercased()
        self.avatar.textColor = .white
        self.avatar.font = UIFont.systemFont(ofSize: 13.0, weight: .semibold)
        self.avatar.textAlignment = .center
        self.avatar.layer.cornerRadius = 15.0
        self.avatar.clipsToBounds = true
        self.addSubview(self.avatar)
        self.titleLabel.text = name
        self.titleLabel.font = UIFont.systemFont(ofSize: 17.0)
        self.titleLabel.textColor = chrome.text
        self.addSubview(self.titleLabel)
        self.toggle.onTintColor = chrome.switchOn
        self.toggle.addTarget(self, action: #selector(self.switched), for: .valueChanged)
        self.addSubview(self.toggle)
        self.toggle.accessibilityLabel = "Hide \(name)"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func switched() {
        self.changed?(self.toggle.isOn)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.avatar.frame = CGRect(x: 16.0, y: (self.bounds.height - 30.0) / 2.0, width: 30.0, height: 30.0)
        let switchSize = self.toggle.intrinsicContentSize
        self.toggle.frame = CGRect(x: self.bounds.width - 16.0 - switchSize.width, y: (self.bounds.height - switchSize.height) / 2.0, width: switchSize.width, height: switchSize.height)
        self.titleLabel.frame = CGRect(x: 58.0, y: 0.0, width: self.toggle.frame.minX - 66.0, height: self.bounds.height)
    }
}

// MARK: - Screen view

final class RedactScreenView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let editor: RedactEditor
    private let preview: RedactPreview
    private let chrome: RedactChrome
    private var themes: [RedactThemeOption]
    private var themeIndex = 0
    private let haptics = RedactHaptics()
    private let dimView = UIView()
    private let sheet = UIView()
    private let cancelButton = UIButton(type: .custom)
    private let cancelGlass: UIVisualEffectView
    private let compareGlass: UIVisualEffectView
    private let shareGlass: UIVisualEffectView
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let compareButton = UIButton(type: .custom)
    private let previewScroll = UIScrollView()
    private let previewContainer = UIView()
    private let settingsScroll = UIScrollView()
    private let settingsDivider = UIView()
    private let themeHeader = UILabel()
    private let themeStrip = UIScrollView()
    private let nightButton = UIButton(type: .custom)
    private var nightGlass: UIVisualEffectView?
    private var isNight = false
    var nightModeChanged: ((Bool) -> Void)?
    private var themeItems: [RedactThemeItem] = []
    private let appearanceSection: RedactSection
    private let peopleSection: RedactSection
    private let spoilerSection: RedactSection
    private let photosRow: RedactSwitchRow
    private let timesRow: RedactSwitchRow
    private let namesRow: RedactSwitchRow
    private var personRows: [RedactPersonRow] = []
    private let detailsRow: RedactSwitchRow
    private let bottomPanel = UIView()
    private let shareButton = UIButton(type: .custom)
    private let shareSpinner = UIActivityIndicatorView(style: .medium)
    private let brushGesture = UIPanGestureRecognizer()

    var close: (() -> Void)?
    var shareTapped: ((Int) -> Void)?

    private var size = CGSize()
    private var top: CGFloat = 0.0
    private var bottom: CGFloat = 0.0
    private var sideInsets: CGFloat = 0.0
    private var keyboardHeight: CGFloat = 0.0
    private weak var dragGesture: UIPanGestureRecognizer?

    private var brushCovering: Bool?
    private var brushTouched = Set<String>()
    private var brushLast: CGPoint?

    // Undo: every change can be taken back, one step at a time.
    private let undoButton = UIButton(type: .custom)
    private let undoGlass: UIVisualEffectView
    private var undoStack: [RedactEditor.Snapshot] = []
    private var committed: RedactEditor.Snapshot
    private var isStroking = false
    private var undoVisible = false

    init(editor: RedactEditor, preview: RedactPreview, chrome: RedactChrome, themes: [RedactThemeOption]) {
        self.editor = editor
        self.preview = preview
        self.chrome = chrome
        self.themes = themes
        let options = editor.state.options
        self.photosRow = RedactSwitchRow(title: "Show Profile Photos", isOn: options.showPhotos, chrome: chrome)
        self.timesRow = RedactSwitchRow(title: "Show Time", isOn: options.showTimes, chrome: chrome)
        self.namesRow = RedactSwitchRow(title: "Hide Everyone", isOn: editor.allPeopleHidden, chrome: chrome)
        self.detailsRow = RedactSwitchRow(title: "Spoiler Links & Numbers", isOn: options.details, chrome: chrome)
        self.appearanceSection = RedactSection(header: nil, footer: nil, chrome: chrome)
        self.peopleSection = RedactSection(header: "People", footer: "Tap a photo or name in the preview to hide that person.", chrome: chrome)
        self.cancelGlass = RedactGlass.make(tint: nil, interactive: true, fallback: chrome.surface)
        self.compareGlass = RedactGlass.make(tint: nil, interactive: true, fallback: chrome.surface)
        self.shareGlass = RedactGlass.make(tint: chrome.accent, interactive: true, fallback: chrome.accent)
        self.spoilerSection = RedactSection(header: "Spoilers", footer: "Tap words or photos to hide them. Hold a message to leave it out.", chrome: chrome)
        self.undoGlass = RedactGlass.make(tint: nil, interactive: true, fallback: chrome.surface)
        self.committed = editor.snapshot
        super.init(frame: .zero)

        self.dimView.backgroundColor = chrome.dim
        self.dimView.alpha = 0.0
        self.dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.closePressed)))
        self.addSubview(self.dimView)

        self.sheet.backgroundColor = chrome.background
        // A floating card, like Telegram's share sheet on iOS 26.
        self.sheet.layer.cornerRadius = 40.0
        self.sheet.layer.cornerCurve = .continuous
        self.sheet.clipsToBounds = true
        self.addSubview(self.sheet)

        self.cancelButton.insertSubview(self.cancelGlass, at: 0)
        self.cancelButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17.0, weight: .semibold)), for: .normal)
        self.cancelButton.tintColor = chrome.text
        self.cancelButton.accessibilityLabel = "Cancel"
        self.cancelButton.addTarget(self, action: #selector(self.closePressed), for: .touchUpInside)
        self.sheet.addSubview(self.cancelButton)

        self.titleLabel.text = "Share as Image"
        self.titleLabel.font = UIFont.systemFont(ofSize: 17.0, weight: .semibold)
        self.titleLabel.textColor = chrome.text
        self.titleLabel.textAlignment = .center
        self.titleLabel.accessibilityTraits = .header
        self.sheet.addSubview(self.titleLabel)

        self.subtitleLabel.font = UIFont.systemFont(ofSize: 13.0)
        self.subtitleLabel.textColor = chrome.secondary
        self.subtitleLabel.textAlignment = .center
        self.sheet.addSubview(self.subtitleLabel)

        self.compareButton.insertSubview(self.compareGlass, at: 0)
        self.compareButton.setImage(UIImage(systemName: "eye", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17.0, weight: .semibold)), for: .normal)
        self.compareButton.tintColor = chrome.text
        self.compareButton.accessibilityLabel = "Hold to see the original"
        self.compareButton.addTarget(self, action: #selector(self.compareDown), for: .touchDown)
        self.compareButton.addTarget(self, action: #selector(self.compareUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        self.sheet.addSubview(self.compareButton)

        self.previewScroll.showsVerticalScrollIndicator = false
        self.previewScroll.alwaysBounceVertical = true
        self.previewScroll.delaysContentTouches = false
        self.previewScroll.contentInsetAdjustmentBehavior = .never
        self.previewContainer.layer.cornerRadius = 26.0
        self.previewContainer.layer.cornerCurve = .continuous
        self.previewContainer.clipsToBounds = true
        // Telegram's message nodes carry gesture recognizers of their own; the preview is a picture
        // here, so every touch goes to the container's tap, hold and brush instead.
        preview.view.isUserInteractionEnabled = false
        self.previewContainer.addSubview(preview.view)
        self.previewScroll.addSubview(self.previewContainer)
        self.sheet.addSubview(self.previewScroll)

        self.undoButton.insertSubview(self.undoGlass, at: 0)
        self.undoButton.setImage(UIImage(systemName: "arrow.uturn.backward", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.0, weight: .bold)), for: .normal)
        self.undoButton.setTitle(" Undo", for: .normal)
        self.undoButton.titleLabel?.font = UIFont.systemFont(ofSize: 15.0, weight: .semibold)
        self.undoButton.setTitleColor(chrome.text, for: .normal)
        self.undoButton.tintColor = chrome.text
        self.undoButton.accessibilityLabel = "Undo"
        self.undoButton.addTarget(self, action: #selector(self.undoPressed), for: .touchUpInside)
        self.undoButton.alpha = 0.0
        self.undoButton.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
        self.undoButton.isUserInteractionEnabled = false
        self.sheet.addSubview(self.undoButton)

        // Tap a word or photo to spoiler it, brush across words, hold a message to leave it out.
        let tap = UITapGestureRecognizer(target: self, action: #selector(self.previewTapped(_:)))
        self.previewContainer.addGestureRecognizer(tap)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(self.previewHeld(_:)))
        hold.minimumPressDuration = 0.45
        self.previewContainer.addGestureRecognizer(hold)
        tap.require(toFail: hold)
        self.brushGesture.addTarget(self, action: #selector(self.previewBrushed(_:)))
        self.brushGesture.delegate = self
        self.previewContainer.addGestureRecognizer(self.brushGesture)
        self.previewScroll.panGestureRecognizer.require(toFail: self.brushGesture)

        self.settingsDivider.backgroundColor = chrome.separator
        self.sheet.addSubview(self.settingsDivider)
        self.settingsScroll.showsVerticalScrollIndicator = false
        self.settingsScroll.alwaysBounceVertical = true
        self.settingsScroll.keyboardDismissMode = .interactive
        self.settingsScroll.contentInsetAdjustmentBehavior = .never
        self.sheet.addSubview(self.settingsScroll)

        self.themeHeader.text = "CHAT THEME"
        let nightGlass = RedactGlass.make(tint: nil, interactive: true, fallback: chrome.surface)
        self.nightGlass = nightGlass
        self.nightButton.insertSubview(nightGlass, at: 0)
        self.nightButton.tintColor = chrome.text
        self.nightButton.accessibilityLabel = "Night themes"
        self.nightButton.addTarget(self, action: #selector(self.nightPressed), for: .touchUpInside)
        self.settingsScroll.addSubview(self.nightButton)
        self.setNightModeButton(false)
        self.themeHeader.font = UIFont.systemFont(ofSize: 13.0)
        self.themeHeader.textColor = chrome.sectionHeader
        self.settingsScroll.addSubview(self.themeHeader)
        self.themeStrip.showsHorizontalScrollIndicator = false
        self.themeStrip.alwaysBounceHorizontal = true
        self.themeStrip.backgroundColor = chrome.surface
        self.themeStrip.layer.cornerRadius = 26.0
        self.themeStrip.layer.cornerCurve = .continuous
        for (index, option) in themes.enumerated() {
            let item = RedactThemeItem(option: option, chrome: chrome)
            item.tag = index
            item.setSelected(index == 0, animated: false)
            item.addTarget(self, action: #selector(self.themePressed(_:)), for: .touchUpInside)
            self.themeItems.append(item)
            self.themeStrip.addSubview(item)
        }
        self.settingsScroll.addSubview(self.themeStrip)

        self.appearanceSection.setRows([self.photosRow, self.timesRow])
        self.settingsScroll.addSubview(self.appearanceSection)
        self.settingsScroll.addSubview(self.peopleSection)
        self.spoilerSection.setRows([self.detailsRow])
        self.settingsScroll.addSubview(self.spoilerSection)

        self.photosRow.changed = { [weak self] isOn in
            self?.setOption { $0.showPhotos = isOn }
        }
        self.timesRow.changed = { [weak self] isOn in
            self?.setOption { $0.showTimes = isOn }
        }
        self.namesRow.changed = { [weak self] isOn in
            guard let self else {
                return
            }
            self.editor.setAllPeopleHidden(isOn)
            self.haptics.select()
            self.edited(animated: true)
        }
        self.detailsRow.changed = { [weak self] _ in
            guard let self else {
                return
            }
            self.editor.state.toggleDetails()
            self.editor.saveOptions()
            self.haptics.select()
            self.edited(animated: true)
        }

        self.bottomPanel.backgroundColor = chrome.background
        self.sheet.addSubview(self.bottomPanel)
        self.shareButton.insertSubview(self.shareGlass, at: 0)
        self.shareButton.setTitle("Share Image", for: .normal)
        self.shareButton.setTitleColor(chrome.onAccent, for: .normal)
        self.shareButton.titleLabel?.font = UIFont.systemFont(ofSize: 17.0, weight: .semibold)
        self.shareButton.addTarget(self, action: #selector(self.sharePressed), for: .touchUpInside)
        for (button, scale) in [(self.shareButton, 0.96), (self.cancelButton, 0.86), (self.compareButton, 0.86), (self.nightButton, 0.84), (self.undoButton, 0.9)] as [(UIButton, CGFloat)] {
            RedactScreenView.addPressSpring(to: button, scale: scale)
        }
        self.shareSpinner.color = chrome.onAccent
        self.shareSpinner.hidesWhenStopped = true
        self.shareButton.addSubview(self.shareSpinner)
        self.bottomPanel.addSubview(self.shareButton)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(self.sheetPanned(_:)))
        pan.delegate = self
        self.sheet.addGestureRecognizer(pan)
        self.dragGesture = pan

        preview.contentHeightChanged = { [weak self] in
            self?.setNeedsLayout()
            // The page count follows the height; keep the subtitle and button in step.
            self?.refresh(animated: true)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(self.keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        self.rebuildPeople()
        self.refresh(animated: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func setNightModeButton(_ night: Bool) {
        self.isNight = night
        let name = night ? "sun.max.fill" : "moon.fill"
        self.nightButton.setImage(UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15.0, weight: .semibold)), for: .normal)
        self.nightButton.accessibilityLabel = night ? "Day themes" : "Night themes"
    }

    @objc private func nightPressed() {
        let night = !self.isNight
        self.haptics.select()
        self.setNightModeButton(night)
        if let imageView = self.nightButton.imageView, !UIAccessibility.isReduceMotionEnabled {
            // The moon and sun turn into each other.
            imageView.transform = CGAffineTransform(rotationAngle: night ? -CGFloat.pi / 1.6 : CGFloat.pi / 1.6).scaledBy(x: 0.3, y: 0.3)
            imageView.alpha = 0.0
            UIView.animate(withDuration: 0.6, delay: 0.0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.0, options: [.beginFromCurrentState], animations: {
                imageView.transform = .identity
                imageView.alpha = 1.0
            })
        }
        self.nightModeChanged?(night)
    }

    func setThemes(_ themes: [RedactThemeOption]) {
        self.themes = themes
        if themes.count == self.themeItems.count {
            for (index, option) in themes.enumerated() {
                let item = self.themeItems[index]
                UIView.transition(with: item, duration: 0.25, options: .transitionCrossDissolve, animations: {
                    item.update(option: option)
                })
            }
            return
        }
        self.themeItems.forEach { $0.removeFromSuperview() }
        self.themeItems = themes.enumerated().map { index, option in
            let item = RedactThemeItem(option: option, chrome: self.chrome)
            item.tag = index
            item.setSelected(index == self.themeIndex, animated: false)
            item.addTarget(self, action: #selector(self.themePressed(_:)), for: .touchUpInside)
            self.themeStrip.addSubview(item)
            return item
        }
        self.setNeedsLayout()
    }

    func updateThemeThumbnail(index: Int, image: UIImage) {
        guard index < self.themeItems.count else {
            return
        }
        UIView.transition(with: self.themeItems[index].imageView, duration: 0.2, options: .transitionCrossDissolve, animations: {
            self.themeItems[index].imageView.image = image
        })
    }

    // MARK: Layout

    func update(size: CGSize, top: CGFloat, bottom: CGFloat, sideInsets: CGFloat) {
        self.size = size
        self.top = top
        self.bottom = bottom
        self.sideInsets = sideInsets
        self.setNeedsLayout()
        self.layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = self.size == .zero ? self.bounds.size : self.size
        self.dimView.frame = CGRect(origin: .zero, size: size)

        let sheetTop = self.top + 8.0
        let margin: CGFloat = 6.0
        let sheetFrame = CGRect(x: margin, y: sheetTop, width: size.width - margin * 2.0, height: size.height - sheetTop - margin)
        self.sheet.bounds = CGRect(origin: .zero, size: sheetFrame.size)
        self.sheet.center = CGPoint(x: sheetFrame.midX, y: sheetFrame.midY)

        let width = sheetFrame.width
        let side: CGFloat = max(16.0, self.sideInsets + 16.0)
        let content = min(width - side * 2.0, 460.0)
        let left = floor((width - content) / 2.0)

        let headerButton: CGFloat = 44.0
        RedactScreenView.place(self.cancelButton, CGRect(x: left, y: 16.0, width: headerButton, height: headerButton))
        RedactScreenView.place(self.compareButton, CGRect(x: left + content - headerButton, y: 16.0, width: headerButton, height: headerButton))
        for (button, glass) in [(self.cancelButton, self.cancelGlass), (self.compareButton, self.compareGlass)] {
            glass.frame = button.bounds
            glass.layer.cornerRadius = headerButton / 2.0
            glass.clipsToBounds = true
            // The icon sits on the glass, not under it.
            if let imageView = button.imageView {
                button.bringSubviewToFront(imageView)
            }
        }
        self.titleLabel.frame = CGRect(x: left + 56.0, y: 17.0, width: content - 112.0, height: 22.0)
        self.subtitleLabel.frame = CGRect(x: left + 56.0, y: 39.0, width: content - 112.0, height: 17.0)

        // Share button, a glass capsule pinned to the bottom.
        let buttonHeight: CGFloat = 52.0
        let bottomInset = max(self.bottom - margin, 14.0)
        let panelHeight = buttonHeight + 12.0 + bottomInset
        let bottomPanelFrame = CGRect(x: 0.0, y: sheetFrame.height - panelHeight, width: width, height: panelHeight)
        RedactScreenView.place(self.bottomPanel, bottomPanelFrame)
        RedactScreenView.place(self.shareButton, CGRect(x: left, y: 8.0, width: content, height: buttonHeight))
        self.shareGlass.frame = self.shareButton.bounds
        self.shareGlass.layer.cornerRadius = buttonHeight / 2.0
        self.shareGlass.layer.cornerCurve = .continuous
        self.shareGlass.clipsToBounds = true
        if let titleLabel = self.shareButton.titleLabel {
            self.shareButton.bringSubviewToFront(titleLabel)
        }
        self.shareButton.bringSubviewToFront(self.shareSpinner)
        self.shareSpinner.center = CGPoint(x: content - 28.0, y: buttonHeight / 2.0)

        // The preview takes up to about half the sheet; the settings scroll beneath it.
        let contentTop: CGFloat = 72.0
        let available = bottomPanelFrame.minY - contentTop
        let previewHeight = max(120.0, self.preview.contentHeight)
        let previewViewport = min(previewHeight + 8.0, floor(available * 0.52))
        let previewFrame = CGRect(x: 0.0, y: contentTop, width: width, height: previewViewport)
        RedactScreenView.place(self.previewScroll, previewFrame)
        if self.preview.view.bounds.width != content {
            self.preview.view.frame = CGRect(x: 0.0, y: 0.0, width: content, height: max(1.0, self.preview.view.bounds.height))
            self.preview.reload(animated: false)
        }
        let height = max(120.0, self.preview.contentHeight)
        self.preview.view.frame = CGRect(x: 0.0, y: 0.0, width: content, height: height)
        self.previewContainer.bounds = CGRect(x: 0.0, y: 0.0, width: content, height: height)
        self.previewContainer.center = CGPoint(x: left + content / 2.0, y: height / 2.0)
        self.previewScroll.contentSize = CGSize(width: width, height: height + 8.0)

        // Undo floats in the preview's bottom corner.
        let undoSize = CGSize(width: 96.0, height: 38.0)
        RedactScreenView.place(self.undoButton, CGRect(x: left + content - 10.0 - undoSize.width, y: previewFrame.maxY - 12.0 - undoSize.height, width: undoSize.width, height: undoSize.height))
        self.undoGlass.frame = self.undoButton.bounds
        self.undoGlass.layer.cornerRadius = undoSize.height / 2.0
        self.undoGlass.clipsToBounds = true
        if let imageView = self.undoButton.imageView {
            self.undoButton.bringSubviewToFront(imageView)
        }
        if let titleLabel = self.undoButton.titleLabel {
            self.undoButton.bringSubviewToFront(titleLabel)
        }

        let settingsTop = previewFrame.maxY + 8.0
        self.settingsDivider.frame = CGRect(x: 0.0, y: settingsTop - 0.5, width: width, height: 1.0 / UIScreen.main.scale)
        self.settingsDivider.alpha = self.settingsScroll.contentOffset.y > 1.0 ? 1.0 : 0.0
        RedactScreenView.place(self.settingsScroll, CGRect(x: 0.0, y: settingsTop, width: width, height: max(0.0, bottomPanelFrame.minY - settingsTop)))

        var y: CGFloat = 14.0
        self.themeHeader.frame = CGRect(x: left + 16.0, y: y, width: content - 80.0, height: 18.0)
        RedactScreenView.place(self.nightButton, CGRect(x: left + content - 40.0, y: y - 12.0, width: 36.0, height: 36.0))
        if let nightGlass = self.nightGlass {
            nightGlass.frame = self.nightButton.bounds
            nightGlass.layer.cornerRadius = 18.0
            nightGlass.clipsToBounds = true
            if let imageView = self.nightButton.imageView {
                self.nightButton.bringSubviewToFront(imageView)
            }
        }
        y += 25.0
        let itemWidth: CGFloat = RedactThemeItem.iconSize.width
        let itemGap: CGFloat = 12.0
        let stripHeight: CGFloat = RedactThemeItem.iconSize.height + 30.0
        self.themeStrip.frame = CGRect(x: left, y: y, width: content, height: stripHeight + 16.0)
        for (index, item) in self.themeItems.enumerated() {
            RedactScreenView.place(item, CGRect(x: 14.0 + CGFloat(index) * (itemWidth + itemGap), y: 12.0, width: itemWidth, height: stripHeight))
        }
        self.themeStrip.contentSize = CGSize(width: 28.0 + CGFloat(self.themeItems.count) * (itemWidth + itemGap) - itemGap, height: stripHeight + 16.0)
        y += stripHeight + 16.0 + 24.0

        for section in [self.appearanceSection, self.peopleSection, self.spoilerSection] {
            let sectionHeight = section.layout(width: content)
            section.frame = CGRect(x: left, y: y, width: content, height: sectionHeight)
            y += sectionHeight + 24.0
        }
        self.settingsScroll.contentSize = CGSize(width: width, height: y)
        self.settingsScroll.contentInset.bottom = max(0.0, self.keyboardHeight - panelHeight)
    }

    /// Lays a view out without disturbing a running scale animation.
    private static func place(_ view: UIView, _ frame: CGRect) {
        // A scroll view's bounds origin is its scroll position, so it is kept.
        view.bounds = CGRect(origin: view.bounds.origin, size: frame.size)
        view.center = CGPoint(x: frame.midX, y: frame.midY)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        self.settingsDivider.alpha = self.settingsScroll.contentOffset.y > 1.0 ? 1.0 : 0.0
    }

    @objc private func keyboardChanged(_ notification: Notification) {
        guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, let window = self.window else {
            return
        }
        let local = self.convert(frame, from: window.screen.coordinateSpace)
        self.keyboardHeight = max(0.0, self.bounds.height - local.minY)
        self.setNeedsLayout()
        UIView.animate(withDuration: 0.25) {
            self.layoutIfNeeded()
        }
    }

    // MARK: People

    /// One switch per person, with their colour, so hiding someone is a tap away here too.
    private func rebuildPeople() {
        let people = self.editor.people
        if self.personRows.map({ $0.personId }) != people.map({ $0.id }) {
            self.personRows = people.enumerated().map { index, person in
                let row = RedactPersonRow(personId: person.id, name: person.name, colorIndex: index, chrome: self.chrome)
                row.changed = { [weak self] _ in
                    guard let self else {
                        return
                    }
                    self.editor.togglePerson(person.id)
                    self.haptics.select()
                    self.edited(animated: true)
                }
                return row
            }
            self.peopleSection.setRows(people.count > 1 ? [self.namesRow] + self.personRows : self.personRows)
            self.setNeedsLayout()
        }
    }

    // MARK: State

    private func setOption(_ update: (inout RedactState.Options) -> Void) {
        update(&self.editor.state.options)
        self.editor.saveOptions()
        self.haptics.select()
        self.edited(animated: true)
    }

    private func refresh(animated: Bool) {
        let total = self.editor.conversation.messages.count
        let included = self.editor.includedCount
        let covered = self.editor.coveredCount
        var parts = [included == total ? (total == 1 ? "1 message" : "\(total) messages") : "\(included) of \(total) messages"]
        let pages = self.preview.pageCount
        if pages > 1 {
            parts.append("\(pages) images")
        }
        if covered > 0 {
            parts.append(covered == 1 ? "1 spoiler" : "\(covered) spoilers")
        }
        let text = parts.joined(separator: " · ")
        if animated && self.subtitleLabel.text != text && !UIAccessibility.isReduceMotionEnabled {
            let transition = CATransition()
            transition.type = .push
            transition.subtype = .fromTop
            transition.duration = 0.28
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.subtitleLabel.layer.add(transition, forKey: "text")
        }
        self.subtitleLabel.text = text
        let enabled = included > 0
        self.shareButton.isEnabled = enabled
        self.shareButton.alpha = enabled ? 1.0 : 0.5
        self.previewContainer.accessibilityLabel = "Image preview: \(text)"
        self.photosRow.toggle.setOn(self.editor.state.options.showPhotos, animated: animated)
        self.timesRow.toggle.setOn(self.editor.state.options.showTimes, animated: animated)
        self.namesRow.toggle.setOn(self.editor.allPeopleHidden, animated: animated)
        for row in self.personRows {
            row.toggle.setOn(self.editor.isPersonHidden(row.personId), animated: animated)
        }
        let shareTitle = pages > 1 ? "Share \(pages) Images" : "Share Image"
        if animated && self.shareButton.title(for: .normal) != shareTitle && !UIAccessibility.isReduceMotionEnabled, let titleLayer = self.shareButton.titleLabel?.layer {
            // The count rolls like a counter.
            let transition = CATransition()
            transition.type = .push
            transition.subtype = .fromTop
            transition.duration = 0.3
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            titleLayer.add(transition, forKey: "title")
        }
        self.shareButton.setTitle(shareTitle, for: .normal)
        self.detailsRow.toggle.setOn(self.editor.state.options.details, animated: animated)
    }

    private func edited(animated: Bool) {
        self.editor.changed()
        self.preview.reload(animated: animated)
        self.rebuildPeople()
        self.refresh(animated: true)
        self.setNeedsLayout()
        UIView.animate(withDuration: 0.3, delay: 0.0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.layoutIfNeeded()
        }
        self.commitHistory()
    }

    // MARK: Undo

    private func commitHistory() {
        guard !self.isStroking else {
            return
        }
        let now = self.editor.snapshot
        guard now != self.committed else {
            return
        }
        if now == self.undoStack.last {
            // Going straight back to where you were is not a new step: it takes the last one away.
            self.undoStack.removeLast()
            self.committed = now
            self.updateUndo(animated: true)
            return
        }
        self.undoStack.append(self.committed)
        if self.undoStack.count > 80 {
            self.undoStack.removeFirst()
        }
        self.committed = now
        self.updateUndo(animated: true)
    }

    private func updateUndo(animated: Bool) {
        let visible = !self.undoStack.isEmpty
        guard visible != self.undoVisible else {
            return
        }
        self.undoVisible = visible
        self.undoButton.isUserInteractionEnabled = visible
        let changes = {
            self.undoButton.alpha = visible ? 1.0 : 0.0
            self.undoButton.transform = visible ? .identity : CGAffineTransform(scaleX: 0.5, y: 0.5)
        }
        if animated {
            UIView.animate(withDuration: visible ? 0.6 : 0.3, delay: 0.0, usingSpringWithDamping: visible ? 0.62 : 1.0, initialSpringVelocity: 0.0, options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
        } else {
            changes()
        }
    }

    @objc private func undoPressed() {
        guard let previous = self.undoStack.popLast() else {
            return
        }
        self.editor.restore(previous)
        self.committed = previous
        self.haptics.select()
        if let imageView = self.undoButton.imageView, !UIAccessibility.isReduceMotionEnabled {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0.0
            spin.toValue = -CGFloat.pi * 2.0
            spin.duration = 0.5
            spin.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.0, 0.2, 1.0)
            imageView.layer.add(spin, forKey: "spin")
        }
        self.editor.changed()
        self.preview.reload(animated: true)
        self.rebuildPeople()
        self.refresh(animated: true)
        self.setNeedsLayout()
        UIView.animate(withDuration: 0.3, delay: 0.0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.layoutIfNeeded()
        }
        self.updateUndo(animated: true)
    }

    /// A soft ring where the finger landed, so every tap answers.
    private func bloom(at point: CGPoint, color: UIColor) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            return
        }
        let size: CGFloat = 46.0
        let ring = UIView(frame: CGRect(x: point.x - size / 2.0, y: point.y - size / 2.0, width: size, height: size))
        ring.isUserInteractionEnabled = false
        ring.layer.cornerRadius = size / 2.0
        ring.layer.borderWidth = 2.0
        ring.layer.borderColor = color.withAlphaComponent(0.85).cgColor
        ring.backgroundColor = color.withAlphaComponent(0.16)
        ring.transform = CGAffineTransform(scaleX: 0.25, y: 0.25)
        self.previewContainer.addSubview(ring)
        UIView.animate(withDuration: 0.55, delay: 0.0, options: [.curveEaseOut], animations: {
            ring.transform = CGAffineTransform(scaleX: 1.5, y: 1.5)
            ring.alpha = 0.0
        }, completion: { _ in
            ring.removeFromSuperview()
        })
    }

    // MARK: Gestures on the preview

    /// Covers or uncovers the word under a point. The first word of a stroke decides which.
    private func apply(at point: CGPoint) -> Bool {
        guard let hit = self.preview.hit(at: point), let index = hit.characterIndex, let piece = self.editor.piece(messageId: hit.messageId, at: index) else {
            return false
        }
        if piece.ids.allSatisfy({ self.brushTouched.contains($0) }) {
            return false
        }
        if self.brushCovering == nil {
            self.brushCovering = !piece.covered
        }
        guard self.brushCovering != piece.covered else {
            return false
        }
        self.brushTouched.formUnion(piece.ids)
        self.editor.state.setCovered(piece.ids, self.brushCovering ?? true)
        self.haptics.tick()
        return true
    }

    @objc private func previewTapped(_ gesture: UITapGestureRecognizer) {
        guard !self.editor.state.peek else {
            return
        }
        self.endEditing(true)
        self.brushCovering = nil
        self.brushTouched.removeAll()
        let point = gesture.location(in: self.preview.view)
        if let hit = self.preview.hit(at: point), let personId = hit.personId {
            self.editor.togglePerson(personId)
            self.bloom(at: point, color: self.chrome.accent)
            self.haptics.hold()
            self.edited(animated: true)
            return
        }
        if self.apply(at: point) {
            self.bloom(at: point, color: self.brushCovering == false ? self.chrome.secondary : self.chrome.accent)
            self.edited(animated: true)
        } else if let hit = self.preview.hit(at: point), hit.isOnMedia {
            self.editor.toggleMediaSpoiler(hit.messageId)
            self.bloom(at: point, color: self.chrome.accent)
            self.haptics.tick()
            self.edited(animated: true)
        }
    }

    @objc private func previewHeld(_ gesture: UILongPressGestureRecognizer) {
        guard !self.editor.state.peek, gesture.state == .began else {
            return
        }
        if let hit = self.preview.hit(at: gesture.location(in: self.preview.view)) {
            self.editor.state.toggleHidden(hit.messageId)
            self.bloom(at: gesture.location(in: self.preview.view), color: self.chrome.secondary)
            self.haptics.hold()
            self.edited(animated: true)
        }
    }

    @objc private func previewBrushed(_ gesture: UIPanGestureRecognizer) {
        let location = gesture.location(in: self.preview.view)
        switch gesture.state {
        case .began:
            self.isStroking = true
            self.brushCovering = nil
            self.brushTouched.removeAll()
            self.haptics.prepare()
            let translation = gesture.translation(in: self.preview.view)
            let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            self.brushLast = start
            var changed = self.apply(at: start)
            changed = self.brush(to: location) || changed
            if changed {
                self.edited(animated: false)
            }
        case .changed:
            if self.brush(to: location) {
                self.edited(animated: false)
            }
        default:
            self.brushLast = nil
            self.isStroking = false
            self.commitHistory()
        }
    }

    /// Walks the path between samples so a fast stroke never skips a word.
    private func brush(to point: CGPoint) -> Bool {
        guard let last = self.brushLast else {
            return false
        }
        var changed = false
        let distance = hypot(point.x - last.x, point.y - last.y)
        let steps = max(1, Int(ceil(distance / 4.0)))
        for step in 1 ... steps {
            let t = CGFloat(step) / CGFloat(steps)
            if self.apply(at: CGPoint(x: last.x + (point.x - last.x) * t, y: last.y + (point.y - last.y) * t)) {
                changed = true
            }
        }
        self.brushLast = point
        return changed
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === self.brushGesture {
            // Sideways strokes brush; vertical ones scroll the preview.
            let velocity = self.brushGesture.velocity(in: self.preview.view)
            return !self.editor.state.peek && abs(velocity.x) > abs(velocity.y) * 0.8
        }
        if let drag = self.dragGesture, gestureRecognizer === drag {
            // Only the header starts a dismiss drag.
            let location = drag.location(in: self.sheet)
            let velocity = drag.velocity(in: self.sheet)
            return location.y < 64.0 && velocity.y > abs(velocity.x)
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    // MARK: Controls

    @objc private func themePressed(_ item: RedactThemeItem) {
        guard item.tag != self.themeIndex else {
            return
        }
        self.themeItems[self.themeIndex].setSelected(false, animated: true)
        self.themeIndex = item.tag
        item.setSelected(true, animated: true)
        self.haptics.select()
        // Cross-dissolve, like Telegram switching chat themes.
        if !UIAccessibility.isReduceMotionEnabled, let snapshot = self.previewContainer.snapshotView(afterScreenUpdates: false) {
            snapshot.frame = self.previewContainer.frame
            self.previewScroll.addSubview(snapshot)
            UIView.animate(withDuration: 0.3, delay: 0.05, options: [], animations: {
                snapshot.alpha = 0.0
            }, completion: { _ in
                snapshot.removeFromSuperview()
            })
        }
        self.preview.setTheme(index: item.tag)
        self.themeStrip.scrollRectToVisible(item.frame.insetBy(dx: -(RedactThemeItem.iconSize.width + 12.0), dy: 0.0), animated: true)
        self.setNeedsLayout()
    }

    @objc private func compareDown() {
        self.editor.state.peek = true
        self.compareButton.setImage(UIImage(systemName: "eye.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17.0, weight: .semibold)), for: .normal)
        self.compareButton.tintColor = self.chrome.accent
        self.haptics.soften()
        self.editor.changed()
        self.preview.reload(animated: true)
        self.setNeedsLayout()
    }

    @objc private func compareUp() {
        guard self.editor.state.peek else {
            return
        }
        self.editor.state.peek = false
        self.compareButton.setImage(UIImage(systemName: "eye", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17.0, weight: .semibold)), for: .normal)
        self.compareButton.tintColor = self.chrome.text
        self.editor.changed()
        self.preview.reload(animated: true)
        self.setNeedsLayout()
    }

    @objc private func closePressed() {
        self.endEditing(true)
        self.close?()
    }

    // MARK: Share

    /// Glass buttons sink under the finger and spring back, like Telegram's on iOS 26.
    private static func addPressSpring(to button: UIButton, scale: CGFloat) {
        button.addAction(UIAction { [weak button] _ in
            guard let button else {
                return
            }
            UIView.animate(withDuration: 0.14, delay: 0.0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
                button.transform = CGAffineTransform(scaleX: scale, y: scale)
            }
        }, for: [.touchDown, .touchDragEnter])
        button.addAction(UIAction { [weak button] _ in
            guard let button else {
                return
            }
            UIView.animate(withDuration: 0.55, delay: 0.0, usingSpringWithDamping: 0.48, initialSpringVelocity: 0.0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                button.transform = .identity
            }
        }, for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
    }

    @objc private func sharePressed() {
        self.endEditing(true)
        guard self.shareButton.isEnabled else {
            return
        }
        // The share sheet opens straight away: it only needs to know how many images there will be.
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        self.shareTapped?(self.preview.pageCount)
    }

    func hideForSending() {
        self.isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.24, delay: 0.0, options: [.curveEaseIn, .beginFromCurrentState]) {
            self.dimView.alpha = 0.0
            self.sheet.alpha = 0.0
            self.sheet.transform = CGAffineTransform(translationX: 0.0, y: 36.0).scaledBy(x: 0.94, y: 0.94)
        }
    }

    func renderPages(completion: @escaping ([UIImage]) -> Void) {
        self.preview.renderPages(completion: completion)
    }

    // MARK: Presentation

    func animateIn() {
        self.layoutIfNeeded()
        let height = self.sheet.bounds.height
        self.sheet.transform = CGAffineTransform(translationX: 0.0, y: height)
        if !UIAccessibility.isReduceMotionEnabled {
            // The preview settles in, then the theme cards slide in one after another.
            self.previewScroll.alpha = 0.0
            self.previewScroll.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            UIView.animate(withDuration: 0.7, delay: 0.1, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.0, options: [.allowUserInteraction]) {
                self.previewScroll.alpha = 1.0
                self.previewScroll.transform = .identity
            }
            for (index, item) in self.themeItems.prefix(8).enumerated() {
                item.alpha = 0.0
                item.transform = CGAffineTransform(translationX: 36.0, y: 0.0).scaledBy(x: 0.9, y: 0.9)
                UIView.animate(withDuration: 0.6, delay: 0.22 + Double(index) * 0.04, usingSpringWithDamping: 0.78, initialSpringVelocity: 0.0, options: [.allowUserInteraction]) {
                    item.alpha = 1.0
                    item.transform = .identity
                }
            }
        }
        let rising: [UIView] = [self.settingsScroll, self.bottomPanel]
        for view in rising {
            view.alpha = 0.0
            view.transform = CGAffineTransform(translationX: 0.0, y: 18.0)
        }
        UIView.animate(withDuration: 0.3) {
            self.dimView.alpha = 1.0
        }
        UIView.animate(withDuration: 0.55, delay: 0.0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0.0, options: [.allowUserInteraction]) {
            self.sheet.transform = .identity
        }
        for (index, view) in rising.enumerated() {
            UIView.animate(withDuration: 0.55, delay: 0.16 + Double(index) * 0.05, usingSpringWithDamping: 0.84, initialSpringVelocity: 0.0, options: [.allowUserInteraction]) {
                view.alpha = 1.0
                view.transform = .identity
            }
        }
    }

    func animateOut(completion: @escaping () -> Void) {
        let height = self.sheet.bounds.height
        UIView.animate(withDuration: 0.25) {
            self.dimView.alpha = 0.0
        }
        UIView.animate(withDuration: 0.3, delay: 0.0, options: [.curveEaseIn, .beginFromCurrentState], animations: {
            self.sheet.transform = CGAffineTransform(translationX: 0.0, y: height)
        }, completion: { _ in
            completion()
        })
    }

    /// Drag the sheet down from its header to close, like a native sheet.
    @objc private func sheetPanned(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        switch gesture.state {
        case .changed:
            let y = max(0.0, translation.y)
            self.sheet.transform = CGAffineTransform(translationX: 0.0, y: y)
            self.dimView.alpha = 1.0 - min(1.0, y / max(1.0, self.sheet.bounds.height))
        case .ended, .cancelled:
            let velocity = gesture.velocity(in: self).y
            if translation.y > 140.0 || velocity > 900.0 {
                self.close?()
            } else {
                UIView.animate(withDuration: 0.5, delay: 0.0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.0, options: [.allowUserInteraction]) {
                    self.sheet.transform = .identity
                    self.dimView.alpha = 1.0
                }
            }
        default:
            break
        }
    }
}
