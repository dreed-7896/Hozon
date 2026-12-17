//
//  TorrentDetailsViewModel.swift
//  Hozon
//
//  The data behind a torrent's details screen. The screen itself (TorrentDetailsView) uses the
//  same layout as a file download's details: hero, status card, actions, then sections.
//

import Combine
import LibTorrent
import MvvmFoundation
import UIKit

class TorrentDetailsViewModel: BaseViewModelWith<TorrentHandle>, ObservableObject, @unchecked Sendable {
    private(set) var torrentHandle: TorrentHandle!

    @Published var title: String = ""
    let dismissSignal = PassthroughSubject<Void, Never>()
    /// Set by the controller: shares the .torrent file (needs UIKit presentation).
    var shareTorrentFileAction: (() -> Void)?
    var shareAction: ((Any) -> Void)?

    override func prepare(with model: TorrentHandle) {
        torrentHandle = model
        title = model.snapshot.name

        disposeBag.bind {
            model.updatePublisher
                .throttle(for: .milliseconds(500), scheduler: DispatchQueue.main, latest: true)
                .sink { [weak self] _ in self?.refresh() }
            DownloadQueue.shared.changed.receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }
            model.removePublisher.receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.dismissSignal.send() }
        }
    }

    private func refresh() {
        let name = torrentHandle.snapshot.name
        if title != name { title = name }
        objectWillChange.send()
    }

    // MARK: State

    var snapshot: TorrentHandle.Snapshot { torrentHandle.snapshot }
    var isQueued: Bool { DownloadQueue.shared.isQueued(torrentHandle) }
    var state: TorrentHandle.State { snapshot.friendlyState }
    var stateTitle: String { isQueued ? "Queued" : state.name }
    var canResume: Bool { snapshot.canResume && !isQueued }
    var canPause: Bool { snapshot.canPause || isQueued }
    var isComplete: Bool { [.finished, .seeding].contains(state) }
    var hasStorageError: Bool { state == .storageError }

    var timeRemaining: String {
        let snapshot = snapshot
        guard snapshot.downloadRate > 0 else { return "—" }
        guard snapshot.totalWanted > snapshot.totalWantedDone else { return "Almost done" }
        return ((snapshot.totalWanted - snapshot.totalWantedDone) / snapshot.downloadRate).timeString
    }

    var torrentFilePath: String? { snapshot.torrentFilePath }
    var infoHashes: TorrentHashes { snapshot.infoHashes }
    var storageName: String? {
        PreferencesStorage.shared.storageScopes.isEmpty ? nil : torrentHandle.storage?.name
    }

    // MARK: Actions

    func resume() { torrentHandle.resumeDownload() }
    func pause() { torrentHandle.pauseDownload() }

    func setSequential(_ enabled: Bool) {
        torrentHandle.setSequentialDownload(enabled)
        objectWillChange.send()
    }

    func setFirstAndLast(_ enabled: Bool) {
        torrentHandle.setFirstLastPriorityDownload(enabled)
        objectWillChange.send()
    }

    func openFiles() {
        navigate(to: TorrentFilesViewModel.self, with: .init(torrentHandle: torrentHandle), by: .show)
    }

    func openTrackers() {
        navigate(to: TorrentTrackersViewModel.self, with: torrentHandle, by: .show)
    }

    func rehash() {
        if hasStorageError { return refreshStorage() }
        alert(title: %"details.rehash.title", message: %"details.rehash.message", actions: [
            .init(title: %"common.cancel", style: .cancel),
            .init(title: %"details.rehash.action", style: .destructive, isPrimary: true, action: { [unowned self] in
                torrentHandle.rehashDownload()
            })
        ])
    }

    func refreshStorage() {
        guard let storage = torrentHandle.storage else { return }
        alert(title: %"details.refreshStorage.title", message: %"details.refreshStorage.message", actions: [
            .init(title: %"common.cancel", style: .cancel),
            .init(title: %"common.continue", style: .default, isPrimary: true, action: { [self] in
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    guard !TorrentService.shared.refreshStorage(storage) else { return }
                    alert(title: %"common.error", message: %"details.refreshStorage.fail.message", actions: [
                        .init(title: %"common.close", style: .cancel, isPrimary: true)
                    ])
                }
            })
        ])
    }

    func remove() {
        alert(title: "Remove download?", message: snapshot.name, actions: [
            .init(title: %"torrent.remove.action.dropData", style: .destructive, action: { [unowned self] in
                TorrentService.shared.removeTorrent(by: torrentHandle.snapshot.infoHashes, deleteFiles: true)
            }),
            .init(title: %"torrent.remove.action.keepData", style: .default, action: { [unowned self] in
                TorrentService.shared.removeTorrent(by: torrentHandle.snapshot.infoHashes, deleteFiles: false)
            }),
            .init(title: %"common.cancel", style: .cancel, isPrimary: true)
        ])
    }

    func copyMagnet() {
        UIPasteboard.general.string = snapshot.magnetLink
        alertWithTimer(message: %"details.share.magnetCopy.result")
    }

    func copy(_ value: String?) { UIPasteboard.general.string = value }
}
