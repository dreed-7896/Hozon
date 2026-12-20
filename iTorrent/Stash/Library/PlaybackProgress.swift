//
//  PlaybackProgress.swift
//  Hozon
//
//  Where each saved video was left off, and whether it was watched to the end: the player records
//  it while playing; the library shows it (Continue watching, progress bars, Watched) and the
//  player resumes from it. Kept as JSON in Application Support, keyed by the file's path inside
//  Hozon's storage, which stays the same across app updates (the container's full path doesn't).
//

import Combine
import Foundation

@MainActor
final class PlaybackProgress: ObservableObject {
    static let shared = PlaybackProgress()

    struct Entry: Codable, Equatable {
        /// Seconds into the video.
        var position: Double
        var duration: Double
        var updated: Date
        /// Played to the end (or marked so).
        var watched: Bool

        var fraction: Double { duration > 0 ? min(max(position / duration, 0), 1) : 0 }
        var remaining: Double { max(duration - position, 0) }
    }

    @Published private(set) var entries: [String: Entry] = [:]
    private let fileURL: URL

    private init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("PlaybackProgress.json")
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            // Entries the first version saved under a full path inside Hozon's own storage move to
            // the path inside it. Paths elsewhere (folders added from the Files app) stay as they are.
            let root = LibraryPath.normalized(TorrentService.downloadPath)
            var migrated: [String: Entry] = [:]
            for (key, entry) in saved {
                var path = key
                if path.hasPrefix("/private/var/") { path.removeFirst("/private".count) }
                if !key.hasPrefix("docs:"), path.hasPrefix(root + "/") {
                    migrated["docs:" + String(path.dropFirst(root.count + 1))] = entry
                } else {
                    migrated[key] = entry
                }
            }
            entries = migrated
        }
    }

    /// The path inside Hozon's storage ("docs:Downloads/Film.mkv"), or the full path elsewhere.
    nonisolated static func key(for url: URL) -> String {
        let path = LibraryPath.normalized(url)
        let root = LibraryPath.normalized(TorrentService.downloadPath)
        if path.hasPrefix(root + "/") { return "docs:" + String(path.dropFirst(root.count + 1)) }
        return path
    }

    func entry(for url: URL) -> Entry? {
        entries[Self.key(for: url)]
    }

    /// Where to start: where it was left, unless it was finished or had barely started.
    func resumePosition(for url: URL) -> Double? {
        guard let entry = entry(for: url), !entry.watched, entry.position >= Self.minimumPosition else { return nil }
        if entry.duration > 0, entry.position > entry.duration - 10 { return nil }
        return entry.position
    }

    /// Less than this far in doesn't count as started.
    private static let minimumPosition: Double = 5

    /// Started and not finished: what Continue watching shows.
    func isInProgress(_ url: URL) -> Bool {
        resumePosition(for: url) != nil
    }

    func isWatched(_ url: URL) -> Bool {
        entry(for: url)?.watched == true
    }

    /// Called while playing, on pause and when the player closes. A few seconds into a video don't
    /// replace where it was left before (opening it by mistake keeps your place).
    func record(url: URL, position: Double, duration: Double) {
        guard url.isFileURL, duration > 1, position.isFinite, duration.isFinite else { return }
        let key = Self.key(for: url)
        let finished = position >= duration - max(10, duration * 0.03)
        guard finished || position >= Self.minimumPosition else { return }
        entries[key] = Entry(position: finished ? duration : position, duration: duration, updated: Date(), watched: finished)
        scheduleSave()
    }

    func markWatched(_ url: URL, duration: Double?) {
        let key = Self.key(for: url)
        let length = duration ?? entries[key]?.duration ?? 0
        entries[key] = Entry(position: length, duration: length, updated: Date(), watched: true)
        scheduleSave()
    }

    func forget(_ url: URL) {
        guard entries.removeValue(forKey: Self.key(for: url)) != nil else { return }
        scheduleSave()
    }

    /// A renamed or moved file keeps its place.
    func move(from source: URL, to destination: URL) {
        guard let entry = entries.removeValue(forKey: Self.key(for: source)) else { return }
        entries[Self.key(for: destination)] = entry
        scheduleSave()
    }

    /// Written right away: an app closed from the app switcher gets no chance to save later.
    private func scheduleSave() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
