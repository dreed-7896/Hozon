//
//  PreferencesViewModel.swift
//  Pulled
//
//  Created by Daniil Vinogradov on 06/11/2023.
//

import Combine
import MvvmFoundation
import SwiftUI
import UIKit

class PreferencesViewModel: BasePreferencesViewModel, @unchecked Sendable {
    required init() {
        super.init()
        binding()
        reload()
    }

    private let colorPickerVM = PRColorPickerViewModel()
    private let storageVM = PRStorageViewModel()

    @Injected private var preferences: PreferencesStorage
    @Injected private var webServerService: WebServerService
}

private extension PreferencesViewModel {
    func binding() {
        disposeBag.bind {
            preferences.$backgroundMode
                .receive(on: .main)
                .sink { [unowned self] _ in
                    reload()
                }
            // Menus show a checkmark on the current choice; rebuild them when it changes.
            BrowserStore.shared.$searchEngine.dropFirst().map { _ in () }
                .merge(with: BrowserStore.shared.$autoClearMinutes.dropFirst().removeDuplicates().map { _ in () })
                .receive(on: DispatchQueue.main)
                .sink { [unowned self] _ in reload() }
        }
    }

    func reload() {
        title.send(%"preferences")

        var sections: [MvvmCollectionSectionModel] = []
        defer { self.sections.send(sections) }

        sections.append(.init(id: "appearance", header: %"preferences.appearance") {
#if !os(visionOS)
            PRButtonViewModel(with: .init(title: %"preferences.appearance.theme", value: preferences.$appAppearance.map(\.name).eraseToAnyPublisher(), accessories: [
                .popUpMenu(
                    .init(title: %"preferences.appearance.theme.action", children: [
                        uiAction(from: .unspecified),
                        uiAction(from: .light),
                        uiAction(from: .dark),
                    ]), options: .init(tintColor: .tintColor)
                ),
            ]))
#endif
            colorPickerVM
        })

        let browser = BrowserStore.shared
        sections.append(.init(id: "browser", header: "Browser", footer: browser.autoClearMinutes >= 0
            ? "History is cleared when you come back to Hozon after the chosen time away. Bookmarks and downloads stay."
            : "Videos you start on a page play in Hozon's player, where you can also save them.") {
            PRButtonViewModel(with: .init(title: "Search engine", value: browser.$searchEngine.map(\.title).eraseToAnyPublisher(), accessories: [
                .popUpMenu(.init(title: "Search engine", children: SearchEngine.allCases.map { engine in
                    UIAction(title: engine.title, state: browser.searchEngine == engine ? .on : .off) { _ in browser.searchEngine = engine }
                }), options: .init(tintColor: .tintColor)),
            ]))
            PRSwitchViewModel(with: .init(title: "Block ads", value: Binding(get: { browser.adBlockEnabled }, set: { browser.adBlockEnabled = $0 })))
            PRSwitchViewModel(with: .init(title: "Play videos in Hozon player", value: Binding(get: { browser.opensVideosInPlayer }, set: { browser.opensVideosInPlayer = $0 })))
            PRSwitchViewModel(with: .init(title: "Dark pages", value: Binding(get: { browser.darkPages }, set: { browser.darkPages = $0 })))
            PRButtonViewModel(with: .init(title: "Clear history", value: browser.$autoClearMinutes.map { BrowserStore.autoClearTitle($0) }.eraseToAnyPublisher(), accessories: [
                .popUpMenu(.init(title: "Clear history after leaving Hozon", children: [-1, 0, 1, 5, 15, 30, 60, 240, 1440].map { minutes in
                    UIAction(title: BrowserStore.autoClearTitle(minutes), state: browser.autoClearMinutes == minutes ? .on : .off) { _ in
                        browser.autoClearMinutes = minutes
                    }
                } + [UIAction(title: "Custom…") { [unowned self] _ in
                    textInput(title: "Clear history after", message: "Minutes away from Hozon.", placeholder: "10",
                              defaultValue: browser.autoClearMinutes > 0 ? "\(browser.autoClearMinutes)" : nil, type: .numberPad) { result in
                        guard let result, let minutes = Int(result), minutes >= 0 else { return }
                        browser.autoClearMinutes = minutes
                    }
                }]), options: .init(tintColor: .tintColor)),
            ]))
            if browser.autoClearMinutes >= 0 {
                PRSwitchViewModel(with: .init(title: "Close open tabs too", value: Binding(get: { browser.autoClearClosesTabs }, set: { browser.autoClearClosesTabs = $0 })))
            }
        })

        sections.append(.init(id: "player", header: "Player", footer: "Off: the player has no Picture in Picture button.") {
            PRSwitchViewModel(with: .init(title: "Picture in Picture", value: Binding(
                get: { UserDefaults.standard.object(forKey: "player.pictureInPicture") as? Bool ?? true },
                set: { UserDefaults.standard.set($0, forKey: "player.pictureInPicture") })))
        })

        sections.append(.init(id: "downloads", header: "Downloads", footer: "Limits are shared by files and torrents. Zero means unlimited. Download parts applies to new file downloads; servers without range support use one connection.") {
            PRButtonViewModel(with: .init(title: "Active transfers", value: preferences.$maxActiveTorrents.map { $0 == 0 ? %"preferences.speedLimits.unlimited" : "\($0)" }.eraseToAnyPublisher()) { [unowned self] in
                textInput(title: "Active transfers", placeholder: %"preferences.speedLimits.unlimited", defaultValue: "\(preferences.maxActiveTorrents)", type: .numberPad) { [unowned self] res in
                    dismissSelection.send()
                    guard let res else { return }
                    preferences.maxActiveTorrents = max(0, Int(res) ?? 0)
                }
            })
            PRButtonViewModel(with: .init(title: "Downloading at once", value: preferences.$maxDownloadingTorrents.map { $0 == 0 ? %"preferences.speedLimits.unlimited" : "\($0)" }.eraseToAnyPublisher()) { [unowned self] in
                textInput(title: "Downloading at once", placeholder: %"preferences.speedLimits.unlimited", defaultValue: "\(preferences.maxDownloadingTorrents)", type: .numberPad) { [unowned self] res in
                    dismissSelection.send()
                    guard let res else { return }
                    preferences.maxDownloadingTorrents = max(0, Int(res) ?? 0)
                }
            })
            PRButtonViewModel(with: .init(title: "Download parts", value: preferences.$fileDownloadParts.map { "\($0)" }.eraseToAnyPublisher()) { [unowned self] in
                textInput(title: "Download parts", message: "Choose between 1 and 16 parts.", placeholder: "4", defaultValue: "\(preferences.fileDownloadParts)", type: .numberPad) { [unowned self] result in
                    dismissSelection.send()
                    guard let result, let parts = Int(result), (1...16).contains(parts) else { return }
                    preferences.fileDownloadParts = parts
                }
            })
            PRButtonViewModel(with: .init(title: %"preferences.speedLimits.download", value: preferences.$maxDownloadSpeed.map { $0 == 0 ? %"preferences.speedLimits.unlimited" : UInt64($0).bitrateToHumanReadable }.eraseToAnyPublisher()) { [unowned self] in
                textInput(title: %"preferences.speedLimits.download", message: %"preferences.speedLimits.hint", placeholder: %"preferences.speedLimits.unlimited", defaultValue: "\(preferences.maxDownloadSpeed / 1024)", type: .numberPad) { [unowned self] res in
                    dismissSelection.send()
                    guard let res else { return }
                    preferences.maxDownloadSpeed = (UInt(res) ?? 0).multipliedReportingOverflow(by: 1024).partialValue
                }
            })
            PRSwitchViewModel(with: .init(title: %"preferences.notifications.download", value: preferences.$isDownloadNotificationsEnabled.binding))
            PRButtonViewModel(with: .init(title: %"preferences.appearance.order", accessories: [.disclosureIndicator()]) { [unowned self] in
                navigate(to: PreferencesSectionGroupingViewModel.self, by: .show)
            })
            PRButtonViewModel(with: .init(title: "Torrents", accessories: [.disclosureIndicator()]) { [unowned self] in
                navigate(to: TorrentPreferencesViewModel.self, by: .show)
            })
        })

        sections.append(.init(id: "memory", header: %"preferences.storage") {
            storageVM
            PRButtonViewModel(with: .init(title: %"preferences", accessories: [.disclosureIndicator()]) { [unowned self] in
                navigate(to: StoragePreferencesViewModel.self, by: .show)
            })
        })

        sections.append(.init(id: "security", header: "Privacy & security") {
            PRButtonViewModel(with: .init(title: "App lock", accessories: [.disclosureIndicator()]) { [unowned self] in
                navigationService?()?.navigationController?.pushViewController(AppLockSettingsViewController(), animated: true)
                dismissSelection.send()
            })
        })

#if IS_SUPPORT_LOCATION_BG
        sections.append(.init(id: "background", header: %"preferences.background") {
            PRSwitchViewModel(with: .init(title: %"preferences.background.enable", value: preferences.$isBackgroundDownloadEnabled.binding))
            PRButtonViewModel(with: .init(title: %"preferences.background.mode", value: preferences.$backgroundMode.map(\.name).eraseToAnyPublisher(), accessories: [
                .popUpMenu(
                    .init(title: %"preferences.background.mode.action", children: [
                        uiAction(from: .audio),
                        uiAction(from: .location),
                    ]), options: .init(tintColor: .tintColor)
                ),
            ]))

            if preferences.backgroundMode == .location {
                PRSwitchViewModel(with: .init(title: %"preferences.background.location.indicator.enable", value: preferences.$isBackgroundLocationIndicatorEnabled.binding))
            }
        })
#endif

        sections.append(.init(id: "filesharing", header: .init(%"preferences.sharing"), footer: webServerService.connectionHint) {
            PRSwitchViewModel(with: .init(id: "filesharingswitch", title: %"common.enable", value: preferences.$isFileSharingEnabled.binding))
            PRButtonViewModel(with: .init(id: "filesharingbutton", title: %"preferences", accessories: [.disclosureIndicator()]) { [unowned self] in
                navigate(to: FileSharingPreferencesViewModel.self, by: .show)
            })
        })

        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
        let appBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown"
        let libtorrentVersion = TorrentService.version
        let version = "Hozon: v\(appVersion)-\(appBuild) | LibTorrent: v\(libtorrentVersion)"
        sections.append(.init(id: "version", header: %"preferences.version", footer: version, style: .insetGrouped) {
            PRButtonViewModel(with: .init(title: %"preferences.version.github", value: Just(%"common.open").eraseToAnyPublisher(), selectAction: { [unowned self] in
                UIApplication.shared.open(.init(string: "https://github.com/dreed-7896/hozon")!)
                dismissSelection.send()
            }))
        })

    }

    func uiAction(from interfaceStyle: UIUserInterfaceStyle) -> UIAction {
        UIAction(title: interfaceStyle.name, state: preferences.appAppearance == interfaceStyle ? .on : .off) { [unowned self] _ in
            updateAppearance(with: interfaceStyle)
        }
    }

    func uiAction(from backgroundMode: BackgroundService.Mode) -> UIAction {
        UIAction(title: backgroundMode.name, state: preferences.backgroundMode == backgroundMode ? .on : .off) { [preferences] _ in
            preferences.backgroundMode = backgroundMode
        }
    }

    func updateAppearance(with interfaceStyle: UIUserInterfaceStyle) {
        guard let vc = navigationService?(),
              let window = vc.view.window
        else { // Dirty way to access VC
            preferences.appAppearance = interfaceStyle
            return
        }

        let currentAppTheme = window.traitCollection.userInterfaceStyle
        let currentDeviceTheme = window.windowScene!.traitCollection.userInterfaceStyle

        let animationNeeded: Bool
        if interfaceStyle == .unspecified {
            animationNeeded = currentAppTheme != currentDeviceTheme
        } else {
            animationNeeded = currentAppTheme != interfaceStyle
        }

        guard animationNeeded else {
            preferences.appAppearance = interfaceStyle
            return
        }

        window.isUserInteractionEnabled = false
        DispatchQueue.main.asyncAfter(deadline: DispatchTime.now() + 0.2) { [self] in
            CircularAnimation.animate(startingPoint: .init(x: window.frame.width / 2, y: -60)) {
                preferences.appAppearance = interfaceStyle
            } completion: {
                window.isUserInteractionEnabled = true
            }
        }
    }
}

private extension UIUserInterfaceStyle {
    var name: String {
        switch self {
        case .unspecified:
            return %"preferences.appearance.theme.system"
        case .light:
            return %"preferences.appearance.theme.light"
        case .dark:
            return %"preferences.appearance.theme.dark"
        @unknown default:
            assertionFailure("Unregistered \(Self.self) enum value is not allowed: \(self)")
            return ""
        }
    }
}

private extension BackgroundService.Mode {
    var name: String {
        switch self {
        case .audio:
            return %"preferences.background.mode.audio"
        case .location:
            return %"preferences.background.mode.location"
        }
    }
}
