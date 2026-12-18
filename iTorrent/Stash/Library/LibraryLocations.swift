//
//  LibraryLocations.swift
//  Hozon
//
//  Folders from the Files app (On My iPhone, iCloud Drive, another app's folder, a USB drive…)
//  that the library reads where they are, without copying. Kept as bookmarks, so access lasts
//  across launches.
//

import Foundation

@MainActor
final class LibraryLocations {
    static let shared = LibraryLocations()

    struct Location: Codable, Identifiable, Equatable {
        let id: UUID
        var name: String
        var bookmark: Data
    }

    private(set) var locations: [Location] = []
    private let defaultsKey = "library.locations"

    private init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([Location].self, from: data) {
            locations = saved
        }
    }

    /// Adds a folder picked in the Files app. A folder that's already there isn't added twice.
    func add(_ url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let path = LibraryPath.normalized(url)
        guard !resolved().contains(where: { LibraryPath.normalized($0.url) == path }) else { return }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? url.lastPathComponent
        locations.append(Location(id: UUID(), name: name, bookmark: bookmark))
        save()
    }

    func remove(_ id: UUID) {
        locations.removeAll { $0.id == id }
        save()
    }

    /// The folders, ready to read. A bookmark that has gone stale is renewed.
    func resolved() -> [(id: UUID, name: String, url: URL)] {
        var result: [(id: UUID, name: String, url: URL)] = []
        var changed = false
        for index in locations.indices {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: locations[index].bookmark, options: [], relativeTo: nil,
                                     bookmarkDataIsStale: &stale) else { continue }
            if stale, url.startAccessingSecurityScopedResource() {
                if let fresh = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                    locations[index].bookmark = fresh
                    changed = true
                }
                url.stopAccessingSecurityScopedResource()
            }
            result.append((locations[index].id, locations[index].name, url))
        }
        if changed { save() }
        return result
    }

    private func save() {
        if let data = try? JSONEncoder().encode(locations) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
