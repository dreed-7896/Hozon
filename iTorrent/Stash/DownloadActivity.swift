//
//  DownloadActivity.swift
//  Hozon
//
//  What is transferring right now, across file downloads and torrents: how many, how fast and
//  how far along. Shown on the Downloads screen, on the browser dock's Downloads button and in
//  the Live Activity.
//

import Combine
import Foundation
import LibTorrent

final class DownloadActivity: ObservableObject {
    static let shared = DownloadActivity()

    /// Running or queued downloads.
    @Published private(set) var activeCount = 0
    /// Combined progress of running downloads (0...1), or nil when nothing with a known size is running.
    @Published private(set) var progress: Double?
    /// Combined download speed of everything running (bytes per second).
    @Published private(set) var speed: UInt64 = 0
    /// All of it at once, for the Live Activity.
    @Published private(set) var summary = Summary()

    struct Summary: Equatable {
        var count = 0
        var progress: Double?
        var speed: UInt64 = 0
        /// The download's name when only one is running.
        var name: String?
        /// Seconds until everything with a known size is done at the current speed.
        var secondsLeft: Double?
    }

    private var subscriptions = Set<AnyCancellable>()

    private init() {
        let files = FileDownloadService.shared.updates.map { _ in () }
        let fileList = FileDownloadService.shared.$downloads.map { _ in () }
        let torrents = TorrentService.shared.updateNotifier.map { _ in () }
        Publishers.Merge3(files, fileList, torrents)
            .prepend(())
            .throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] in self?.refresh() }
            .store(in: &subscriptions)
    }

    private func refresh() {
        let files = FileDownloadService.shared.downloads.filter { $0.isActive || $0.state == .queued }
        // Fetching a magnet's metadata counts: it's the start of the download.
        let torrents = TorrentService.shared.torrents.values.filter { [.downloading, .downloadingMetadata].contains($0.snapshot.friendlyState) }
        let count = files.count + torrents.count
        var done: Double = 0
        var total: Double = 0
        for file in files where file.totalBytes > 0 {
            done += Double(file.receivedBytes)
            total += Double(file.totalBytes)
        }
        for handle in torrents {
            done += Double(handle.snapshot.totalWantedDone)
            total += Double(handle.snapshot.totalWanted)
        }
        let combined = total > 0 ? min(1, done / total) : nil
        let fileSpeed = files.filter(\.isActive).reduce(UInt64(0)) { $0 + $1.speed }
        let torrentSpeed = torrents.reduce(UInt64(0)) { $0 + UInt64($1.snapshot.downloadRate) }
        let totalSpeed = fileSpeed + torrentSpeed
        if activeCount != count { activeCount = count }
        if progress != combined { progress = combined }
        if speed != totalSpeed { speed = totalSpeed }

        let name = count == 1 ? (files.first?.name ?? torrents.first?.snapshot.name) : nil
        let secondsLeft = totalSpeed > 0 && total > done ? (total - done) / Double(totalSpeed) : nil
        let next = Summary(count: count, progress: combined, speed: totalSpeed, name: name, secondsLeft: secondsLeft)
        if summary != next { summary = next }
    }

    /// "850 KB/s", "1.2 MB/s", "12 MB/s".
    static func compactSpeed(_ bytesPerSecond: UInt64) -> String { bytesPerSecond.compactSpeed }
}
