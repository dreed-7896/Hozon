//
//  AppRootController.swift
//  Hozon
//
//  Two homes, each its own navigation stack: the Library (videos, shows, folders; the app opens
//  here) and Downloads (the downloads list, from which details and settings push in). The dock
//  at the bottom of each switches between them. The browser is a full-screen cover over both:
//  it slides up from the dock's Browser button and back down from the Downloads button on the
//  browser's own dock. Tabs and pages stay loaded while it is down.
//

import Combine
import LibTorrent
import MvvmFoundation
import UIKit

/// The Downloads stack. Screens that ask for a "detail" (built for the old split view) push here.
final class DownloadsNavigationController: BaseNavigationController {
    override func showDetailViewController(_ vc: UIViewController, sender: Any?) {
        // A wrapped controller is a new detail "root": it replaces whatever detail is open.
        if let navigation = vc as? UINavigationController, let top = navigation.topViewController {
            navigation.setViewControllers([], animated: false)
            if let root = viewControllers.first, viewControllers.count > 1 {
                setViewControllers([root, top], animated: true)
            } else {
                pushViewController(top, animated: true)
            }
        } else {
            pushViewController(vc, animated: true)
        }
    }
}

final class AppRootController: UIViewController {
    private(set) static weak var current: AppRootController?

    let browser = BrowserViewController()
    let library: BaseNavigationController
    let downloads: DownloadsNavigationController
    /// The home on screen (under the browser, when it's up).
    @Published private(set) var section: HozonSection = .library
    /// The browser covers the homes.
    @Published private(set) var isBrowserVisible = false

    init(downloadsRoot: UIViewController) {
        downloads = DownloadsNavigationController()
        downloads.viewControllers = [downloadsRoot]
        library = BaseNavigationController()
        library.viewControllers = [LibraryViewController()]
        super.init(nibName: nil, bundle: nil)
        Self.current = self
        // A full-screen cover: UIKit lays out both screens with the real safe areas.
        browser.modalPresentationStyle = .fullScreen
        browser.modalTransitionStyle = .coverVertical
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = SColor.bg

        attach(controller(for: section))
    }

    /// Only the home on screen is a child, with its view in the hierarchy (as with tabs); UIKit
    /// tells it when it appears and lays it out with the real safe area.
    private func attach(_ home: UIViewController) {
        addChild(home)
        home.view.frame = view.bounds
        home.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(home.view)
        home.didMove(toParent: self)
    }

    private func detach(_ home: UIViewController) {
        home.willMove(toParent: nil)
        home.view.removeFromSuperview()
        home.removeFromParent()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Back on a home, however the browser went away.
        if presentedViewController !== browser {
            isBrowserVisible = false
            browser.turnsUprightToClose = false
        }
        repairHomeLayoutIfNeeded()
        // Anything still settling (a turn, the status bar coming back) gets a second look.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.repairHomeLayoutIfNeeded() }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.repairHomeLayoutIfNeeded() }
    }

    /// After a full-screen cover (the browser, the player) goes away, a home could come back with
    /// a stale safe area, its bar up under the status bar. Putting it back in place recomputes it.
    private func repairHomeLayoutIfNeeded() {
        guard let window = view.window, presentedViewController == nil else { return }
        let home = controller(for: section)
        guard home.parent === self else { return }
        let expected = window.safeAreaInsets.top
        let barTop = home.isNavigationBarHidden ? expected : home.navigationBar.frame.minY
        guard abs(home.view.safeAreaInsets.top - expected) > 1 || abs(barTop - expected) > 1 else { return }
        detach(home)
        attach(home)
        // Hiding and showing the bar places it below the status bar again.
        if !home.isNavigationBarHidden {
            home.setNavigationBarHidden(true, animated: false)
            home.setNavigationBarHidden(false, animated: false)
        }
        home.view.setNeedsLayout()
        home.view.layoutIfNeeded()
    }

    // The homes stay upright on iPhone (turning them sideways and back left their tops under the
    // status bar); the player and the browser turn on their own.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        traitCollection.userInterfaceIdiom == .pad ? .all : .portrait
    }

    override var childForStatusBarStyle: UIViewController? { controller(for: section) }
    override var childForHomeIndicatorAutoHidden: UIViewController? { controller(for: section) }

    var isShowingDownloads: Bool { !isBrowserVisible && section == .downloads }

    private func controller(for section: HozonSection) -> UINavigationController {
        switch section {
        case .library: return library
        case .downloads: return downloads
        }
    }

    // MARK: - Homes

    /// Switches between the Library and Downloads (under the browser, if it's up).
    func select(_ section: HozonSection) {
        guard section != self.section else { return }
        let outgoing = controller(for: self.section)
        let incoming = controller(for: section)
        if outgoing.isViewLoaded { outgoing.view.endEditing(true) }
        let visible = viewIfLoaded?.window != nil && presentedViewController == nil
        self.section = section
        if isViewLoaded {
            // UIKit tells each one it goes away or appears as its view leaves or joins the window.
            detach(outgoing)
            attach(incoming)
        }
        if visible {
            // A quick fade, so the switch doesn't flash.
            incoming.view.alpha = 0
            UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                incoming.view.alpha = 1
            }
        }
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    // MARK: - Browser

    /// Slides the browser up over the home. `completion` runs once it's on screen.
    func showBrowser(animated: Bool = true, completion: (() -> Void)? = nil) {
        browser.loadViewIfNeeded()
        if let presented = presentedViewController, presented.isBeingDismissed {
            // Still sliding away: open again once it's gone.
            retry { $0.showBrowser(animated: animated, completion: completion) }
            return
        }
        if presentedViewController === browser {
            isBrowserVisible = true
            // Close whatever covers the browser (a sheet opened from Downloads can't be there, but its own can).
            if browser.presentedViewController != nil, !browser.isBeingPresented {
                browser.dismiss(animated: animated) { completion?() }
            } else {
                completion?()
            }
            return
        }
        let present = { [weak self] in
            guard let self else { return }
            self.controller(for: self.section).view.endEditing(true)
            self.isBrowserVisible = true
            self.present(self.browser, animated: animated) {
                UIAccessibility.post(notification: .screenChanged, argument: nil)
                completion?()
            }
        }
        // A sheet over the home goes first.
        if presentedViewController != nil { dismiss(animated: false, completion: present) } else { present() }
    }

    /// Slides the browser down, back to the home under it.
    func hideBrowser(animated: Bool = true, completion: (() -> Void)? = nil) {
        guard presentedViewController === browser else {
            isBrowserVisible = false
            completion?()
            return
        }
        if browser.isBeingPresented || browser.isBeingDismissed {
            retry { $0.hideBrowser(animated: animated, completion: completion) }
            return
        }
        browser.view.endEditing(true)
        isBrowserVisible = false
        turnBrowserUpright { [weak self] in
            // Dismissing from here also closes anything the browser itself presented.
            self?.dismiss(animated: animated) {
                UIAccessibility.post(notification: .screenChanged, argument: nil)
                completion?()
            }
        }
    }

    /// The browser can turn sideways, the homes can't (on iPhone). A sideways browser turns
    /// upright before it goes, so the home under it never turns as it comes back (turning then
    /// left its bar up under the status bar).
    private func turnBrowserUpright(then action: @escaping () -> Void) {
        guard traitCollection.userInterfaceIdiom != .pad, presentedViewController === browser,
              let scene = browser.view.window?.windowScene, scene.interfaceOrientation.isLandscape else {
            action()
            return
        }
        browser.turnsUprightToClose = true
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: action)
    }

    // MARK: - Navigation

    /// Brings Downloads to the front: closes the browser and anything presented.
    /// `completion` runs once Downloads is visible, so a pushed screen slides in on top of it.
    func showDownloads(completion: (() -> Void)? = nil) {
        select(.downloads)
        guard let presented = presentedViewController else {
            isBrowserVisible = false
            completion?()
            return
        }
        if presented.isBeingPresented || presented.isBeingDismissed {
            retry { $0.showDownloads(completion: completion) }
            return
        }
        isBrowserVisible = false
        downloads.view.endEditing(true)
        // Only the browser is up: slide it down. Otherwise close everything at once.
        let animated = presented === browser && browser.presentedViewController == nil && completion == nil
        let close: () -> Void = { [weak self] in
            self?.dismiss(animated: animated) { completion?() }
        }
        if presented === browser { turnBrowserUpright(then: close) } else { close() }
    }

    /// Opens `url` in a new browser tab. Returns false if there's no browser.
    @discardableResult
    static func openInBrowser(_ url: URL) -> Bool {
        guard let current else { return false }
        current.browser.loadViewIfNeeded()
        current.browser.open(url, inNewTab: true)
        current.showBrowser()
        return true
    }

    /// Runs `action` once a running present or dismiss has had time to finish.
    private func retry(_ action: @escaping (AppRootController) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            action(self)
        }
    }

    // Download screens open inside the Downloads stack.
    override func showDetailViewController(_ vc: UIViewController, sender: Any?) {
        showDownloads { [weak self] in self?.downloads.showDetailViewController(vc, sender: sender) }
    }
}

extension UIWindow {
    /// The Downloads navigation stack.
    var downloadsNavigationController: UINavigationController? {
        (rootViewController as? AppRootController)?.downloads
    }
}
