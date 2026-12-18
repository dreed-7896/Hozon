//
//  LibraryFolderView.swift
//  Hozon
//
//  A folder in the library: what it holds (counted all the way down), its folders as cards,
//  then its files, each with where you are in it or how far it has downloaded. Sorting, new
//  folders, importing and the folder's videos are in the bar above.
//

import SwiftUI
import UIKit

struct LibraryFolderScreen: View {
    let folderURL: URL
    @ObservedObject var store: LibraryStore
    @ObservedObject var progress: PlaybackProgress
    @ObservedObject var sorting: LibrarySortState
    let actions: LibraryActions

    var body: some View {
        let contents = store.contents(of: folderURL) ?? LibraryStore.Contents()
        let items = sorting.sort.apply(contents.items)
        let folders = contents.folders
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let folder = store.folder(at: folderURL) {
                    summary(folder)
                }
                if !folders.isEmpty {
                    if !items.isEmpty { LibrarySectionHeader(title: "Folders") }
                    LibraryFolderGrid(folders: folders, progress: progress, actions: actions)
                }
                if !items.isEmpty {
                    if !folders.isEmpty {
                        LibrarySectionHeader(title: "Files")
                            .padding(.top, 4)
                    }
                    LibraryItemList(items: items, progress: progress, actions: actions)
                }
                if store.isLoaded, folders.isEmpty, items.isEmpty {
                    empty
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .background(Color.sBg.ignoresSafeArea())
    }

    /// "12 videos · 38.2 GB · 3 watched · 2 downloading".
    private func summary(_ folder: LibraryStore.Folder) -> some View {
        var parts = [LibraryFormat.folderSummary(folder)]
        let watched = folder.videos.filter { progress.isWatched($0) }.count
        if watched > 0 { parts.append("\(watched) watched") }
        if folder.downloading > 0 { parts.append("\(folder.downloading) downloading") }
        return Text(parts.joined(separator: " · "))
            .font(.sInter(14))
            .foregroundStyle(Color.sText3)
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Icon.folderOpen.view(30)
                .foregroundStyle(Color.sText3)
                .frame(width: 64, height: 64)
                .background(Circle().fill(Color.sS2))
            Text("This folder is empty")
                .font(.sDisplay(19, .bold))
                .foregroundStyle(Color.sText)
            Text("Import files from the Files app, or move videos here from their options.")
                .font(.sInter(14))
                .foregroundStyle(Color.sText3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HozonCapsuleButton(title: "Import files", icon: .upload) { actions.importFiles() }
                .frame(maxWidth: 240)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }
}
