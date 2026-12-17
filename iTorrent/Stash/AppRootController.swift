//
//  AppRootController.swift
//  Hozon
//
//  Downloads is the app: a navigation stack with the downloads list at its root, from which
//  details, files, the player and settings push in. The browser is a full-screen cover that
//  slides up from the Browser button at the bottom of Downloads and slides back down from the
//  Downloads button on the browser's dock. Tabs and pages stay loaded while it is down.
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
    let downloads: DownloadsNavigationController
    /// The browser covers Downloads.
    @Published private(set) var isBrowserVisible = false

    init(downloadsRoot: UIViewController) {
        downloads = DownloadsNavigationController()
        downloads.viewControllers = [downloadsRoot]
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

        addChild(downloads)
        downloads.view.frame = view.bounds
        downloads.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(downloads.view)
        downloads.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Back on Downloads, however the browser went away.
        if presentedViewController !== browser { isBrowserVisible = false }
    }

    override var childForStatusBarStyle: UIViewController? { downloads }
    override var childForHomeIndicatorAutoHidden: UIViewController? { downloads }

    var isShowingDownloads: Bool { !isBrowserVisible }

    // MARK: - Browser

    /// Slides the browser up over Downloads. `completion` runs once it's on screen.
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
            self.downloads.view.endEditing(true)
            self.isBrowserVisible = true
            self.present(self.browser, animated: animated) {
                UIAccessibility.post(notification: .screenChanged, argument: nil)
                completion?()
            }
        }
        // A sheet over Downloads goes first.
        if presentedViewController != nil { dismiss(animated: false, completion: present) } else { present() }
    }

    /// Slides the browser down, back to Downloads.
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
        // Dismissing from here also closes anything the browser itself presented.
        dismiss(animated: animated) {
            UIAccessibility.post(notification: .screenChanged, argument: nil)
            completion?()
        }
    }

    // MARK: - Navigation

    /// Brings Downloads to the front: closes the browser and anything presented.
    /// `completion` runs once Downloads is visible, so a pushed screen slides in on top of it.
    func showDownloads(completion: (() -> Void)? = nil) {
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
        dismiss(animated: animated) { completion?() }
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
