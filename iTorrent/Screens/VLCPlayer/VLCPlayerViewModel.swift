//
//  VLCPlayerViewModel.swift
//  IDownloader
//
//  Created by Даниил Виноградов on 21.03.2026.
//

import Foundation
import MvvmFoundation
import LibTorrent
import SwiftVLC
import UniformTypeIdentifiers
import Combine
import UIKit

extension VLCPlayerViewModel {
    struct Config {
        let url: URL
        let torrentPair: (handle: TorrentHandle, fileIndex: Int)?
        var playlist: [URL] = []
        /// For a web stream: the page's Referer and User-Agent.
        var headers: [String: String] = [:]
        /// Where to start (seconds), e.g. where the page's video was paused.
        var startTime: Double = 0
        /// Shown instead of the file name (a web video's page title).
        var title: String?
        /// Saves a web stream to Downloads; shows a Download button when set.
        var downloadAction: (() -> Void)?
    }
}

class VLCPlayerViewModel: BaseViewModelWith<VLCPlayerViewModel.Config>, ObservableObject {
    @Published private(set) var url: URL!
    private(set) var torrentPair: (handle: TorrentHandle, fileIndex: Int)?

    @Published var showOverlay: Bool = true
    @Published var segmentedProgress: [Double]?
    /// Portrait by default; the last choice is remembered for the next video and across next/previous.
    @Published var isLandscape = UserDefaults.standard.bool(forKey: "player.isLandscape") {
        didSet { UserDefaults.standard.set(isLandscape, forKey: "player.isLandscape") }
    }
    @Published var playerSafeAreaInsets: UIEdgeInsets = .zero
    @Published private(set) var playlistIndex = 0
    private(set) var playlist: [URL] = []
    let closeSignal = PassthroughSubject<Void, Never>()
    let volumeSignal = PassthroughSubject<Float, Never>()
    private(set) var headers: [String: String] = [:]
    private var startTime: Double = 0
    private var customTitle: String?
    private(set) var downloadAction: (() -> Void)?

    /// A web stream rather than a saved file.
    var isRemote: Bool { url.map { !$0.isFileURL } ?? false }

    var displayTitle: String {
        if let customTitle, !customTitle.isEmpty, url == playlist.first { return customTitle }
        guard let url else { return "" }
        if !url.isFileURL, url.lastPathComponent.isEmpty || url.lastPathComponent == "/" { return url.host ?? "Video" }
        return MediaTitle.clean(fileName(url)).title
    }

    /// Year, episode and resolution from a release-style file name ("2026 · 1080p").
    var displayDetail: String? {
        guard let url, url.isFileURL else { return nil }
        if let customTitle, !customTitle.isEmpty, url == playlist.first { return nil }
        return MediaTitle.clean(fileName(url)).detail
    }

    private func fileName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? url.deletingPathExtension().lastPathComponent
    }

    /// The start position for the current item; used once.
    func consumeStartTime() -> Double {
        defer { startTime = 0 }
        return startTime
    }

    override func prepare(with model: Config) {
        self.url = model.url
        self.torrentPair = model.torrentPair
        headers = model.headers
        startTime = model.startTime
        customTitle = model.title
        downloadAction = model.downloadAction
        playlist = model.playlist.isEmpty ? makeDefaultPlaylist(for: model) : model.playlist
        playlistIndex = playlist.firstIndex { $0.standardizedFileURL == model.url.standardizedFileURL } ?? 0
        binding()
    }

    private func makeDefaultPlaylist(for model: Config) -> [URL] {
        guard model.url.isFileURL, Self.isVideoFile(model.url) else { return [model.url] }
        var candidates: [URL] = []
        if let pair = model.torrentPair, let root = pair.handle.snapshot.downloadPath {
            candidates = pair.handle.snapshot.files.filter { $0.downloaded >= $0.size }
                .map { root.appendingPathComponent($0.path) }
        } else {
            let parent = model.url.deletingLastPathComponent()
            let downloads = TorrentService.downloadPath.appendingPathComponent("Downloads")
            if UUID(uuidString: parent.lastPathComponent) != nil,
               parent.deletingLastPathComponent().standardizedFileURL == downloads.standardizedFileURL {
                // File downloads have separate UUID folders but form one video collection.
                for child in children(of: downloads) {
                    if UUID(uuidString: child.lastPathComponent) != nil, child.isDirectory {
                        candidates.append(contentsOf: children(of: child))
                    } else {
                        candidates.append(child)
                    }
                }
            } else {
                candidates = children(of: parent)
            }
        }

        var incomplete = Set<URL>()
        for handle in TorrentService.shared.torrents.values {
            guard let root = handle.snapshot.downloadPath else { continue }
            for file in handle.snapshot.files where file.downloaded < file.size {
                incomplete.insert(root.appendingPathComponent(file.path).standardizedFileURL)
            }
        }
        for download in FileDownloadService.shared.downloads where download.state != .completed {
            if let url = FileDownloadService.shared.fileURL(download.id) { incomplete.insert(url.standardizedFileURL) }
        }

        let current = model.url.standardizedFileURL
        candidates.append(model.url)
        return Array(Set(candidates.map(\.standardizedFileURL)))
            .filter { $0 == current || (Self.isVideoFile($0) && !incomplete.contains($0) && Self.validateURL($0)) }
            .sorted {
                let order = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
                return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
            }
    }

    private func children(of url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
    }

    private func binding() {
        guard let torrentPair else { return }
        refreshSegmentedProgress()
        disposeBag.bind {
            torrentPair.handle.updatePublisher.sink { [weak self] update in
                guard let self else { return }
                refreshSegmentedProgress()
            }
        }
    }

    private func refreshSegmentedProgress() {
        guard let torrentPair else { return }
        guard torrentPair.handle.snapshot.files.indices.contains(torrentPair.fileIndex) else { return }
        let file = torrentPair.handle.snapshot.files[torrentPair.fileIndex]
        segmentedProgress = file.segmentedProgress
    }

    static func validateURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        guard url.isFileURL, (try? url.checkResourceIsReachable()) == true else { return false }

        let resourceValues = try? url.resourceValues(forKeys: [.isRegularFileKey])
        return resourceValues?.isRegularFile != false
    }

    static func isMediaFile(_ url: URL) -> Bool {
        let type = UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .movie) == true || type?.conforms(to: .audio) == true
            || ["mkv", "avi", "webm", "flv", "wmv", "ts", "mts", "m2ts", "vob", "ogv", "m4v", "mp4", "mov", "mp3", "flac", "ogg", "opus"].contains(url.pathExtension.lowercased())
    }

    static func isVideoFile(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
            || ["mkv", "avi", "webm", "flv", "wmv", "ts", "mts", "m2ts", "vob", "ogv", "m4v", "mp4", "mov"].contains(url.pathExtension.lowercased())
    }

    var hasPrevious: Bool { playlistIndex > 0 }
    var hasNext: Bool { playlistIndex + 1 < playlist.count }

    func moveInPlaylist(by offset: Int) {
        guard offset != 0 else { return }
        var index = playlistIndex + offset
        while playlist.indices.contains(index) {
            let nextURL = playlist[index]
            if Self.validateURL(nextURL) {
                playlistIndex = index
                torrentPair = nil
                segmentedProgress = nil
                url = nextURL
                return
            }
            index += offset > 0 ? 1 : -1
        }
    }

    static func canOpenInVLC(_ url: URL, timeoutMilliseconds: Int32 = 3_000) async -> Media? {
        guard validateURL(url), let media = try? Media(url: url) else { return nil }

        do {
            let metadata = try await media.parse(timeout: .milliseconds(Int64(timeoutMilliseconds)))
            if !media.tracks().isEmpty { return media }
            if (metadata.duration ?? media.duration)?.milliseconds ?? 0 > 0 { return media }
            return nil
        } catch {
            return nil
        }
    }

    static func canOpenInVLCSync(_ url: URL, timeoutMilliseconds: Int32 = 100) -> Media? {
        guard validateURL(url), let media = try? Media(url: url) else { return nil }
        return media
    }
}
