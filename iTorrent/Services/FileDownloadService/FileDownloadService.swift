import Combine
import Foundation
import LibTorrent
import UIKit
import UserNotifications

struct FileDownload: Codable, Identifiable {
    enum State: String, Codable { case queued, preparing, downloading, paused, assembling, completed, failed }
    var id = UUID()
    var url: URL
    var name: String
    var state: State = .preparing
    var requestedParts: Int
    var parts = 1
    var totalBytes: Int64 = 0
    var receivedBytes: Int64 = 0
    var speed: UInt64 = 0
    var generation = UUID()
    var validator: String?
    var completedParts: [Int] = []
    var error: String?
    var createdAt = Date()
    /// The web page this download came from. Kept so an expired link can be fetched again.
    var page: URL?
    /// The page title, when known.
    var title: String?
    /// `.hls` downloads an HLS stream segment by segment; nil means a plain file.
    var kind: Kind?
    /// Extra request headers (Referer, User-Agent) captured from the browser.
    var headers: [String: String]?
    /// The site's picture for the video (player poster or og:image); saved by `PosterStore`.
    var poster: URL?
    enum Kind: String, Codable { case file, hls }
    var isHLS: Bool { kind == .hls }
    var progress: Double { totalBytes > 0 ? min(1, Double(receivedBytes) / Double(totalBytes)) : 0 }
    var isActive: Bool { [.preparing, .downloading, .assembling].contains(state) }
    var queueEligible: Bool { isActive || state == .queued }
    var listState: TorrentHandle.State {
        switch state {
        case .completed: return .finished
        case .paused, .queued: return .paused
        case .failed: return .storageError
        case .preparing: return .downloadingMetadata
        case .downloading, .assembling: return .downloading
        }
    }
    var stateTitle: String {
        switch state {
        case .queued: return "Queued"
        case .preparing: return "Connecting"
        case .downloading: return "Downloading"
        case .paused: return "Paused"
        case .assembling: return "Assembling"
        case .completed: return "Done"
        case .failed: return "Failed"
        }
    }
    var activityID: String { "file-\(id.uuidString)" }
    var timeRemaining: String {
        guard speed > 0, totalBytes > receivedBytes else { return "—" }
        let seconds = (totalBytes - receivedBytes) / Int64(speed)
        return seconds >= 3600 ? "\(seconds / 3600)h \(seconds % 3600 / 60)m" : "\(seconds / 60)m \(seconds % 60)s"
    }
}

/// All mutations and URLSession delegate callbacks run on the main queue.
/// Download bodies are streamed to disk by the system, including while suspended.
final class FileDownloadService: NSObject, ObservableObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = FileDownloadService()
    static let sessionIdentifier = "com.dreed7896.hozon.files"
    @Published private(set) var downloads: [FileDownload] = []
    let updates = PassthroughSubject<FileDownload, Never>()
    var backgroundCompletion: (() -> Void)?

    private var tasks: [Int: URLSessionDownloadTask] = [:]
    private var hlsTasks: [UUID: Task<Void, Never>] = [:]
    private var bytes: [Int: Int64] = [:]
    private var samples: [UUID: (Date, Int64)] = [:]
    private var restoring = true
    private var assembling = Set<UUID>()
    private var pendingAssemblies = 0
    private var backgroundEventsFinished = false
    private let ioQueue = DispatchQueue(label: "Stash.files.assembly", qos: .utility)
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.httpMaximumConnectionsPerHost = 16
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 7 * 24 * 60 * 60
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()
    private var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FileDownloads", isDirectory: true)
    }
    private var manifest: URL { root.appendingPathComponent("downloads.json") }

    private override init() {
        super.init()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: manifest), let saved = try? JSONDecoder().decode([FileDownload].self, from: data) {
            downloads = saved.map { item in
                var item = item
                if [.preparing, .downloading].contains(item.state) { item.state = .queued; item.speed = 0 }
                return item
            }
        }
        session.getAllTasks { [weak self] existing in
            DispatchQueue.main.async {
                guard let self else { return }
                for task in existing {
                    guard let task = task as? URLSessionDownloadTask,
                          let tag = Tag(task), let item = self.item(tag), item.state != .completed, item.state != .failed
                    else { task.cancel(); continue }
                    self.tasks[task.taskIdentifier] = task
                    self.bytes[task.taskIdentifier] = task.countOfBytesReceived
                    if item.state == .paused || item.state == .queued { task.suspend() } else { task.resume() }
                }
                self.restoring = false
                for item in self.downloads where item.queueEligible {
                    if item.isHLS {
                        self.downloads[self.index(item.id)!].state = .queued
                    } else if item.completedParts.count == item.parts, !item.completedParts.isEmpty {
                        self.assemble(item.id)
                    } else if !self.tasks.values.contains(where: { Tag($0)?.id == item.id }) {
                        self.downloads[self.index(item.id)!].state = .queued
                    }
                }
                DownloadQueue.shared.schedule()
            }
        }
    }

    @discardableResult
    func add(_ url: URL, page: URL? = nil, title: String? = nil, kind: FileDownload.Kind? = nil,
             headers: [String: String]? = nil, name: String? = nil, poster: URL? = nil, pagePoster: URL? = nil) -> UUID? {
        guard ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else { return nil }
        let kind = kind ?? (HLSDownloader.isPlaylist(url) ? .hls : nil)
        if let existing = downloads.first(where: { $0.url == url && $0.state != .completed }) {
            if let index = index(existing.id), downloads[index].page == nil, let page {
                downloads[index].page = page
                downloads[index].title = downloads[index].title ?? title
                publish(existing.id)
            }
            PosterStore.shared.fetch([poster, pagePoster].compactMap { $0 }, for: existing.id, headers: headers)
            if [.paused, .failed].contains(existing.state) { resume(existing.id) }
            DownloadQueue.shared.startPendingDownloads()
            return existing.id
        }
        var item = FileDownload(url: url, name: name ?? (url.lastPathComponent.isEmpty ? "Download" : url.lastPathComponent),
                                state: .queued, requestedParts: min(16, max(1, PreferencesStorage.shared.fileDownloadParts)),
                                page: page == url ? nil : page, title: title)
        item.kind = kind
        item.headers = headers
        item.poster = poster ?? pagePoster
        PosterStore.shared.fetch([poster, pagePoster].compactMap { $0 }, for: item.id, headers: headers)
        if kind == .hls { item.name = HLSDownloader.fileName(title: title, url: url, fragmented: false) }
        downloads.insert(item, at: 0)
        publish(item.id)
        DownloadQueue.shared.startPendingDownloads()
        return item.id
    }

    /// Adds a shared link. A web page is searched for its video, so sharing a page saves the video
    /// and remembers the page. A page without a downloadable video is listed as failed with its website.
    @MainActor @discardableResult
    func add(_ link: SharedLink) async -> UUID? {
        let url = link.url
        guard ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else { return nil }
        let page = link.page ?? (PageMediaResolver.looksLikeFile(url) ? nil : url)
        // A direct file link (or a video the share already found on its page) downloads as is.
        if PageMediaResolver.looksLikeFile(url) || (link.page != nil && link.page != url) {
            return add(url, page: link.page, title: link.title)
        }
        let result = await PageMediaResolver.resolve(page ?? url)
        guard result.isPage else { return add(url, page: link.page, title: link.title) }
        if let media = result.media { return add(media, page: page, title: link.title ?? result.title, poster: result.image) }
        if let existing = downloads.first(where: { $0.url == url && $0.state == .failed }) { return existing.id }
        var item = FileDownload(url: url, name: link.title ?? result.title ?? url.host ?? "Web page", state: .failed,
                                requestedParts: 1, page: url, title: link.title ?? result.title)
        item.error = "No downloadable video was found on this page. Open the website, start the video, then share again."
        downloads.insert(item, at: 0)
        publish(item.id)
        return item.id
    }

    /// Looks for the video on the download's website again and restarts it from the fresh link.
    @MainActor
    func refetchFromWebsite(_ id: UUID) async -> String? {
        guard let page = downloads.first(where: { $0.id == id })?.page else { return "This download has no website saved." }
        let result = await PageMediaResolver.resolve(page)
        guard let media = result.media else {
            return result.isPage ? "No downloadable video was found on the website." : "The website could not be loaded."
        }
        replaceSource(id, with: media)
        return nil
    }

    /// Restarts a download from `url`, keeping its website and place in the list.
    func replaceSource(_ id: UUID, with url: URL) {
        guard let index = index(id) else { return }
        if downloads[index].state == .completed, let file = fileURL(id) { try? FileManager.default.removeItem(at: file) }
        downloads[index].generation = UUID()
        cancelTasks(id)
        try? FileManager.default.removeItem(at: directory(id))
        downloads[index].url = url
        downloads[index].kind = HLSDownloader.isPlaylist(url) ? .hls : nil
        downloads[index].completedParts = []
        downloads[index].receivedBytes = 0
        downloads[index].totalBytes = 0
        downloads[index].parts = 1
        downloads[index].speed = 0
        downloads[index].error = nil
        downloads[index].validator = nil
        downloads[index].requestedParts = min(16, max(1, PreferencesStorage.shared.fileDownloadParts))
        downloads[index].state = .queued
        samples[id] = nil
        publish(id)
        DownloadQueue.shared.startPendingDownloads()
    }

    func pause(_ id: UUID) {
        guard let index = index(id), [.queued, .preparing, .downloading].contains(downloads[index].state) else { return }
        downloads[index].state = .paused
        downloads[index].speed = 0
        tasks.values.filter { Tag($0)?.id == id }.forEach { $0.suspend() }
        hlsTasks.removeValue(forKey: id)?.cancel()
        publish(id)
    }

    func resume(_ id: UUID) {
        guard let index = index(id), [.paused, .failed].contains(downloads[index].state) else { return }
        // A web page with no video found: look on the page again instead of saving its HTML.
        if downloads[index].page != nil, downloads[index].page == downloads[index].url {
            Task { @MainActor in
                if let message = await self.refetchFromWebsite(id), let index = self.index(id) {
                    self.downloads[index].error = message
                    self.publish(id)
                }
            }
            return
        }
        downloads[index].state = .queued
        downloads[index].error = nil
        publish(id)
        DownloadQueue.shared.schedule()
    }

    func setQueueAllowed(_ id: UUID, _ allowed: Bool) {
        guard !restoring, let index = index(id) else { return }
        if !allowed, [.preparing, .downloading].contains(downloads[index].state) {
            downloads[index].state = .queued
            downloads[index].speed = 0
            tasks.values.filter { Tag($0)?.id == id }.forEach { $0.suspend() }
            hlsTasks.removeValue(forKey: id)?.cancel()
            samples[id] = nil
            publish(id)
        } else if allowed, downloads[index].state == .queued {
            let active = tasks.values.filter { Tag($0)?.id == id }
            if active.isEmpty { restart(id); return }
            downloads[index].state = .downloading
            samples[id] = nil
            active.forEach { $0.resume() }
            publish(id)
        }
    }

    struct Connection {
        let number: Int
        let received: Int64
        let total: Int64
        var progress: Double { total > 0 ? min(1, max(0, Double(received) / Double(total))) : 0 }
    }

    func connections(_ id: UUID) -> [Connection] {
        guard let item = downloads.first(where: { $0.id == id }) else { return [] }
        if item.isHLS { return [Connection(number: 1, received: item.receivedBytes, total: max(item.totalBytes, item.receivedBytes))] }
        let chunk = item.totalBytes / Int64(max(1, item.parts))
        return (0..<item.parts).map { part in
            let length = part == item.parts - 1 ? item.totalBytes - Int64(part) * chunk : chunk
            let task = tasks.values.first { task in
                guard let tag = Tag(task), tag.id == id else { return false }
                return max(0, tag.part) == part
            }
            let received = item.state == .completed || item.state == .assembling || item.completedParts.contains(part)
                ? length : task.map { bytes[$0.taskIdentifier] ?? $0.countOfBytesReceived } ?? 0
            return Connection(number: part + 1, received: received, total: length)
        }
    }

    func remove(_ id: UUID, deleteFiles: Bool = true) {
        cancelTasks(id)
        try? FileManager.default.removeItem(at: directory(id))
        if deleteFiles, let file = fileURL(id) { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        if let index = index(id) {
            downloads[index].state = .failed
            updates.send(downloads[index])
            downloads.remove(at: index)
        }
        samples[id] = nil
        if deleteFiles { PosterStore.shared.remove(id) }
        save()
    }

    func fileURL(_ id: UUID) -> URL? {
        guard let item = downloads.first(where: { $0.id == id }) else { return nil }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true).appendingPathComponent(item.name)
    }

    func renameCompletedFile(_ id: UUID, to name: String) throws {
        guard let index = index(id), downloads[index].state == .completed,
              let source = fileURL(id) else { return }
        let destination = source.deletingLastPathComponent().appendingPathComponent(name)
        if source != destination { try FileManager.default.moveItem(at: source, to: destination) }
        downloads[index].name = name
        publish(id)
    }

    private struct Tag {
        var id: UUID
        var generation: UUID
        var part: Int
        var start: Int64
        var end: Int64
        // -1: capability probe, -2: single connection, >= 0: range part.
        init?(_ task: URLSessionTask) {
            guard let value = task.taskDescription else { return nil }
            let fields = value.split(separator: "|")
            guard fields.count == 5, let id = UUID(uuidString: String(fields[0])),
                  let generation = UUID(uuidString: String(fields[1])), let part = Int(fields[2]),
                  let start = Int64(fields[3]), let end = Int64(fields[4]) else { return nil }
            self.id = id; self.generation = generation; self.part = part; self.start = start; self.end = end
        }
    }

    private func index(_ id: UUID) -> Int? { downloads.firstIndex { $0.id == id } }
    private func item(_ tag: Tag) -> FileDownload? {
        downloads.first { $0.id == tag.id && $0.generation == tag.generation }
    }
    private func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func partURL(_ id: UUID, _ part: Int) -> URL { directory(id).appendingPathComponent("\(part).part") }

    private func start(_ id: UUID) {
        guard let index = index(id) else { return }
        if downloads[index].isHLS { startHLS(id); return }
        downloads[index].state = .preparing
        publish(id)
        createTask(downloads[index], part: downloads[index].requestedParts > 1 ? -1 : -2, start: 0, end: 0)
    }

    private func createTask(_ item: FileDownload, part: Int, start: Int64, end: Int64) {
        var request = URLRequest(url: item.url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.allowsCellularAccess = PreferencesStorage.shared.isCellularEnabled
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        item.headers?.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        if part != -2 {
            request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            if part >= 0, let validator = item.validator { request.setValue(validator, forHTTPHeaderField: "If-Range") }
        }
        let task = session.downloadTask(with: request)
        task.taskDescription = "\(item.id.uuidString)|\(item.generation.uuidString)|\(part)|\(start)|\(end)"
        tasks[task.taskIdentifier] = task
        if item.state != .paused && item.state != .queued { task.resume() }
    }

    private func cancelTasks(_ id: UUID) {
        hlsTasks.removeValue(forKey: id)?.cancel()
        let obsolete = tasks.values.filter { Tag($0)?.id == id }
        for task in obsolete {
            tasks[task.taskIdentifier] = nil
            bytes[task.taskIdentifier] = nil
            task.cancel()
        }
    }

    private func restart(_ id: UUID, single: Bool = false) {
        guard let index = index(id) else { return }
        if downloads[index].isHLS {
            // Finished segments stay on disk, so a stream resumes where it stopped.
            hlsTasks.removeValue(forKey: id)?.cancel()
            downloads[index].generation = UUID()
            downloads[index].error = nil
            downloads[index].speed = 0
            if restoring { publish(id) } else { startHLS(id) }
            return
        }
        let previousState = downloads[index].state
        // Invalidate callbacks from cancelled tasks before scheduling replacements.
        downloads[index].generation = UUID()
        cancelTasks(id)
        try? FileManager.default.removeItem(at: directory(id))
        downloads[index].completedParts = []
        downloads[index].receivedBytes = 0
        downloads[index].totalBytes = 0
        downloads[index].parts = 1
        downloads[index].speed = 0
        downloads[index].error = nil
        downloads[index].validator = nil
        downloads[index].state = .preparing
        samples[id] = nil
        if restoring {
            publish(id)
        } else if single {
            if previousState == .paused || previousState == .queued { downloads[index].state = previousState }
            publish(id)
            createTask(downloads[index], part: -2, start: 0, end: 0)
        } else { start(id) }
    }

    private func fail(_ id: UUID, _ message: String) {
        guard let index = index(id) else { return }
        downloads[index].generation = UUID()
        downloads[index].state = .failed
        downloads[index].error = message
        downloads[index].speed = 0
        cancelTasks(id)
        publish(id)
    }

    private func save() {
        do { try JSONEncoder().encode(downloads).write(to: manifest, options: .atomic) }
        catch { print("File download state: \(error.localizedDescription)") }
    }
    private func publish(_ id: UUID, persist: Bool = true) {
        if persist { save() }
        if let index = index(id) { updates.send(downloads[index]) }
    }

    private static func range(_ response: HTTPURLResponse) -> (Int64, Int64, Int64)? {
        guard let header = response.value(forHTTPHeaderField: "Content-Range"), header.lowercased().hasPrefix("bytes ") else { return nil }
        let fields = header.dropFirst(6).split(whereSeparator: { $0 == "-" || $0 == "/" })
        guard fields.count == 3, let start = Int64(fields[0]), let end = Int64(fields[1]), let total = Int64(fields[2]),
              start >= 0, end >= start, total > end else { return nil }
        return (start, end, total)
    }

    private static func filename(_ response: URLResponse) -> String {
        let value = (response.suggestedFilename ?? "Download").components(separatedBy: CharacterSet(charactersIn: "/\\")).last ?? "Download"
        let cleaned = value.components(separatedBy: .controlCharacters).joined()
        var name = cleaned
        while name.utf8.count > 180 { name.removeLast() }
        return name.isEmpty || name == "." || name == ".." ? "Download" : name
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let tag = Tag(downloadTask), item(tag) != nil, let index = index(tag.id) else { return }
        let response = downloadTask.response as? HTTPURLResponse
        // A server ignoring the probe Range is already streaming the complete file: keep it.
        if tag.part == -1, response?.statusCode == 206 { return }
        if tag.part >= 0, let response, response.statusCode == 200 {
            restart(tag.id, single: true)
            return
        }
        if tag.part < 0 {
            downloads[index].totalBytes = max(0, totalBytesExpectedToWrite)
            if let response { downloads[index].name = Self.filename(response) }
        }
        bytes[downloadTask.taskIdentifier] = totalBytesWritten
        var received: Int64 = 0
        for part in downloads[index].completedParts {
            let attributes = try? FileManager.default.attributesOfItem(atPath: partURL(tag.id, part).path)
            received += (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        }
        for task in tasks.values where Tag(task)?.id == tag.id { received += bytes[task.taskIdentifier] ?? 0 }
        downloads[index].receivedBytes = received
        if downloads[index].state != .paused && downloads[index].state != .queued { downloads[index].state = .downloading }
        let now = Date()
        if let previous = samples[tag.id] {
            let elapsed = now.timeIntervalSince(previous.0)
            if elapsed >= 1 {
                downloads[index].speed = (downloads[index].state == .paused || downloads[index].state == .queued) ? 0 : UInt64(max(0, Double(received - previous.1) / elapsed))
                samples[tag.id] = (now, received)
                publish(tag.id, persist: false)
            }
        } else { samples[tag.id] = (now, received) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let tag = Tag(downloadTask), let item = item(tag), let index = index(tag.id),
              let response = downloadTask.response as? HTTPURLResponse else { return }
        tasks[downloadTask.taskIdentifier] = nil
        bytes[downloadTask.taskIdentifier] = nil
        guard (200...299).contains(response.statusCode) else {
            // 416: ranges unsupported. 429/503: the server rate-limits parallel connections.
            if [416, 429, 503].contains(response.statusCode), tag.part != -2 { restart(tag.id, single: true) }
            else { fail(tag.id, "Server returned HTTP \(response.statusCode).") }
            return
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: location.path))?[.size] as? NSNumber)?.int64Value ?? -1
        let range = Self.range(response)
        let encoded = response.value(forHTTPHeaderField: "Content-Encoding").map { $0.lowercased() != "identity" } ?? false
        if tag.part == -1, response.statusCode == 206 {
            guard let range, range.0 == 0, range.1 == 0, size == 1, !encoded else { restart(tag.id, single: true); return }
            downloads[index].name = Self.filename(response)
            downloads[index].totalBytes = range.2
            let etag = response.value(forHTTPHeaderField: "ETag")
            downloads[index].validator = etag.flatMap { $0.hasPrefix("W/") ? nil : $0 } ?? response.value(forHTTPHeaderField: "Last-Modified")
            downloads[index].parts = Int(min(Int64(item.requestedParts), range.2))
            if item.state != .paused && item.state != .queued { downloads[index].state = .downloading }
            publish(tag.id)
            let updated = downloads[index]
            let chunk = range.2 / Int64(updated.parts)
            for part in 0..<updated.parts {
                let start = Int64(part) * chunk
                let end = part == updated.parts - 1 ? range.2 - 1 : start + chunk - 1
                createTask(updated, part: part, start: start, end: end)
            }
            return
        }
        if tag.part >= 0 {
            guard response.statusCode == 206, let range, range.0 == tag.start, range.1 == tag.end,
                  range.2 == item.totalBytes, size == tag.end - tag.start + 1, !encoded else { restart(tag.id, single: true); return }
            if let validator = item.validator,
               let actual = response.value(forHTTPHeaderField: validator.hasPrefix("\"") ? "ETag" : "Last-Modified"), actual != validator {
                fail(tag.id, "The file changed on the server. Retry the download.")
                return
            }
        } else {
            guard response.statusCode == 200 || (response.statusCode == 206 && range?.0 == 0 && range.map({ $0.1 == $0.2 - 1 }) == true),
                  size >= 0, response.expectedContentLength < 0 || encoded || size == response.expectedContentLength
            else { fail(tag.id, "The server returned an incomplete file."); return }
            downloads[index].name = Self.filename(response)
            downloads[index].totalBytes = size
            downloads[index].parts = 1
        }
        let part = max(0, tag.part)
        do {
            try FileManager.default.createDirectory(at: directory(tag.id), withIntermediateDirectories: true)
            let target = partURL(tag.id, part)
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.moveItem(at: location, to: target)
            if !downloads[index].completedParts.contains(part) { downloads[index].completedParts.append(part) }
            downloads[index].receivedBytes = connections(tag.id).reduce(0) { $0 + $1.received }
            publish(tag.id)
            if downloads[index].completedParts.count == downloads[index].parts { assemble(tag.id) }
        } catch { fail(tag.id, error.localizedDescription) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let tag = Tag(task), item(tag) != nil, let error else { return }
        tasks[task.taskIdentifier] = nil
        bytes[task.taskIdentifier] = nil
        fail(tag.id, error.localizedDescription)
    }

    private func assemble(_ id: UUID) {
        guard let index = index(id), let destination = fileURL(id), assembling.insert(id).inserted else { return }
        downloads[index].state = .assembling
        let item = downloads[index]
        downloads[index].receivedBytes = item.totalBytes
        downloads[index].speed = 0
        publish(id)
        let parts = (0..<item.parts).map { partURL(id, $0) }
        pendingAssemblies += 1
        ioQueue.async { [weak self] in
            let temporary = destination.deletingLastPathComponent().appendingPathComponent(".\(item.generation.uuidString).assembling")
            let result: Result<Int64, Error> = Result {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: temporary.path, contents: nil)
                let output = try FileHandle(forWritingTo: temporary)
                defer { try? output.close() }
                for part in parts {
                    let input = try FileHandle(forReadingFrom: part)
                    defer { try? input.close() }
                    while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty { try output.write(contentsOf: data) }
                }
                try output.synchronize()
                let size = (try FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value
                guard item.isHLS || size == item.totalBytes else { throw URLError(.cannotDecodeContentData) }
                return size ?? item.totalBytes
            }
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.assembling.remove(id); self.pendingAssemblies -= 1; self.finishBackgroundEventsIfNeeded() }
                guard let index = self.index(id), self.downloads[index].generation == item.generation else {
                    try? FileManager.default.removeItem(at: temporary)
                    return
                }
                do {
                    let size = try result.get()
                    self.downloads[index].totalBytes = size
                    if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
                    try FileManager.default.moveItem(at: temporary, to: destination)
                    self.downloads[index].state = .completed
                    self.downloads[index].receivedBytes = size
                    try? FileManager.default.removeItem(at: self.directory(id))
                    self.publish(id)
                    // Only while the app is in the background. Downloads that finished while it was closed are
                    // handed over when it opens again; the list already shows those.
                    if PreferencesStorage.shared.isDownloadNotificationsEnabled, UIApplication.shared.applicationState == .background {
                        let content = UNMutableNotificationContent()
                        content.title = "Download complete"
                        content.body = item.name
                        content.sound = .default
                        UNUserNotificationCenter.current().add(.init(identifier: item.activityID, content: content, trigger: nil))
                    }
                } catch {
                    try? FileManager.default.removeItem(at: temporary)
                    self.fail(id, error.localizedDescription)
                }
            }
        }
    }

    // MARK: - HLS

    /// Downloads the stream's segments into numbered parts (skipping finished ones), then joins them.
    private func startHLS(_ id: UUID) {
        guard let index = index(id) else { return }
        hlsTasks.removeValue(forKey: id)?.cancel()
        downloads[index].state = .preparing
        downloads[index].error = nil
        publish(id)
        let item = downloads[index]
        let folder = directory(id)
        hlsTasks[id] = Task { [weak self] in
            do {
                let plan = try await HLSDownloader.plan(for: item.url, headers: item.headers ?? [:])
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let count = plan.parts.count
                await MainActor.run {
                    guard let self, let index = self.index(id), self.downloads[index].generation == item.generation else { return }
                    self.downloads[index].parts = count
                    self.downloads[index].name = HLSDownloader.fileName(title: item.title, url: item.url, fragmented: plan.fragmented)
                    if self.downloads[index].state == .preparing { self.downloads[index].state = .downloading }
                    self.publish(id)
                }
                var done = Set(item.completedParts)
                var received: Int64 = 0
                for number in done {
                    let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("\(number).part").path))?[.size]
                    received += (size as? NSNumber)?.int64Value ?? 0
                }
                var window: (Date, Int64) = (Date(), received)
                var keys: [URL: Data] = [:]
                for (number, part) in plan.parts.enumerated() where !done.contains(number) {
                    try Task.checkCancellation()
                    var data = try await HLSDownloader.fetch(part.url, headers: item.headers ?? [:], range: part.range)
                    if let key = part.key {
                        if keys[key.url] == nil { keys[key.url] = try await HLSDownloader.fetch(key.url, headers: item.headers ?? [:]) }
                        data = try HLSDownloader.decrypt(data, key: keys[key.url]!, iv: key.iv ?? HLSDownloader.iv(sequence: part.sequence))
                    }
                    try Task.checkCancellation()
                    try data.write(to: folder.appendingPathComponent("\(number).part"), options: .atomic)
                    done.insert(number)
                    received += Int64(data.count)
                    let finished = done.count
                    let now = Date()
                    let elapsed = now.timeIntervalSince(window.0)
                    let speed: UInt64? = elapsed >= 1 ? UInt64(max(0, Double(received - window.1) / elapsed)) : nil
                    if speed != nil { window = (now, received) }
                    let total = Int64(Double(received) / Double(finished) * Double(count))
                    let snapshot = received
                    await MainActor.run {
                        guard let self, let index = self.index(id), self.downloads[index].generation == item.generation else { return }
                        if !self.downloads[index].completedParts.contains(number) { self.downloads[index].completedParts.append(number) }
                        self.downloads[index].receivedBytes = snapshot
                        self.downloads[index].totalBytes = max(total, snapshot)
                        if let speed { self.downloads[index].speed = speed }
                        if self.downloads[index].state == .preparing { self.downloads[index].state = .downloading }
                        self.publish(id, persist: finished % 10 == 0 || finished == count)
                    }
                }
                let finalSize = received
                await MainActor.run {
                    guard let self, let index = self.index(id), self.downloads[index].generation == item.generation else { return }
                    self.hlsTasks[id] = nil
                    self.downloads[index].completedParts = Array(0..<count)
                    self.downloads[index].totalBytes = finalSize
                    self.assemble(id)
                }
            } catch is CancellationError {
            } catch {
                if (error as? URLError)?.code == .cancelled { return }
                await MainActor.run {
                    guard let self, let index = self.index(id), self.downloads[index].generation == item.generation else { return }
                    self.fail(id, error.localizedDescription)
                }
            }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        backgroundEventsFinished = true
        finishBackgroundEventsIfNeeded()
    }
    private func finishBackgroundEventsIfNeeded() {
        guard backgroundEventsFinished, pendingAssemblies == 0 else { return }
        backgroundEventsFinished = false
        let completion = backgroundCompletion
        backgroundCompletion = nil
        completion?()
    }
}

/// One FIFO queue for both engines. A multipart file consumes one transfer slot.
final class DownloadQueue {
    static let shared = DownloadQueue()
    let changed = PassthroughSubject<Void, Never>()
    private var subscriptions = Set<AnyCancellable>()
    private var requested = Set(UserDefaults.standard.stringArray(forKey: "downloadQueueRequestedTorrents") ?? [])
    private var manuallyPaused = Set<String>()
    private var running = Set<String>()
    private var pending = false
    private var applying = false
    private var lastCommands: [String: (Bool, Date)] = [:]

    private init() {
        TorrentService.shared.updateNotifier.sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
        TorrentService.shared.$torrents.sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
        FileDownloadService.shared.updates.sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
        PreferencesStorage.shared.settingsUpdatePublisher.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
        Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
        schedule()
    }

    func enqueue(_ handle: TorrentHandle) {
        let key = handle.snapshot.infoHashes.best.hex
        manuallyPaused.remove(key)
        requested.insert(key)
        handle.clearError()
        save()
        schedule()
    }

    func pause(_ handle: TorrentHandle) {
        let key = handle.snapshot.infoHashes.best.hex
        manuallyPaused.insert(key)
        requested.remove(key)
        running.remove(key)
        handle.pause()
        save()
        changed.send()
        schedule()
    }

    func isQueued(_ handle: TorrentHandle) -> Bool {
        let key = handle.snapshot.infoHashes.best.hex
        return requested.contains(key) && !running.contains(key) && handle.snapshot.friendlyState != .storageError
    }

    var hasPendingTorrentDownloads: Bool {
        // Background-service checks can run off the main queue; read a saved
        // snapshot instead of the queue's mutable requested set.
        let pendingRequests = Set(UserDefaults.standard.stringArray(forKey: "downloadQueueRequestedTorrents") ?? [])
        return TorrentService.shared.torrents.values.contains { handle in
            let snapshot = handle.snapshot
            return pendingRequests.contains(snapshot.infoHashes.best.hex)
                && !snapshot.isFinished && snapshot.friendlyState != .storageError
        }
    }

    /// Shared links should submit transfer tasks before the app can be suspended.
    func startPendingDownloads() {
        guard Thread.isMainThread else { schedule(); return }
        apply()
    }

    func schedule() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pending = false
            self.apply()
        }
    }

    private func save() {
        let saved = Set(UserDefaults.standard.stringArray(forKey: "downloadQueueRequestedTorrents") ?? [])
        if saved != requested { UserDefaults.standard.set(Array(requested), forKey: "downloadQueueRequestedTorrents") }
    }

    private func apply() {
        guard !applying else { return }
        applying = true
        defer { applying = false }
        let service = TorrentService.shared
        let files = FileDownloadService.shared
        let handles = Array(service.torrents.values).filter { $0.snapshot.isValid }
        // A newly added handle can briefly have no valid snapshot. Keep its start
        // request until the engine publishes a usable snapshot or removes it.
        let existing = Set(service.torrents.keys.map { $0.best.hex })
        requested.formIntersection(existing)
        for handle in handles where !handle.snapshot.isPaused {
            let key = handle.snapshot.infoHashes.best.hex
            if manuallyPaused.contains(key) {
                let last = lastCommands[key]
                if last == nil || last!.0 || Date().timeIntervalSince(last!.1) >= 1 {
                    handle.pause()
                    lastCommands[key] = (false, Date())
                }
            } else { requested.insert(key) }
        }
        struct Entry {
            let key: String
            let date: Date
            let torrent: TorrentHandle?
            let file: UUID?
            let isSeed: Bool
        }
        var entries = handles.filter { requested.contains($0.snapshot.infoHashes.best.hex) && $0.snapshot.friendlyState != .storageError }.map {
            Entry(key: $0.snapshot.infoHashes.best.hex, date: $0.metadata.dateAdded, torrent: $0, file: nil,
                  isSeed: $0.snapshot.isFinished)
        }
        entries += files.downloads.filter { $0.queueEligible && $0.state != .assembling }.map {
            Entry(key: $0.activityID, date: $0.createdAt, torrent: nil, file: $0.id, isSeed: false)
        }
        entries.sort {
            if $0.isSeed != $1.isSeed { return !$0.isSeed }
            return $0.date == $1.date ? $0.key < $1.key : $0.date < $1.date
        }
        let preferences = PreferencesStorage.shared
        func limit(_ value: Int) -> Int { value <= 0 ? Int.max : value }
        var active = 0, downloading = 0, seeding = 0
        var selected = Set<String>()
        for entry in entries {
            guard active < limit(preferences.maxActiveTorrents),
                  entry.isSeed ? seeding < limit(preferences.maxUploadingTorrents) : downloading < limit(preferences.maxDownloadingTorrents)
            else { continue }
            selected.insert(entry.key)
            active += 1
            if entry.isSeed { seeding += 1 } else { downloading += 1 }
        }
        let old = running
        running = selected
        // Suspend outgoing transfers before starting replacements.
        for allowed in [false, true] {
            for entry in entries where selected.contains(entry.key) == allowed {
                if let handle = entry.torrent {
                    let needsCommand = handle.snapshot.isPaused == allowed
                    let last = lastCommands[entry.key]
                    if needsCommand && (last == nil || last!.0 != allowed || Date().timeIntervalSince(last!.1) >= 1) {
                        if allowed { handle.resume() } else { handle.pause() }
                        lastCommands[entry.key] = (allowed, Date())
                    }
                } else if let id = entry.file { files.setQueueAllowed(id, allowed) }
            }
        }
        save()
        if old != running { changed.send() }
    }
}

extension TorrentHandle {
    func resumeDownload() {
        if Thread.isMainThread { DownloadQueue.shared.enqueue(self) }
        else { DispatchQueue.main.async { DownloadQueue.shared.enqueue(self) } }
    }
    func rehashDownload() {
        if Thread.isMainThread { DownloadQueue.shared.enqueue(self); rehash() }
        else { DispatchQueue.main.async { DownloadQueue.shared.enqueue(self); self.rehash() } }
    }
    func pauseDownload() {
        if Thread.isMainThread { DownloadQueue.shared.pause(self) }
        else { DispatchQueue.main.async { DownloadQueue.shared.pause(self) } }
    }
}
