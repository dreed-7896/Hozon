//
//  LibraryStore.swift
//  Hozon
//
//  What the library shows, read from storage: the folders at the top of Hozon's storage and the
//  storage locations you added, what each folder holds (its folders and files), and totals for
//  every folder (files, videos, size, what's still downloading). File downloads keep their own
//  folders inside Downloads; their files show in Downloads itself. Scans run in the background.
//

import Combine
import Foundation
import LibTorrent
import UIKit
import UniformTypeIdentifiers

/// One spelling for a file's path. iOS hands out some paths with "/private" in front.
enum LibraryPath {
    static func normalized(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        if path.hasPrefix("/private/var/") { path.removeFirst("/private".count) }
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    enum FileKind: String, CaseIterable, Sendable {
        case video, audio, image, document, archive

        var name: String {
            switch self {
            case .video: return "Video"
            case .audio: return "Audio"
            case .image: return "Image"
            case .document: return "Document"
            case .archive: return "Archive"
            }
        }
    }

    /// A file in the library.
    struct Item: Identifiable, Hashable, Sendable {
        let url: URL
        let kind: FileKind
        let size: Int64
        let added: Date
        /// Videos: the readable title ("The Odyssey"); other files: the file name.
        let title: String
        /// Videos: year, episode and resolution from the name ("2025 · 1080p").
        let detail: String?
        /// Still downloading: a torrent's file, or a file download that isn't finished.
        let isIncomplete: Bool
        /// Not on disk yet (a file download that's still in progress).
        var isPending = false

        var id: String { LibraryPath.normalized(url) }
        var fileName: String { url.lastPathComponent }
        var isVideo: Bool { kind == .video }
        /// Plays (or opens) now.
        var isReady: Bool { !isIncomplete }
    }

    /// A folder with what's inside it, counted all the way down.
    struct Folder: Identifiable, Hashable, Sendable {
        let url: URL
        let name: String
        /// A storage location you added (another app's folder, iCloud Drive…).
        let isLocation: Bool
        /// A folder added to the library from the Files app (nil for torrent storage locations).
        var locationID: UUID?
        var fileCount = 0
        var videoCount = 0
        var size: Int64 = 0
        /// Finished videos inside, newest first: the folder's pictures, and what's watched.
        var videos: [URL] = []
        /// Files inside that are still downloading.
        var downloading = 0
        var latest: Date = .distantPast

        var id: String { LibraryPath.normalized(url) }
        var covers: [URL] { Array(videos.prefix(4)) }
        var isDownloads: Bool { !isLocation && id == LibraryPath.normalized(TorrentService.downloadsFolder) }
    }

    /// What a folder holds directly.
    struct Contents: Sendable {
        var folders: [Folder] = []
        var items: [Item] = []
    }

    /// The folders at the top of storage (Downloads first), then the locations you added.
    @Published private(set) var roots: [Folder] = []
    /// Files loose at the top of storage.
    @Published private(set) var rootItems: [Item] = []
    /// Every folder's contents, by its path.
    @Published private(set) var contents: [String: Contents] = [:]
    /// Every file, newest first.
    @Published private(set) var allItems: [Item] = []
    @Published private(set) var isLoaded = false

    private var scopedURLs: [URL] = []
    private var generation = UUID()
    private var subscriptions = Set<AnyCancellable>()
    private var pendingReload: Task<Void, Never>?

    private init() {
        FileDownloadService.shared.$downloads
            .map { $0.map { "\($0.id)|\($0.state.rawValue)" } }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleReload() }
            .store(in: &subscriptions)
        // Something started, finished or stopped downloading.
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
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    func reload() {
        pendingReload?.cancel()
        pendingReload = nil
        let documents = TorrentService.downloadPath
        // New access first, then the old let go, so a location never drops out in between.
        let previous = scopedURLs
        scopedURLs = []
        let documentsKey = LibraryPath.normalized(documents)
        var seen: Set<String> = [documentsKey]
        var locations: [(url: URL, name: String, id: UUID?)] = []
        for scope in PreferencesStorage.shared.storageScopes.values.sorted(by: { $0.name < $1.name }) where scope.allowed {
            if scope.url.startAccessingSecurityScopedResource() { scopedURLs.append(scope.url) }
            let key = LibraryPath.normalized(scope.url)
            if !key.hasPrefix(documentsKey + "/"), seen.insert(key).inserted { locations.append((scope.url, scope.name, nil)) }
        }
        for location in LibraryLocations.shared.resolved() {
            // Already in the library as part of Hozon's own storage.
            if LibraryPath.normalized(location.url).hasPrefix(documentsKey + "/") { continue }
            if location.url.startAccessingSecurityScopedResource() { scopedURLs.append(location.url) }
            if seen.insert(LibraryPath.normalized(location.url)).inserted { locations.append((location.url, location.name, location.id)) }
        }
        previous.forEach { $0.stopAccessingSecurityScopedResource() }

        // Files still downloading.
        var incomplete = Set<String>()
        for handle in Array(TorrentService.shared.torrents.values) {
            let snapshot = handle.snapshot
            guard let root = snapshot.downloadPath else { continue }
            for file in snapshot.files where file.downloaded < file.size {
                incomplete.insert(LibraryPath.normalized(root.appendingPathComponent(file.path)))
            }
        }
        for download in FileDownloadService.shared.downloads where download.state != .completed {
            if let url = FileDownloadService.shared.fileURL(download.id) { incomplete.insert(LibraryPath.normalized(url)) }
        }

        let generation = UUID()
        self.generation = generation
        let marked = incomplete
        let scanLocations = locations
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Self.scan(documents: documents, locations: scanLocations, incomplete: marked)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                self.apply(result)
            }
        }
    }

    // MARK: - Lookups

    func contents(of folder: URL) -> Contents? {
        contents[LibraryPath.normalized(folder)]
    }

    func folder(at url: URL) -> Folder? {
        let key = LibraryPath.normalized(url)
        if let root = roots.first(where: { $0.id == key }) { return root }
        for value in contents.values {
            if let folder = value.folders.first(where: { $0.id == key }) { return folder }
        }
        return nil
    }

    func items(matching query: String) -> [Item] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        return allItems.filter {
            $0.title.localizedCaseInsensitiveContains(text) || $0.fileName.localizedCaseInsensitiveContains(text)
        }
    }

    /// The finished videos next to this one, in name order: the player's next and previous.
    func playlist(for item: Item) -> [URL] {
        let siblings = contents[Self.displayParent(of: item.url)]?.items ?? []
        let videos = siblings.filter { $0.isVideo && $0.isReady }
            .sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
            .map(\.url)
        return videos.isEmpty ? [item.url] : videos
    }

    // MARK: - Scanning

    private struct ScanResult: Sendable {
        var roots: [Folder] = []
        var contents: [String: Contents] = [:]
        var allItems: [Item] = []
    }

    private func apply(_ result: ScanResult) {
        var contents = result.contents
        var roots = result.roots
        var allItems = result.allItems

        // File downloads still in progress aren't on disk yet; they show in Downloads.
        let downloadsURL = TorrentService.downloadsFolder
        let downloadsKey = LibraryPath.normalized(downloadsURL)
        var pending: [Item] = []
        for download in FileDownloadService.shared.downloads where download.state != .completed {
            guard let url = FileDownloadService.shared.fileURL(download.id),
                  !FileManager.default.fileExists(atPath: url.path) else { continue }
            let kind = Self.kind(of: url)
            var title = kind == .video ? MediaTitle.display(url.deletingPathExtension().lastPathComponent).title : url.lastPathComponent
            if kind == .video, let pageTitle = download.title, !pageTitle.isEmpty { title = pageTitle }
            pending.append(Item(url: url, kind: kind, size: download.totalBytes, added: download.createdAt,
                                title: title, detail: nil, isIncomplete: true, isPending: true))
        }
        if !pending.isEmpty {
            contents[downloadsKey, default: Contents()].items.append(contentsOf: pending)
            allItems.append(contentsOf: pending)
            if let index = roots.firstIndex(where: { $0.id == downloadsKey }) {
                roots[index].downloading += pending.count
                roots[index].fileCount += pending.count
            } else {
                var folder = Folder(url: downloadsURL, name: "Downloads", isLocation: false)
                folder.downloading = pending.count
                folder.fileCount = pending.count
                roots.insert(folder, at: 0)
            }
        }

        self.roots = roots
        self.contents = contents
        self.allItems = allItems.sorted { $0.added > $1.added }
        rootItems = contents[LibraryPath.normalized(TorrentService.downloadPath)]?.items ?? []
        isLoaded = true
    }

    /// Where a file shows: its folder, except that a file download's own folder shows as Downloads.
    nonisolated static func displayParent(of url: URL) -> String {
        let parent = url.deletingLastPathComponent()
        if isTransparent(parent) { return LibraryPath.normalized(parent.deletingLastPathComponent()) }
        return LibraryPath.normalized(parent)
    }

    /// A file download's own folder ("Downloads/<id>"), which the library doesn't show.
    nonisolated private static func isTransparent(_ folder: URL) -> Bool {
        UUID(uuidString: folder.lastPathComponent) != nil
            && LibraryPath.normalized(folder.deletingLastPathComponent()) == LibraryPath.normalized(TorrentService.downloadsFolder)
    }

    nonisolated private static func scan(documents: URL, locations: [(url: URL, name: String, id: UUID?)], incomplete: Set<String>) -> ScanResult {
        var result = ScanResult()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        let documentsKey = LibraryPath.normalized(documents)

        var folders: [String: Folder] = [:]
        /// Folder path → the folder it shows in.
        var folderParents: [String: String] = [:]
        var files: [(item: Item, parent: String)] = []
        var videoDates: [String: [(url: URL, date: Date)]] = [:]
        var stopKeys: Set<String> = [documentsKey]
        /// A location that overlaps Hozon's storage (or another location) lists each file once.
        var seenFiles = Set<String>()

        func visit(root: URL, isLocation: Bool) {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                let parentKey = displayParent(of: url)
                if values.isDirectory == true {
                    // Hozon's own settings folder.
                    if !isLocation, url.lastPathComponent == "config", LibraryPath.normalized(url.deletingLastPathComponent()) == documentsKey {
                        enumerator.skipDescendants()
                        continue
                    }
                    if isTransparent(url) { continue }
                    let key = LibraryPath.normalized(url)
                    if folders[key] != nil {
                        enumerator.skipDescendants()
                        continue
                    }
                    folders[key] = Folder(url: url, name: url.lastPathComponent, isLocation: false)
                    folderParents[key] = parentKey
                    continue
                }
                guard values.isRegularFile == true, seenFiles.insert(LibraryPath.normalized(url)).inserted else { continue }
                let size = Int64(values.fileSize ?? 0)
                let added = values.creationDate ?? values.contentModificationDate ?? .distantPast
                let kind = kind(of: url)
                let isIncomplete = incomplete.contains(LibraryPath.normalized(url))
                let item: Item
                if kind == .video {
                    let cleaned = MediaTitle.display(url.deletingPathExtension().lastPathComponent)
                    item = Item(url: url, kind: kind, size: size, added: added, title: cleaned.title, detail: cleaned.detail, isIncomplete: isIncomplete)
                } else {
                    item = Item(url: url, kind: kind, size: size, added: added, title: url.lastPathComponent, detail: nil, isIncomplete: isIncomplete)
                }
                files.append((item, parentKey))
            }
        }

        visit(root: documents, isLocation: false)
        for location in locations {
            let key = LibraryPath.normalized(location.url)
            folders[key] = Folder(url: location.url, name: location.name, isLocation: true, locationID: location.id)
            stopKeys.insert(key)
            visit(root: location.url, isLocation: true)
        }

        // Totals, counted up through every folder a file is in.
        for (item, parentKey) in files {
            var key: String? = parentKey
            while let current = key {
                if var folder = folders[current] {
                    folder.fileCount += 1
                    folder.size += item.size
                    folder.latest = max(folder.latest, item.added)
                    if item.isIncomplete {
                        folder.downloading += 1
                    } else if item.isVideo {
                        folder.videoCount += 1
                        videoDates[current, default: []].append((item.url, item.added))
                    }
                    folders[current] = folder
                }
                if stopKeys.contains(current) { break }
                key = folderParents[current]
            }
            result.contents[parentKey, default: Contents()].items.append(item)
            result.allItems.append(item)
        }
        for (key, dates) in videoDates {
            folders[key]?.videos = dates.sorted { $0.date > $1.date }.map(\.url)
        }

        // Each folder in the folder it shows in.
        for (key, parentKey) in folderParents {
            guard let folder = folders[key] else { continue }
            if parentKey == documentsKey {
                result.roots.append(folder)
            } else {
                result.contents[parentKey, default: Contents()].folders.append(folder)
            }
        }
        for key in Array(result.contents.keys) {
            result.contents[key]?.folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        let downloadsKey = LibraryPath.normalized(TorrentService.downloadsFolder)
        result.roots.sort { lhs, rhs in
            if (lhs.id == downloadsKey) != (rhs.id == downloadsKey) { return lhs.id == downloadsKey }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        for location in locations {
            if let folder = folders[LibraryPath.normalized(location.url)] { result.roots.append(folder) }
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

// MARK: - Download status

/// How far along a file that's still downloading is, and whether it's moving.
struct LibraryDownloadStatus: Equatable {
    enum State: Equatable {
        case downloading, paused, waiting, checking, failed
    }

    var state: State
    var progress: Double

    var title: String {
        switch state {
        case .downloading: return "Downloading"
        case .paused: return "Paused"
        case .waiting: return "Waiting"
        case .checking: return "Checking"
        case .failed: return "Failed"
        }
    }

    /// "Downloading · 45%".
    var summary: String { "\(title) · \(Int((progress * 100).rounded(.down)))%" }

    /// The live status of these files (by normalized path), from torrents and file downloads.
    @MainActor
    static func current(for keys: Set<String>) -> [String: LibraryDownloadStatus] {
        var result: [String: LibraryDownloadStatus] = [:]
        guard !keys.isEmpty else { return result }
        for handle in Array(TorrentService.shared.torrents.values) {
            let snapshot = handle.snapshot
            guard let root = snapshot.downloadPath else { continue }
            let state: State
            switch snapshot.friendlyState {
            case .downloading, .downloadingMetadata: state = .downloading
            case .paused: state = .paused
            case .checkingFiles, .checkingResumeData: state = .checking
            case .storageError: state = .failed
            default: state = .waiting
            }
            for file in snapshot.files {
                let key = LibraryPath.normalized(root.appendingPathComponent(file.path))
                guard keys.contains(key) else { continue }
                let progress = file.size > 0 ? Double(file.downloaded) / Double(file.size) : 0
                result[key] = LibraryDownloadStatus(state: state, progress: min(max(progress, 0), 1))
            }
        }
        for download in FileDownloadService.shared.downloads {
            guard let url = FileDownloadService.shared.fileURL(download.id) else { continue }
            let key = LibraryPath.normalized(url)
            guard keys.contains(key) else { continue }
            let state: State
            switch download.state {
            case .completed: continue
            case .preparing, .downloading, .assembling: state = .downloading
            case .paused: state = .paused
            case .queued: state = .waiting
            case .failed: state = .failed
            }
            result[key] = LibraryDownloadStatus(state: state, progress: download.progress)
        }
        return result
    }
}
