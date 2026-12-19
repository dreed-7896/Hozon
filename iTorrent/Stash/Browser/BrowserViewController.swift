//
//  BrowserViewController.swift
//  Hozon
//
//  The browser layer over Downloads: web content above one bottom dock. The dock holds the
//  address field (with the ad-block shield) and Back, Forward/Home, Menu, Downloads (back to
//  the Downloads screen) and Tabs.
//  It tucks away while scrolling down and rides on top of the keyboard while typing.
//  A floating button appears when the page has a video to save.
//

import Combine
import LibTorrent
import MvvmFoundation
import SwiftUI
import UIKit
import WebKit

final class BrowserViewController: UIViewController {
    let session = BrowserSession()
    private var tabSubscriptions = Set<AnyCancellable>()
    private var subscriptions = Set<AnyCancellable>()

    // Content
    private let contentView = UIView()
    private var startPage: UIHostingController<StartPageView>?
    private let suggestionsView = UITableView(frame: .zero, style: .plain)
    private var suggestions: [BrowserHistoryEntry] = []
    /// What's typed in the address bar; shown as the first "Search …" row.
    private var suggestionQuery = ""
    private weak var shownWebView: WKWebView?
    private var shownTabID: UUID?
    private var scrollObservation: NSKeyValueObservation?
    private var themeObservations: [NSKeyValueObservation] = []
    /// Fills the status bar area with the page's theme color, like Safari.
    private let statusBackdrop = UIView()
    private var statusBarStyle: UIStatusBarStyle = .default
    private var lastScrollOffset: CGFloat = 0
    /// The colors drawn along the top and bottom edges of the shown page, read from small snapshots.
    /// WebKit's own guess (`underPageBackgroundColor`) can be the system black for pages that set no
    /// background, which left a black band under the status bar on white pages.
    private var pageEdgeColors: (top: UIColor?, bottom: UIColor?) = (nil, nil)
    private weak var pageEdgeSource: WKWebView?
    private var pageEdgeSample: DispatchWorkItem?

    // Dock
    private let dock = UIView()
    private let progressView = UIProgressView(progressViewStyle: .bar)
    private let addressBox = UIView()
    private let shieldButton = UIButton(type: .system)
    private let addressField = UITextField()
    private let reloadButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let buttonRow = UIStackView()
    private let backButton = UIButton(type: .system)
    private lazy var dockBottom: NSLayoutConstraint = self.dock.bottomAnchor.constraint(equalTo: self.view.bottomAnchor, constant: -20)
    private let forwardButton = UIButton(type: .system)
    private let menuButton = UIButton(type: .system)
    private let downloadsButton = UIButton(type: .system)
    private let downloadsBadge = UILabel()
    private let downloadsRing = CAShapeLayer()
    private let tabsButton = UIButton(type: .system)
    private var isDockCollapsed = false
    /// Typing in the page (not the address bar): the dock steps aside instead of riding on the keyboard.
    private var isTypingInPage = false
    private lazy var dockAboveKeyboard: NSLayoutConstraint = self.dock.bottomAnchor.constraint(
        lessThanOrEqualTo: self.view.keyboardLayoutGuide.topAnchor, constant: -6)

    // Video button
    private let videoButton = UIButton(type: .custom)
    private let videoBadge = UILabel()

    private var isEditingAddress = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = SColor.bg
        // Nothing draws outside the browser: the start page's glow spilled over Downloads while the
        // browser slid away.
        view.clipsToBounds = true
        buildDock()
        buildContent()
        buildVideoButton()
        buildSuggestions()

        session.$selectedID.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] id in
                guard let self, id != self.shownTabID || id == nil else { return }
                self.showSelectedTab()
            }
            .store(in: &subscriptions)
        session.$tabs.receive(on: DispatchQueue.main)
            .sink { [weak self] tabs in self?.updateTabsButton(count: tabs.count) }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                self?.session.save()
                BrowserStore.shared.noteLeftApp()
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in self?.autoClearIfDue() }
            .store(in: &subscriptions)
        let store = BrowserStore.shared
        Publishers.CombineLatest(store.$adBlockEnabled, store.$adBlockAllowlist).dropFirst()
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] _, _ in self?.refreshAdBlock(reload: true) }
            .store(in: &subscriptions)
        store.$darkPages.dropFirst().removeDuplicates()
            .sink { [weak self] enabled in self?.applyDarkPages(enabled) }
            .store(in: &subscriptions)
        DownloadActivity.shared.$speed.receive(on: DispatchQueue.main)
            .sink { [weak self] speed in self?.updateDownloadsBadge(speed) }
            .store(in: &subscriptions)
        DownloadActivity.shared.$progress.receive(on: DispatchQueue.main)
            .sink { [weak self] progress in self?.updateDownloadsRing(progress) }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
            .sink { [weak self] _ in self?.keyboardWillShow() }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
            .sink { [weak self] _ in self?.setTypingInPage(false) }
            .store(in: &subscriptions)

        AdBlocker.refreshListIfNeeded()
        refreshAdBlock(reload: false)
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { statusBarStyle }

    /// Set while closing from landscape on iPhone: the browser turns upright before it goes.
    var turnsUprightToClose = false {
        didSet {
            guard turnsUprightToClose != oldValue else { return }
            setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        turnsUprightToClose ? .portrait : super.supportedInterfaceOrientations
    }

    /// VoiceOver's escape gesture goes back to Downloads (unless the address bar is being edited).
    override func accessibilityPerformEscape() -> Bool {
        if isEditingAddress {
            addressField.resignFirstResponder()
        } else {
            AppRootController.current?.showDownloads()
        }
        return true
    }

    /// Colors the area under the status bar from the page (theme-color meta tag, else the color drawn
    /// along its top edge), and the area around the dock from the page's bottom edge, so the page runs
    /// edge to edge. The start page's own background runs up under the status bar.
    private func updateStatusBackdrop() {
        var color: UIColor = SColor.bg
        var surround: UIColor = SColor.bg
        if let tab = session.selected, !tab.isHome, tab.isWebViewLoaded, tab.webView === shownWebView, startPage == nil {
            let webView = tab.webView
            let edges: (top: UIColor?, bottom: UIColor?) = pageEdgeSource === webView ? pageEdgeColors : (top: nil, bottom: nil)
            color = webView.themeColor ?? edges.top ?? webView.underPageBackgroundColor ?? SColor.bg
            surround = edges.bottom ?? webView.underPageBackgroundColor ?? webView.themeColor ?? SColor.bg
        }
        let resolved = color.resolvedColor(with: traitCollection)
        let resolvedSurround = surround.resolvedColor(with: traitCollection)
        let backdrop: UIColor = startPage == nil ? resolved : .clear
        UIView.animate(withDuration: 0.2) {
            self.statusBackdrop.backgroundColor = backdrop
            self.view.backgroundColor = resolvedSurround
            self.contentView.backgroundColor = resolvedSurround
        }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let light = 0.2126 * red + 0.7152 * green + 0.0722 * blue > 0.6
        let style: UIStatusBarStyle = light ? .darkContent : .lightContent
        if style != statusBarStyle {
            statusBarStyle = style
            setNeedsStatusBarAppearanceUpdate()
        }
    }

    /// Reads the page's edge colors once scrolling or loading settles.
    private func schedulePageEdgeSample(after delay: TimeInterval = 0.3) {
        pageEdgeSample?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.samplePageEdges() }
        pageEdgeSample = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Snapshots a thin strip along the top and bottom of the shown page and keeps their main colors.
    private func samplePageEdges() {
        guard let webView = shownWebView, startPage == nil, webView.window != nil,
              webView.bounds.width > 1, webView.bounds.height > 8 else { return }
        let bounds = webView.bounds
        let top = CGRect(x: 0, y: 0, width: bounds.width, height: 2)
        let bottom = CGRect(x: 0, y: bounds.height - 2, width: bounds.width, height: 2)
        snapshotColor(of: webView, strip: top) { [weak self, weak webView] topColor in
            guard let self, let webView else { return }
            self.snapshotColor(of: webView, strip: bottom) { [weak self, weak webView] bottomColor in
                guard let self, let webView, webView === self.shownWebView else { return }
                self.pageEdgeColors = (top: topColor, bottom: bottomColor)
                self.pageEdgeSource = webView
                self.updateStatusBackdrop()
            }
        }
    }

    private func snapshotColor(of webView: WKWebView, strip: CGRect, completion: @escaping (UIColor?) -> Void) {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = strip
        configuration.snapshotWidth = NSNumber(value: 96)
        webView.takeSnapshot(with: configuration) { image, _ in
            completion(image?.dominantEdgeColor)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        // Layer colors don't follow light/dark on their own.
        downloadsRing.strokeColor = SColor.mint.resolvedColor(with: traitCollection).cgColor
        addressBox.layer.borderColor = isEditingAddress ? view.tintColor.cgColor : UIColor.clear.cgColor
        updateStatusBackdrop()
        updateTabsButton(count: session.tabs.count)
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        dockBottom.constant = -DockMetrics.bottomGap(deviceSafeBottom: view.safeAreaInsets.bottom)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = downloadsButton.bounds
        guard bounds.width > 0 else { return }
        downloadsRing.frame = bounds
        downloadsRing.path = UIBezierPath(arcCenter: CGPoint(x: bounds.midX, y: bounds.midY), radius: 10,
                                          startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
    }

    private func updateDownloadsRing(_ progress: Double?) {
        guard let progress else {
            downloadsRing.isHidden = true
            return
        }
        downloadsRing.strokeColor = SColor.mint.resolvedColor(with: traitCollection).cgColor
        downloadsRing.isHidden = false
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.6)
        downloadsRing.strokeEnd = CGFloat(max(0.03, progress))
        CATransaction.commit()
    }

    // MARK: - Layout

    private func iconButton(_ button: UIButton, _ icon: Icon, label: String, size: CGFloat = 24) {
        var configuration = UIButton.Configuration.plain()
        configuration.image = icon.image(size)
        configuration.baseForegroundColor = SColor.text
        configuration.contentInsets = .zero
        button.configuration = configuration
        button.accessibilityLabel = label
        button.configurationUpdateHandler = { button in
            var updated = button.configuration
            updated?.baseForegroundColor = button.isEnabled ? SColor.text : SColor.text3.withAlphaComponent(0.4)
            button.configuration = updated
            button.alpha = button.isHighlighted ? 0.55 : 1
        }
    }

    private func buildDock() {
        // A floating rounded dock above the home indicator (and above the keyboard while typing).
        dock.backgroundColor = SColor.s1
        dock.layer.cornerRadius = 26
        dock.layer.cornerCurve = .continuous
        dock.layer.borderWidth = 1
        dock.borderColor = SColor.border
        dock.shadowColor = SColor.shadow
        dock.layer.shadowOpacity = 1
        dock.layer.shadowRadius = 18
        dock.layer.shadowOffset = CGSize(width: 0, height: 6)
        dock.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dock)

        // Address capsule: shield | field | reload, with the load progress along its bottom edge.
        addressBox.backgroundColor = SColor.s2
        addressBox.layer.cornerRadius = 21
        addressBox.layer.cornerCurve = .continuous
        addressBox.layer.borderColor = UIColor.clear.cgColor
        addressBox.layer.borderWidth = 1.5
        addressBox.clipsToBounds = true
        addressBox.translatesAutoresizingMaskIntoConstraints = false

        progressView.trackTintColor = .clear
        progressView.alpha = 0
        progressView.translatesAutoresizingMaskIntoConstraints = false
        addressBox.addSubview(progressView)

        iconButton(shieldButton, .shield, label: "Ad blocker", size: 21)
        shieldButton.showsMenuAsPrimaryAction = true
        shieldButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.shieldMenu() ?? [])
        }])

        let divider = UIView()
        divider.backgroundColor = SColor.divider
        divider.translatesAutoresizingMaskIntoConstraints = false

        addressField.placeholder = "Search or enter address"
        addressField.font = SFont.ui(16, .medium) ?? .systemFont(ofSize: 16, weight: .medium)
        addressField.textColor = SColor.text
        addressField.keyboardType = .webSearch
        addressField.returnKeyType = .go
        addressField.autocapitalizationType = .none
        addressField.autocorrectionType = .no
        addressField.spellCheckingType = .no
        addressField.clearButtonMode = .whileEditing
        addressField.textContentType = .URL
        addressField.delegate = self
        addressField.addTarget(self, action: #selector(addressChanged), for: .editingChanged)

        iconButton(reloadButton, .reload, label: "Reload", size: 20)
        reloadButton.addTarget(self, action: #selector(reloadOrStop), for: .touchUpInside)

        let inner = UIStackView(arrangedSubviews: [shieldButton, divider, addressField, reloadButton])
        inner.spacing = 10
        inner.alignment = .center
        inner.translatesAutoresizingMaskIntoConstraints = false
        addressBox.addSubview(inner)

        // Swipe the address bar to move between tabs.
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(addressSwiped(_:)))
            swipe.direction = direction
            addressBox.addGestureRecognizer(swipe)
        }

        var cancel = UIButton.Configuration.plain()
        var cancelTitle = AttributedString("Cancel")
        cancelTitle.font = SFont.ui(15, .semibold) ?? .systemFont(ofSize: 15, weight: .semibold)
        cancel.attributedTitle = cancelTitle
        cancel.contentInsets = .init(top: 0, leading: 12, bottom: 0, trailing: 4)
        cancelButton.configuration = cancel
        cancelButton.isHidden = true
        cancelButton.addTarget(self, action: #selector(cancelEditing), for: .touchUpInside)
        cancelButton.setContentHuggingPriority(.required, for: .horizontal)
        cancelButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let addressRow = UIStackView(arrangedSubviews: [addressBox, cancelButton])
        addressRow.alignment = .fill
        addressRow.isLayoutMarginsRelativeArrangement = true
        addressRow.directionalLayoutMargins = .init(top: 8, leading: 8, bottom: 2, trailing: 8)

        // Buttons: back, forward/home, menu, downloads, tabs
        iconButton(backButton, .back, label: "Back")
        iconButton(forwardButton, .forward, label: "Forward")
        iconButton(menuButton, .menu, label: "Menu")
        iconButton(downloadsButton, .downloads, label: "Downloads")
        downloadsButton.accessibilityHint = "Back to your downloads"
        backButton.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        forwardButton.addTarget(self, action: #selector(goForwardOrHome), for: .touchUpInside)
        menuButton.addTarget(self, action: #selector(showMenu), for: .touchUpInside)
        downloadsButton.addTarget(self, action: #selector(showDownloads), for: .touchUpInside)
        tabsButton.addTarget(self, action: #selector(showTabs), for: .touchUpInside)
        tabsButton.accessibilityLabel = "Tabs"
        tabsButton.accessibilityHint = "Hold to open a new tab"
        backButton.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(backLongPress(_:))))
        tabsButton.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(tabsLongPress(_:))))

        downloadsBadge.font = SFont.ui(9, .bold) ?? .systemFont(ofSize: 9, weight: .bold)
        downloadsBadge.textAlignment = .center
        downloadsBadge.isHidden = true
        downloadsBadge.backgroundColor = SColor.mint
        downloadsBadge.textColor = SColor.onAccent
        downloadsBadge.layer.cornerRadius = 7.5
        downloadsBadge.layer.masksToBounds = true
        downloadsBadge.translatesAutoresizingMaskIntoConstraints = false
        downloadsButton.addSubview(downloadsBadge)

        // Progress of running downloads, drawn over the icon's circle.
        downloadsRing.fillColor = UIColor.clear.cgColor
        downloadsRing.strokeColor = SColor.mint.cgColor
        downloadsRing.lineWidth = 2.4
        downloadsRing.lineCap = .round
        downloadsRing.strokeEnd = 0
        downloadsRing.isHidden = true
        downloadsButton.layer.addSublayer(downloadsRing)

        for button in [backButton, forwardButton, menuButton, downloadsButton, tabsButton] { buttonRow.addArrangedSubview(button) }
        buttonRow.distribution = .fillEqually
        buttonRow.heightAnchor.constraint(equalToConstant: 50).isActive = true

        let stack = UIStackView(arrangedSubviews: [addressRow, buttonRow])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        dock.addSubview(stack)

        // Just above the home indicator, and 6pt above the keyboard while it's up.
        if #available(iOS 17, *) { view.keyboardLayoutGuide.usesBottomSafeArea = false }
        dockBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            dock.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 10),
            dock.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -10),
            dockBottom,
            dockAboveKeyboard,

            stack.topAnchor.constraint(equalTo: dock.topAnchor),
            stack.leadingAnchor.constraint(equalTo: dock.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: dock.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: dock.bottomAnchor, constant: -2),

            addressBox.heightAnchor.constraint(equalToConstant: 44),
            inner.leadingAnchor.constraint(equalTo: addressBox.leadingAnchor, constant: 6),
            inner.trailingAnchor.constraint(equalTo: addressBox.trailingAnchor, constant: -6),
            inner.topAnchor.constraint(equalTo: addressBox.topAnchor),
            inner.bottomAnchor.constraint(equalTo: addressBox.bottomAnchor),
            shieldButton.widthAnchor.constraint(equalToConstant: 34),
            shieldButton.heightAnchor.constraint(equalToConstant: 34),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 20),
            reloadButton.widthAnchor.constraint(equalToConstant: 34),
            reloadButton.heightAnchor.constraint(equalToConstant: 34),
            progressView.leadingAnchor.constraint(equalTo: addressBox.leadingAnchor),
            progressView.trailingAnchor.constraint(equalTo: addressBox.trailingAnchor),
            progressView.bottomAnchor.constraint(equalTo: addressBox.bottomAnchor),
            progressView.heightAnchor.constraint(equalToConstant: 2.5),

            downloadsBadge.leadingAnchor.constraint(equalTo: downloadsButton.centerXAnchor, constant: 3),
            downloadsBadge.centerYAnchor.constraint(equalTo: downloadsButton.centerYAnchor, constant: -11),
            downloadsBadge.heightAnchor.constraint(equalToConstant: 15),
            downloadsBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 15)
        ])
        updateTabsButton(count: session.tabs.count)
    }

    private func buildContent() {
        contentView.backgroundColor = SColor.bg
        contentView.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(contentView, at: 0)
        statusBackdrop.backgroundColor = SColor.bg
        statusBackdrop.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(statusBackdrop, aboveSubview: contentView)
        NSLayoutConstraint.activate([
            statusBackdrop.topAnchor.constraint(equalTo: view.topAnchor),
            statusBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusBackdrop.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            // Content runs up under the status bar: web pages start below it (their own constraint),
            // the start page's background fills it.
            contentView.topAnchor.constraint(equalTo: view.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -8)
        ])
    }

    private func buildVideoButton() {
        var configuration = UIButton.Configuration.filled()
        configuration.image = Icon.saveVideo.image(26)
        configuration.cornerStyle = .capsule
        videoButton.configuration = configuration
        videoButton.configurationUpdateHandler = { button in
            var updated = button.configuration
            updated?.baseBackgroundColor = SColor.mint
            updated?.baseForegroundColor = SColor.onAccent
            button.configuration = updated
            button.transform = button.isHighlighted ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity
        }
        videoButton.accessibilityLabel = "Save video"
        videoButton.layer.shadowColor = UIColor.black.cgColor
        videoButton.layer.shadowOpacity = 0.4
        videoButton.layer.shadowRadius = 12
        videoButton.layer.shadowOffset = CGSize(width: 0, height: 5)
        videoButton.addTarget(self, action: #selector(showMedia), for: .touchUpInside)
        videoButton.translatesAutoresizingMaskIntoConstraints = false
        videoButton.isHidden = true
        view.addSubview(videoButton)

        videoBadge.font = SFont.ui(11, .bold) ?? .systemFont(ofSize: 11, weight: .bold)
        videoBadge.textColor = SColor.bg
        videoBadge.backgroundColor = SColor.text
        videoBadge.textAlignment = .center
        videoBadge.layer.cornerRadius = 10
        videoBadge.layer.masksToBounds = true
        videoBadge.translatesAutoresizingMaskIntoConstraints = false
        videoButton.addSubview(videoBadge)

        NSLayoutConstraint.activate([
            videoButton.widthAnchor.constraint(equalToConstant: 58),
            videoButton.heightAnchor.constraint(equalToConstant: 58),
            videoButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -18),
            videoButton.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -16),
            videoBadge.topAnchor.constraint(equalTo: videoButton.topAnchor, constant: -4),
            videoBadge.trailingAnchor.constraint(equalTo: videoButton.trailingAnchor, constant: 4),
            videoBadge.heightAnchor.constraint(equalToConstant: 20),
            videoBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 20)
        ])
    }

    private func buildSuggestions() {
        suggestionsView.backgroundColor = SColor.bg
        suggestionsView.separatorColor = SColor.divider
        suggestionsView.separatorInset = UIEdgeInsets(top: 0, left: 60, bottom: 0, right: 0)
        suggestionsView.sectionHeaderTopPadding = 0
        suggestionsView.keyboardDismissMode = .onDrag
        suggestionsView.dataSource = self
        suggestionsView.delegate = self
        suggestionsView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        suggestionsView.isHidden = true
        suggestionsView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(suggestionsView)
        NSLayoutConstraint.activate([
            suggestionsView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            suggestionsView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            suggestionsView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            suggestionsView.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -8)
        ])
    }

    // MARK: - Dock state

    /// A rounded square with the tab count; filled for a private tab.
    private static func tabsImage(count: Int, filled: Bool) -> UIImage {
        let size = CGSize(width: 24, height: 24)
        let text = count > 99 ? "∞" : "\(count)"
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 6)
            UIColor.black.setStroke()
            UIColor.black.setFill()
            path.lineWidth = 1.6
            if filled { path.fill() } else { path.stroke() }
            let font = SFont.ui(text.count > 1 ? 10 : 11.5, .bold) ?? .systemFont(ofSize: 11, weight: .bold)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
            let textSize = (text as NSString).size(withAttributes: attributes)
            let origin = CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2)
            if filled { context.cgContext.setBlendMode(.clear) }
            (text as NSString).draw(at: origin, withAttributes: attributes)
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    private func updateTabsButton(count: Int) {
        var configuration = UIButton.Configuration.plain()
        configuration.image = Self.tabsImage(count: count, filled: session.selected?.isPrivate == true)
        configuration.baseForegroundColor = SColor.text
        configuration.contentInsets = .zero
        tabsButton.configuration = configuration
        tabsButton.configurationUpdateHandler = { button in button.alpha = button.isHighlighted ? 0.55 : 1 }
        tabsButton.accessibilityValue = "\(count) tabs"
    }

    /// The combined download speed over the Downloads button (hidden when nothing is transferring).
    private func updateDownloadsBadge(_ speed: UInt64) {
        downloadsBadge.isHidden = speed == 0
        downloadsBadge.text = speed == 0 ? nil : " \(Self.compactSpeed(speed)) "
        downloadsButton.accessibilityValue = speed == 0 ? nil : "\(Self.compactSpeed(speed)) per second"
    }

    /// "850 KB/s", "1.2 MB/s", "12 MB/s".
    static func compactSpeed(_ bytesPerSecond: UInt64) -> String {
        DownloadActivity.compactSpeed(bytesPerSecond)
    }

    private func updateShield() {
        let tab = session.selected
        let page = tab?.isHome == true ? nil : tab?.url
        let active = BrowserStore.shared.isAdBlockActive(on: page)
        shieldButton.configuration?.image = (active ? Icon.shield : Icon.shieldOff).image(21)
        shieldButton.configurationUpdateHandler = { button in
            var updated = button.configuration
            updated?.baseForegroundColor = active ? SColor.mint : SColor.text3
            button.configuration = updated
            button.alpha = button.isHighlighted ? 0.55 : 1
        }
        shieldButton.setNeedsUpdateConfiguration()
        shieldButton.accessibilityValue = active ? "On" : "Off"
    }

    private func updateNavigationButtons() {
        guard let tab = session.selected else { return }
        let onPage = tab.isWebViewLoaded && !tab.isHome
        backButton.isEnabled = tab.isHome ? tab.isWebViewLoaded : tab.canGoBack
        let showsHome = onPage && !tab.canGoForward
        forwardButton.configuration?.image = (showsHome ? Icon.home : Icon.forward).image(24)
        forwardButton.accessibilityLabel = showsHome ? "Home" : "Forward"
        forwardButton.isEnabled = onPage || (tab.isHome && tab.canGoForward)
    }

    // MARK: - Tab switching

    @objc private func addressSwiped(_ gesture: UISwipeGestureRecognizer) {
        guard !isEditingAddress else { return }
        switchTab(by: gesture.direction == .left ? 1 : -1)
    }

    /// Slides to the next or previous tab (swiping the address bar).
    private func switchTab(by offset: Int) {
        guard let index = session.selectedIndex else { return }
        let target = index + offset
        guard session.tabs.indices.contains(target) else {
            // Nudge: there's no tab that way.
            let shift: CGFloat = offset > 0 ? -10 : 10
            UIView.animate(withDuration: 0.12, animations: { self.addressBox.transform = CGAffineTransform(translationX: shift, y: 0) }) { _ in
                UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.5, initialSpringVelocity: 0.8) {
                    self.addressBox.transform = .identity
                }
            }
            return
        }
        UISelectionFeedbackGenerator().selectionChanged()
        let width = contentView.bounds.width
        let snapshot = contentView.snapshotView(afterScreenUpdates: false)
        if let snapshot {
            snapshot.frame = contentView.frame
            view.insertSubview(snapshot, aboveSubview: contentView)
        }
        session.select(session.tabs[target].id)
        showSelectedTab()
        contentView.transform = CGAffineTransform(translationX: offset > 0 ? width : -width, y: 0)
        UIView.animate(withDuration: 0.32, delay: 0, options: .curveEaseOut) {
            self.contentView.transform = .identity
            snapshot?.transform = CGAffineTransform(translationX: offset > 0 ? -width * 0.35 : width * 0.35, y: 0)
            snapshot?.alpha = 0
        } completion: { _ in
            snapshot?.removeFromSuperview()
        }
    }

    private func keyboardWillShow() {
        // The address bar keeps the dock on the keyboard; typing in the page puts it away.
        setTypingInPage(!addressField.isFirstResponder && view.window != nil && presentedViewController == nil)
    }

    /// While typing in the page the dock (address bar and buttons) hides instead of riding on the
    /// keyboard, so the page and what's being typed stay in view.
    private func setTypingInPage(_ typing: Bool) {
        guard typing != isTypingInPage else { return }
        isTypingInPage = typing
        dockAboveKeyboard.isActive = !typing
        dock.isUserInteractionEnabled = !typing
        videoButton.isUserInteractionEnabled = !typing
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            self.dock.alpha = typing ? 0 : 1
            self.videoButton.alpha = typing ? 0 : (self.isDockCollapsed ? 0.85 : 1)
            self.view.layoutIfNeeded()
        }
    }

    private func setDockCollapsed(_ collapsed: Bool, animated: Bool = true) {
        guard collapsed != isDockCollapsed, !(collapsed && isEditingAddress) else { return }
        isDockCollapsed = collapsed
        let changes = {
            self.buttonRow.isHidden = collapsed
            self.buttonRow.alpha = collapsed ? 0 : 1
            self.videoButton.alpha = collapsed ? 0.85 : 1
            self.view.layoutIfNeeded()
        }
        if animated { UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .curveEaseOut], animations: changes) } else { changes() }
    }

    private func scrolled(_ scrollView: UIScrollView) {
        let offset = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        defer { lastScrollOffset = offset }
        // What's under the status bar changes as the page scrolls (sticky headers, sections).
        if scrollView.isDragging || scrollView.isDecelerating { schedulePageEdgeSample() }
        guard scrollView.isDragging || scrollView.isDecelerating else { return }
        let delta = offset - lastScrollOffset
        let atBottom = offset + scrollView.bounds.height >= scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - 4
        if offset <= 8 { setDockCollapsed(false) } else if atBottom { return } else if delta > 6 { setDockCollapsed(true) } else if delta < -10 { setDockCollapsed(false) }
    }

    // MARK: - Tabs

    private func showSelectedTab() {
        guard let tab = session.selected else { return }
        shownTabID = tab.id
        tabSubscriptions.removeAll()
        scrollObservation = nil
        themeObservations = []
        shownWebView?.removeFromSuperview()
        shownWebView = nil
        setDockCollapsed(false, animated: false)

        if tab.isWebViewLoaded || tab.pendingURL != nil { attachWebView(of: tab) }
        updateStartPage()

        tab.$url.combineLatest(tab.$title).receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in self?.updateAddressField(); self?.updateShield() }
            .store(in: &tabSubscriptions)
        tab.$progress.combineLatest(tab.$isLoading).receive(on: DispatchQueue.main)
            .sink { [weak self] progress, loading in self?.updateProgress(progress, loading: loading) }
            .store(in: &tabSubscriptions)
        tab.$canGoBack.combineLatest(tab.$canGoForward, tab.$isHome).receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _ in self?.updateNavigationButtons(); self?.updateStartPage(); self?.updateAddressField() }
            .store(in: &tabSubscriptions)
        tab.$media.combineLatest(tab.$isHome).receive(on: DispatchQueue.main)
            .sink { [weak self] media, home in self?.updateVideoButton(home ? [] : media) }
            .store(in: &tabSubscriptions)
        updateTabsButton(count: session.tabs.count)
        updateShield()
    }

    /// The start page shows for a fresh tab and when Home is pressed.
    private func updateStartPage() {
        defer { updateStatusBackdrop() }
        guard let tab = session.selected else { return }
        let showHome = tab.isHome || (!tab.isWebViewLoaded && tab.pendingURL == nil)
        if showHome {
            if startPage == nil {
                let host = UIHostingController(rootView: makeStartPage(isPrivate: tab.isPrivate))
                host.view.backgroundColor = SColor.bg
                // Its glow is drawn well past its edges; keep it inside.
                host.view.clipsToBounds = true
                addChild(host)
                host.view.translatesAutoresizingMaskIntoConstraints = false
                contentView.addSubview(host.view)
                NSLayoutConstraint.activate([
                    host.view.topAnchor.constraint(equalTo: contentView.topAnchor),
                    host.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                    host.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                    host.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
                ])
                host.didMove(toParent: self)
                startPage = host
            } else {
                startPage?.rootView = makeStartPage(isPrivate: tab.isPrivate)
            }
            contentView.bringSubviewToFront(startPage!.view)
            startPage?.view.backgroundColor = SColor.bg
        } else if let startPage {
            startPage.willMove(toParent: nil)
            startPage.view.removeFromSuperview()
            startPage.removeFromParent()
            self.startPage = nil
        }
    }

    private func makeStartPage(isPrivate: Bool) -> StartPageView {
        StartPageView(isPrivate: isPrivate,
                      onOpen: { [weak self] url in self?.open(url) },
                      onAdd: { [weak self] in self?.promptAddFavorite() })
    }

    private func attachWebView(of tab: BrowserTab) {
        let webView = tab.webView
        webView.navigationDelegate = self
        webView.uiDelegate = self
        if webView.superview !== contentView {
            webView.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.topAnchor.constraint(equalTo: contentView.safeAreaLayoutGuide.topAnchor),
                webView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                webView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
            ])
        }
        if webView.scrollView.refreshControl == nil {
            let refresh = UIRefreshControl()
            refresh.tintColor = SColor.text3
            refresh.addAction(UIAction { [weak webView, weak refresh] _ in
                webView?.reload()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { refresh?.endRefreshing() }
            }, for: .valueChanged)
            webView.scrollView.refreshControl = refresh
        }
        shownWebView = webView
        tab.playHandler = { [weak self] tab, body, frame in self?.playVideo(from: tab, message: body, frame: frame) }
        lastScrollOffset = webView.scrollView.contentOffset.y
        themeObservations = [
            webView.observe(\.themeColor, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.updateStatusBackdrop() }
            },
            webView.observe(\.underPageBackgroundColor, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.updateStatusBackdrop()
                    self?.schedulePageEdgeSample()
                }
            }
        ]
        schedulePageEdgeSample(after: 0.1)
        scrollObservation = webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
            self?.scrolled(scrollView)
        }
        view.bringSubviewToFront(videoButton)
        view.bringSubviewToFront(suggestionsView)
    }

    /// Opens `url` in the selected tab (or a new tab).
    func open(_ url: URL, inNewTab: Bool = false) {
        if url.scheme?.lowercased() == "magnet" {
            handleExternal(url)
            return
        }
        if inNewTab {
            session.newTab(url: url, afterCurrent: true)
            return
        }
        guard let tab = session.selected else { return }
        tab.isHome = false
        let wasLoaded = tab.isWebViewLoaded
        if !wasLoaded {
            tab.pendingURL = url
            tab.url = url
        }
        if !wasLoaded || shownWebView !== tab.webView { attachWebView(of: tab) }
        if wasLoaded { tab.load(url) }
        updateStartPage()
        updateAddressField()
    }

    private func updateAddressField() {
        guard !isEditingAddress, let tab = session.selected else { return }
        let url = tab.isHome ? nil : tab.url
        if let url, url.scheme == "https" || url.scheme == "http" {
            var host = url.host ?? url.absoluteString
            if host.hasPrefix("www.") { host.removeFirst(4) }
            addressField.text = host
        } else {
            addressField.text = url?.absoluteString
        }
        addressField.placeholder = tab.isPrivate ? "Private · Search or enter address" : "Search \(BrowserStore.shared.searchEngine.title) or enter address"
        reloadButton.isHidden = url == nil
    }

    private func updateProgress(_ progress: Double, loading: Bool) {
        progressView.progressTintColor = view.tintColor
        if loading {
            progressView.alpha = 1
            progressView.setProgress(Float(max(0.08, progress)), animated: progress > 0.1)
        } else {
            progressView.setProgress(1, animated: true)
            UIView.animate(withDuration: 0.25, delay: 0.2) { self.progressView.alpha = 0 } completion: { _ in
                self.progressView.setProgress(0, animated: false)
            }
        }
        reloadButton.configuration?.image = (loading ? Icon.stop : Icon.reload).image(20)
        reloadButton.accessibilityLabel = loading ? "Stop" : "Reload"
        if loading { setDockCollapsed(false) }
    }

    private func updateVideoButton(_ media: [DetectedMedia]) {
        let count = media.count
        let wasHidden = videoButton.isHidden
        videoButton.isHidden = count == 0
        videoBadge.text = count > 1 ? " \(count) " : nil
        videoBadge.isHidden = count <= 1
        if wasHidden, count > 0 {
            videoButton.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
            UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 0.8) {
                self.videoButton.transform = .identity
            }
            pulseVideoButton()
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        }
    }

    /// Two soft rings expanding from the save button when a video is first found.
    private func pulseVideoButton() {
        let side: CGFloat = 58
        for index in 0..<2 {
            let ring = CAShapeLayer()
            ring.path = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).cgPath
            ring.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            ring.position = CGPoint(x: side / 2, y: side / 2)
            ring.fillColor = UIColor.clear.cgColor
            ring.strokeColor = SColor.mint.resolvedColor(with: traitCollection).cgColor
            ring.lineWidth = 2
            ring.opacity = 0
            videoButton.layer.insertSublayer(ring, at: 0)
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1
            scale.toValue = 1.7
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.7
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 1.1
            group.beginTime = CACurrentMediaTime() + Double(index) * 0.35
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.fillMode = .backwards
            ring.add(group, forKey: "pulse")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2 + Double(index) * 0.35) { ring.removeFromSuperlayer() }
        }
    }

    // MARK: - Actions

    @objc private func addressChanged() {
        suggestionQuery = (addressField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        suggestions = BrowserStore.shared.suggestions(for: suggestionQuery)
        suggestionsView.reloadData()
        suggestionsView.isHidden = suggestionQuery.isEmpty
        if !suggestionQuery.isEmpty { view.bringSubviewToFront(suggestionsView) }
    }

    @objc private func cancelEditing() {
        addressField.resignFirstResponder()
    }

    @objc private func reloadOrStop() {
        guard let tab = session.selected, tab.isWebViewLoaded else { return }
        if tab.isLoading { tab.webView.stopLoading() } else { tab.webView.reload() }
    }

    @objc private func goBack() {
        guard let tab = session.selected, tab.isWebViewLoaded else { return }
        if tab.isHome { tab.isHome = false; updateStartPage(); return }
        if tab.webView.canGoBack { tab.webView.goBack() }
    }

    @objc private func goForwardOrHome() {
        guard let tab = session.selected else { return }
        if tab.isHome {
            tab.isHome = false
            if tab.isWebViewLoaded, tab.webView.canGoForward { tab.webView.goForward() }
        } else if tab.isWebViewLoaded, tab.webView.canGoForward {
            tab.webView.goForward()
        } else {
            tab.isHome = true
        }
        updateStartPage()
    }

    @objc private func backLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let tab = session.selected, tab.isWebViewLoaded else { return }
        let items = tab.webView.backForwardList.backList.reversed().prefix(12)
        guard !items.isEmpty else { return }
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        for item in items {
            sheet.addAction(UIAlertAction(title: item.title?.isEmpty == false ? item.title : item.url.host, style: .default) { _ in
                tab.isHome = false
                tab.webView.go(to: item)
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = backButton
        present(sheet, animated: true)
    }

    @objc private func tabsLongPress(_ gesture: UILongPressGestureRecognizer) {
        // Hold the tabs button: open a new tab right away.
        guard gesture.state == .began else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        addressField.resignFirstResponder()
        session.newTab(isPrivate: session.selected?.isPrivate ?? false)
        toast(session.selected?.isPrivate == true ? "New private tab" : "New tab")
    }

    @objc private func showDownloads() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        addressField.resignFirstResponder()
        AppRootController.current?.showDownloads()
    }

    @objc private func showTabs() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        addressField.resignFirstResponder()
        let present = { [weak self] in
            guard let self else { return }
            let view = TabsView(session: self.session, onDone: { [weak self] in
                // Only close the switcher: with nothing presented, dismiss would close the browser.
                guard let self, self.presentedViewController != nil else { return }
                self.dismiss(animated: true)
            })
            let host = UIHostingController(rootView: view)
            host.view.backgroundColor = SColor.bg
            host.modalPresentationStyle = .fullScreen
            self.present(host, animated: true)
        }
        if let tab = session.selected, !tab.isHome { tab.takeSnapshot(completion: present) } else { present() }
    }

    @objc private func showMedia() {
        guard let tab = session.selected else { return }
        tab.hasNewMedia = false
        weak var hostRef: UIHostingController<MediaSheetView>?
        let sheet = MediaSheetView(tab: tab, onDownload: { [weak self] media in
            self?.download(media, from: tab)
            hostRef?.dismiss(animated: true)
        }, onClose: { hostRef?.dismiss(animated: true) })
        let host = UIHostingController(rootView: sheet)
        hostRef = host
        host.view.backgroundColor = SColor.bg
        if let presentation = host.sheetPresentationController {
            presentation.detents = [.medium(), .large()]
            presentation.prefersGrabberVisible = true
        }
        present(host, animated: true)
    }

    // MARK: - Menu

    @objc private func showMenu() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        addressField.resignFirstResponder()
        guard let tab = session.selected else { return }
        let page = tab.isHome ? nil : tab.url.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        let state = BrowserMenuState(title: page == nil ? "Hozon" : (tab.title.isEmpty ? page?.host ?? "" : tab.title),
                                     url: page, iconURL: tab.iconURL, isPrivate: tab.isPrivate,
                                     desktopMode: tab.desktopMode, darkPages: BrowserStore.shared.darkPages,
                                     adBlockOnSite: BrowserStore.shared.isAdBlockActive(on: page),
                                     isBookmarked: BrowserStore.shared.isBookmarked(page),
                                     isFavorite: BrowserStore.shared.isFavorite(page))
        weak var hostRef: UIHostingController<BrowserMenuView>?
        let menu = BrowserMenuView(state: state) { [weak self] action in
            hostRef?.dismiss(animated: true) { self?.handleMenu(action, tab: tab, page: page) }
        }
        let host = UIHostingController(rootView: menu)
        hostRef = host
        host.view.backgroundColor = SColor.s1
        if let presentation = host.sheetPresentationController {
            presentation.detents = [.medium(), .large()]
            presentation.prefersGrabberVisible = true
        }
        present(host, animated: true)
    }

    private func handleMenu(_ action: BrowserMenuAction, tab: BrowserTab, page: URL?) {
        let store = BrowserStore.shared
        switch action {
        case .share:
            guard let page else { return }
            let controller = UIActivityViewController(activityItems: [page], applicationActivities: nil)
            controller.popoverPresentationController?.sourceView = menuButton
            present(controller, animated: true)
        case .toggleSiteAdBlock:
            store.setAdBlock(!store.isAdBlockActive(on: page), on: page)
            updateShield()
        case .toggleAdBlock:
            store.adBlockEnabled.toggle()
            updateShield()
        case .desktop:
            tab.setDesktopMode(!tab.desktopMode)
        case .darkPages:
            store.darkPages.toggle()
        case .find:
            if #available(iOS 16.0, *), tab.isWebViewLoaded {
                tab.webView.findInteraction?.presentFindNavigator(showingReplace: false)
            }
        case .newTab:
            session.newTab()
        case .newPrivateTab:
            session.newTab(isPrivate: true)
        case .openInPrivate:
            if let page { session.newTab(url: page, isPrivate: true) }
        case .bookmarks:
            showLibrary(section: 0)
        case .history:
            showLibrary(section: 1)
        case .files:
            presentSheet(FileBrowserViewController())
        case .settings:
            presentSheet(PreferencesViewModel().resolveVC())
        case .downloads:
            AppRootController.current?.showDownloads()
        case .toggleBookmark:
            if let page {
                store.toggleBookmark(title: tab.title, url: page, iconURL: tab.iconURL)
                if store.isBookmarked(page) { captureSnapshot(of: tab, for: page) }
                toast(store.isBookmarked(page) ? "Bookmarked" : "Bookmark removed")
            }
        case .addToStartPage:
            if let page {
                store.addFavorite(title: tab.title, url: page, iconURL: tab.iconURL)
                if let icon = tab.iconURL { SiteIconCache.shared.store(iconURL: icon, for: page) }
                captureSnapshot(of: tab, for: page)
                toast("Added to start page")
            }
        case .copyLink:
            if let page { UIPasteboard.general.url = page; toast("Link copied") }
        case .clearData:
            confirmClearData()
        case .searchEngine(let engine):
            store.searchEngine = engine
            updateAddressField()
        }
    }

    /// Saves what the page looks like now as the thumbnail of a bookmark or start-page site.
    private func captureSnapshot(of tab: BrowserTab, for url: URL) {
        guard tab.isWebViewLoaded, tab.webView.window != nil, tab.webView.bounds.width > 0 else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = 420
        tab.webView.takeSnapshot(with: configuration) { image, _ in
            if let image { PageSnapshotStore.shared.save(image, for: url) }
        }
    }

    /// Refreshes the thumbnail of a saved site when it's visited (missing or older than three days).
    private func refreshSavedSnapshot(for tab: BrowserTab, url: URL) {
        guard !tab.isPrivate else { return }
        let snapshots = PageSnapshotStore.shared
        let key = snapshots.key(url)
        let store = BrowserStore.shared
        guard let saved = (store.favorites + store.bookmarks).map(\.url).first(where: { snapshots.key($0) == key }),
              (snapshots.age(for: saved) ?? .infinity) > 3 * 24 * 3600 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak tab] in
            guard let self, let tab, tab === self.session.selected, !tab.isHome, tab.url.map(snapshots.key) == key else { return }
            self.captureSnapshot(of: tab, for: saved)
        }
    }

    /// Files and Settings open as their own sheets (with their own navigation), separate from Downloads.
    private func presentSheet(_ controller: UIViewController) {
        let navigation = UINavigationController.resolve()
        navigation.viewControllers = [controller]
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        let close = UIBarButtonItem(image: Icon.close.image(24), primaryAction: UIAction { [weak navigation] _ in
            navigation?.dismiss(animated: true)
        })
        close.accessibilityLabel = "Close"
        controller.navigationItem.leadingItemGroups.insert(.fixedGroup(items: [close]), at: 0)
        present(navigation, animated: true)
    }

    private func shieldMenu() -> [UIMenuElement] {
        let store = BrowserStore.shared
        let tab = session.selected
        let page = tab?.isHome == true ? nil : tab?.url
        var items: [UIMenuElement] = []
        if let page, let host = BrowserStore.siteKey(page), store.adBlockEnabled {
            let active = store.isAdBlockActive(on: page)
            items.append(UIAction(title: active ? "Allow ads on \(host)" : "Block ads on \(host)",
                                  image: (active ? Icon.shieldOff : Icon.shield).image(22)) { [weak self] _ in
                store.setAdBlock(!active, on: page)
                self?.updateShield()
            })
        }
        items.append(UIAction(title: "Ad blocker", image: Icon.shield.image(22), state: store.adBlockEnabled ? .on : .off) { [weak self] _ in
            store.adBlockEnabled.toggle()
            self?.updateShield()
        })
        return [UIMenu(title: "Blocks ads, trackers, video ads and pop-ups", children: items)]
    }

    private func showLibrary(section: Int) {
        weak var hostRef: UIHostingController<LibraryView>?
        let view = LibraryView(initialSection: section, onOpen: { [weak self] url in
            hostRef?.dismiss(animated: true)
            self?.open(url)
        }, onOpenInNewTab: { [weak self] url in
            hostRef?.dismiss(animated: true)
            self?.open(url, inNewTab: true)
        }, onClose: { hostRef?.dismiss(animated: true) })
        let host = UIHostingController(rootView: view)
        hostRef = host
        host.view.backgroundColor = SColor.bg
        present(host, animated: true)
    }

    private func promptAddFavorite() {
        let alert = UIAlertController(title: "Add to start page", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "Name" }
        alert.addTextField {
            $0.placeholder = "Address"
            $0.keyboardType = .URL
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Add", style: .default) { [weak alert] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            let text = alert?.textFields?.last?.text ?? ""
            guard !text.isEmpty, let url = BrowserStore.shared.url(for: text), url.host != nil else { return }
            BrowserStore.shared.favorites.append(BrowserBookmark(title: name.isEmpty ? (url.host ?? text) : name, url: url))
        })
        present(alert, animated: true)
    }

    private func confirmClearData() {
        let alert = UIAlertController(title: "Clear browsing data?",
                                      message: "History, cookies, cache and site data are removed. Bookmarks and downloads stay.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Clear", style: .destructive) { [weak self] _ in
            BrowserStore.shared.clearHistory()
            WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
            HTTPCookieStorage.shared.removeCookies(since: .distantPast)
            self?.toast("Browsing data cleared")
        })
        present(alert, animated: true)
    }

    // MARK: - Ad block & page scripts

    private func refreshAdBlock(reload: Bool) {
        Task { @MainActor in
            let list = await AdBlockCache.prepare()
            for tab in session.tabs where tab.isWebViewLoaded {
                let controller = tab.webView.configuration.userContentController
                controller.removeAllContentRuleLists()
                if BrowserStore.shared.adBlockEnabled, let list { controller.add(list) }
                PageScripts.install(on: controller)
                if reload, tab === session.selected, !tab.isHome { tab.webView.reload() }
            }
            updateShield()
        }
    }

    /// Dark pages: sites with their own dark theme get it (prefers-color-scheme), others get their
    /// colors remapped by `DarkPages`. Switching applies to open pages without reloading them.
    private func applyDarkPages(_ enabled: Bool) {
        for tab in session.tabs where tab.isWebViewLoaded {
            tab.webView.overrideUserInterfaceStyle = enabled ? .dark : .unspecified
            PageScripts.install(on: tab.webView.configuration.userContentController)
            tab.webView.evaluateJavaScript(DarkPages.toggle(enabled), in: nil, in: .page) { _ in }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.updateStatusBackdrop() }
    }

    // MARK: - Auto-clear

    /// Clears history (and closes tabs) when the app was away longer than the chosen time.
    private func autoClearIfDue() {
        let store = BrowserStore.shared
        guard store.autoClearIsDue() else { return }
        store.clearHistory()
        if store.autoClearClosesTabs {
            if presentedViewController is UIHostingController<TabsView> || presentedViewController is UIHostingController<LibraryView> {
                dismiss(animated: false)
            }
            addressField.resignFirstResponder()
            session.closeAll()
            showSelectedTab()
        }
    }

    // MARK: - Hozon player

    /// A video the user started on the page plays in Hozon's player instead.
    private func playVideo(from tab: BrowserTab, message body: [String: Any], frame: WKFrameInfo) {
        guard BrowserStore.shared.opensVideosInPlayer, tab === session.selected, !tab.isHome,
              presentedViewController == nil, view.window != nil else { return }
        let direct = (body["url"] as? String).flatMap(URL.init(string:)).flatMap {
            ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil
        }
        let frameURL = (body["frame"] as? String).flatMap(URL.init(string:))
        let pageTitle = (body["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let title = tab.title.isEmpty ? pageTitle : tab.title
        var media: DetectedMedia?
        if let direct {
            media = tab.media.first { $0.url == direct } ?? DetectedMedia(url: direct, kind: .file, frame: frameURL, pageTitle: title)
        } else {
            // A stream the page plays from a blob: use what Hozon found on the page (HLS first).
            media = tab.media.first { $0.kind == .hls } ?? tab.media.first { $0.kind == .file }
        }
        guard var media else { return }
        if media.poster == nil, let poster = (body["poster"] as? String).flatMap(URL.init(string:)),
           ["http", "https"].contains(poster.scheme?.lowercased() ?? "") {
            media.poster = poster
        }
        tab.webView.evaluateJavaScript(PlayerHandoff.pauseVideos, in: frame, in: .page) { _ in }
        let start = (body["time"] as? Double) ?? (body["time"] as? NSNumber)?.doubleValue ?? 0
        let item = media
        Task { @MainActor in
            let headers = await tab.downloadHeaders(for: item, includeCookies: false)
            guard self.presentedViewController == nil else { return }
            let config = VLCPlayerViewModel.Config(
                url: item.url, torrentPair: nil, headers: headers, startTime: start, title: title,
                downloadAction: item.canDownload ? { [weak self, weak tab] in
                    guard let self, let tab else { return }
                    self.download(item, from: tab)
                } : nil
            )
            let model = VLCPlayerViewModel(with: config)
            let navigation = BaseNavigationController()
            navigation.viewControllers = [model.resolveVC()]
            navigation.modalPresentationStyle = .fullScreen
            self.present(navigation, animated: true)
        }
    }

    private static func site(_ host: String?) -> String? {
        guard let parts = host?.lowercased().split(separator: "."), parts.count >= 2 else { return host?.lowercased() }
        return parts.suffix(2).joined(separator: ".")
    }

    // MARK: - Downloads

    private func download(_ media: DetectedMedia, from tab: BrowserTab) {
        guard media.canDownload else { return }
        Task { @MainActor in
            let headers = await tab.downloadHeaders(for: media, includeCookies: media.kind == .file)
            let title = tab.title.isEmpty ? media.pageTitle : tab.title
            let page = tab.url.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
            // Both the player's poster and the page's picture: the larger one becomes the thumbnail.
            let pageImage = await tab.pageImage()
            let id = FileDownloadService.shared.add(media.url, page: tab.isPrivate ? nil : page, title: title,
                                                    kind: media.kind == .hls ? .hls : .file, headers: headers,
                                                    poster: media.poster ?? pageImage, pagePoster: pageImage)
            if id != nil {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                toast("Saving to Downloads", action: "View") { AppRootController.current?.showDownloads() }
            } else {
                toast("This video can't be downloaded")
            }
        }
    }

    /// Downloads a link the page asked to download (or the user picked from a link's menu).
    private func downloadLink(_ url: URL, from tab: BrowserTab?, isFile: Bool) {
        if url.scheme?.lowercased() == "magnet" { handleExternal(url); return }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        Task { @MainActor in
            let probe = DetectedMedia(url: url, kind: .file, frame: tab?.url)
            let headers = await tab?.downloadHeaders(for: probe, includeCookies: true)
            let page = tab?.isPrivate == true ? nil : tab?.url
            if isFile || PageMediaResolver.looksLikeFile(url) {
                FileDownloadService.shared.add(url, page: page, title: nil, headers: headers)
            } else {
                await FileDownloadService.shared.add(SharedLink(url: url, page: nil, title: nil))
            }
            toast("Saving to Downloads", action: "View") { AppRootController.current?.showDownloads() }
        }
    }

    private func offerDownload(_ url: URL, name: String?, from tab: BrowserTab?) {
        let alert = UIAlertController(title: "Download file?", message: name ?? url.lastPathComponent, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Download", style: .default) { [weak self] _ in
            self?.downloadLink(url, from: tab, isFile: true)
        })
        present(alert, animated: true)
    }

    private func handleExternal(_ url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "magnet" {
            (view.window?.windowScene?.delegate as? SceneDelegate)?.processURL(url)
            toast("Torrent added", action: "View") { AppRootController.current?.showDownloads() }
            return
        }
        UIApplication.shared.open(url)
    }

    // MARK: - Toast

    private var toastView: UIView?

    func toast(_ message: String, action: String? = nil, handler: (() -> Void)? = nil) {
        toastView?.removeFromSuperview()
        let box = UIView()
        box.backgroundColor = SColor.text
        box.layer.cornerRadius = 16
        box.layer.cornerCurve = .continuous
        box.layer.shadowColor = UIColor.black.cgColor
        box.layer.shadowOpacity = 0.3
        box.layer.shadowRadius = 10
        box.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.text = message
        label.font = SFont.ui(14, .semibold) ?? .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = SColor.bg
        label.numberOfLines = 2
        let stack = UIStackView(arrangedSubviews: [label])
        stack.spacing = 12
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        if let action {
            let button = UIButton(type: .system)
            var configuration = UIButton.Configuration.plain()
            var title = AttributedString(action.uppercased())
            title.font = SFont.mono(13, .bold) ?? .monospacedSystemFont(ofSize: 13, weight: .bold)
            configuration.attributedTitle = title
            configuration.baseForegroundColor = view.tintColor
            configuration.contentInsets = .init(top: 4, leading: 8, bottom: 4, trailing: 0)
            button.configuration = configuration
            button.addAction(UIAction { [weak box] _ in
                handler?()
                box?.removeFromSuperview()
            }, for: .touchUpInside)
            button.setContentHuggingPriority(.required, for: .horizontal)
            stack.addArrangedSubview(button)
        }
        box.addSubview(stack)
        view.addSubview(box)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            box.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            box.trailingAnchor.constraint(equalTo: videoButton.isHidden ? view.safeAreaLayoutGuide.trailingAnchor : videoButton.leadingAnchor,
                                          constant: -16),
            box.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -16)
        ])
        toastView = box
        box.alpha = 0
        UIView.animate(withDuration: 0.2) { box.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak box] in
            UIView.animate(withDuration: 0.25, animations: { box?.alpha = 0 }) { _ in box?.removeFromSuperview() }
        }
    }
}

// MARK: - Address field

extension BrowserViewController: UITextFieldDelegate {
    func textFieldDidBeginEditing(_ textField: UITextField) {
        isEditingAddress = true
        setTypingInPage(false)
        setDockCollapsed(false, animated: false)
        let tab = session.selected
        textField.text = tab?.isHome == true ? nil : tab?.url?.absoluteString
        DispatchQueue.main.async { textField.selectAll(nil) }
        addressBox.layer.borderColor = view.tintColor.cgColor
        UIView.animate(withDuration: 0.2) {
            self.cancelButton.isHidden = false
            self.reloadButton.isHidden = true
            self.buttonRow.isHidden = true
            self.buttonRow.alpha = 0
            self.view.layoutIfNeeded()
        }
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        isEditingAddress = false
        addressBox.layer.borderColor = UIColor.clear.cgColor
        suggestionsView.isHidden = true
        UIView.animate(withDuration: 0.2) {
            self.cancelButton.isHidden = true
            self.buttonRow.isHidden = false
            self.buttonRow.alpha = 1
            self.view.layoutIfNeeded()
        }
        isDockCollapsed = false
        updateAddressField()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if let url = BrowserStore.shared.url(for: textField.text ?? "") {
            textField.resignFirstResponder()
            open(url)
        }
        return false
    }
}

extension BrowserViewController: UITableViewDataSource, UITableViewDelegate {
    // Section 0: "Search …" / "Go to …" for what's typed. Section 1: matching bookmarks and history.
    func numberOfSections(in tableView: UITableView) -> Int { 2 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? (suggestionQuery.isEmpty ? 0 : 1) : suggestions.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.textProperties.font = SFont.ui(15, .semibold) ?? .systemFont(ofSize: 15, weight: .semibold)
        content.textProperties.color = SColor.text
        content.textProperties.numberOfLines = 1
        content.secondaryTextProperties.font = SFont.ui(13) ?? .systemFont(ofSize: 13)
        content.secondaryTextProperties.color = SColor.text3
        content.secondaryTextProperties.numberOfLines = 1
        content.imageProperties.maximumSize = CGSize(width: 30, height: 30)
        content.imageProperties.reservedLayoutSize = CGSize(width: 30, height: 30)
        content.imageProperties.cornerRadius = 8
        content.imageToTextPadding = 14
        content.directionalLayoutMargins = .init(top: 10, leading: 16, bottom: 10, trailing: 16)
        if indexPath.section == 0 {
            let target = BrowserStore.shared.url(for: suggestionQuery)
            let isSearch = target?.host == BrowserStore.shared.searchEngine.url(for: "x")?.host
            content.text = suggestionQuery
            content.secondaryText = isSearch ? "Search \(BrowserStore.shared.searchEngine.title)" : "Go to \(target?.host ?? suggestionQuery)"
            content.image = (isSearch ? Icon.search : Icon.globe).image(22)
            content.imageProperties.tintColor = SColor.mint
        } else {
            let entry = suggestions[indexPath.row]
            content.text = entry.title
            var host = entry.url.host ?? entry.url.absoluteString
            if host.hasPrefix("www.") { host.removeFirst(4) }
            content.secondaryText = host
            content.image = SiteIconCache.shared.cached(for: entry.url) ?? (entry.date == .distantPast ? Icon.bookmark : Icon.history).image(22)
            content.imageProperties.tintColor = SColor.text3
        }
        cell.contentConfiguration = content
        cell.backgroundColor = .clear
        let selected = UIView()
        selected.backgroundColor = SColor.s2
        cell.selectedBackgroundView = selected
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let target = indexPath.section == 0 ? BrowserStore.shared.url(for: suggestionQuery) : suggestions[indexPath.row].url
        addressField.resignFirstResponder()
        if let target { open(target) }
    }
}

// MARK: - WebKit

extension BrowserViewController: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel, preferences); return }
        let scheme = url.scheme?.lowercased() ?? ""
        if !["http", "https", "about", "data", "blob", "file", "javascript"].contains(scheme) {
            decisionHandler(.cancel, preferences)
            handleExternal(url)
            return
        }
        // Ad-network redirects in the main frame (click-jacking ads) are dropped.
        if navigationAction.targetFrame?.isMainFrame == true, navigationAction.navigationType != .linkActivated,
           BrowserStore.shared.isAdBlockActive(on: webView.url), AdBlocker.isAdHost(url.host) {
            decisionHandler(.cancel, preferences)
            return
        }
        if navigationAction.shouldPerformDownload {
            decisionHandler(.cancel, preferences)
            offerDownload(url, name: nil, from: session.tab(for: webView))
            return
        }
        preferences.preferredContentMode = session.tab(for: webView)?.desktopMode == true ? .desktop : .mobile
        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let response = navigationResponse.response
        let tab = session.tab(for: webView)
        let mime = response.mimeType?.lowercased() ?? ""
        let disposition = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        if let url = response.url, mime.hasPrefix("video/") || mime.contains("mpegurl") {
            tab?.addDirectMedia(url)
            if navigationResponse.canShowMIMEType, !disposition.hasPrefix("attachment") {
                decisionHandler(.allow)
                return
            }
        }
        if let url = response.url, navigationResponse.isForMainFrame,
           !navigationResponse.canShowMIMEType || disposition.hasPrefix("attachment") {
            decisionHandler(.cancel)
            offerDownload(url, name: response.suggestedFilename, from: tab)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard let tab = session.tab(for: webView) else { return }
        tab.resetMedia()
        tab.iconURL = nil
        if tab.isHome, tab === session.selected { tab.isHome = false }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        session.tab(for: webView)?.captureUserAgent()
        // A new page: the previous page's edge colors no longer apply.
        if webView === pageEdgeSource { pageEdgeSource = nil }
        if webView === shownWebView {
            setDockCollapsed(false)
            updateStatusBackdrop()
            schedulePageEdgeSample(after: 0.5)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let tab = session.tab(for: webView), let url = webView.url else { return }
        tab.captureIcon()
        if !tab.isPrivate { BrowserStore.shared.record(title: webView.title, url: url) }
        if webView === shownWebView {
            refreshSavedSnapshot(for: tab, url: url)
            updateStatusBackdrop()
            schedulePageEdgeSample(after: 0.15)
        }
        session.save()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showLoadError(error, in: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showLoadError(error, in: webView)
    }

    private func showLoadError(_ error: Error, in webView: WKWebView) {
        let nsError = error as NSError
        // Cancelled loads, interrupted frames (a download took over) and blocked content are not errors to show.
        if nsError.code == NSURLErrorCancelled || (nsError.domain == "WebKitErrorDomain" && [102, 104, 204].contains(nsError.code)) { return }
        guard webView === shownWebView else { return }
        toast(nsError.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let opener = session.tab(for: webView)
        let target = navigationAction.request.url
        // Pop-up blocking: ad servers always; other sites' pop-ups unless the user tapped a link.
        if BrowserStore.shared.isAdBlockActive(on: webView.url) {
            if AdBlocker.isAdHost(target?.host) { return nil }
            let crossSite = Self.site(target?.host) != Self.site(webView.url?.host)
            if navigationAction.navigationType != .linkActivated, crossSite || target?.host == nil {
                if let target, target.host != nil {
                    toast("Pop-up blocked", action: "Open") { [weak self] in
                        self?.session.newTab(url: target, isPrivate: opener?.isPrivate ?? false, afterCurrent: true)
                    }
                } else {
                    toast("Pop-up blocked")
                }
                return nil
            }
        }
        let tab = session.newTab(isPrivate: opener?.isPrivate ?? false, configuration: configuration, afterCurrent: true, select: false)
        let newWebView = tab.webView
        session.select(tab.id)
        return newWebView
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let tab = session.tab(for: webView) { session.close(tab.id) }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        guard webView === shownWebView, presentedViewController == nil else { completionHandler(); return }
        let alert = UIAlertController(title: frame.request.url?.host, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        guard webView === shownWebView, presentedViewController == nil else { completionHandler(false); return }
        let alert = UIAlertController(title: frame.request.url?.host, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        guard webView === shownWebView, presentedViewController == nil else { completionHandler(nil); return }
        let alert = UIAlertController(title: frame.request.url?.host, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in completionHandler(alert?.textFields?.first?.text) })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                 completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        guard let url = elementInfo.linkURL else { completionHandler(nil); return }
        let tab = session.tab(for: webView)
        let isMedia = PageMediaResolver.mediaExtensions.contains(url.pathExtension.lowercased()) || HLSDownloader.isPlaylist(url)
        completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggested in
            var actions: [UIMenuElement] = [
                UIAction(title: "Open in new tab", image: Icon.addSquare.image(22)) { _ in
                    self?.session.newTab(url: url, isPrivate: tab?.isPrivate ?? false, afterCurrent: true, select: false)
                    self?.toast("Opened in a new tab")
                },
                UIAction(title: "Open in private tab", image: Icon.incognito.image(22)) { _ in
                    self?.session.newTab(url: url, isPrivate: true, afterCurrent: true, select: false)
                    self?.toast("Opened in a private tab")
                },
                UIAction(title: isMedia ? "Download video" : "Download link", image: Icon.saveVideo.image(22)) { _ in
                    self?.downloadLink(url, from: tab, isFile: isMedia)
                },
                UIAction(title: "Copy link", image: Icon.copy.image(22)) { _ in
                    UIPasteboard.general.url = url
                }
            ]
            if BrowserStore.shared.bookmarks.contains(where: { $0.url == url }) == false {
                actions.append(UIAction(title: "Add to bookmarks", image: Icon.bookmarkAdd.image(22)) { _ in
                    BrowserStore.shared.toggleBookmark(title: nil, url: url, iconURL: nil)
                })
            }
            return UIMenu(children: [UIMenu(options: .displayInline, children: actions)] + suggested)
        })
    }
}

private extension UIImage {
    /// The main color of a thin strip of a page: the most common color (to the nearest few levels),
    /// so a logo or a button doesn't tint it. Nil when the strip is see-through.
    var dominantEdgeColor: UIColor? {
        // Web view snapshots are bitmap-backed.
        guard let image = cgImage else { return nil }
        let width = max(1, min(image.width, 96))
        let bytesPerRow = width * 4
        let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: bytesPerRow)
        defer { pixels.deallocate() }
        pixels.initialize(repeating: 0, count: bytesPerRow)
        guard let context = CGContext(data: pixels, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: 1))

        struct Bucket { var count = 0, red = 0, green = 0, blue = 0 }
        var buckets: [Int: Bucket] = [:]
        for x in 0..<width {
            let offset = x * 4
            guard pixels[offset + 3] > 200 else { continue }
            let red = Int(pixels[offset]), green = Int(pixels[offset + 1]), blue = Int(pixels[offset + 2])
            let key = (red >> 4) << 8 | (green >> 4) << 4 | (blue >> 4)
            buckets[key, default: Bucket()].count += 1
            buckets[key, default: Bucket()].red += red
            buckets[key, default: Bucket()].green += green
            buckets[key, default: Bucket()].blue += blue
        }
        guard let best = buckets.values.max(by: { $0.count < $1.count }), best.count > 0 else { return nil }
        let total = CGFloat(best.count) * 255
        return UIColor(red: CGFloat(best.red) / total, green: CGFloat(best.green) / total, blue: CGFloat(best.blue) / total, alpha: 1)
    }
}
