//
//  BrowserStore.swift
//  Hozon
//
//  Bookmarks, history, search engine, open tabs and browser switches, kept in UserDefaults.
//

import Combine
import Foundation

struct BrowserBookmark: Codable, Hashable, Identifiable {
    var id = UUID()
    var title: String
    var url: URL
    /// The site's own icon (apple-touch-icon or the largest favicon), when the page provided one.
    var iconURL: URL?
    /// The folder holding this bookmark; nil is the top level.
    var folderID: UUID?
}

struct BookmarkFolder: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    /// The folder this one is inside; nil is the top level.
    var parentID: UUID?
}

struct BrowserHistoryEntry: Codable, Hashable, Identifiable {
    var id = UUID()
    var title: String
    var url: URL
    var date = Date()
}

struct SavedBrowserTab: Codable {
    var url: URL?
    var title: String?
}

enum SearchEngine: String, Codable, CaseIterable, Identifiable {
    case google, duckDuckGo, bing, brave

    var id: String { rawValue }
    var title: String {
        switch self {
        case .google: return "Google"
        case .duckDuckGo: return "DuckDuckGo"
        case .bing: return "Bing"
        case .brave: return "Brave Search"
        }
    }

    func url(for query: String) -> URL? {
        var components: URLComponents?
        switch self {
        case .google: components = URLComponents(string: "https://www.google.com/search")
        case .duckDuckGo: components = URLComponents(string: "https://duckduckgo.com/")
        case .bing: components = URLComponents(string: "https://www.bing.com/search")
        case .brave: components = URLComponents(string: "https://search.brave.com/search")
        }
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        return components?.url
    }
}

final class BrowserStore: ObservableObject {
    static let shared = BrowserStore()

    /// Sites on the start page.
    @Published var favorites: [BrowserBookmark] { didSet { save(favorites, "browser.favorites") } }
    @Published var bookmarks: [BrowserBookmark] { didSet { save(bookmarks, "browser.bookmarks.v2") } }
    @Published var bookmarkFolders: [BookmarkFolder] { didSet { save(bookmarkFolders, "browser.bookmarkFolders") } }
    /// Minutes after leaving the app before history is cleared (and tabs closed); -1 is off.
    @Published var autoClearMinutes: Int { didSet { defaults.set(autoClearMinutes, forKey: "browser.autoClearMinutes") } }
    /// Auto-clear also closes the open tabs.
    @Published var autoClearClosesTabs: Bool { didSet { defaults.set(autoClearClosesTabs, forKey: "browser.autoClearClosesTabs") } }
    /// Videos played on web pages open in Hozon's own player.
    @Published var opensVideosInPlayer: Bool { didSet { defaults.set(opensVideosInPlayer, forKey: "browser.opensVideosInPlayer") } }
    /// Sites where the ad blocker is off.
    @Published var adBlockAllowlist: [String] { didSet { save(adBlockAllowlist, "browser.adBlockAllowlist") } }
    @Published var darkPages: Bool { didSet { UserDefaults.standard.set(darkPages, forKey: "browser.darkPages") } }
    @Published private(set) var history: [BrowserHistoryEntry] { didSet { save(history, "browser.history") } }
    @Published var searchEngine: SearchEngine { didSet { save(searchEngine, "browser.searchEngine") } }
    @Published var adBlockEnabled: Bool { didSet { UserDefaults.standard.set(adBlockEnabled, forKey: "browser.adBlock") } }

    private let defaults = UserDefaults.standard

    private init() {
        favorites = Self.load("browser.favorites") ?? Self.defaultFavorites
        bookmarks = Self.load("browser.bookmarks.v2") ?? []
        bookmarkFolders = Self.load("browser.bookmarkFolders") ?? []
        autoClearMinutes = UserDefaults.standard.object(forKey: "browser.autoClearMinutes") as? Int ?? -1
        autoClearClosesTabs = UserDefaults.standard.object(forKey: "browser.autoClearClosesTabs") as? Bool ?? true
        opensVideosInPlayer = UserDefaults.standard.object(forKey: "browser.opensVideosInPlayer") as? Bool ?? true
        adBlockAllowlist = Self.load("browser.adBlockAllowlist") ?? []
        darkPages = UserDefaults.standard.bool(forKey: "browser.darkPages")
        history = Self.load("browser.history") ?? []
        searchEngine = Self.load("browser.searchEngine") ?? .google
        adBlockEnabled = UserDefaults.standard.object(forKey: "browser.adBlock") as? Bool ?? true
    }

    static let defaultFavorites: [BrowserBookmark] = [
        ("Google", "https://www.google.com"),
        ("YouTube", "https://m.youtube.com"),
        ("Instagram", "https://www.instagram.com"),
        ("X", "https://x.com"),
        ("Facebook", "https://m.facebook.com"),
        ("Reddit", "https://www.reddit.com"),
        ("Vimeo", "https://vimeo.com"),
        ("Dailymotion", "https://www.dailymotion.com"),
        ("Wikipedia", "https://www.wikipedia.org")
    ].compactMap { title, link in URL(string: link).map { BrowserBookmark(title: title, url: $0) } }

    // MARK: - Address bar

    /// A URL for typed text: a web address as is (https added when missing), anything else as a search.
    func url(for text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           ["http", "https", "about", "file", "data", "magnet"].contains(scheme) {
            return url
        }
        let looksLikeHost = !trimmed.contains(" ") && (trimmed.contains(".") || trimmed.hasPrefix("localhost"))
            && !trimmed.hasSuffix(".")
        if looksLikeHost, let url = URL(string: "https://" + trimmed), url.host != nil { return url }
        return searchEngine.url(for: trimmed)
    }

    func suggestions(for text: String, limit: Int = 8) -> [BrowserHistoryEntry] {
        let query = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return [] }
        var seen = Set<URL>()
        let marks = (favorites + bookmarks).map { BrowserHistoryEntry(title: $0.title, url: $0.url, date: .distantPast) }
        return (marks + history).filter { entry in
            (entry.title.lowercased().contains(query) || entry.url.absoluteString.lowercased().contains(query))
                && seen.insert(entry.url).inserted
        }.prefix(limit).map { $0 }
    }

    // MARK: - Bookmarks

    func isBookmarked(_ url: URL?) -> Bool {
        guard let url else { return false }
        return bookmarks.contains { $0.url == url }
    }

    func toggleBookmark(title: String?, url: URL, iconURL: URL?, folderID: UUID? = nil) {
        if let index = bookmarks.firstIndex(where: { $0.url == url }) {
            bookmarks.remove(at: index)
        } else {
            bookmarks.insert(BrowserBookmark(title: Self.name(title, url), url: url, iconURL: iconURL, folderID: folderID), at: 0)
        }
    }

    // MARK: - Bookmark folders

    func bookmarks(in folderID: UUID?) -> [BrowserBookmark] { bookmarks.filter { $0.folderID == folderID } }
    func folders(in parentID: UUID?) -> [BookmarkFolder] {
        bookmarkFolders.filter { $0.parentID == parentID }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func folder(_ id: UUID?) -> BookmarkFolder? { id.flatMap { id in bookmarkFolders.first { $0.id == id } } }

    /// Bookmarks inside a folder and all its subfolders.
    func itemCount(in folderID: UUID) -> Int {
        bookmarks(in: folderID).count + folders(in: folderID).reduce(0) { $0 + 1 + itemCount(in: $1.id) }
    }

    @discardableResult
    func addFolder(named name: String, in parentID: UUID?) -> BookmarkFolder {
        let folder = BookmarkFolder(name: name, parentID: parentID)
        bookmarkFolders.append(folder)
        return folder
    }

    func renameFolder(_ id: UUID, to name: String) {
        guard let index = bookmarkFolders.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        bookmarkFolders[index].name = name
    }

    /// Removes a folder; what it held moves up to its parent.
    func deleteFolder(_ id: UUID) {
        guard let folder = self.folder(id) else { return }
        for index in bookmarks.indices where bookmarks[index].folderID == id { bookmarks[index].folderID = folder.parentID }
        for index in bookmarkFolders.indices where bookmarkFolders[index].parentID == id { bookmarkFolders[index].parentID = folder.parentID }
        bookmarkFolders.removeAll { $0.id == id }
    }

    func moveBookmark(_ id: UUID, to folderID: UUID?) {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        bookmarks[index].folderID = folderID
    }

    func moveFolder(_ id: UUID, to parentID: UUID?) {
        // A folder can't go inside itself or one of its own subfolders.
        var cursor = parentID
        while let current = cursor {
            if current == id { return }
            cursor = folder(current)?.parentID
        }
        guard let index = bookmarkFolders.firstIndex(where: { $0.id == id }) else { return }
        bookmarkFolders[index].parentID = parentID
    }

    func renameBookmark(_ id: UUID, to title: String) {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }), !title.isEmpty else { return }
        bookmarks[index].title = title
    }

    /// "Folder / Subfolder" for a folder, for menus.
    func path(of folderID: UUID) -> String {
        var names: [String] = []
        var cursor: UUID? = folderID
        while let id = cursor, let folder = self.folder(id) {
            names.insert(folder.name, at: 0)
            cursor = folder.parentID
        }
        return names.joined(separator: " / ")
    }

    // MARK: - Auto-clear

    private static let leftAtKey = "browser.leftAppAt"

    /// Remembers when the app went to the background.
    func noteLeftApp() { defaults.set(Date(), forKey: Self.leftAtKey) }

    /// True when auto-clear is on and the app has been away long enough. Consumes the timestamp.
    func autoClearIsDue() -> Bool {
        defer { defaults.removeObject(forKey: Self.leftAtKey) }
        guard autoClearMinutes >= 0, let left = defaults.object(forKey: Self.leftAtKey) as? Date else { return false }
        return Date().timeIntervalSince(left) >= Double(autoClearMinutes) * 60
    }

    static func autoClearTitle(_ minutes: Int) -> String {
        switch minutes {
        case ..<0: return "Off"
        case 0: return "Immediately"
        case 1: return "After 1 minute"
        case 60: return "After 1 hour"
        default: return minutes % 60 == 0 ? "After \(minutes / 60) hours" : "After \(minutes) minutes"
        }
    }

    func isFavorite(_ url: URL?) -> Bool {
        guard let host = url?.host else { return false }
        return favorites.contains { $0.url.host == host }
    }

    func addFavorite(title: String?, url: URL, iconURL: URL?) {
        guard !isFavorite(url) else { return }
        let short = url.host.map { host -> String in
            let parts = host.replacingOccurrences(of: "www.", with: "").split(separator: ".")
            return parts.first.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? host
        }
        favorites.append(BrowserBookmark(title: short ?? Self.name(title, url), url: url, iconURL: iconURL))
    }

    private static func name(_ title: String?, _ url: URL) -> String {
        (title?.isEmpty == false ? title : nil) ?? url.host ?? url.absoluteString
    }

    // MARK: - Ad blocker sites

    static func siteKey(_ url: URL?) -> String? {
        guard var host = url?.host?.lowercased() else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if host.hasPrefix("m.") { host.removeFirst(2) }
        return host
    }

    func isAdBlockActive(on url: URL?) -> Bool {
        guard adBlockEnabled else { return false }
        guard let key = Self.siteKey(url) else { return true }
        return !adBlockAllowlist.contains(key)
    }

    func setAdBlock(_ enabled: Bool, on url: URL?) {
        guard let key = Self.siteKey(url) else { return }
        adBlockAllowlist.removeAll { $0 == key }
        if !enabled { adBlockAllowlist.append(key) }
    }

    // MARK: - History

    func record(title: String?, url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        let name = (title?.isEmpty == false ? title : nil) ?? url.host ?? url.absoluteString
        if let first = history.first, first.url == url {
            history[0].title = name
            history[0].date = Date()
            return
        }
        history.insert(BrowserHistoryEntry(title: name, url: url), at: 0)
        if history.count > 1000 { history.removeLast(history.count - 1000) }
    }

    func updateTitle(_ title: String, for url: URL) {
        guard !title.isEmpty, let index = history.prefix(5).firstIndex(where: { $0.url == url }), history[index].title != title else { return }
        history[index].title = title
    }

    func removeHistory(_ ids: Set<UUID>) { history.removeAll { ids.contains($0.id) } }
    func clearHistory() { history = [] }

    // MARK: - Tabs

    var savedTabs: [SavedBrowserTab] {
        get { Self.load("browser.tabs") ?? [] }
        set { save(newValue, "browser.tabs") }
    }

    var savedSelection: Int {
        get { defaults.integer(forKey: "browser.selectedTab") }
        set { defaults.set(newValue, forKey: "browser.selectedTab") }
    }

    // MARK: - Persistence

    private static func load<T: Decodable>(_ key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}
