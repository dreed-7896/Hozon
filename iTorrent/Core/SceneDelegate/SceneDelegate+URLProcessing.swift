//
//  SceneDelegate+URLProcessing.swift
//  Pulled
//
//  Created by Даниил Виноградов on 06.04.2024.
//

import LibTorrent
import MvvmFoundation
import UIKit

extension SceneDelegate {
    func processURL(_ url: URL, page: URL? = nil, title: String? = nil) {
        Task { @MainActor in
            let application = UIApplication.shared
            let startupTask = application.beginBackgroundTask(withName: "Start shared download", expirationHandler: nil)
            defer {
                if startupTask != .invalid { application.endBackgroundTask(startupTask) }
            }
            if ["stash", "pulled", "idownloader"].contains(url.scheme?.lowercased() ?? ""), url.host == "shared" {
                let links = SharedDownloadInbox.links(from: url)
                let page = SharedDownloadInbox.page(from: url)
                consumeSharedLinks()
                links.forEach { processURL($0, page: page) }
                return
            }
            // The downloads Live Activity: open Downloads.
            if ["stash", "pulled", "idownloader"].contains(url.scheme?.lowercased() ?? ""),
               url.absoluteString.lowercased().hasSuffix(":downloads") {
                showFileDownloads()
                return
            }
            let filePrefix = url.absoluteString.hasPrefix("IDownloader:hash:file-") ? "IDownloader:hash:file-" : "Pulled:hash:file-"
            if url.absoluteString.hasPrefix(filePrefix),
               let id = UUID(uuidString: String(url.absoluteString.dropFirst(filePrefix.count))) {
                showFileDownloads(selected: id)
                return
            }
            if tryOpenTorrentDetails(with: url) { return }
            if tryOpenAddTorrent(with: url) { return }
            if tryOpenAddMagnet(with: url) {
                (window?.rootViewController as? AppRootController)?.showDownloads()
                startSharedDownloads()
                return
            }
            if let id = await FileDownloadService.shared.add(SharedLink(url: url, page: page, title: title)) {
                startSharedDownloads()
                showFileDownloads(selected: id)
            }
        }
    }

    func consumeSharedLinks() {
        SharedDownloadInbox.consume { processURL($0.url, page: $0.page, title: $0.title) }
    }

    private func startSharedDownloads() {
        DownloadQueue.shared.startPendingDownloads()
        if UIApplication.shared.applicationState == .background { startBackgroundIfNeeded() }
    }

    func showFileDownloads(selected: UUID? = nil) {
        (window?.rootViewController as? AppRootController)?.showDownloads()
        guard let selected else { window?.downloadsNavigationController?.popToRootViewController(animated: true); return }
        let controller = FileDownloadDetailsViewModel.resolveVC(with: selected)
        window?.rootViewController?.navigate(to: controller, by: .detail(asRoot: true))
    }
}

private extension SceneDelegate {
    // Open torrent details by hash from Life Activity
    func tryOpenTorrentDetails(with url: URL) -> Bool {
        let prefix = ["Pulled:hash:", "IDownloader:hash:", "iTorrent:hash:"].first { url.absoluteString.hasPrefix($0) } ?? "Pulled:hash:"

        guard url.absoluteString.hasPrefix(prefix) else { return false }
        let hash = url.absoluteString.replacingOccurrences(of: prefix, with: "")

        guard let torrent = TorrentService.shared.torrents.values.first(where: { $0.snapshot.infoHashes.best.hex == hash })
        else { return false }

        AppDelegate.showTorrentDetailScreen(with: torrent)
        return true
    }

    // Add new torrent flow by file URL
    func tryOpenAddTorrent(with url: URL) -> Bool {
        guard url.isFileURL, url.pathExtension.lowercased() == "torrent",
              let rootViewController = window?.rootViewController?.topPresented
        else {
            return false
        }

        TorrentAddViewModel.present(with: url, from: rootViewController)
        return true
    }

    // Add new torrent by Magnet URL
    func tryOpenAddMagnet(with url: URL) -> Bool {
        guard url.scheme?.lowercased() == "magnet",
              let magnet = MagnetURI(with: url)
        else { return false }

        if let existing = TorrentService.shared.torrents[magnet.infoHashes] {
            if !existing.snapshot.isFinished { existing.resumeDownload() }
        } else {
            TorrentService.shared.addTorrent(by: magnet)
        }
        return true
    }
}
