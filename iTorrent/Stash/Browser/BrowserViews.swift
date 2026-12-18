//
//  BrowserViews.swift
//  Hozon
//
//  SwiftUI screens of the browser: the start page, the tab switcher, the list of videos
//  found on a page, and bookmarks & history. Rounded, dark-first, Hugeicons throughout.
//

import SwiftUI

// MARK: - Shared pieces

/// Slight press feedback: fades and shrinks a touch.
struct HozonPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A round icon button on a soft surface (close, share, clear…).
struct HozonCircleButton: View {
    let icon: Icon
    var label: String
    var size: CGFloat = 38
    var tint: Color = .sText
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            icon.view(size * 0.48)
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.sS2))
                .overlay(Circle().strokeBorder(Color.sBorder, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityLabel(label)
    }
}

/// A capsule button: accent-filled when prominent, soft surface otherwise.
struct HozonCapsuleButton: View {
    let title: String
    var icon: Icon?
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let icon { icon.view(18) }
                Text(title).font(.sInter(15, .semibold)).lineLimit(1)
            }
            .foregroundStyle(prominent ? Color.sOnAccent : Color.sText)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(Capsule().fill(prominent ? Color.sMint : Color.sS2))
            .overlay(Capsule().strokeBorder((prominent ? Color.clear : Color.sBorder), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(HozonPressStyle())
    }
}

/// Soft colored light behind a screen.
private struct GlowBackground: View {
    var muted = false

    var body: some View {
        ZStack {
            Color.sBg
            Circle()
                .fill(Brand.violet.opacity(muted ? 0.16 : 0.30))
                .frame(width: 420, height: 420)
                .blur(radius: 110)
                .offset(x: 150, y: -40)
            Circle()
                .fill(Brand.mint.opacity(muted ? 0.10 : 0.22))
                .frame(width: 380, height: 380)
                .blur(radius: 110)
                .offset(x: -170, y: -260)
            Circle()
                .fill(Brand.ember.opacity(muted ? 0.08 : 0.16))
                .frame(width: 360, height: 360)
                .blur(radius: 120)
                .offset(x: -120, y: 300)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Start page

struct StartPageView: View {
    var isPrivate: Bool
    var onOpen: (URL) -> Void
    var onAdd: () -> Void

    @ObservedObject private var store = BrowserStore.shared
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 4)

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                // The logo and the square site tiles sit in the middle of the screen.
                VStack(spacing: 34) {
                    logo
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(store.favorites) { favorite in
                            Button { onOpen(favorite.url) } label: {
                                VStack(spacing: 7) {
                                    PageThumbnail(title: favorite.title, url: favorite.url, iconURL: favorite.iconURL,
                                                  aspectRatio: 1, cornerRadius: 18, iconScale: 0.5)
                                        .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                                    Text(favorite.title)
                                        .font(.sInter(12, .medium))
                                        .foregroundStyle(Color.sText2)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(HozonPressStyle())
                            .contextMenu {
                                Button(role: .destructive) {
                                    store.favorites.removeAll { $0.id == favorite.id }
                                } label: { Label("Remove from start page", image: Icon.delete.assetName) }
                            }
                        }
                        Button(action: onAdd) {
                            VStack(spacing: 7) {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(Color.sText3.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay(Icon.add.view(24).foregroundStyle(Color.sText2))
                                Text("Add").font(.sInter(12, .medium)).foregroundStyle(Color.sText3)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(HozonPressStyle())
                        .accessibilityLabel("Add to start page")
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.vertical, 24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        .background(GlowBackground(muted: isPrivate))
    }

    private var logo: some View {
        VStack(spacing: 6) {
            if isPrivate {
                Icon.incognito.view(34)
                    .foregroundStyle(Color.sText2)
                    .padding(.bottom, 4)
            }
            Text(isPrivate ? "Private" : "Hozon")
                .font(.sDisplay(52, .heavy))
                .tracking(-1.6)
                .foregroundStyle(LinearGradient(colors: isPrivate ? [Color.sText, Color.sText2] : [Brand.mint, Brand.teal],
                                                startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: (isPrivate ? Color.clear : Brand.mint).opacity(0.25), radius: 18)
            if isPrivate {
                Text("History and cookies from this tab are forgotten")
                    .font(.sInter(13, .medium))
                    .foregroundStyle(Color.sText3)
            }
        }
    }
}

// MARK: - Tabs

struct TabsView: View {
    @ObservedObject var session: BrowserSession
    var onDone: () -> Void

    private let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tabs").font(.sDisplay(30, .heavy)).tracking(-0.8).foregroundStyle(Color.sText)
                    Text(session.tabs.count == 1 ? "1 open tab" : "\(session.tabs.count) open tabs")
                        .font(.sInter(13, .medium)).foregroundStyle(Color.sText3)
                }
                Spacer()
                Button {
                    session.closeAll()
                    onDone()
                } label: {
                    Text("Close all")
                        .font(.sInter(14, .semibold))
                        .foregroundStyle(Color.sCoral)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Capsule().fill(Color.sCoral.opacity(0.12)))
                }
                .buttonStyle(HozonPressStyle())
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ScrollView {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(session.tabs) { tab in
                        TabCard(tab: tab, selected: tab.id == session.selectedID,
                                onSelect: {
                                    session.select(tab.id)
                                    onDone()
                                },
                                onClose: { close(tab) })
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 20)
            }

            HStack(spacing: 10) {
                HozonCapsuleButton(title: "Private", icon: .incognito) {
                    session.newTab(isPrivate: true)
                    onDone()
                }
                HozonCapsuleButton(title: "New tab", icon: .add, prominent: true) {
                    session.newTab()
                    onDone()
                }
                HozonCapsuleButton(title: "Done", action: onDone)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .background(Color.sS1.ignoresSafeArea(edges: .bottom))
            .overlay(Rectangle().fill(Color.sDivider).frame(height: 1), alignment: .top)
        }
        .background(Color.sBg.ignoresSafeArea())
    }

    /// Closing the last tab leaves a fresh start page and returns to it.
    private func close(_ tab: BrowserTab) {
        if session.tabs.count <= 1 {
            session.closeAll()
            onDone()
        } else {
            withAnimation(.easeOut(duration: 0.2)) { session.close(tab.id) }
        }
    }
}

private struct TabCard: View {
    @ObservedObject var tab: BrowserTab
    var selected: Bool
    var onSelect: () -> Void
    var onClose: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    if tab.isPrivate {
                        Icon.incognito.view(15).foregroundStyle(Color.sText2)
                    } else if let url = tab.url, !tab.isHome {
                        SiteIcon(title: title, url: url, iconURL: tab.iconURL, size: 16, cornerRadius: 4)
                    } else {
                        Icon.grid.view(15).foregroundStyle(Color.sText3)
                    }
                    Text(title).font(.sInter(12, .semibold)).foregroundStyle(Color.sText).lineLimit(1)
                    Spacer(minLength: 34)
                }
                .padding(.leading, 11)
                .frame(height: 34)
                .background(selected ? Color.sS3 : Color.sS2)

                // The preview has a fixed shape; a tall page snapshot shows its top and is cut off below.
                Color.sS1
                    .aspectRatio(1.1, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .top) {
                        if let snapshot = tab.snapshot, !tab.isHome {
                            Image(uiImage: snapshot).resizable().scaledToFill()
                        } else {
                            VStack(spacing: 8) {
                                (tab.url == nil || tab.isHome ? Icon.sparkles : Icon.globe).view(26)
                                    .foregroundStyle(Color.sText3)
                                Text(tab.isHome || tab.url == nil ? "Start page" : tab.url?.host ?? "Start page")
                                    .font(.sInter(12, .medium)).foregroundStyle(Color.sText3).lineLimit(1)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .clipped()
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(selected ? Color.sMint : Color.sBorder, lineWidth: selected ? 2.5 : 1)
            )
            .shadow(color: .black.opacity(0.25), radius: 10, y: 5)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(HozonPressStyle())
        // Overlaid after the card's button so it always receives its own taps.
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Icon.stop.view(12)
                    .foregroundStyle(Color.sText)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.sBg.opacity(0.65)))
                    .frame(width: 44, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close tab")
        }
    }

    private var title: String {
        if tab.isHome || (tab.url == nil && tab.title.isEmpty) { return tab.isPrivate ? "Private tab" : "New tab" }
        if !tab.title.isEmpty { return tab.title }
        return tab.url?.host ?? "New tab"
    }
}

// MARK: - Videos on the page

struct MediaSheetView: View {
    @ObservedObject var tab: BrowserTab
    var onDownload: (DetectedMedia) -> Void
    var onClose: () -> Void

    private var sorted: [DetectedMedia] {
        tab.media.sorted { lhs, rhs in
            if lhs.canDownload != rhs.canDownload { return lhs.canDownload }
            let left = lhs.height ?? Int(lhs.quality?.dropLast() ?? "") ?? 0
            let right = rhs.height ?? Int(rhs.quality?.dropLast() ?? "") ?? 0
            if left != right { return left > right }
            return lhs.detectedAt < rhs.detectedAt
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 12) {
                Icon.video.view(22)
                    .foregroundStyle(Color.sOnAccent)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.sMint))
                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.media.count == 1 ? "1 video found" : "\(tab.media.count) videos found")
                        .font(.sDisplay(22, .heavy))
                        .tracking(-0.4)
                        .foregroundStyle(Color.sText)
                    Text(tab.url?.host ?? "This page")
                        .font(.sInter(13, .medium))
                        .foregroundStyle(Color.sText3)
                        .lineLimit(1)
                }
                Spacer()
                HozonCircleButton(icon: .stop, label: "Close", action: onClose)
            }

            if tab.media.isEmpty {
                VStack(spacing: 12) {
                    Icon.video.view(34).foregroundStyle(Color.sText3)
                    Text("No videos yet").font(.sInter(16, .semibold)).foregroundStyle(Color.sText)
                    Text("Start playing the video, then tap the download button again.")
                        .font(.sInter(14)).foregroundStyle(Color.sText3).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(sorted) { media in
                            MediaRow(media: media) { onDownload(media) }
                        }
                    }
                }
                Text("Streams (HLS) are saved as one video file. DASH streams and protected (DRM) videos can't be saved.")
                    .font(.sInter(12)).foregroundStyle(Color.sText3)
            }
        }
        .padding(20)
        .background(Color.sBg.ignoresSafeArea())
    }
}

private struct MediaRow: View {
    let media: DetectedMedia
    let onDownload: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            (media.kind == .file ? Icon.video : Icon.globe).view(20)
                .foregroundStyle(media.canDownload ? Color.sMint : Color.sText3)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.sS2))
            VStack(alignment: .leading, spacing: 3) {
                Text(media.displayName).font(.sInter(15, .semibold)).foregroundStyle(Color.sText).lineLimit(1)
                Text(media.details).font(.sInter(12)).foregroundStyle(Color.sText3).lineLimit(2)
            }
            Spacer(minLength: 6)
            if media.canDownload {
                Button(action: onDownload) {
                    HStack(spacing: 6) {
                        Icon.saveVideo.view(16)
                        Text("Save").font(.sInter(14, .semibold))
                    }
                    .foregroundStyle(Color.sOnAccent)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(Capsule().fill(Color.sMint))
                }
                .buttonStyle(HozonPressStyle())
            } else {
                Text("Not supported")
                    .font(.sInter(11, .semibold))
                    .foregroundStyle(Color.sText3)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Capsule().fill(Color.sS2))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.sS1))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.sBorder, lineWidth: 1))
        .contextMenu {
            Button { UIPasteboard.general.url = media.url } label: { Label("Copy video link", systemImage: "doc.on.doc") }
        }
    }
}

// MARK: - Bookmarks & history

struct LibraryView: View {
    var onOpen: (URL) -> Void
    var onOpenInNewTab: (URL) -> Void
    var onClose: () -> Void

    @ObservedObject private var store = BrowserStore.shared
    @State private var section: Int
    @State private var folderID: UUID?
    @State private var confirmClear = false
    @State private var prompt: LibraryPrompt?
    @State private var promptText = ""

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 3)

    init(initialSection: Int = 0, onOpen: @escaping (URL) -> Void, onOpenInNewTab: @escaping (URL) -> Void,
         onClose: @escaping () -> Void) {
        self.onOpen = onOpen
        self.onOpenInNewTab = onOpenInNewTab
        self.onClose = onClose
        _section = State(initialValue: initialSection)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Picker("", selection: $section) {
                Text("Bookmarks").tag(0)
                Text("History").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)

            if section == 0 {
                bookmarksGrid
            } else if store.history.isEmpty {
                emptyState(.history, "No history", "Pages you visit appear here.")
            } else {
                historyList
            }
        }
        .background(Color.sBg.ignoresSafeArea())
        .alert("Clear history?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) { store.clearHistory() }
        }
        .alert(prompt?.title ?? "", isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
            TextField(prompt?.placeholder ?? "", text: $promptText)
            Button("Cancel", role: .cancel) { prompt = nil }
            Button(prompt?.action ?? "Save") { commitPrompt() }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            if section == 0, let folder = store.folder(folderID) {
                HozonCircleButton(icon: .back, label: "Back") {
                    withAnimation(.easeOut(duration: 0.2)) { folderID = folder.parentID }
                }
                Text(folder.name)
                    .font(.sDisplay(26, .heavy)).tracking(-0.6).foregroundStyle(Color.sText).lineLimit(1)
            } else {
                Text(section == 0 ? "Bookmarks" : "History")
                    .font(.sDisplay(30, .heavy)).tracking(-0.8).foregroundStyle(Color.sText)
            }
            Spacer()
            if section == 0 {
                HozonCircleButton(icon: .folderAdd, label: "New folder") {
                    promptText = ""
                    prompt = .newFolder
                }
            } else if !store.history.isEmpty {
                HozonCircleButton(icon: .delete, label: "Clear history", tint: .sCoral) { confirmClear = true }
            }
            HozonCircleButton(icon: .stop, label: "Close", action: onClose)
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
    }

    // MARK: Bookmarks

    @ViewBuilder
    private var bookmarksGrid: some View {
        let folders = store.folders(in: folderID)
        let marks = store.bookmarks(in: folderID)
        if folders.isEmpty, marks.isEmpty {
            if folderID == nil {
                emptyState(.bookmark, "No bookmarks yet", "Open the menu on any page and choose Add to bookmarks.")
            } else {
                emptyState(.folder, "Empty folder", "Move bookmarks here from their menu.")
            }
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(folders) { folder in folderTile(folder) }
                    ForEach(marks) { bookmark in bookmarkTile(bookmark) }
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
        }
    }

    private func folderTile(_ folder: BookmarkFolder) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { folderID = folder.id }
        } label: {
            VStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.sS2)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(folderPreview(folder))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.sBorder, lineWidth: 1))
                VStack(spacing: 1) {
                    Text(folder.name).font(.sInter(13, .semibold)).foregroundStyle(Color.sText).lineLimit(1)
                    Text(countText(store.itemCount(in: folder.id))).font(.sInter(11)).foregroundStyle(Color.sText3)
                }
            }
        }
        .buttonStyle(HozonPressStyle())
        .contextMenu {
            Button {
                promptText = folder.name
                prompt = .renameFolder(folder.id)
            } label: { Label("Rename", image: Icon.edit.assetName) }
            moveMenu(excluding: folder.id) { store.moveFolder(folder.id, to: $0) }
            Button(role: .destructive) { store.deleteFolder(folder.id) } label: {
                Label("Delete folder", image: Icon.delete.assetName)
            }
        }
    }

    /// Up to four of the folder's sites, else a folder glyph.
    @ViewBuilder
    private func folderPreview(_ folder: BookmarkFolder) -> some View {
        let marks = Array(store.bookmarks(in: folder.id).prefix(4))
        if marks.isEmpty {
            Icon.folder.view(34).foregroundStyle(Color.sMint)
        } else {
            GeometryReader { proxy in
                let side = max(1, (proxy.size.width - 30) / 2)
                LazyVGrid(columns: [GridItem(.fixed(side), spacing: 8), GridItem(.fixed(side), spacing: 8)], spacing: 8) {
                    ForEach(marks) { mark in
                        SiteIcon(title: mark.title, url: mark.url, iconURL: mark.iconURL, size: side, cornerRadius: side * 0.26)
                    }
                }
                .padding(11)
            }
        }
    }

    private func bookmarkTile(_ bookmark: BrowserBookmark) -> some View {
        Button { onOpen(bookmark.url) } label: {
            VStack(spacing: 7) {
                PageThumbnail(title: bookmark.title, url: bookmark.url, iconURL: bookmark.iconURL,
                              aspectRatio: 1, cornerRadius: 18, iconScale: 0.45)
                VStack(spacing: 1) {
                    Text(bookmark.title).font(.sInter(13, .semibold)).foregroundStyle(Color.sText).lineLimit(1)
                    Text(Self.host(bookmark.url)).font(.sInter(11)).foregroundStyle(Color.sText3).lineLimit(1)
                }
            }
        }
        .buttonStyle(HozonPressStyle())
        .contextMenu {
            Button { onOpenInNewTab(bookmark.url) } label: { Label("Open in new tab", image: Icon.addSquare.assetName) }
            Button {
                promptText = bookmark.title
                prompt = .renameBookmark(bookmark.id)
            } label: { Label("Rename", image: Icon.edit.assetName) }
            moveMenu(excluding: nil) { store.moveBookmark(bookmark.id, to: $0) }
            Button { UIPasteboard.general.url = bookmark.url } label: { Label("Copy link", image: Icon.copy.assetName) }
            Button(role: .destructive) { store.bookmarks.removeAll { $0.id == bookmark.id } } label: {
                Label("Delete", image: Icon.delete.assetName)
            }
        }
    }

    /// "Move to" with the top level and every folder (except `excluded` and what's inside it).
    private func moveMenu(excluding excluded: UUID?, move: @escaping (UUID?) -> Void) -> some View {
        Menu {
            Button { move(nil) } label: { Label("Bookmarks", image: Icon.bookmark.assetName) }
            ForEach(store.bookmarkFolders.filter { folder in
                guard let excluded else { return true }
                return !isInside(folder.id, excluded)
            }.sorted { store.path(of: $0.id).localizedStandardCompare(store.path(of: $1.id)) == .orderedAscending }) { folder in
                Button { move(folder.id) } label: { Label(store.path(of: folder.id), image: Icon.folder.assetName) }
            }
        } label: { Label("Move to…", image: Icon.folderOpen.assetName) }
    }

    /// True when `id` is `ancestor` or sits somewhere inside it.
    private func isInside(_ id: UUID, _ ancestor: UUID) -> Bool {
        var cursor: UUID? = id
        while let current = cursor {
            if current == ancestor { return true }
            cursor = store.folder(current)?.parentID
        }
        return false
    }

    private func countText(_ count: Int) -> String { count == 1 ? "1 item" : "\(count) items" }

    private static func host(_ url: URL) -> String {
        var host = url.host ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    private func commitPrompt() {
        let text = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { prompt = nil }
        guard !text.isEmpty, let prompt else { return }
        switch prompt {
        case .newFolder: store.addFolder(named: text, in: folderID)
        case .renameFolder(let id): store.renameFolder(id, to: text)
        case .renameBookmark(let id): store.renameBookmark(id, to: text)
        }
    }

    // MARK: History

    private var historyList: some View {
        List {
            ForEach(store.history) { entry in
                historyRow(entry)
            }
            .onDelete { offsets in store.removeHistory(Set(offsets.map { store.history[$0].id })) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func emptyState(_ icon: Icon, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 12) {
            icon.view(28)
                .foregroundStyle(Color.sText2)
                .frame(width: 64, height: 64)
                .background(Circle().fill(Color.sS2))
            Text(title).font(.sInter(17, .semibold)).foregroundStyle(Color.sText)
            Text(detail).font(.sInter(14)).foregroundStyle(Color.sText3).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
    }

    private func historyRow(_ entry: BrowserHistoryEntry) -> some View {
        Button { onOpen(entry.url) } label: {
            HStack(spacing: 12) {
                SiteIcon(title: entry.title, url: entry.url, size: 34, cornerRadius: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(.sInter(15, .medium)).foregroundStyle(Color.sText).lineLimit(1)
                    Text(entry.url.host ?? entry.url.absoluteString).font(.sInter(12)).foregroundStyle(Color.sText3).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(entry.date, style: .time).font(.sInter(12)).foregroundStyle(Color.sText3)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(HozonPressStyle())
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(Color.sDivider)
        .contextMenu {
            Button { onOpenInNewTab(entry.url) } label: { Label("Open in new tab", image: Icon.addSquare.assetName) }
            Button { UIPasteboard.general.url = entry.url } label: { Label("Copy link", image: Icon.copy.assetName) }
        }
    }
}

private enum LibraryPrompt: Equatable {
    case newFolder
    case renameFolder(UUID)
    case renameBookmark(UUID)

    var title: String {
        switch self {
        case .newFolder: return "New folder"
        case .renameFolder: return "Rename folder"
        case .renameBookmark: return "Rename bookmark"
        }
    }

    var placeholder: String {
        switch self {
        case .renameBookmark: return "Title"
        default: return "Folder name"
        }
    }

    var action: String { self == .newFolder ? "Create" : "Save" }
}
