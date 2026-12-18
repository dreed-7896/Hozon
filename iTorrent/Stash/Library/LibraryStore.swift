//
//  LibraryStore.swift
//  Hozon
//
//  What the library shows, read from storage: every finished video (Hozon's own storage and the
//  storage locations you added), shows grouped from episode names ("Show.S01E03…"), the folders at
//  the top of storage, the other files, and how much space videos and other files take. Scans run
//  in the background; files still downloading are left out.
//

import Combine
import Foundation
import LibTorrent
import UIKit
import UniformTypeIdentifiers

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    enum FileKind: String, CaseIterable, Sendable {
        case video, audio, image, document, archive

        var title: String {
            switch self {
            case .video: return "Videos"
            case .audio: return "Audio"
            case .image: return "Images"
            case .document: return "Documents"
            case .archive: return "Archives"
            }
        }
    }

    struct Video: Identifiable, Hashable, Sendable {
        let url: URL
        /// The readable title ("The Odyssey"), and year, episode and resolution when the name has them.
        let title: String
        let detail: String?
        let size: Int64
        let added: Date
        let season: Int?
        let episode: Int?
        /// The show it belongs to, for episodes.
        let showTitle: String?

        var id: String { url.standardizedFileURL.path }
        var fileName: String { url.lastPathComponent }
        var folderName: String { url.deletingLastPathComponent().lastPathComponent }
        var format: String { url.pathExtension.uppercased() }
        var isEpisode: Bool { episode != nil }

        /// "S1 · E3", for episodes.
        var episodeLabel: String? {
            guard let episode else { return nil }
            return season.map { "S\($0) · E\(episode)" } ?? "E\(episode)"
        }
    }

    struct Show: Identifiable, Hashable, Sendable {
        let title: String
        /// In order: by season, then episode.
        let episodes: [Video]

        var id: String { title.lowercased() }
        var seasons: [Int] { Array(Set(episodes.compactMap(\.season))).sorted() }
        var size: Int64 { episodes.reduce(0) { $0 + $1.size } }
    }

    struct Folder: Identifiable, Hashable, Sendable {
        let url: URL
        let name: String
        let fileCount: Int
        let videoCount: Int
        let size: Int64
        /// A storage location you added (another app's folder, iCloud Drive…).
        let isLocation: Bool
        /// A video inside, for the folder's picture.
        let coverVideo: URL?

        var id: String { url.standardizedFileURL.path }
    }

    struct File: Identifiable, Hashable, Sendable {
        let url: URL
        let kind: FileKind
        let size: Int64
        let modified: Date

        var id: String { url.standardizedFileURL.path }
        var name: String { url.lastPathComponent }
    }

    struct Storage: Equatable, Sendable {
        var videoBytes: Int64 = 0
        var otherBytes: Int64 = 0
        var freeBytes: Int64 = 0
        var totalBytes: Int64 = 0
    }

    @Published private(set) var videos: [Video] = []
    @Published private(set) var shows: [Show] = []
    @Published private(set) var folders: [Folder] = []
    /// Everything that isn't a video, newest first.
    @Published private(set) var files: [File] = []
    @Published private(set) var fileCounts: [FileKind: Int] = [:]
    @Published private(set) var storage = Storage()
    @Published private(set) var isLoaded = false

    private var scopedURLs: [URL] = []
    private var generation = UUID()
    private var subscriptions = Set<AnyCancellable>()
    private var pendingReload: Task<Void, Never>?

    private init() {
        FileDownloadService.shared.$downloads
            .map { $0.filter { $0.state == .completed }.map(\.id) }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleReload() }
            .store(in: &subscriptions)
        // Something finished (or stopped) downloading: torrents and file downloads alike.
        DownloadActivity.shared.$activeCount
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleReload() }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.scheduleReload() }
            .store(in: &subscriptions)
    }

    /// A reload a moment from now; bursts of changes become one scan.
    func scheduleReload() {
        pendingReload?.cancel()
        pendingReload = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    func reload() {
        pendingReload?.cancel()
        pendingReload = nil
        scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        scopedURLs = []
        let documents = TorrentService.downloadPath
        var locations: [(url: URL, name: String)] = []
        for scope in PreferencesStorage.shared.storageScopes.values.sorted(by: { $0.name < $1.name }) where scope.allowed {
            if scope.url.startAccessingSecurityScopedResource() { scopedURLs.append(scope.url) }
            if scope.url.standardizedFileURL != documents.standardizedFileURL { locations.append((scope.url, scope.name)) }
        }

        // Files still downloading stay out.
        var incomplete = Set<String>()
        for handle in Array(TorrentService.shared.torrents.values) {
            let snapshot = handle.snapshot
            guard let root = snapshot.downloadPath else { continue }
            for file in snapshot.files where file.downloaded < file.size {
                incomplete.insert(root.appendingPathComponent(file.path).standardizedFileURL.path)
            }
        }
        for download in FileDownloadService.shared.downloads where download.state != .completed {
            if let url = FileDownloadService.shared.fileURL(download.id) { incomplete.insert(url.standardizedFileURL.path) }
        }

        let generation = UUID()
        self.generation = generation
        let excluded = incomplete
        let scanLocations = locations
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Self.scan(documents: documents, locations: scanLocations, excluded: excluded)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                self.apply(result)
            }
        }
    }

    // MARK: - Lookups

    func videos(matching query: String) -> [Video] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return videos }
        return videos.filter {
            $0.title.localizedCaseInsensitiveContains(text) || $0.fileName.localizedCaseInsensitiveContains(text)
        }
    }

    func files(matching query: String, kind: FileKind?) -> [File] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return files.filter { file in
            (kind == nil || file.kind == kind) && (text.isEmpty || file.name.localizedCaseInsensitiveContains(text))
        }
    }

    /// The other videos in the same folder, in name order: the player's next and previous.
    func playlist(for video: Video) -> [URL] {
        if let showTitle = video.showTitle, let show = shows.first(where: { $0.title == showTitle }) {
            return show.episodes.map(\.url)
        }
        let folder = video.url.deletingLastPathComponent().standardizedFileURL
        return videos.filter { $0.url.deletingLastPathComponent().standardizedFileURL == folder }
            .sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
            .map(\.url)
    }

    // MARK: - Scanning

    private struct ScanResult: Sendable {
        var videos: [Video] = []
        var files: [File] = []
        var folders: [Folder] = []
        var storage = Storage()
    }

    private func apply(_ result: ScanResult) {
        videos = result.videos
        files = result.files
        folders = result.folders
        storage = result.storage
        var counts: [FileKind: Int] = [:]
        for file in result.files { counts[file.kind, default: 0] += 1 }
        counts[.video] = result.videos.count
        fileCounts = counts

        // Episodes of the same show, together.
        var grouped: [String: [Video]] = [:]
        var titles: [String: String] = [:]
        for video in result.videos {
            guard let showTitle = video.showTitle else { continue }
            let key = showTitle.lowercased()
            grouped[key, default: []].append(video)
            if titles[key] == nil { titles[key] = showTitle }
        }
        shows = grouped.map { key, episodes in
            Show(title: titles[key] ?? key, episodes: episodes.sorted {
                if ($0.season ?? 0) != ($1.season ?? 0) { return ($0.season ?? 0) < ($1.season ?? 0) }
                return ($0.episode ?? 0) < ($1.episode ?? 0)
            })
        }
        .sorted { ($0.episodes.map(\.added).max() ?? .distantPast) > ($1.episodes.map(\.added).max() ?? .distantPast) }
        isLoaded = true
    }

    nonisolated private static func scan(documents: URL, locations: [(url: URL, name: String)], excluded: Set<String>) -> ScanResult {
        var result = ScanResult()
        var seen = Set<String>()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]

        struct FolderTotals { var files = 0; var videos = 0; var size: Int64 = 0; var cover: URL? }
        var topFolders: [String: FolderTotals] = [:]
        var locationTotals: [String: FolderTotals] = [:]

        func visit(root: URL, isLocation: Bool) {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
            let rootPath = root.standardizedFileURL.path
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if values.isSymbolicLink == true || (!isLocation && url.lastPathComponent == "config" && url.deletingLastPathComponent().standardizedFileURL.path == rootPath) {
                    enumerator.skipDescendants()
                    continue
                }
                guard values.isRegularFile == true else { continue }
                let path = url.standardizedFileURL.path
                guard !excluded.contains(path), seen.insert(path).inserted else { continue }

                let size = Int64(values.fileSize ?? 0)
                let modified = values.contentModificationDate ?? .distantPast
                let kind = kind(of: url)

                // The folder at the top of storage it's in (or the location it's in).
                let relative = path.hasPrefix(rootPath + "/") ? String(path.dropFirst(rootPath.count + 1)) : url.lastPathComponent
                let components = relative.split(separator: "/")
                if isLocation {
                    var totals = locationTotals[rootPath] ?? FolderTotals()
                    totals.files += 1
                    totals.size += size
                    if kind == .video { totals.videos += 1; totals.cover = totals.cover ?? url }
                    locationTotals[rootPath] = totals
                } else if components.count > 1, let top = components.first {
                    var totals = topFolders[String(top)] ?? FolderTotals()
                    totals.files += 1
                    totals.size += size
                    if kind == .video { totals.videos += 1; totals.cover = totals.cover ?? url }
                    topFolders[String(top)] = totals
                }

                if kind == .video {
                    let name = url.deletingPathExtension().lastPathComponent
                    let cleaned = MediaTitle.clean(name)
                    let episode = MediaTitle.episode(in: name)
                    result.videos.append(Video(url: url, title: cleaned.title, detail: cleaned.detail, size: size,
                                               added: values.creationDate ?? modified,
                                               season: episode?.season, episode: episode?.episode,
                                               showTitle: episode == nil ? nil : cleaned.title))
                    if !isLocation { result.storage.videoBytes += size }
                } else {
                    result.files.append(File(url: url, kind: kind, size: size, modified: modified))
                    if !isLocation { result.storage.otherBytes += size }
                }
            }
        }

        visit(root: documents, isLocation: false)
        for location in locations { visit(root: location.url, isLocation: true) }

        result.videos.sort { $0.added > $1.added }
        result.files.sort { $0.modified > $1.modified }

        // Folders at the top of storage, then the locations you added.
        let topURLs = (try? FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                                    options: [.skipsHiddenFiles])) ?? []
        var folders: [Folder] = []
        for url in topURLs where url.lastPathComponent != "config" {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            let totals = topFolders[url.lastPathComponent] ?? FolderTotals()
            folders.append(Folder(url: url, name: url.lastPathComponent, fileCount: totals.files, videoCount: totals.videos,
                                  size: totals.size, isLocation: false, coverVideo: totals.cover))
        }
        folders.sort { lhs, rhs in
            // Downloads first, then by name.
            if (lhs.name == "Downloads") != (rhs.name == "Downloads") { return lhs.name == "Downloads" }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        for location in locations {
            let totals = locationTotals[location.url.standardizedFileURL.path] ?? FolderTotals()
            folders.append(Folder(url: location.url, name: location.name, fileCount: totals.files, videoCount: totals.videos,
                                  size: totals.size, isLocation: true, coverVideo: totals.cover))
        }
        result.folders = folders

        if let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) {
            result.storage.totalBytes = Int64(values.volumeTotalCapacity ?? 0)
            result.storage.freeBytes = values.volumeAvailableCapacityForImportantUsage ?? 0
        }
        return result
    }

    nonisolated static func kind(of url: URL) -> FileKind {
        let ext = url.pathExtension.lowercased()
        if ThumbnailProvider.isVideo(url) { return .video }
        let type = UTType(filenameExtension: ext)
        if type?.conforms(to: .audio) == true || ["mp3", "flac", "m4a", "aac", "wav", "ogg", "opus", "alac", "aiff"].contains(ext) { return .audio }
        if ThumbnailProvider.isImage(url) { return .image }
        if type?.conforms(to: .archive) == true || ["zip", "rar", "7z", "tar", "gz", "bz2", "xz"].contains(ext) { return .archive }
        return .document
    }
}
