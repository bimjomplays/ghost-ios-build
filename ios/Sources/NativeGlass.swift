import UIKit
import WebKit

/// Ghost's fixed chrome in Apple's real iOS 26 Liquid Glass (UIGlassEffect), drawn over the web UI (a71, finished in a72).
///
/// ui.js (initNativeGlass) keeps its own tab bar, chat header and composer in the layout but invisible, and reports
/// what they show (and, for the tab bar and header, where they are at rest); this view puts real glass there, so the
/// material samples and bends the web content scrolling underneath. Taps, text, the mic and the + menu go back to
/// ui.js through window.__ghostNG. The composer lays itself out natively (iOS 26 Messages' bar, riding the keyboard)
/// and tells ui.js its height. While the chat slides in or is swiped back, ui.js tells this view the screens' offsets
/// directly (op nativeGlassNav), so the chrome moves with the same curve instead of trailing a poll.
/// Only on iOS 26+, with Reduce Transparency off and Settings > Appearance > Native Glass on; otherwise CSS glass.
/// An image view that remembers which picture it is waiting for (a late download never lands on a reused view).
final class GhostURLImageView: UIImageView { var url: String? }

/// A full-size layer that only takes touches on its subviews.
final class GhostPassView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

@available(iOS 26.0, *)
final class GhostGlassChrome: UIView, UITextViewDelegate {
    private weak var webView: WKWebView?
    private let run: (String) -> Void
    /// the inbox's chrome (tab bar, search, new chat) and the chat's (header, composer): each moves with its screen
    private let homeLayer = GhostPassView()
    private let chatLayer = GhostPassView()

    init(webView: WKWebView, run: @escaping (String) -> Void) {
        self.webView = webView
        self.run = run
        super.init(frame: .zero)
        backgroundColor = .clear
        addSubview(homeLayer)
        addSubview(chatLayer)
        buildTabBar()
        buildHomeHeader()
        buildHeader()
        buildComposer()
        buildPress()
        buildPlusMenu()
        for v in [trayGlass, menuGlass] { v.alpha = 0; v.isHidden = true }
        for v in [tabGlass, searchButton, newChatButton, backButton, titleGlass, actionButton, backBadge] as [UIView] { v.alpha = 0; v.isHidden = true }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        homeLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        homeLayer.center = CGPoint(x: bounds.midX, y: bounds.midY)
        chatLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        chatLayer.center = CGPoint(x: bounds.midX, y: bounds.midY)
        layoutComposer(animated: false)
    }

    /// Only the glass pieces take touches; everywhere else the web view underneath gets them.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === homeLayer || hit === chatLayer ? nil : hit
    }

    // MARK: materials

    private static func glass(interactive: Bool = true, tint: UIColor? = nil) -> UIGlassEffect {
        let g = UIGlassEffect(style: .regular)
        g.isInteractive = interactive
        g.tintColor = tint
        return g
    }
    fileprivate static func symbol(_ name: String, _ size: CGFloat, _ weight: UIImage.SymbolWeight = .medium) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
    }
    private static func glassButton(_ symbolName: String, _ size: CGFloat, weight: UIImage.SymbolWeight = .medium, prominent: Bool = false, label: String) -> UIButton {
        var c: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        c.image = symbol(symbolName, size, weight)
        c.baseForegroundColor = .white
        c.cornerStyle = .capsule
        c.contentInsets = .zero
        let b = UIButton(configuration: c)
        b.accessibilityLabel = label
        return b
    }
    static let blue = UIColor(red: 0x0a / 255, green: 0x7a / 255, blue: 1, alpha: 1)

    // MARK: tab bar (inbox)

    private let tabGlass = UIVisualEffectView(effect: GhostGlassChrome.glass())
    // the selected tab, as iOS 26 tab bars draw it: at rest a quiet lighter capsule, and while it slides to another tab
    // a clear glass lens rides on top and fades away when it lands. (The warm rim a row's avatar can leave on the bar's
    // rounded end is the bar's own glass edge refracting it, lens or not: CI runs 6 and 7.)
    private let tabSelection = UIView()
    private let tabLens = UIVisualEffectView(effect: nil) // (glass comes and goes by animating .effect, Apple's way)
    private var tabItems: [String: TabItem] = [:]
    private var activeTab: String?

    private final class TabItem: UIControl {
        let icon = UIImageView()
        let label = UILabel()
        let badge = UILabel()
        var symbolName = ""
        override init(frame: CGRect) {
            super.init(frame: frame)
            icon.contentMode = .center
            label.textAlignment = .center
            badge.textAlignment = .center
            badge.font = .systemFont(ofSize: 11, weight: .semibold)
            badge.textColor = .white
            badge.backgroundColor = UIColor(red: 1, green: 0.23, blue: 0.19, alpha: 1)
            badge.layer.cornerRadius = 8.5
            badge.layer.masksToBounds = true
            for v in [icon, label, badge] { v.isUserInteractionEnabled = false; addSubview(v) }
        }
        required init?(coder: NSCoder) { fatalError() }
        func set(active: Bool, text: String, badgeText: String) {
            // iOS 26: the selected tab takes the accent (dark-mode system blue) on the same weight, not white and bold
            let color = active ? UIColor(red: 0x0a / 255, green: 0x84 / 255, blue: 1, alpha: 1) : UIColor(red: 235 / 255, green: 235 / 255, blue: 245 / 255, alpha: 0.62)
            icon.image = GhostGlassChrome.symbol(symbolName, 18, .regular)
            icon.tintColor = color
            label.text = text
            label.font = .systemFont(ofSize: 10, weight: .medium)
            label.textColor = color
            badge.text = badgeText
            badge.isHidden = badgeText.isEmpty
            accessibilityLabel = text
            accessibilityTraits = active ? [.button, .selected] : .button
            isAccessibilityElement = true
            setNeedsLayout()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            let h = bounds.height
            icon.frame = CGRect(x: 0, y: h / 2 - 17, width: bounds.width, height: 22)
            label.frame = CGRect(x: 0, y: h / 2 + 7, width: bounds.width, height: 13)
            let bw = max(17, badge.intrinsicContentSize.width + 9)
            badge.frame = CGRect(x: bounds.width / 2 + 4, y: h / 2 - 22, width: bw, height: 17)
        }
    }

    private func buildTabBar() {
        tabGlass.cornerConfiguration = .capsule()
        tabSelection.backgroundColor = UIColor(white: 1, alpha: 0.12)
        tabSelection.layer.cornerCurve = .continuous
        tabSelection.isUserInteractionEnabled = false // (taps go to the tab under it)
        tabLens.cornerConfiguration = .capsule()
        tabLens.isUserInteractionEnabled = false
        tabGlass.contentView.addSubview(tabSelection)
        tabGlass.contentView.addSubview(tabLens)
        homeLayer.addSubview(tabGlass)
    }
    private static let tabSymbols = ["chats": "bubble.left.fill", "stories": "camera", "gallery": "photo", "settings": "gearshape", "tiktok": "play.rectangle"]

    private func applyTab(_ s: [String: Any]?) {
        guard let s, let r = rect(s["rect"]) else { return setShown(tabGlass, false) }
        tabGlass.frame = restFrame(r, home: true)
        let items = s["items"] as? [[String: Any]] ?? []
        var seen = Set<String>()
        var activeFrame: CGRect?
        for item in items {
            guard let tab = item["tab"] as? String, let ir = rect(item["rect"]) else { continue }
            seen.insert(tab)
            let view: TabItem
            if let v = tabItems[tab] { view = v } else {
                view = TabItem(frame: .zero)
                view.symbolName = Self.tabSymbols[tab] ?? "circle"
                view.addAction(UIAction { [weak self] _ in
                    UISelectionFeedbackGenerator().selectionChanged()
                    self?.run("window.__ghostNG && window.__ghostNG.tap('tab:\(tab)')")
                }, for: .touchUpInside)
                tabItems[tab] = view
                tabGlass.contentView.addSubview(view)
            }
            view.frame = ir.offsetBy(dx: -r.minX, dy: -r.minY)
            let active = item["active"] as? Bool ?? false
            view.set(active: active, text: item["label"] as? String ?? tab, badgeText: item["badge"] as? String ?? "")
            if active { activeFrame = view.frame; if activeTab != tab { activeTab = tab } }
        }
        for (tab, v) in tabItems where !seen.contains(tab) { v.removeFromSuperview(); tabItems[tab] = nil }
        if let f = activeFrame {
            let moving = tabSelection.frame != .zero && tabSelection.frame != f && !tabGlass.isHidden
            tabSelection.layer.cornerRadius = f.height / 2
            if moving {
                tabLens.frame = tabSelection.frame.insetBy(dx: -4, dy: -4)
                UIView.animate(withDuration: 0.12) { self.tabLens.effect = UIGlassEffect(style: .clear) }
                UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0.4) {
                    self.tabSelection.frame = f
                    self.tabLens.frame = f.insetBy(dx: -4, dy: -4)
                } completion: { _ in
                    UIView.animate(withDuration: 0.25) { self.tabLens.effect = nil }
                }
            } else { tabSelection.frame = f }
            tabSelection.isHidden = false
        } else { tabSelection.isHidden = true; tabLens.effect = nil }
        setShown(tabGlass, true)
    }

    // MARK: chat header

    private let backButton = GhostGlassChrome.glassButton("chevron.left", 17, weight: .semibold, label: "Back")
    private let backBadge = UILabel()
    private let titleGlass = UIVisualEffectView(effect: GhostGlassChrome.glass())
    private let titleName = UILabel()
    private let titleSub = UILabel()
    private let avatars = [GhostURLImageView(), GhostURLImageView()]
    private let actionButton = GhostGlassChrome.glassButton("video", 15, weight: .medium, label: "Chat actions")
    private var avatarURLs: [String] = []

    private func buildHeader() {
        backButton.addAction(UIAction { [weak self] _ in self?.run("window.__ghostNG && window.__ghostNG.tap('back')") }, for: .touchUpInside)
        actionButton.addAction(UIAction { [weak self] _ in self?.run("window.__ghostNG && window.__ghostNG.tap('action')") }, for: .touchUpInside)
        backBadge.font = .systemFont(ofSize: 10, weight: .semibold)
        backBadge.textColor = .white
        backBadge.textAlignment = .center
        backBadge.backgroundColor = Self.blue
        backBadge.layer.cornerRadius = 8.5
        backBadge.layer.masksToBounds = true
        titleGlass.cornerConfiguration = .capsule()
        titleName.font = .systemFont(ofSize: 14.5, weight: .semibold)
        titleName.textColor = .white
        titleSub.font = .systemFont(ofSize: 11, weight: .medium)
        titleSub.textColor = UIColor(red: 0xc7 / 255, green: 0xc4 / 255, blue: 1, alpha: 1)
        for a in avatars.reversed() {
            a.contentMode = .scaleAspectFill
            a.layer.cornerRadius = 14
            a.layer.masksToBounds = true
            a.layer.borderColor = UIColor(red: 28 / 255, green: 30 / 255, blue: 38 / 255, alpha: 0.96).cgColor
            a.backgroundColor = UIColor(white: 0.25, alpha: 1)
            titleGlass.contentView.addSubview(a)
        }
        titleGlass.contentView.addSubview(titleName)
        titleGlass.contentView.addSubview(titleSub)
        titleGlass.isAccessibilityElement = true
        titleGlass.accessibilityTraits = .button
        titleGlass.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(titleTapped)))
        for v in [backButton, titleGlass, actionButton, backBadge] { chatLayer.addSubview(v) }
    }
    @objc private func titleTapped() { run("window.__ghostNG && window.__ghostNG.tap('title')") }

    private func applyHeader(_ s: [String: Any]?) {
        guard let s else { for v in [backButton, titleGlass, actionButton, backBadge] { setShown(v, false) }; return }
        let back = s["back"] as? [String: Any]
        if let br = rect(back?["rect"]) {
            backButton.frame = br
            setShown(backButton, true)
            let badge = back?["badge"] as? String ?? ""
            backBadge.text = badge
            let bw = max(17, backBadge.intrinsicContentSize.width + 8)
            backBadge.frame = CGRect(x: br.maxX + 5 - bw, y: br.minY - 2, width: bw, height: 17)
            setShown(backBadge, !badge.isEmpty)
        } else { setShown(backButton, false); setShown(backBadge, false) }
        if let a = s["action"] as? [String: Any], let ar = rect(a["rect"]) {
            actionButton.frame = ar
            setShown(actionButton, true)
        } else { setShown(actionButton, false) }
        if let t = s["title"] as? [String: Any], var tr = rect(t["rect"]) {
            titleName.text = t["name"] as? String
            let sub = t["sub"] as? String ?? ""
            if t["unseen"] as? Bool == true, let ghost = Self.symbol("eye.slash.fill", 9, .semibold)?.withTintColor(titleSub.textColor, renderingMode: .alwaysOriginal) {
                let text = NSMutableAttributedString(attachment: NSTextAttachment(image: ghost))
                text.append(NSAttributedString(string: " " + sub))
                titleSub.attributedText = text
            } else { titleSub.text = sub }
            let urls = (t["avatars"] as? [String] ?? [])
            if urls != avatarURLs { avatarURLs = urls; for (i, a) in avatars.enumerated() { load(i < urls.count ? urls[i] : nil, into: a) } }
            let cluster = urls.count >= 2
            avatars[0].frame = CGRect(x: 6, y: (tr.height - 28) / 2, width: 28, height: 28)
            avatars[1].frame = avatars[0].frame.offsetBy(dx: 16, dy: 0)
            avatars[1].isHidden = !cluster
            for a in avatars { a.layer.borderWidth = cluster ? 1.5 : 0 }
            let textX: CGFloat = 6 + (cluster ? 44 : 28) + 9
            // SF Pro here is a little wider than the web's text: grow the pill (centred) rather than cut the name
            let need = textX + max(titleName.intrinsicContentSize.width, titleSub.intrinsicContentSize.width) + 15
            if need > tr.width {
                let left = backButton.isHidden ? 12 : backButton.frame.maxX + 9
                let right = actionButton.isHidden ? bounds.width - 12 : actionButton.frame.minX - 9
                let w = min(need, right - left)
                tr = CGRect(x: max(left, min(tr.midX - w / 2, right - w)), y: tr.minY, width: w, height: tr.height)
            }
            titleGlass.frame = tr
            let tw = max(0, tr.width - textX - 15)
            // no subtitle (a 1:1 with nothing to say under the name): the name is centred on the avatar (1.20.1)
            titleSub.isHidden = sub.isEmpty
            titleName.frame = CGRect(x: textX, y: sub.isEmpty ? (tr.height - 17.5) / 2 : tr.height / 2 - 16, width: tw, height: 17.5)
            titleSub.frame = CGRect(x: textX, y: tr.height / 2 + 2.5, width: tw, height: 13.5)
            titleGlass.accessibilityLabel = (titleName.text ?? "") + ", " + sub
            setShown(titleGlass, true)
        } else { setShown(titleGlass, false) }
    }

    private var imageCache: [String: UIImage] = [:]
    private func load(_ url: String?, into view: GhostURLImageView) {
        guard view.url != url || view.image == nil else { return }
        view.url = url
        view.image = nil
        guard let url else { return }
        if let img = imageCache[url] { view.image = img; return }
        let done: (UIImage?) -> Void = { [weak self, weak view] img in
            guard let img else { return }
            self?.imageCache[url] = img
            if view?.url == url { view?.image = img }
        }
        if url.hasPrefix("data:"), let comma = url.firstIndex(of: ","), url[..<comma].hasSuffix(";base64") {
            done(Data(base64Encoded: String(url[url.index(after: comma)...])).flatMap(UIImage.init(data:)))
        } else if let u = URL(string: url), u.scheme == "https" {
            URLSession.shared.dataTask(with: u) { data, _, _ in
                let img = data.flatMap(UIImage.init(data:))
                DispatchQueue.main.async { done(img) }
            }.resume()
        }
    }

    // MARK: inbox header buttons (search, new chat)

    private let searchButton = GhostGlassChrome.glassButton("magnifyingglass", 16, weight: .semibold, label: "Search chats")
    private let newChatButton = GhostGlassChrome.glassButton("square.and.pencil", 16, weight: .semibold, label: "New chat")

    private func buildHomeHeader() {
        searchButton.addAction(UIAction { [weak self] _ in self?.run("window.__ghostNG && window.__ghostNG.tap('home-search')") }, for: .touchUpInside)
        newChatButton.addAction(UIAction { [weak self] _ in self?.run("window.__ghostNG && window.__ghostNG.tap('home-new')") }, for: .touchUpInside)
        homeLayer.addSubview(searchButton)
        homeLayer.addSubview(newChatButton)
    }
    private func applyHomeHeader(_ s: [String: Any]?) {
        for (b, key) in [(searchButton, "search"), (newChatButton, "new")] {
            if let r = rect(s?[key]) { b.frame = restFrame(r, home: true); setShown(b, true) } else { setShown(b, false) }
        }
    }

    // MARK: composer (iOS 26 Messages' bottom bar)
    //
    // Calibrated on Apple's iOS 26 Messages press images (Round 9 calibration.png; scale from the 17 pt text): a separate
    // 40 pt round glass + (a ~15 pt cross) on the left 16 pt in, a 12 pt gap, then the glass capsule field to 16 pt from
    // the right edge, 40 pt tall for one line; the field holds the placeholder 17 pt in, and at its right end the grey
    // mic (dictation) with Ghost's sticker button 9 pt left of it. Typing swaps those for the blue send capsule (38 x 28,
    // 6 pt in from the right and bottom; Apple's is a capsule too, ~1.33:1). The bar sits 24 pt above the bottom of the
    // screen, 15 pt above the keyboard, rides the keyboard's own animation, and grows a line at a time to 7 lines (the +
    // and the icons stay on the last line).

    private enum M {
        static let side: CGFloat = 16, plus: CGFloat = 40, gap: CGFloat = 12, minField: CGFloat = 40
        static let kbGap: CGFloat = 15, bottomGap: CGFloat = 24, textInset: CGFloat = 17
        static let send = CGSize(width: 38, height: 28), sendInset: CGFloat = 6
        static let maxLines: CGFloat = 7
    }

    private final class ComposerTextView: UITextView {
        var onPasteImages: (([UIImage]) -> Void)?
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), UIPasteboard.general.hasImages { return true }
            return super.canPerformAction(action, withSender: sender)
        }
        /// a picture on the clipboard is sent like a Gallery pick (ui.js sendPastedImages); text pastes as text, unless
        /// the clipboard's text is only a link next to the picture (as the web field did)
        override func paste(_ sender: Any?) {
            let pb = UIPasteboard.general
            let text = pb.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let onlyLink = text.isEmpty || (text.hasPrefix("http") && !text.contains(" "))
            if pb.hasImages, onlyLink, let images = pb.images, !images.isEmpty {
                onPasteImages?(images)
                return
            }
            super.paste(sender)
        }
    }

    /// Bars of a recording's level, newest on the right (dictation and voice notes).
    private final class Waveform: UIView {
        var levels: [Float] = [] { didSet { setNeedsDisplay() } }
        var color = UIColor.white
        override init(frame: CGRect) { super.init(frame: frame); isOpaque = false; backgroundColor = .clear; isUserInteractionEnabled = false }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ rect: CGRect) {
            guard let c = UIGraphicsGetCurrentContext() else { return }
            let bar: CGFloat = 2.5, step: CGFloat = 4.5
            let n = Int(bounds.width / step)
            let shown = levels.suffix(n)
            c.setFillColor(color.cgColor)
            var x = bounds.width - CGFloat(shown.count) * step
            for l in shown {
                let h = max(3, CGFloat(l) * (bounds.height - 4))
                let r = CGRect(x: x, y: (bounds.height - h) / 2, width: bar, height: h)
                c.addPath(UIBezierPath(roundedRect: r, cornerRadius: bar / 2).cgPath)
                x += step
            }
            c.fillPath()
        }
    }

    private let plusButton = GhostGlassChrome.glassButton("plus", 15, weight: .medium, label: "More") // (Apple: a ~15 pt cross)
    private let fieldGlass = UIVisualEffectView(effect: GhostGlassChrome.glass(interactive: false))
    private let textView = ComposerTextView()
    private let placeholder = UILabel()
    private let stickerButton = UIButton(type: .system)
    private let micButton = UIButton(configuration: .plain())
    private let sendButton = UIButton(configuration: .filled())
    // dictation (GhostDictation) and the + menu's voice note share one strip inside the field
    private let strip = UIView()
    private let stripCancel = UIButton(type: .system)
    private let stripDot = UIView()
    private let stripTime = UILabel()
    private let stripWave = Waveform()
    private let stripSpinner = UIActivityIndicatorView(style: .medium)
    private let stripNote = UILabel()
    private let noteLabel = UILabel()
    // reply bar and @mention list above the field
    private let replyGlass = UIVisualEffectView(effect: GhostGlassChrome.glass(interactive: false))
    private let replyLine = UIView()
    private let replyName = UILabel()
    private let replyText = UILabel()
    private let replyClose = UIButton(type: .system)
    private let mentionGlass = UIVisualEffectView(effect: GhostGlassChrome.glass(interactive: false))
    private var mentionRows: [UIView] = []
    private var mentionKey = ""

    private var composerShown = false
    private var kbTop: CGFloat?
    private var recentSent: [String] = []
    private var sendOnReturn = false
    private var voiceNote: [String: Any]?
    private var hasReply = false
    private var mentionCount = 0
    private var lastReportedHeight: CGFloat = -1
    private var dictationObserver: UUID?
    private var dictation: GhostDictation { GhostDictation.shared }
    private static let grey = UIColor(red: 235 / 255, green: 235 / 255, blue: 245 / 255, alpha: 0.6)

    // the sticker button's outline smiley, drawn here: iOS 26 renders both face.smiling and smiley as a filled grey disc,
    // much heavier than the thin mic beside it (CI shots). A 1.4 pt ring the mic's height, two eyes and a smile.
    private static let stickerImage: UIImage = {
        let d: CGFloat = 18
        return UIGraphicsImageRenderer(size: CGSize(width: d, height: d)).image { _ in
            UIColor.black.setStroke()
            UIColor.black.setFill()
            let ring = UIBezierPath(ovalIn: CGRect(x: 0.7, y: 0.7, width: d - 1.4, height: d - 1.4))
            ring.lineWidth = 1.4
            ring.stroke()
            UIBezierPath(ovalIn: CGRect(x: 5.6, y: 5.6, width: 1.9, height: 2.6)).fill()
            UIBezierPath(ovalIn: CGRect(x: 10.5, y: 5.6, width: 1.9, height: 2.6)).fill()
            let smile = UIBezierPath(arcCenter: CGPoint(x: d / 2, y: 8.6), radius: 4.6, startAngle: .pi * 0.2, endAngle: .pi * 0.8, clockwise: true)
            smile.lineWidth = 1.4
            smile.lineCapStyle = .round
            smile.stroke()
        }.withRenderingMode(.alwaysTemplate)
    }()

    private func buildComposer() {
        plusButton.addAction(UIAction { [weak self] _ in self?.togglePlusMenu() }, for: .touchUpInside)
        fieldGlass.cornerConfiguration = .capsule(maximumRadius: M.minField / 2)
        textView.backgroundColor = .clear
        textView.font = .systemFont(ofSize: 17)
        textView.textColor = .white
        textView.tintColor = Self.blue
        textView.keyboardAppearance = .dark
        let vPad = ((M.minField - (textView.font?.lineHeight ?? 20.3)) / 2).rounded(.down)
        textView.textContainerInset = UIEdgeInsets(top: vPad, left: M.textInset, bottom: vPad, right: 4)
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = false
        textView.delegate = self
        textView.accessibilityLabel = "Message"
        textView.onPasteImages = { [weak self] images in self?.pasteImages(images) }
        placeholder.font = .systemFont(ofSize: 17)
        placeholder.textColor = Self.grey
        placeholder.isUserInteractionEnabled = false
        stickerButton.setImage(Self.stickerImage, for: .normal)
        stickerButton.tintColor = Self.grey
        stickerButton.accessibilityLabel = "Stickers, Bitmoji and GIFs"
        stickerButton.addAction(UIAction { [weak self] _ in
            UISelectionFeedbackGenerator().selectionChanged()
            self?.textView.resignFirstResponder()
            self?.run("window.__ghostNG && window.__ghostNG.tap('sticker')")
        }, for: .touchUpInside)
        micButton.accessibilityLabel = "Dictate"
        micButton.configuration?.contentInsets = .zero
        micButton.addTarget(self, action: #selector(micDown), for: .touchDown)
        micButton.addTarget(self, action: #selector(micUp), for: [.touchUpInside, .touchUpOutside])
        micButton.addTarget(self, action: #selector(micCancelTouch), for: .touchCancel)
        var sc = UIButton.Configuration.filled()
        sc.baseBackgroundColor = Self.blue
        sc.baseForegroundColor = .white
        sc.cornerStyle = .capsule
        sc.contentInsets = .zero
        sc.image = Self.symbol("arrow.up", 15, .bold)
        sendButton.configuration = sc
        sendButton.accessibilityLabel = "Send"
        sendButton.addAction(UIAction { [weak self] _ in self?.sendTapped() }, for: .touchUpInside)

        stripCancel.setImage(Self.symbol("xmark", 14, .semibold), for: .normal)
        stripCancel.tintColor = .white
        stripCancel.accessibilityLabel = "Cancel"
        stripCancel.addAction(UIAction { [weak self] _ in self?.stripCancelled() }, for: .touchUpInside)
        stripDot.backgroundColor = UIColor(red: 1, green: 0.27, blue: 0.23, alpha: 1)
        stripDot.layer.cornerRadius = 4
        stripTime.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        stripTime.textColor = .white
        stripNote.font = .systemFont(ofSize: 15)
        stripNote.textColor = Self.grey
        stripSpinner.color = .white
        stripWave.color = UIColor(white: 1, alpha: 0.9)
        for v in [stripCancel, stripDot, stripTime, stripWave, stripSpinner, stripNote] as [UIView] { strip.addSubview(v) }
        strip.isHidden = true
        noteLabel.font = .systemFont(ofSize: 12, weight: .medium)
        noteLabel.textColor = Self.grey
        noteLabel.textAlignment = .center
        noteLabel.isHidden = true

        for v in [textView, placeholder, strip, stickerButton, micButton, sendButton] as [UIView] { fieldGlass.contentView.addSubview(v) }
        fieldGlass.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(fieldTapped)))

        replyGlass.cornerConfiguration = .uniformCorners(radius: .fixed(18))
        replyLine.backgroundColor = Self.blue
        replyLine.layer.cornerRadius = 1.5
        replyName.font = .systemFont(ofSize: 13, weight: .semibold)
        replyName.textColor = UIColor(red: 0.45, green: 0.7, blue: 1, alpha: 1)
        replyText.font = .systemFont(ofSize: 14)
        replyText.textColor = Self.grey
        replyClose.setImage(Self.symbol("xmark", 12, .bold), for: .normal)
        replyClose.tintColor = Self.grey
        replyClose.accessibilityLabel = "Cancel reply"
        replyClose.addAction(UIAction { [weak self] _ in self?.run("window.__ghostNG && window.__ghostNG.tap('reply-close')") }, for: .touchUpInside)
        for v in [replyLine, replyName, replyText, replyClose] as [UIView] { replyGlass.contentView.addSubview(v) }
        mentionGlass.cornerConfiguration = .uniformCorners(radius: .fixed(20))
        mentionGlass.clipsToBounds = true

        for v in [replyGlass, mentionGlass, plusButton, fieldGlass, noteLabel] as [UIView] { chatLayer.addSubview(v) }
        for v in [replyGlass, mentionGlass, plusButton, fieldGlass, noteLabel] as [UIView] { v.alpha = 0; v.isHidden = true }
        dictationObserver = dictation.observe { [weak self] in self?.dictationChanged() }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillChange(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillChange(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    @objc private func fieldTapped() { if strip.isHidden { textView.becomeFirstResponder() } }
    func focusComposer() { if composerShown { textView.becomeFirstResponder() } }
    func blurComposer() { if textView.isFirstResponder { textView.resignFirstResponder() } }

    // MARK: text

    func textViewDidChange(_ textView: UITextView) {
        let text = textView.text ?? ""
        recentSent.append(text)
        if recentSent.count > 40 { recentSent.removeFirst(recentSent.count - 40) }
        let caret = textView.selectedRange.location
        run("window.__ghostNG && window.__ghostNG.setText(\(Self.json(text)), \(caret))")
        layoutComposer(animated: true)
    }
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // Return is a new line, as in Messages, unless Settings > Chats > Send with Return Key is on
        if text == "\n", sendOnReturn {
            if hasText { sendTapped() }
            return false
        }
        return true
    }
    private var hasText: Bool { !(textView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func sendTapped() {
        if voiceNote != nil { // ↑ in the voice-note strip: send the recording (the field may be empty)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            run("window.__ghostNG && window.__ghostNG.voiceNote('send')")
            return
        }
        guard hasText else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        run("window.__ghostNG && window.__ghostNG.tap('send')")
        textView.text = ""
        recentSent = [""]
        layoutComposer(animated: true)
    }

    private func pasteImages(_ images: [UIImage]) {
        let urls = images.prefix(10).compactMap { img -> String? in
            guard let d = img.jpegData(compressionQuality: 0.92) else { return nil }
            return "data:image/jpeg;base64," + d.base64EncodedString()
        }
        guard !urls.isEmpty, let d = try? JSONSerialization.data(withJSONObject: urls), let list = String(data: d, encoding: .utf8) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        run("window.__ghostNG && window.__ghostNG.pasteImages(\(list))")
    }

    // MARK: dictation (the mic)

    @objc private func micDown() {
        dictation.prepareHaptics()
        switch dictation.press.down(at: Date(), recording: dictation.phase == .recording) {
        case .start: Task { await dictation.start() }
        default: break
        }
    }
    @objc private func micUp() {
        switch dictation.press.up(at: Date(), recording: dictation.phase == .recording) {
        case .start: Task { await dictation.start() }
        case .insert: finishDictation()
        default: break
        }
    }
    @objc private func micCancelTouch() { dictation.press.reset() }

    private func finishDictation() {
        let draft = textView.text ?? ""
        Task { @MainActor in
            guard let t = await dictation.finish() else { return }
            if t.text.isEmpty { dictation.show("Didn't catch that"); return }
            let merged = GhostVoiceMath.merge(draft == (textView.text ?? "") ? draft : (textView.text ?? ""), t.text)
            textView.text = merged
            textViewDidChange(textView)
            textView.becomeFirstResponder()
            textView.selectedRange = NSRange(location: (merged as NSString).length, length: 0)
            if t.source == .phone, t.why != nil { dictation.show("Transcribed on this iPhone: " + (t.why ?? "")) }
        }
    }

    private func dictationChanged() { layoutComposer(animated: true) }

    private func stripCancelled() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if voiceNote != nil { run("window.__ghostNG && window.__ghostNG.voiceNote('cancel')"); return }
        dictation.cancel()
    }

    // MARK: layout

    @objc private func keyboardWillChange(_ note: Notification) {
        var top: CGFloat?
        if note.name != UIResponder.keyboardWillHideNotification,
           let f = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue {
            let local = convert(f, from: nil)
            if local.minY < bounds.height - 1 { top = local.minY }
        }
        guard top != kbTop else { return }
        kbTop = top
        let d = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        let curve = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 7
        // the keyboard's own duration and curve: the bar rides on top of it
        UIView.animate(withDuration: d, delay: 0, options: [UIView.AnimationOptions(rawValue: curve << 16), .beginFromCurrentState, .allowUserInteraction]) {
            self.layoutComposer(animated: false)
        }
    }

    private func layoutComposer(animated: Bool) {
        guard composerShown else { return }
        if animated {
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.layoutComposer(animated: false)
            }
            return
        }
        let w = bounds.width
        let safeB = safeAreaInsets.bottom
        let bottom = kbTop.map { $0 - M.kbGap } ?? (bounds.height - max(12, min(M.bottomGap, safeB > 0 ? safeB - 10 : 12)))
        let fieldX = M.side + M.plus + M.gap
        let fw = w - fieldX - M.side
        let dict = dictation.phase
        let stripOn = voiceNote != nil || dict != .idle
        let typed = hasText
        // the text area stops before the icons (empty: sticker + mic; typed: the send capsule)
        let reserve: CGFloat = typed ? M.send.width + M.sendInset + 6 : 72
        let lineH = textView.font?.lineHeight ?? 20.3
        let maxH = M.minField + lineH * (M.maxLines - 1)
        let need = ceil(textView.sizeThatFits(CGSize(width: fw - reserve, height: .greatestFiniteMagnitude)).height)
        let fh = stripOn ? M.minField : min(maxH, max(M.minField, need))
        textView.isScrollEnabled = !stripOn && need > maxH
        let field = CGRect(x: fieldX, y: bottom - fh, width: fw, height: fh)
        fieldGlass.frame = field
        plusButton.frame = CGRect(x: M.side, y: bottom - M.plus, width: M.plus, height: M.plus)
        textView.frame = CGRect(x: 0, y: 0, width: fw - reserve, height: fh)
        placeholder.frame = CGRect(x: M.textInset, y: fh - M.minField, width: fw - 72 - M.textInset, height: M.minField)
        let row = fh - M.minField
        let sendFrame = CGRect(x: fw - M.sendInset - M.send.width, y: fh - M.sendInset - M.send.height, width: M.send.width, height: M.send.height)
        sendButton.frame = sendFrame
        stickerButton.frame = CGRect(x: fw - 62, y: row, width: 32, height: M.minField)
        // the mic: a grey glyph in the field; while dictating, a blue stop capsule where send would be
        let micActive = dict == .recording
        if micActive {
            micButton.frame = sendFrame
            var c = UIButton.Configuration.filled()
            c.baseBackgroundColor = Self.blue
            c.baseForegroundColor = .white
            c.cornerStyle = .capsule
            c.contentInsets = .zero
            c.image = Self.symbol("stop.fill", 12, .bold)
            micButton.configuration = c
            micButton.accessibilityLabel = "Stop and insert the words"
        } else {
            micButton.frame = CGRect(x: fw - 38, y: row, width: 32, height: M.minField)
            var c = UIButton.Configuration.plain()
            c.baseForegroundColor = Self.grey
            c.contentInsets = .zero
            c.image = Self.symbol("mic", 13.5, .regular) // (Apple: ~12 x 18 pt, thinner than the 18 pt symbol)
            micButton.configuration = c
            micButton.accessibilityLabel = "Dictate"
        }
        textView.isHidden = stripOn
        placeholder.isHidden = stripOn || !(textView.text ?? "").isEmpty
        strip.isHidden = !stripOn
        stickerButton.isHidden = stripOn || typed
        micButton.isHidden = voiceNote != nil || dict == .transcribing || (typed && !micActive)
        sendButton.isHidden = !(voiceNote != nil || (typed && !stripOn))
        if stripOn {
            strip.frame = CGRect(x: 0, y: 0, width: fw, height: fh)
            stripCancel.frame = CGRect(x: 6, y: 4, width: 32, height: 32)
            stripDot.frame = CGRect(x: 44, y: 16, width: 8, height: 8)
            stripTime.frame = CGRect(x: 58, y: 0, width: 44, height: 40)
            let waveX: CGFloat = 104, waveR = fw - M.send.width - M.sendInset - 10
            stripWave.frame = CGRect(x: waveX, y: 9, width: max(0, waveR - waveX), height: 22)
            stripSpinner.frame = CGRect(x: 44, y: 10, width: 20, height: 20)
            stripNote.frame = CGRect(x: 72, y: 0, width: fw - 80, height: 40)
            if let v = voiceNote {
                stripDot.isHidden = false
                stripTime.isHidden = false
                stripTime.text = v["time"] as? String ?? "0:00"
                stripWave.isHidden = false
                stripWave.levels = (v["levels"] as? [NSNumber] ?? []).map { $0.floatValue }
                stripWave.color = UIColor(red: 1, green: 0.42, blue: 0.38, alpha: 1)
                stripSpinner.stopAnimating()
                stripNote.isHidden = true
                sendButton.accessibilityLabel = "Send voice note"
            } else if dict == .recording {
                stripDot.isHidden = false
                stripTime.isHidden = false
                stripTime.text = GhostVoiceMath.clock(dictation.elapsed)
                stripWave.isHidden = false
                stripWave.levels = dictation.levels
                stripWave.color = UIColor(white: 1, alpha: 0.9)
                stripSpinner.stopAnimating()
                stripNote.isHidden = true
            } else {
                stripDot.isHidden = true
                stripTime.isHidden = true
                stripWave.isHidden = true
                stripSpinner.startAnimating()
                stripNote.isHidden = false
                stripNote.text = "Writing it down…"
            }
        } else {
            stripSpinner.stopAnimating()
            sendButton.accessibilityLabel = "Send"
        }
        // the note under the bar (dictation fell back to the iPhone, nothing heard, no microphone...)
        if let n = dictation.note {
            noteLabel.text = n
            noteLabel.frame = CGRect(x: M.side, y: field.minY - 22, width: w - 2 * M.side, height: 16)
            noteLabel.isHidden = false
            noteLabel.alpha = 1
        } else { noteLabel.isHidden = true }
        // reply bar, then the @mention list, above the field
        var top = field.minY - (dictation.note == nil ? 0 : 22)
        if hasReply {
            replyGlass.frame = CGRect(x: field.minX, y: top - 8 - 46, width: field.width, height: 46)
            replyLine.frame = CGRect(x: 14, y: 9, width: 3, height: 28)
            replyName.frame = CGRect(x: 26, y: 6, width: field.width - 70, height: 17)
            replyText.frame = CGRect(x: 26, y: 23, width: field.width - 70, height: 18)
            replyClose.frame = CGRect(x: field.width - 40, y: 7, width: 32, height: 32)
            top = replyGlass.frame.minY
        }
        if mentionCount > 0 {
            let h = CGFloat(mentionCount) * 48 + 8
            mentionGlass.frame = CGRect(x: field.minX, y: top - 8 - h, width: field.width, height: h)
            for (i, r) in mentionRows.enumerated() { r.frame = CGRect(x: 0, y: 4 + CGFloat(i) * 48, width: field.width, height: 48) }
        }
        reportComposerHeight(webBottom: kbTop ?? bounds.height, top: field.minY)
    }

    /// ui.js keeps its own (invisible) composer exactly this tall, so the thread, the typing row and the reply bar's
    /// space end where the native bar starts
    private func reportComposerHeight(webBottom: CGFloat, top: CGFloat) {
        guard let web = webView else { return }
        let ptsPerCss = web.convert(CGRect(x: 0, y: 0, width: factor, height: factor), to: self).width
        guard ptsPerCss > 0 else { return }
        let css = ((webBottom - top) / ptsPerCss * 10).rounded() / 10
        guard abs(css - lastReportedHeight) > 0.4 else { return }
        lastReportedHeight = css
        run("window.__ghostNG && window.__ghostNG.composerSize(\(css))")
    }

    private func applyComposer(_ s: [String: Any]?) {
        guard let s else {
            if composerShown {
                composerShown = false
                if dictation.phase != .idle { dictation.cancel() }
                for v in [plusButton, fieldGlass, replyGlass, mentionGlass, noteLabel] as [UIView] { setShown(v, false) }
                closePlusMenu()
            }
            return
        }
        sendOnReturn = s["sendOnReturn"] as? Bool ?? false
        textView.returnKeyType = sendOnReturn ? .send : .default
        placeholder.text = s["placeholder"] as? String ?? "Message"
        let text = s["text"] as? String ?? ""
        if text != (textView.text ?? "") && !recentSent.contains(text) {
            textView.text = text
            recentSent = [text]
        }
        voiceNote = s["voiceNote"] as? [String: Any]
        if let r = s["reply"] as? [String: Any] {
            hasReply = true
            replyName.text = r["name"] as? String
            replyText.text = r["text"] as? String
            replyGlass.accessibilityLabel = "Replying to " + (replyName.text ?? "")
        } else { hasReply = false }
        applyMentions(s["mentions"] as? [[String: Any]] ?? [])
        let first = !composerShown
        composerShown = true
        UIView.performWithoutAnimation { if first { layoutComposer(animated: false) } }
        if !first { layoutComposer(animated: false) }
        setShown(plusButton, true)
        setShown(fieldGlass, true)
        setShown(replyGlass, hasReply)
        setShown(mentionGlass, mentionCount > 0)
    }

    private func applyMentions(_ list: [[String: Any]]) {
        let key = list.map { "\($0["user"] ?? "")" }.joined(separator: ",")
        mentionCount = list.count
        guard key != mentionKey else { return }
        mentionKey = key
        mentionRows.forEach { $0.removeFromSuperview() }
        mentionRows = []
        for (i, m) in list.enumerated() {
            let row = UIControl()
            row.isAccessibilityElement = true
            row.accessibilityLabel = (m["name"] as? String ?? "") + ", @" + (m["user"] as? String ?? "")
            let av = GhostURLImageView(frame: CGRect(x: 12, y: 9, width: 30, height: 30))
            av.layer.cornerRadius = 15
            av.layer.masksToBounds = true
            av.contentMode = .scaleAspectFill
            av.backgroundColor = UIColor(white: 1, alpha: 0.14)
            if let url = m["avatar"] as? String { load(url, into: av) } else {
                av.image = Self.symbol("sparkles", 14, .semibold)
                av.tintColor = .white
                av.contentMode = .center
            }
            let name = UILabel(frame: CGRect(x: 52, y: 6, width: 260, height: 19))
            name.text = m["name"] as? String
            name.font = .systemFont(ofSize: 15, weight: .semibold)
            name.textColor = .white
            let user = UILabel(frame: CGRect(x: 52, y: 25, width: 260, height: 17))
            user.text = "@" + (m["user"] as? String ?? "")
            user.font = .systemFont(ofSize: 13)
            user.textColor = Self.grey
            for v in [av, name, user] as [UIView] { v.isUserInteractionEnabled = false; row.addSubview(v) }
            row.addAction(UIAction { [weak self] _ in
                UISelectionFeedbackGenerator().selectionChanged()
                self?.run("window.__ghostNG && window.__ghostNG.mention(\(i))")
            }, for: .touchUpInside)
            mentionGlass.contentView.addSubview(row)
            mentionRows.append(row)
        }
    }

    // MARK: + menu (Messages' list of apps: Camera, Photos, Stickers, Voice note)

    private let plusBackdrop = UIVisualEffectView(effect: nil)
    private let plusPanel = UIVisualEffectView(effect: GhostGlassChrome.glass(interactive: false))
    private var plusOpen = false
    private static let plusItems: [(id: String, label: String, symbol: String, color: UIColor)] = [
        ("camera", "Camera", "camera.fill", UIColor(white: 0.42, alpha: 1)),
        ("photos", "Photos", "photo.on.rectangle.angled", UIColor(red: 0.2, green: 0.55, blue: 1, alpha: 1)),
        ("stickers", "Stickers", "face.smiling.inverse", UIColor(red: 1, green: 0.72, blue: 0.1, alpha: 1)),
        ("voice", "Voice Note", "waveform", UIColor(red: 1, green: 0.3, blue: 0.3, alpha: 1)),
    ]

    private func buildPlusMenu() {
        plusBackdrop.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(backdropTapped)))
        plusBackdrop.isHidden = true
        plusPanel.cornerConfiguration = .uniformCorners(radius: .fixed(26))
        plusPanel.isHidden = true
        for (i, item) in Self.plusItems.enumerated() {
            let row = UIControl()
            row.tag = i
            row.isAccessibilityElement = true
            row.accessibilityLabel = item.label
            row.accessibilityTraits = .button
            let disc = UIView(frame: CGRect(x: 14, y: 8, width: 36, height: 36))
            disc.backgroundColor = item.color
            disc.layer.cornerRadius = 18
            let icon = UIImageView(image: Self.symbol(item.symbol, 16, .semibold))
            icon.tintColor = .white
            icon.contentMode = .center
            icon.frame = disc.bounds
            disc.addSubview(icon)
            let label = UILabel(frame: CGRect(x: 62, y: 0, width: 160, height: 52))
            label.text = item.label
            label.font = .systemFont(ofSize: 17, weight: .medium)
            label.textColor = .white
            for v in [disc, label] { v.isUserInteractionEnabled = false; row.addSubview(v) }
            row.addAction(UIAction { [weak self] _ in self?.plusPicked(item.id) }, for: .touchUpInside)
            plusPanel.contentView.addSubview(row)
        }
        addSubview(plusBackdrop)
        addSubview(plusPanel)
    }
    @objc private func backdropTapped() { closePlusMenu() }

    private func togglePlusMenu() { plusOpen ? closePlusMenu() : openPlusMenu() }

    private func openPlusMenu() {
        guard composerShown, !plusOpen else { return }
        plusOpen = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        textView.resignFirstResponder()
        let rowH: CGFloat = 52, n = CGFloat(Self.plusItems.count)
        let panel = CGRect(x: M.side, y: plusButton.frame.minY + chatLayer.frame.minY - 12 - (n * rowH + 12), width: 220, height: n * rowH + 12)
        plusBackdrop.frame = bounds
        plusPanel.frame = panel
        for (i, row) in plusPanel.contentView.subviews.enumerated() { row.frame = CGRect(x: 0, y: 6 + CGFloat(i) * rowH, width: panel.width, height: rowH) }
        plusBackdrop.isHidden = false
        plusPanel.isHidden = false
        bringSubviewToFront(plusBackdrop)
        bringSubviewToFront(plusPanel)
        // grows out of the + button
        let origin = plusButton.convert(CGPoint(x: plusButton.bounds.midX, y: plusButton.bounds.midY), to: self)
        plusPanel.transform = CGAffineTransform(translationX: origin.x - panel.midX, y: origin.y - panel.midY).scaledBy(x: 0.2, y: 0.2)
        plusPanel.alpha = 0
        plusButton.configuration?.image = Self.symbol("xmark", 16, .semibold)
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.2) {
            self.plusPanel.transform = .identity
            self.plusPanel.alpha = 1
            self.plusBackdrop.effect = UIBlurEffect(style: .systemThinMaterialDark)
        }
        plusButton.accessibilityLabel = "Close"
        UIAccessibility.post(notification: .screenChanged, argument: plusPanel.contentView.subviews.first)
    }

    func closePlusMenu() {
        guard plusOpen else { return }
        plusOpen = false
        plusButton.configuration?.image = Self.symbol("plus", 18, .medium)
        plusButton.accessibilityLabel = "More"
        let origin = plusButton.convert(CGPoint(x: plusButton.bounds.midX, y: plusButton.bounds.midY), to: self)
        let panel = plusPanel.frame
        UIView.animate(withDuration: 0.26, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            self.plusPanel.transform = CGAffineTransform(translationX: origin.x - panel.midX, y: origin.y - panel.midY).scaledBy(x: 0.2, y: 0.2)
            self.plusPanel.alpha = 0
            self.plusBackdrop.effect = nil
        } completion: { _ in
            if !self.plusOpen { self.plusPanel.isHidden = true; self.plusBackdrop.isHidden = true; self.plusPanel.transform = .identity }
        }
    }

    private func plusPicked(_ id: String) {
        UISelectionFeedbackGenerator().selectionChanged()
        closePlusMenu()
        run("window.__ghostNG && window.__ghostNG.plus(\(Self.json(id)))")
    }

    // MARK: long-press (reactions tray + menu)

    private let trayGlass = UIVisualEffectView(effect: GhostGlassChrome.glass())
    private let menuGlass = UIVisualEffectView(effect: GhostGlassChrome.glass())
    private var trayViews: [UIView] = []
    private var menuViews: [UIView] = []
    private var lastPress = ""
    private static let menuSymbols = ["phonesnap": "checkmark", "reply": "arrowshape.turn.up.left", "copy": "doc.on.doc", "save": "bookmark",
                                      "bookmark": "star", "pin": "pin", "stick": "face.smiling", "fav": "face.smiling",
                                      "photos": "square.and.arrow.down", "delete": "trash"]

    private func buildPress() {
        trayGlass.cornerConfiguration = .capsule()
        menuGlass.cornerConfiguration = .uniformCorners(radius: .fixed(22))
        menuGlass.clipsToBounds = true
        addSubview(trayGlass)
        addSubview(menuGlass)
    }
    private func pressButton(_ id: String, frame: CGRect, label: String) -> UIControl {
        let c = UIControl(frame: frame)
        c.accessibilityLabel = label
        c.isAccessibilityElement = true
        c.accessibilityTraits = .button // (VoiceOver, and the UI tour finds "Reply" as a button)
        c.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.run("window.__ghostNG && window.__ghostNG.tap(\(GhostGlassChrome.json(id)))")
        }, for: .touchUpInside)
        return c
    }

    private func applyPress(_ s: [String: Any]?) {
        let tray = s?["tray"] as? [String: Any], menu = s?["menu"] as? [String: Any]
        if let tray, let tr = rect(tray["rect"]) {
            trayGlass.frame = tr
            // rebuild the contents only when they change (they're fixed while the layer is open)
            let key = "\(tray["items"] ?? "")|\(tray["more"] ?? "")|\(tr.size)"
            if key != lastPress {
                lastPress = key
                trayViews.forEach { $0.removeFromSuperview() }
                trayViews = []
                for item in tray["items"] as? [[String: Any]] ?? [] {
                    guard let ir = rect(item["rect"]) else { continue }
                    let f = ir.offsetBy(dx: -tr.minX, dy: -tr.minY)
                    let emoji = item["emoji"] as? String ?? ""
                    let c = pressButton("react:" + emoji, frame: f, label: "React " + emoji)
                    if item["mine"] as? Bool == true {
                        let ring = UIView(frame: c.bounds.insetBy(dx: 1, dy: 1))
                        ring.backgroundColor = GhostGlassChrome.blue.withAlphaComponent(0.32)
                        ring.layer.cornerRadius = ring.bounds.width / 2
                        ring.layer.borderWidth = 1
                        ring.layer.borderColor = GhostGlassChrome.blue.withAlphaComponent(0.8).cgColor
                        ring.isUserInteractionEnabled = false
                        c.addSubview(ring)
                    }
                    if let url = item["img"] as? String {
                        let iv = GhostURLImageView(frame: c.bounds.insetBy(dx: f.width * 0.12, dy: f.height * 0.12))
                        iv.contentMode = .scaleAspectFit
                        iv.isUserInteractionEnabled = false
                        load(url, into: iv)
                        c.addSubview(iv)
                    } else {
                        let l = UILabel(frame: c.bounds)
                        l.text = emoji
                        l.font = .systemFont(ofSize: f.height * 0.6)
                        l.textAlignment = .center
                        c.addSubview(l)
                    }
                    trayGlass.contentView.addSubview(c)
                    trayViews.append(c)
                }
                if let mr = rect(tray["more"]) {
                    let f = mr.offsetBy(dx: -tr.minX, dy: -tr.minY)
                    let sep = UIView(frame: CGRect(x: f.minX - 7, y: f.midY - 12, width: 0.5, height: 24))
                    sep.backgroundColor = UIColor(white: 1, alpha: 0.22)
                    trayGlass.contentView.addSubview(sep)
                    trayViews.append(sep)
                    let c = pressButton("react-more", frame: f, label: "More reactions")
                    let disc = UIView(frame: c.bounds.insetBy(dx: 2, dy: 2))
                    disc.backgroundColor = UIColor(white: 1, alpha: 0.14)
                    disc.layer.cornerRadius = disc.bounds.width / 2
                    disc.isUserInteractionEnabled = false
                    let plus = UIImageView(image: GhostGlassChrome.symbol("plus", 18, .medium))
                    plus.tintColor = .white
                    plus.frame = c.bounds
                    plus.contentMode = .center
                    c.addSubview(disc)
                    c.addSubview(plus)
                    trayGlass.contentView.addSubview(c)
                    trayViews.append(c)
                }
            }
            setShown(trayGlass, true)
        } else { setShown(trayGlass, false); if tray == nil { lastPress = "" } }

        if let menu, let mr = rect(menu["rect"]) {
            menuGlass.frame = mr
            menuViews.forEach { $0.removeFromSuperview() }
            menuViews = []
            let local = { (r: CGRect) in r.offsetBy(dx: -mr.minX, dy: -mr.minY) }
            if let head = menu["head"] as? [String: Any], let hr = rect(head["rect"]) {
                let f = local(hr)
                let band = UIView(frame: f)
                band.backgroundColor = UIColor(white: 1, alpha: 0.05)
                band.isUserInteractionEnabled = false
                let lines = head["lines"] as? [String] ?? []
                for (i, line) in lines.enumerated() {
                    // one line (the time alone): centred in the band, not clipped at its top (1.20.1)
                    let y = lines.count == 1 ? (f.height - 19) / 2 : i == 0 ? f.height / 2 - 21 : f.height / 2 + 2
                    let l = UILabel(frame: CGRect(x: 16, y: y, width: f.width - (lines.count == 1 ? 32 : 100), height: 19))
                    l.text = line
                    l.font = i == 0 ? .systemFont(ofSize: 14, weight: .semibold) : .systemFont(ofSize: 13)
                    l.textColor = i == 0 ? .white : UIColor(red: 235 / 255, green: 235 / 255, blue: 245 / 255, alpha: 0.62)
                    band.addSubview(l)
                }
                for (i, url) in (head["avatars"] as? [String] ?? []).enumerated().reversed() {
                    let iv = GhostURLImageView(frame: CGRect(x: f.width - 16 - 18 - CGFloat(i) * 13, y: f.height / 2 + 1, width: 18, height: 18))
                    iv.layer.cornerRadius = 9
                    iv.layer.masksToBounds = true
                    iv.contentMode = .scaleAspectFill
                    iv.backgroundColor = UIColor(white: 0.3, alpha: 1)
                    load(url, into: iv)
                    band.addSubview(iv)
                }
                menuGlass.contentView.addSubview(band)
                menuViews.append(band)
            }
            let rows = menu["rows"] as? [[String: Any]] ?? []
            for (i, row) in rows.enumerated() {
                guard let rr = rect(row["rect"]), let act = row["act"] as? String else { continue }
                let f = local(rr)
                let label = row["label"] as? String ?? act
                let danger = row["danger"] as? Bool == true
                let color = danger ? UIColor(red: 1, green: 0.27, blue: 0.36, alpha: 1) : UIColor.white
                let c = pressButton("act:" + act, frame: f, label: label)
                let l = UILabel(frame: CGRect(x: 16, y: 0, width: f.width - 60, height: f.height))
                l.text = label
                l.font = .systemFont(ofSize: 17)
                l.textColor = color
                let icon = UIImageView(image: GhostGlassChrome.symbol(GhostGlassChrome.menuSymbols[act] ?? "circle", 16, .regular))
                icon.tintColor = color
                icon.contentMode = .center
                icon.frame = CGRect(x: f.width - 44, y: 0, width: 30, height: f.height)
                c.addSubview(l)
                c.addSubview(icon)
                if i > 0 {
                    let sep = UIView(frame: CGRect(x: 16, y: 0, width: f.width - 32, height: 0.5))
                    sep.backgroundColor = UIColor(white: 1, alpha: 0.12)
                    c.addSubview(sep)
                }
                menuGlass.contentView.addSubview(c)
                menuViews.append(c)
            }
            setShown(menuGlass, true)
        } else { setShown(menuGlass, false) }
    }

    // MARK: state from ui.js

    private var factor: CGFloat = 1
    /// ui.js's CSS pixels -> this view's points (the web view is laid out wider and scaled down: App.swift appScale)
    private func rect(_ any: Any?) -> CGRect? {
        guard let a = any as? [NSNumber], a.count == 4, let web = webView else { return nil }
        let r = CGRect(x: CGFloat(a[0].doubleValue) * factor, y: CGFloat(a[1].doubleValue) * factor,
                       width: CGFloat(a[2].doubleValue) * factor, height: CGFloat(a[3].doubleValue) * factor)
        return web.convert(r, to: self)
    }
    /// the tab bar's and header's rects come at rest (ui.js takes its screen's slide out): the layer's transform moves them
    private func restFrame(_ r: CGRect, home: Bool) -> CGRect { r }

    /// One state from ui.js: { on, vw, vh, nav, tab, home, header, composer, press } (each part null when it isn't shown).
    func apply(_ state: [String: Any]) {
        guard state["on"] as? Bool == true, let web = webView else { return hideAll() }
        let vw = (state["vw"] as? NSNumber)?.doubleValue ?? 0
        factor = vw > 0 ? web.bounds.width / CGFloat(vw) : 1
        if let n = state["nav"] as? [String: Any], !navAnimating {
            setNav(conv: CGFloat((n["conv"] as? NSNumber)?.doubleValue ?? 0), home: CGFloat((n["home"] as? NSNumber)?.doubleValue ?? 0), ms: 0)
        }
        UIView.performWithoutAnimation {
            applyTab(state["tab"] as? [String: Any])
            applyHomeHeader(state["home"] as? [String: Any])
            applyHeader(state["header"] as? [String: Any])
            applyPress(state["press"] as? [String: Any])
        }
        applyComposer(state["composer"] as? [String: Any])
        if state["header"] == nil || state["header"] is NSNull, textView.isFirstResponder { textView.resignFirstResponder() }
    }
    func hideAll() {
        for v in [tabGlass, searchButton, newChatButton, backButton, titleGlass, actionButton, backBadge, trayGlass, menuGlass] as [UIView] { setShown(v, false) }
        applyComposer(nil)
        if textView.isFirstResponder { textView.resignFirstResponder() }
    }

    // MARK: the chat sliding in / swiped back

    private var navAnimator: UIViewPropertyAnimator?
    private var navAnimating = false
    private var navConv: CGFloat = 0, navHome: CGFloat = 0
    /// Each layer's offset as a share of the width (the chat: 0 open … 1 off to the right; the inbox: 0 … -0.3), with
    /// the web's own slide curve (ui.css --gh-spring, 0.38 s) when ms > 0. ui.js sends it as it moves its screens.
    func setNav(conv: CGFloat, home: CGFloat, ms: Double) {
        if conv == navConv && home == navHome && (ms > 0) == navAnimating { return }
        navConv = conv
        navHome = home
        let w = bounds.width
        let apply = {
            self.chatLayer.transform = CGAffineTransform(translationX: conv * w, y: 0)
            self.homeLayer.transform = CGAffineTransform(translationX: home * w, y: 0)
        }
        navAnimator?.stopAnimation(true)
        navAnimator = nil
        if ms > 0 {
            navAnimating = true
            let a = UIViewPropertyAnimator(duration: ms / 1000, timingParameters: UICubicTimingParameters(controlPoint1: CGPoint(x: 0.32, y: 0.72), controlPoint2: CGPoint(x: 0, y: 1)))
            a.isUserInteractionEnabled = true
            a.addAnimations(apply)
            a.addCompletion { [weak self] _ in self?.navAnimating = false }
            navAnimator = a
            a.startAnimation()
        } else {
            navAnimating = false
            UIView.performWithoutAnimation(apply)
        }
    }

    private func setShown(_ v: UIView, _ show: Bool) {
        if show == !v.isHidden && (show ? v.alpha == 1 : true) { return }
        if show {
            v.isHidden = false
            UIView.animate(withDuration: 0.16) { v.alpha = 1 }
        } else {
            v.alpha = 0
            v.isHidden = true
        }
    }
    fileprivate static func json(_ s: String) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: [s]), let t = String(data: d, encoding: .utf8) else { return "\"\"" }
        return t + "[0]"
    }
}
