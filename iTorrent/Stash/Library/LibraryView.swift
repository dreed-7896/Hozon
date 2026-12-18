//
//  LibraryView.swift
//  Hozon
//
//  The Library, where the app opens. Videos: Continue watching, Shows, and every video in a
//  grid (newest first, or by name or size). Folders: storage, Import and New folder, the folders
//  and locations, and recent files by kind. Search covers either. The dock switches to Downloads
//  or opens the browser.
//

import SwiftUI
import UIKit

/// What the Library shows and asks for. The controller fills in the actions.
@MainActor
final class LibraryModel: ObservableObject {
    enum Mode: Hashable {
        case videos, folders
    }

    enum Sort: String, CaseIterable, Identifiable {
        case newest, oldest, name, size

        var id: String { rawValue }

        var title: String {
            switch self {
            case .newest: return "Newest"
            case .oldest: return "Oldest"
            case .name: return "Name"
            case .size: return "Largest"
            }
        }
    }

    @Published var mode: Mode = .videos
    @Published var query = ""
    @Published var isSearching = false
    @Published var sort: Sort {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "library.sort") }
    }
    /// The Folders chip: nil is All.
    @Published var fileKind: LibraryStore.FileKind?
    @Published var showsAllFiles = false
    /// Bumped by the dock's Library button: back to the top.
    @Published var scrollToTopRequest = 0

    var play: (LibraryStore.Video) -> Void = { _ in }
    var showOptions: (LibraryStore.Video) -> Void = { _ in }
    var openShow: (LibraryStore.Show) -> Void = { _ in }
    var openFolder: (LibraryStore.Folder) -> Void = { _ in }
    var openFile: (LibraryStore.File) -> Void = { _ in }
    var shareFile: (URL) -> Void = { _ in }
    var renameFile: (URL) -> Void = { _ in }
    var moveFile: (URL) -> Void = { _ in }
    var deleteFile: (URL) -> Void = { _ in }
    var importFiles: () -> Void = {}
    var newFolder: () -> Void = {}
    var pasteLink: () -> Void = {}
    var openBrowser: () -> Void = {}
    var openDownloads: () -> Void = {}
    var openSettings: () -> Void = {}

    init() {
        sort = Sort(rawValue: UserDefaults.standard.string(forKey: "library.sort") ?? "") ?? .newest
    }

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func sorted(_ videos: [LibraryStore.Video]) -> [LibraryStore.Video] {
        switch sort {
        case .newest: return videos.sorted { $0.added > $1.added }
        case .oldest: return videos.sorted { $0.added < $1.added }
        case .name: return videos.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .size: return videos.sorted { $0.size > $1.size }
        }
    }
}

struct LibraryScreen: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var progress: PlaybackProgress
    @ObservedObject var model: LibraryModel

    private static let topID = "library.top"

    var body: some View {
        GeometryReader { geometry in
            let safeTop = geometry.safeAreaInsets.top
            let safeBottom = geometry.safeAreaInsets.bottom
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        LibraryHeader(store: store, model: model)
                            .id(Self.topID)
                        content
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, Self.dockClearance(safeBottom: safeBottom))
                    .frame(maxWidth: 900)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.immediately)
                .onChange(of: model.scrollToTopRequest) { _ in
                    withAnimation(.easeOut(duration: 0.3)) { reader.scrollTo(Self.topID, anchor: .top) }
                }
            }
            .overlay(alignment: .top) {
                // The status bar stays readable over scrolled content.
                Color.sBg.opacity(0.96)
                    .frame(height: safeTop)
                    .offset(y: -safeTop)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                HozonDock(selected: .library, onLibrary: {
                    model.scrollToTopRequest += 1
                }, onDownloads: {
                    model.openDownloads()
                }, onBrowser: {
                    model.openBrowser()
                })
                .padding(.horizontal, 10)
                // Just above the home indicator, as on Downloads.
                .padding(.bottom, DockMetrics.bottomGap(deviceSafeBottom: safeBottom) - safeBottom)
            }
        }
        .background(Color.sBg.ignoresSafeArea())
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    @ViewBuilder
    private var content: some View {
        if !store.isLoaded {
            ProgressView()
                .tint(Color.sText3)
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
        } else if model.mode == .folders {
            LibraryFoldersContent(store: store, model: model)
        } else if store.videos.isEmpty {
            LibraryFirstRun(model: model, hasFiles: !store.files.isEmpty)
        } else {
            LibraryVideosContent(store: store, progress: progress, model: model)
        }
    }

    /// Room under the last row so it scrolls clear of the dock.
    private static func dockClearance(safeBottom: CGFloat) -> CGFloat {
        max(0, HozonDock.height + DockMetrics.bottomGap(deviceSafeBottom: safeBottom) - safeBottom) + 24
    }
}

// MARK: - Header

private struct LibraryHeader: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var model: LibraryModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if model.isSearching {
                searchBar
            } else {
                titleRow
            }
            modePicker
        }
    }

    private var hasContent: Bool { !store.videos.isEmpty || !store.files.isEmpty }

    /// "42 videos · 86.4 GB" or "214 items · 96.8 GB".
    private var summary: String? {
        guard store.isLoaded, hasContent else { return nil }
        if model.mode == .videos {
            let size = store.videos.reduce(Int64(0)) { $0 + $1.size }
            let count = store.videos.count == 1 ? "1 video" : "\(store.videos.count) videos"
            return "\(count) · \(LibraryFormat.bytes(size))"
        }
        let count = store.videos.count + store.files.count
        let size = store.videos.reduce(Int64(0)) { $0 + $1.size } + store.files.reduce(Int64(0)) { $0 + $1.size }
        return "\(count == 1 ? "1 item" : "\(count) items") · \(LibraryFormat.bytes(size))"
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Library")
                    .font(.sDisplay(34, .heavy))
                    .tracking(-0.7)
                    .foregroundStyle(Color.sText)
                    .accessibilityAddTraits(.isHeader)
                if let summary {
                    Text(summary)
                        .font(.sInter(14))
                        .monospacedDigit()
                        .foregroundStyle(Color.sText3)
                }
            }
            Spacer(minLength: 8)
            if hasContent {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { model.isSearching = true }
                } label: {
                    LibraryCircleIcon(icon: .search)
                }
                .buttonStyle(HozonPressStyle())
                .accessibilityLabel(model.mode == .videos ? "Search videos" : "Search files")
            }
            moreMenu
        }
    }

    private var moreMenu: some View {
        Menu {
            Section("Sort videos") {
                ForEach(LibraryModel.Sort.allCases) { sort in
                    Button {
                        model.sort = sort
                    } label: {
                        if model.sort == sort {
                            Label(sort.title, systemImage: "checkmark")
                        } else {
                            Text(sort.title)
                        }
                    }
                }
            }
            Section {
                Button { model.importFiles() } label: { Label("Import from Files", systemImage: "square.and.arrow.down") }
                Button { model.newFolder() } label: { Label("New folder", systemImage: "folder.badge.plus") }
            }
            Section {
                Button { model.openSettings() } label: { Label("Settings", systemImage: "gearshape") }
            }
        } label: {
            LibraryCircleIcon(icon: .filter)
        }
        .accessibilityLabel("Sort and more")
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Icon.search.view(18)
                    .foregroundStyle(Color.sText3)
                TextField(model.mode == .videos ? "Search videos" : "Search files", text: $model.query)
                    .font(.sInter(16))
                    .foregroundStyle(Color.sText)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !model.query.isEmpty {
                    Button {
                        model.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.sText3)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(Capsule().fill(Color.sS2))
            .overlay(Capsule().strokeBorder(Color.sBorder, lineWidth: 1))

            Button("Cancel") {
                searchFocused = false
                model.query = ""
                withAnimation(.easeOut(duration: 0.2)) { model.isSearching = false }
            }
            .font(.sInter(15, .semibold))
            .foregroundStyle(Color.sText2)
        }
        .padding(.top, 6)
        .task {
            // Focus once the field is on screen.
            try? await Task.sleep(for: .milliseconds(80))
            searchFocused = true
        }
    }

    private var modePicker: some View {
        HStack(spacing: 4) {
            segment("Videos", .videos)
            segment("Folders", .folders)
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.sS1))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.sDivider, lineWidth: 1))
    }

    private func segment(_ title: String, _ mode: LibraryModel.Mode) -> some View {
        let selected = model.mode == mode
        return Button {
            guard !selected else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.easeOut(duration: 0.18)) { model.mode = mode }
        } label: {
            Text(title)
                .font(.sInter(14, .semibold))
                .foregroundStyle(selected ? Color.sText : Color.sText2)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? Color.sS3 : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Videos

private struct ContinueItem: Identifiable {
    let video: LibraryStore.Video
    let entry: PlaybackProgress.Entry
    var id: String { video.id }
}

private struct LibraryVideosContent: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var progress: PlaybackProgress
    @ObservedObject var model: LibraryModel

    var body: some View {
        if model.trimmedQuery.isEmpty {
            VStack(alignment: .leading, spacing: 28) {
                let started = continueItems
                if !started.isEmpty { continueWatching(started) }
                if !store.shows.isEmpty { showsRow }
                allVideos
            }
        } else {
            searchResults(model.trimmedQuery)
        }
    }

    /// Started and not finished, most recent first.
    private var continueItems: [ContinueItem] {
        let items = store.videos.compactMap { video -> ContinueItem? in
            guard progress.resumePosition(for: video.url) != nil, let entry = progress.entry(for: video.url) else { return nil }
            return ContinueItem(video: video, entry: entry)
        }
        return Array(items.sorted { $0.entry.updated > $1.entry.updated }.prefix(12))
    }

    private func continueWatching(_ items: [ContinueItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LibrarySectionHeader(title: "Continue watching")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in
                        ContinueCard(video: item.video, entry: item.entry)
                            .libraryTile(onTap: { model.play(item.video) }, onHold: { model.showOptions(item.video) })
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.horizontal, -20)
        }
    }

    private var showsRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            LibrarySectionHeader(title: "Shows")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(store.shows) { show in
                        ShowCard(show: show, cover: show.upNext(progress), summary: show.summary(progress))
                            .libraryTile(onTap: { model.openShow(show) }, onHold: { model.openShow(show) })
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.horizontal, -20)
        }
    }

    private var allVideos: some View {
        VStack(alignment: .leading, spacing: 14) {
            LibrarySectionHeader(title: model.sort == .newest ? "Recently added" : "All videos") {
                sortMenu
            }
            videoGrid(model.sorted(store.videos))
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(LibraryModel.Sort.allCases) { sort in
                Button {
                    model.sort = sort
                } label: {
                    if model.sort == sort {
                        Label(sort.title, systemImage: "checkmark")
                    } else {
                        Text(sort.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(model.sort.title)
                    .font(.sInter(13, .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(Color.sText2)
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .frame(height: 32)
            .background(Capsule().fill(Color.sS1))
            .overlay(Capsule().strokeBorder(Color.sBorder, lineWidth: 1))
        }
        .accessibilityLabel("Sort videos")
        .accessibilityValue(model.sort.title)
    }

    private func videoGrid(_ videos: [LibraryStore.Video]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)], alignment: .leading, spacing: 20) {
            ForEach(videos) { video in
                VideoTile(video: video, entry: progress.entry(for: video.url))
                    .libraryTile(onTap: { model.play(video) }, onHold: { model.showOptions(video) })
            }
        }
    }

    private func searchResults(_ query: String) -> some View {
        let results = model.sorted(store.videos(matching: query))
        let heading = results.isEmpty
            ? "No videos match “\(query)”"
            : (results.count == 1 ? "1 video" : "\(results.count) videos")
        return VStack(alignment: .leading, spacing: 14) {
            Text(heading)
                .font(.sInter(14, .semibold))
                .foregroundStyle(Color.sText3)
            if !results.isEmpty { videoGrid(results) }
        }
    }
}

// MARK: - Folders

private struct LibraryFoldersContent: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var model: LibraryModel

    private static let collapsedCount = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if model.trimmedQuery.isEmpty {
                LibraryStorageCard(storage: store.storage, onImport: { model.importFiles() }, onNewFolder: { model.newFolder() })
            }
            if totalCount > 0 { kindChips }
            let folders = visibleFolders
            if model.fileKind == nil, !folders.isEmpty { foldersSection(folders) }
            filesSection
        }
    }

    private var totalCount: Int { store.fileCounts.values.reduce(0, +) }

    private var visibleFolders: [LibraryStore.Folder] {
        let query = model.trimmedQuery
        guard !query.isEmpty else { return store.folders }
        return store.folders.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// Videos and other files together, newest first, of the chosen kind.
    private var visibleFiles: [LibraryStore.File] {
        let query = model.trimmedQuery
        var items: [LibraryStore.File] = []
        if model.fileKind == nil || model.fileKind == .video {
            items += store.videos(matching: query).map {
                LibraryStore.File(url: $0.url, kind: .video, size: $0.size, modified: $0.added)
            }
        }
        if model.fileKind != .video {
            items += store.files(matching: query, kind: model.fileKind)
        }
        return items.sorted { $0.modified > $1.modified }
    }

    private var kindChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                LibraryChip(title: "All", count: totalCount, isSelected: model.fileKind == nil) { select(nil) }
                ForEach(LibraryStore.FileKind.allCases.filter { (store.fileCounts[$0] ?? 0) > 0 }, id: \.self) { kind in
                    LibraryChip(title: kind.title, count: store.fileCounts[kind] ?? 0, isSelected: model.fileKind == kind) {
                        select(kind)
                    }
                }
            }
            .padding(.horizontal, 20)
        }
        .padding(.horizontal, -20)
    }

    private func select(_ kind: LibraryStore.FileKind?) {
        guard model.fileKind != kind else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        model.fileKind = kind
        model.showsAllFiles = false
    }

    private func foldersSection(_ folders: [LibraryStore.Folder]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LibrarySectionHeader(title: "Folders")
            LibraryRowGroup(items: folders) { folder in
                Button {
                    model.openFolder(folder)
                } label: {
                    LibraryFolderRow(folder: folder)
                }
                .buttonStyle(LibraryRowStyle())
            }
        }
    }

    private var filesSection: some View {
        let items = visibleFiles
        let collapsible = items.count > Self.collapsedCount && model.trimmedQuery.isEmpty
        let shown = collapsible && !model.showsAllFiles ? Array(items.prefix(Self.collapsedCount)) : items
        let title = model.fileKind?.title ?? (model.trimmedQuery.isEmpty ? "Recent files" : "Files")
        return VStack(alignment: .leading, spacing: 12) {
            LibrarySectionHeader(title: title) {
                if collapsible {
                    Button(model.showsAllFiles ? "Show less" : "See all") {
                        withAnimation(.easeOut(duration: 0.2)) { model.showsAllFiles.toggle() }
                    }
                    .font(.sInter(14, .semibold))
                    .foregroundStyle(Color.sText2)
                }
            }
            if shown.isEmpty {
                Text(model.trimmedQuery.isEmpty ? "Nothing here yet. Import files or save some from the browser." : "No files match “\(model.trimmedQuery)”")
                    .font(.sInter(14))
                    .foregroundStyle(Color.sText3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LibraryRowGroup(items: shown) { file in
                    Button {
                        model.openFile(file)
                    } label: {
                        LibraryFileRow(file: file)
                    }
                    .buttonStyle(LibraryRowStyle())
                    .contextMenu { fileMenu(file) }
                }
            }
        }
    }

    @ViewBuilder
    private func fileMenu(_ file: LibraryStore.File) -> some View {
        Button { model.openFile(file) } label: { Label(file.kind == .video ? "Play" : "Open", systemImage: file.kind == .video ? "play" : "doc") }
        Button { model.shareFile(file.url) } label: { Label("Share", systemImage: "square.and.arrow.up") }
        Button { model.renameFile(file.url) } label: { Label("Rename", systemImage: "pencil") }
        Button { model.moveFile(file.url) } label: { Label("Move to folder", systemImage: "folder") }
        Button(role: .destructive) { model.deleteFile(file.url) } label: { Label("Delete", systemImage: "trash") }
    }
}

/// How much room the library takes on the device, and Import and New folder.
private struct LibraryStorageCard: View {
    let storage: LibraryStore.Storage
    let onImport: () -> Void
    let onNewFolder: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("On this \(UIDevice.current.model)")
                    .font(.sInter(15, .semibold))
                    .foregroundStyle(Color.sText)
                Spacer(minLength: 8)
                if storage.totalBytes > 0 {
                    Text("\(LibraryFormat.bytes(storage.freeBytes)) free")
                        .font(.sMono(12, .semibold))
                        .foregroundStyle(Color.sText2)
                }
            }
            bar
            legend
            HStack(spacing: 8) {
                cardButton("Import", icon: .upload, action: onImport)
                cardButton("New folder", icon: .folderAdd, action: onNewFolder)
            }
            .padding(.top, 4)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.sS1))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.sDivider, lineWidth: 1))
    }

    /// Videos, other files, everything else on the device, then free space.
    private var bar: some View {
        GeometryReader { geometry in
            let total = CGFloat(max(storage.totalBytes, 1))
            let width = geometry.size.width
            let others = max(storage.totalBytes - storage.freeBytes - storage.videoBytes - storage.otherBytes, 0)
            HStack(spacing: 0) {
                Rectangle().fill(Color.sMint)
                    .frame(width: storage.videoBytes > 0 ? max(3, width * CGFloat(storage.videoBytes) / total) : 0)
                Rectangle().fill(Color.sText2)
                    .frame(width: storage.otherBytes > 0 ? max(3, width * CGFloat(storage.otherBytes) / total) : 0)
                Rectangle().fill(Color.sLine2)
                    .frame(width: width * CGFloat(others) / total)
                Spacer(minLength: 0)
            }
        }
        .frame(height: 8)
        .background(Color.sS3)
        .clipShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Storage")
        .accessibilityValue("Videos \(LibraryFormat.bytes(storage.videoBytes)), other files \(LibraryFormat.bytes(storage.otherBytes)), \(LibraryFormat.bytes(storage.freeBytes)) free")
    }

    private var legend: some View {
        HStack(spacing: 16) {
            legendItem("Videos \(LibraryFormat.bytes(storage.videoBytes))", color: Color.sMint)
            legendItem("Other \(LibraryFormat.bytes(storage.otherBytes))", color: Color.sText2)
            if storage.totalBytes > 0 {
                legendItem("Free \(LibraryFormat.bytes(storage.freeBytes))", color: Color.sS3)
            }
        }
        .accessibilityHidden(true)
    }

    private func legendItem(_ text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text)
                .font(.sInter(12))
                .foregroundStyle(Color.sText2)
                .lineLimit(1)
        }
    }

    private func cardButton(_ title: String, icon: Icon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon.view(18)
                Text(title)
                    .font(.sInter(14, .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.sText)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.sS2))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.sBorder, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(HozonPressStyle())
    }
}

// MARK: - First run

/// No videos yet: where they come from.
private struct LibraryFirstRun: View {
    @ObservedObject var model: LibraryModel
    let hasFiles: Bool

    var body: some View {
        VStack(spacing: 24) {
            ZStack {
                Circle()
                    .fill(Color.sMint.opacity(0.12))
                    .frame(width: 132, height: 132)
                Circle()
                    .fill(Color.sMint.opacity(0.2))
                    .frame(width: 96, height: 96)
                Image(systemName: "play.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Color.sOnAccent)
                    .frame(width: 60, height: 60)
                    .background(Circle().fill(Color.sMint))
            }
            .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(hasFiles ? "No videos yet" : "Your videos live here")
                    .font(.sDisplay(26, .heavy))
                    .tracking(-0.5)
                    .foregroundStyle(Color.sText)
                    .multilineTextAlignment(.center)
                Text("Save videos from the browser, add a link, or bring them in from the Files app. They play right here, even offline.")
                    .font(.sInter(15))
                    .foregroundStyle(Color.sText3)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 10) {
                HozonCapsuleButton(title: "Open browser", icon: .globe, prominent: true) { model.openBrowser() }
                HozonCapsuleButton(title: "Paste a link", icon: .link) { model.pasteLink() }
                HozonCapsuleButton(title: "Import from Files", icon: .upload) { model.importFiles() }
            }
            .frame(maxWidth: 340)
        }
        .padding(.horizontal, 8)
        .padding(.top, 36)
        .frame(maxWidth: .infinity)
    }
}
