//
//  SceneDelegate.swift
//  Pulled
//
//  Created by Daniil Vinogradov on 29/10/2023.
//

import LibTorrent
import MvvmFoundation
import UIKit
import AVKit

class SceneDelegate: MvvmSceneDelegate {
    private(set) var appLock: AppLockController?
    override func initialSetup() {
        UIView.enableUIColorsToLayer()
    }

    override func register(in container: Container) {
        registerAVPlayer(in: container)
        container.register(type: UINavigationController.self, factory: BaseNavigationController.init)
        container.register(type: UISplitViewController.self, factory: BaseSplitViewController.init)
        container.registerSingleton(factory: { TorrentService.shared })
        container.registerSingleton(factory: { PreferencesStorage.shared })
        container.registerSingleton(factory: { BackgroundService.shared })
        container.registerSingleton(factory: NetworkMonitoringService.init)
        container.registerSingleton(factory: ImageLoader.init)
        container.registerSingleton(factory: TrackersListService.init)
        container.registerDaemon(factory: TorrentMonitoringService.init)
        container.registerDaemon(factory: RssFeedProvider.init)
        container.registerDaemon(factory: WebServerService.init)
        container.registerDaemon(factory: LiveActivityService.init)
        _ = DownloadQueue.shared
        container.registerDaemon(factory: IntentsService.init)
        container.registerDaemon(factory: CellularNotAllowedOverlay.init)
    }

    override func routing(in router: Router) {
        // MARK: Cells
        router.register(TorrentListItemView.self)

        router.register(RssFeedCell.self)
        router.register(RssChannelItemCell.self)

        router.register(TrackerCellView.self)


        router.register(PRSwitchView.self)
        router.register(PRButtonView.self)
        router.register(PRStorageCell.self)
        router.register(PRColorPickerCell.self)

        // MARK: Controllers
        router.register(BaseHostingViewController<StoragePreferencesView>.self)

        router.register(TorrentListViewController<TorrentListViewModel>.self)
        router.register(TorrentDetailsViewController<TorrentDetailsViewModel>.self)
        router.register(FileDownloadDetailsViewController<FileDownloadDetailsViewModel>.self)
        router.register(TorrentFilesViewController<TorrentFilesViewModel>.self)
        router.register(TorrentAddViewController<TorrentAddViewModel>.self)
        router.register(TorrentTrackersViewController<TorrentTrackersViewModel>.self)

        router.register(CellularToggleSetupViewController<CellularToggleSetupViewModel>.self)

        router.register(BasePreferencesViewController<PreferencesViewModel>.self)
        router.register(BasePreferencesViewController<ProxyPreferencesViewModel>.self)
        router.register(TrackersListPreferencesViewController.self)
        router.register(TrackersListDetailsPreferencesViewController.self)
        router.register(BasePreferencesViewController<ConnectionPreferencesViewModel>.self)
        router.register(BasePreferencesViewController<TorrentPreferencesViewModel>.self)
        router.register(BasePreferencesViewController<FileSharingPreferencesViewModel>.self)
        router.register(PreferencesSectionGroupingViewController.self)

        router.register(RssListViewController.self)
        router.register(RssChannelViewController.self)
        router.register(RssDetailsViewController.self)
        router.register(RssListPreferencesViewController.self)
        router.register(RssSearchViewController.self)

        router.register(VLCPlayerViewController.self)
    }

    override func resolveRootVC(with router: Router) -> UIViewController {
        let vc = router.resolve(TorrentListViewModel())
        return AppRootController(downloadsRoot: vc)
    }

    override func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        super.scene(scene, willConnectTo: session, options: connectionOptions)
        if let window { appLock = AppLockController(window: window) }
        invokeInitialSetup()
        consumeSharedLinks()
        connectionOptions.urlContexts.forEach { context in
            let url = context.url
            processURL(url)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        URLContexts.forEach { context in
            let url = context.url
            processURL(url)
        }
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        appLock?.didEnterBackground()
        UIApplication.shared.applicationIconBadgeNumber = 0
        startBackgroundIfNeeded()
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        UIApplication.shared.applicationIconBadgeNumber = 0
        stopBackground()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        appLock?.didBecomeActive()
        syncIconWithAccent()
        consumeSharedLinks()
        NotificationCenter.default.post(name: .init("fileDownloadsBecameActive"), object: nil)
    }

    /// The icon matches the accent (after the accent was reset on update, or icons from before).
    /// Shortly after becoming active: iOS can refuse an icon change made during activation.
    private func syncIconWithAccent() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard UIApplication.shared.applicationState == .active else { return }
            AccentIcon.apply(for: PreferencesStorage.shared.tintColor)
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        appLock?.willResignActive()
    }

    override func binding() {
        disposeBag.bind {
            tintColorBind
            appAppearanceBind
            backgroundDownloadModeBind
            backgroundStateObserverBind
        }
    }
}

private extension SceneDelegate {
    func invokeInitialSetup() {
        guard let window else { return }

        Task { @MainActor [weak window] in
            try await Task.sleep(for: .seconds(0.5))
            guard let window else { return }
            await InitialSetupFlow.startIfNeeded(in: window)
        }
    }
}
