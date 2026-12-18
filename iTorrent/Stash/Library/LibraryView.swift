//
//  LibraryView.swift
//  Hozon
//
//  The Library, where the app opens: your folders (Downloads first, then your own, then the
//  storage locations you added) as cards, and any files at the top of storage. Search finds
//  files anywhere. The dock switches to Downloads or opens the browser.
//

import SwiftUI
import UIKit

/// What the library's screens ask for. Each screen's controller fills these in.
@MainActor
final class LibraryActions {
    var openFolder: (LibraryStore.Folder) -> Void = { _ in }
    /// Opens a file; the list it's in gives the player its next and previous.
    var open: (LibraryStore.Item, [LibraryStore.Item]) -> Void = { _, _ in }
    var options: (LibraryStore.Item) -> Void = { _ in }
    var share: (URL) -> Void = { _ in }
    var rename: (URL) -> Void = { _ in }
    var move: (URL) -> Void = { _ in }
    var delete: (URL) -> Void = { _ in }
    var renameFolder: (LibraryStore.Folder) -> Void = { _ in }
    var deleteFolder: (LibraryStore.Folder) -> Void = { _ in }
    var importFiles: () -> Void = {}
    var newFolder: () -> Void = {}
    /// Adds a folder from the Files app, read where it is.
    var addLocation: () -> Void = {}
    var removeLocation: (LibraryStore.Folder) -> Void = { _ in }
    var pasteLink: () -> Void = {}
    var openBrowser: () -> Void = {}
    var openDownloads: () -> Void = {}
    var openSettings: () -> Void = {}
}

/// How files in a folder are ordered.
enum LibrarySort: String, CaseIterable, Identifiable {
    case name, newest, size

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: return "Name"
        case .newest: return "Newest"
        case .size: return "Largest"
        }
    }

    func apply(_ items: [LibraryStore.Item]) -> [LibraryStore.Item] {
        switch self {
        case .name: return items.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        case .newest: return items.sorted { $0.added > $1.added }
        case .size: return items.sorted { $0.size > $1.size }
        }
    }
}

@MainActor
final class LibrarySortState: ObservableObject {
    static let shared = LibrarySortState()

    @Published var sort: LibrarySort {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "library.folderSort") }
    }

    private init() {
        sort = LibrarySort(rawValue: UserDefaults.standard.string(forKey: "library.folderSort") ?? "") ?? .name
    }
}

/// The Library's own state: search, and the dock's back-to-top.
@MainActor
final class LibraryModel: ObservableObject {
    @Published var query = ""
    @Published var isSearching = false
    @Published var scrollToTopRequest = 0

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct LibraryScreen: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var progress: PlaybackProgress
    @ObservedObject var model: LibraryModel
    let actions: LibraryActions

    private static let topID = "library.top"

    var body: some View {
        GeometryReader { geometry in
            let safeTop = geometry.safeAreaInsets.top
            let safeBottom = geometry.safeAreaInsets.bottom
            let next = continueItem
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        LibraryHeader(store: store, model: model, actions: actions)
                            .id(Self.topID)
                        content
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, Self.dockClearance(safeBottom: safeBottom) + (next == nil ? 0 : 72))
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
            .overlay(alignment: .bottomTrailing) {
                if !model.isSearching, let next {
                    LibraryContinueButton(title: next.item.title, fraction: next.entry.fraction) {
                        actions.open(next.item, [])
                    }
                    .padding(.trailing, 18)
                    .padding(.bottom, DockMetrics.bottomGap(deviceSafeBottom: safeBottom) - safeBottom + HozonDock.height + 14)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: next?.item.id)
            .overlay(alignment: .bottom) {
                HozonDock(selected: .library, onLibrary: {
                    model.scrollToTopRequest += 1
                }, onDownloads: {
                    actions.openDownloads()
                }, onBrowser: {
                    actions.openBrowser()
                })
                .padding(.horizontal, 10)
                // Just above the home indicator, as on Downloads.
                .padding(.bottom, DockMetrics.bottomGap(deviceSafeBottom: safeBottom) - safeBottom)
            }
        }
        .background(Color.sBg.ignoresSafeArea())
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    /// The video you were last watching and haven't finished.
    private var continueItem: (item: LibraryStore.Item, entry: PlaybackProgress.Entry)? {
        guard progress.entries.values.contains(where: { !$0.watched && $0.position >= 5 }) else { return nil }
        var best: (item: LibraryStore.Item, entry: PlaybackProgress.Entry)?
        for item in store.allItems where item.isVideo && item.isReady {
            guard progress.resumePosition(for: item.url) != nil, let entry = progress.entry(for: item.url) else { continue }
            if best.map({ entry.updated > $0.entry.updated }) ?? true { best = (item, entry) }
        }
        return best
    }

    /// Nothing saved yet, and no folders of your own.
    private var isFirstRun: Bool {
        store.allItems.isEmpty && !store.roots.contains { !$0.isDownloads }
    }

    @ViewBuilder
    private var content: some View {
        if !store.isLoaded {
            ProgressView()
                .tint(Color.sText3)
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
        } else if model.isSearching, !model.trimmedQuery.isEmpty {
            searchResults(model.trimmedQuery)
        } else if isFirstRun {
            LibraryFirstRun(actions: actions)
        } else {
            LibraryFolderGrid(folders: store.roots, progress: progress, actions: actions, showsAddCard: true)
            if !store.rootItems.isEmpty {
                LibrarySectionHeader(title: "Files")
                    .padding(.top, 4)
                LibraryItemList(items: LibrarySort.name.apply(store.rootItems), progress: progress, actions: actions)
            }
        }
    }

    private func searchResults(_ query: String) -> some View {
        let results = store.items(matching: query)
        let heading = results.isEmpty
            ? "Nothing matches “\(query)”"
            : (results.count == 1 ? "1 file" : "\(results.count) files")
        return VStack(alignment: .leading, spacing: 10) {
            Text(heading)
                .font(.sInter(14, .semibold))
                .foregroundStyle(Color.sText3)
            if !results.isEmpty {
                LibraryItemList(items: results, progress: progress, actions: actions)
            }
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
    let actions: LibraryActions
    @FocusState private var searchFocused: Bool

    var body: some View {
        if model.isSearching {
            searchBar
        } else {
            titleRow
        }
    }

    /// "4 folders · 86.4 GB".
    private var summary: String? {
        guard store.isLoaded, !store.roots.isEmpty else { return nil }
        let size = store.roots.reduce(Int64(0)) { $0 + $1.size } + store.rootItems.reduce(Int64(0)) { $0 + $1.size }
        let count = store.roots.count == 1 ? "1 folder" : "\(store.roots.count) folders"
        return size > 0 ? "\(count) · \(LibraryFormat.bytes(size))" : count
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
            if !store.allItems.isEmpty {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { model.isSearching = true }
                } label: {
                    LibraryCircleIcon(icon: .search)
                }
                .buttonStyle(HozonPressStyle())
                .accessibilityLabel("Search files")
            }
            Menu {
                Button { actions.newFolder() } label: { Label("New folder", systemImage: "folder.badge.plus") }
                Button { actions.addLocation() } label: { Label("Add a folder from Files", systemImage: "externaldrive.badge.plus") }
                Button { actions.importFiles() } label: { Label("Import from Files", systemImage: "square.and.arrow.down") }
                Divider()
                Button { actions.openSettings() } label: { Label("Settings", systemImage: "gearshape") }
            } label: {
                LibraryCircleIcon(icon: .more)
            }
            .accessibilityLabel("More")
        }
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Icon.search.view(18)
                    .foregroundStyle(Color.sText3)
                TextField("Search files", text: $model.query)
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
}

// MARK: - Folders and files

/// Folder cards, two or more to a row.
struct LibraryFolderGrid: View {
    let folders: [LibraryStore.Folder]
    @ObservedObject var progress: PlaybackProgress
    let actions: LibraryActions
    /// A last card that adds a folder from the Files app.
    var showsAddCard = false

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14, alignment: .top)], alignment: .leading, spacing: 20) {
            ForEach(folders) { folder in
                Button {
                    actions.openFolder(folder)
                } label: {
                    LibraryFolderCard(folder: folder, watched: folder.videos.filter { progress.isWatched($0) }.count)
                }
                .buttonStyle(HozonPressStyle())
                .contextMenu { folderMenu(folder) }
            }
            if showsAddCard {
                Button {
                    actions.addLocation()
                } label: {
                    LibraryAddFolderCard()
                }
                .buttonStyle(HozonPressStyle())
            }
        }
    }

    @ViewBuilder
    private func folderMenu(_ folder: LibraryStore.Folder) -> some View {
        Button { actions.openFolder(folder) } label: { Label("Open", systemImage: "folder") }
        if folder.locationID != nil {
            Button(role: .destructive) { actions.removeLocation(folder) } label: { Label("Remove from Library", systemImage: "minus.circle") }
        }
        if !folder.isLocation, !folder.isDownloads {
            Button { actions.renameFolder(folder) } label: { Label("Rename", systemImage: "pencil") }
            Button(role: .destructive) { actions.deleteFolder(folder) } label: { Label("Delete", systemImage: "trash") }
        }
    }
}

/// Files, one to a row, with where you are in each video and how far each download is. While
/// something here is downloading, its progress updates every second.
struct LibraryItemList: View {
    let items: [LibraryStore.Item]
    @ObservedObject var progress: PlaybackProgress
    let actions: LibraryActions

    @State private var statuses: [String: LibraryDownloadStatus] = [:]

    private var downloadingKeys: Set<String> { Set(items.filter { !$0.isReady }.map(\.id)) }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(items) { item in
                row(item)
            }
        }
        .task(id: downloadingKeys) {
            let keys = downloadingKeys
            guard !keys.isEmpty else {
                statuses = [:]
                return
            }
            while !Task.isCancelled {
                let current = LibraryDownloadStatus.current(for: keys)
                if current != statuses { statuses = current }
                // Finished: scan again so it plays.
                if current.values.contains(where: { $0.progress >= 1 }) { LibraryStore.shared.scheduleReload() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @ViewBuilder
    private func row(_ item: LibraryStore.Item) -> some View {
        let content = LibraryItemRow(item: item, entry: item.isVideo ? progress.entry(for: item.url) : nil, status: statuses[item.id])
        if !item.isReady {
            Button {
                actions.open(item, items)
            } label: {
                content
            }
            .buttonStyle(LibraryRowStyle())
        } else if item.isVideo {
            HStack(spacing: 0) {
                content
                    .libraryTile(onTap: { actions.open(item, items) }, onHold: { actions.options(item) })
                Button {
                    actions.options(item)
                } label: {
                    LibraryMoreLabel()
                }
                .buttonStyle(LibraryRowStyle())
                .accessibilityLabel("Options for \(item.title)")
            }
        } else {
            HStack(spacing: 0) {
                Button {
                    actions.open(item, items)
                } label: {
                    content
                }
                .buttonStyle(LibraryRowStyle())
                .contextMenu { fileMenu(item) }
                Menu {
                    fileMenu(item)
                } label: {
                    LibraryMoreLabel()
                }
                .accessibilityLabel("Options for \(item.title)")
            }
        }
    }

    @ViewBuilder
    private func fileMenu(_ item: LibraryStore.Item) -> some View {
        Button { actions.open(item, items) } label: { Label("Open", systemImage: "doc") }
        Button { actions.share(item.url) } label: { Label("Share", systemImage: "square.and.arrow.up") }
        Button { actions.rename(item.url) } label: { Label("Rename", systemImage: "pencil") }
        Button { actions.move(item.url) } label: { Label("Move to folder", systemImage: "folder") }
        Button(role: .destructive) { actions.delete(item.url) } label: { Label("Delete", systemImage: "trash") }
    }
}

// MARK: - First run

/// Nothing saved yet: where videos come from.
private struct LibraryFirstRun: View {
    let actions: LibraryActions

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
                Text("Your videos live here")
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
                HozonCapsuleButton(title: "Open browser", icon: .globe, prominent: true) { actions.openBrowser() }
                HozonCapsuleButton(title: "Paste a link", icon: .link) { actions.pasteLink() }
                HozonCapsuleButton(title: "Import from Files", icon: .upload) { actions.importFiles() }
                HozonCapsuleButton(title: "Add a folder from Files", icon: .drive) { actions.addLocation() }
            }
            .frame(maxWidth: 340)
        }
        .padding(.horizontal, 8)
        .padding(.top, 36)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Continue watching

/// Floats above the dock: plays what you were last watching, from where you left it.
private struct LibraryContinueButton: View {
    let title: String
    let fraction: Double
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color.sMint)
                Circle()
                    .inset(by: 4)
                    .stroke(Color.sOnAccent.opacity(0.22), lineWidth: 2.5)
                Circle()
                    .inset(by: 4)
                    .trim(from: 0, to: CGFloat(min(max(fraction, 0.02), 1)))
                    .stroke(Color.sOnAccent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "play.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color.sOnAccent)
                    .offset(x: 2)
            }
            .frame(width: 58, height: 58)
            .shadow(color: Color(uiColor: SColor.shadow), radius: 14, y: 6)
            .contentShape(Circle())
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityLabel("Continue watching")
        .accessibilityValue(title)
    }
}

/// The last folder card: adds a folder from the Files app.
private struct LibraryAddFolderCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.sLine2, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay {
                    Image(systemName: "plus")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Color.sText2)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text("Add a folder")
                    .font(.sInter(15, .semibold))
                    .foregroundStyle(Color.sText)
                Text("From the Files app")
                    .font(.sInter(13))
                    .foregroundStyle(Color.sText3)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Add a folder from the Files app")
        .accessibilityAddTraits(.isButton)
    }
}
