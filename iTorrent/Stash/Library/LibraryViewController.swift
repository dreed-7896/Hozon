//
//  LibraryViewController.swift
//  Hozon
//
//  The Library's screens in UIKit's navigation: the Library itself (the app's first screen, with
//  its own top instead of a bar) and a folder (with the bar), and what they do with files:
//  playing (picking up where you left off), options, renaming, moving, sharing, deleting,
//  importing and new folders.
//

import LibTorrent
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A screen that draws its own top: the navigation bar hides while it's in front.
@MainActor
protocol HidesNavigationBar: AnyObject {}

// MARK: - Library

final class LibraryViewController: UIViewController, HidesNavigationBar {
    private let store = LibraryStore.shared
    private let model = LibraryModel()
    private let actions = LibraryActions()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Library"
        view.backgroundColor = SColor.bg
        LibraryOperations.shared.connect(actions, to: self, folder: nil)

        let host = UIHostingController(rootView: LibraryScreen(store: store, progress: PlaybackProgress.shared, model: model, actions: actions))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        store.reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        navigationController?.setToolbarHidden(true, animated: animated)
        HozonDockState.shared.refresh()
        // Back from the player, a folder or the browser: pick up what changed.
        if store.isLoaded { store.scheduleReload() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // A pushed screen has the bar.
        if let navigation = navigationController, let top = navigation.topViewController, top !== self {
            navigation.setNavigationBarHidden(false, animated: animated)
        }
    }
}

// MARK: - Folder

final class LibraryFolderViewController: UIViewController {
    private let folderURL: URL
    private let actions = LibraryActions()

    init(folder: URL, name: String) {
        folderURL = folder
        super.init(nibName: nil, bundle: nil)
        title = name
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = SColor.bg
        navigationItem.largeTitleDisplayMode = .never
        LibraryOperations.shared.connect(actions, to: self, folder: folderURL)

        let screen = LibraryFolderScreen(folderURL: folderURL, store: LibraryStore.shared, progress: PlaybackProgress.shared,
                                         sorting: LibrarySortState.shared, actions: actions)
        let host = UIHostingController(rootView: screen)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let videos = UIBarButtonItem(image: Icon.film.image(22), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            let gallery = VideoGalleryViewController(folder: self.folderURL, folderName: self.title)
            self.navigationController?.pushViewController(gallery, animated: true)
        })
        videos.accessibilityLabel = "Videos in this folder"
        let more = UIBarButtonItem(image: Icon.more.image(22), menu: UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.menuElements() ?? [])
            }
        ]))
        more.accessibilityLabel = "Sort and more"
        // The first item sits at the trailing edge.
        navigationItem.rightBarButtonItems = [more, videos]
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        navigationController?.setToolbarHidden(true, animated: animated)
        if LibraryStore.shared.isLoaded { LibraryStore.shared.scheduleReload() }
    }

    private func menuElements() -> [UIMenuElement] {
        let sorting = LibrarySortState.shared
        let sorts = LibrarySort.allCases.map { sort in
            UIAction(title: sort.title, state: sorting.sort == sort ? .on : .off) { _ in
                sorting.sort = sort
            }
        }
        let actions = self.actions
        return [
            UIMenu(title: "Sort by", options: .displayInline, children: sorts),
            UIMenu(options: .displayInline, children: [
                UIAction(title: "New folder", image: UIImage(systemName: "folder.badge.plus")) { _ in actions.newFolder() },
                UIAction(title: "Import here", image: UIImage(systemName: "square.and.arrow.down")) { _ in actions.importFiles() }
            ])
        ]
    }
}

// MARK: - Operations

/// What the library does with files. Shared by its screens; each screen connects its actions
/// with itself as the place to present from.
@MainActor
final class LibraryOperations: NSObject, UIDocumentPickerDelegate, QLPreviewControllerDataSource {
    static let shared = LibraryOperations()

    private var store: LibraryStore { .shared }
    private var progress: PlaybackProgress { .shared }
    private var previewURL: URL?
    private weak var importPresenter: UIViewController?
    private var importFolder: URL?
    /// What the document picker is open for.
    private var pickingFolderToAdd = false

    /// Fills in a screen's actions. `folder` is where new folders and imports go (nil: the Library).
    func connect(_ actions: LibraryActions, to screen: UIViewController, folder: URL?) {
        actions.openFolder = { [weak screen] folder in
            screen?.navigationController?.pushViewController(LibraryFolderViewController(folder: folder.url, name: folder.name), animated: true)
        }
        actions.open = { [weak self, weak screen] item, list in
            guard let self, let screen else { return }
            self.open(item, in: list, from: screen)
        }
        actions.options = { [weak self, weak screen] item in
            guard let self, let screen else { return }
            self.showOptions(for: item, in: screen)
        }
        actions.share = { [weak self, weak screen] url in
            guard let self, let screen else { return }
            self.share([url], in: screen)
        }
        actions.rename = { [weak self, weak screen] url in
            guard let self, let screen else { return }
            self.rename(url, in: screen)
        }
        actions.move = { [weak self, weak screen] url in
            guard let self, let screen else { return }
            self.move(url, in: screen)
        }
        actions.delete = { [weak self, weak screen] url in
            guard let self, let screen else { return }
            self.delete([url], in: screen)
        }
        actions.renameFolder = { [weak self, weak screen] folder in
            guard let self, let screen else { return }
            self.renameFolder(folder, in: screen)
        }
        actions.deleteFolder = { [weak self, weak screen] folder in
            guard let self, let screen else { return }
            self.deleteFolder(folder, in: screen)
        }
        let root = TorrentService.downloadPath
        actions.importFiles = { [weak self, weak screen] in
            guard let self, let screen else { return }
            self.importFiles(into: folder ?? root.appendingPathComponent("Imported", isDirectory: true), in: screen)
        }
        actions.newFolder = { [weak self, weak screen] in
            guard let self, let screen else { return }
            self.newFolder(in: folder ?? root, from: screen)
        }
        actions.addLocation = { [weak self, weak screen] in
            guard let self, let screen else { return }
            self.addLocation(in: screen)
        }
        actions.removeLocation = { [weak self, weak screen] folder in
            guard let self, let screen else { return }
            self.removeLocation(folder, in: screen)
        }
        actions.pasteLink = { [weak screen] in
            screen?.presentAddDownloadSheet {
                // Show it downloading.
                AppRootController.current?.select(.downloads)
            }
        }
        actions.openBrowser = {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            AppRootController.current?.showBrowser()
        }
        actions.openDownloads = {
            AppRootController.current?.select(.downloads)
        }
        actions.openSettings = { [weak screen] in
            screen?.navigationController?.pushViewController(PreferencesViewModel().resolveVC(), animated: true)
        }
    }

    // MARK: Opening

    /// Videos play (picking up where you left off) with the list's other videos as next and
    /// previous; other files open in Quick Look. A torrent's video plays while it downloads.
    func open(_ item: LibraryStore.Item, in list: [LibraryStore.Item], from presenter: UIViewController) {
        if !item.isReady {
            if item.isVideo, !item.isPending, let pair = torrentPair(for: item.url) {
                presentPlayer(VLCPlayerViewModel.Config(url: item.url, torrentPair: pair), in: presenter)
            } else if item.isPending || !managedDownloads(for: item.url).isEmpty {
                AppRootController.current?.showDownloads()
            } else {
                showMessage("Still downloading", "It opens once it has finished downloading.", in: presenter)
            }
            return
        }
        if item.isVideo {
            var playlist = list.filter { $0.isVideo && $0.isReady }.map(\.url)
            if !playlist.contains(item.url) { playlist = store.playlist(for: item) }
            play(item.url, playlist: playlist, in: presenter)
        } else if VLCPlayerViewModel.isMediaFile(item.url) {
            presentPlayer(VLCPlayerViewModel.Config(url: item.url, torrentPair: nil), in: presenter)
        } else if QLPreviewController.canPreview(item.url as NSURL) {
            previewURL = item.url
            let preview = QLPreviewController()
            preview.dataSource = self
            presenter.present(preview, animated: true)
        } else {
            share([item.url], in: presenter)
        }
    }

    /// Plays a video; it picks up where it was left unless `fromStart`.
    func play(_ url: URL, playlist: [URL], fromStart: Bool = false, in presenter: UIViewController) {
        var config = VLCPlayerViewModel.Config(url: url, torrentPair: nil, playlist: playlist)
        config.resume = !fromStart
        presentPlayer(config, in: presenter)
    }

    private func presentPlayer(_ config: VLCPlayerViewModel.Config, in presenter: UIViewController) {
        let model = VLCPlayerViewModel(with: config)
        let navigation = BaseNavigationController()
        navigation.viewControllers = [model.resolveVC()]
        navigation.modalPresentationStyle = .fullScreen
        presenter.present(navigation, animated: true)
    }

    private func torrentPair(for url: URL) -> (handle: TorrentHandle, fileIndex: Int)? {
        let key = LibraryPath.normalized(url)
        for handle in Array(TorrentService.shared.torrents.values) {
            let snapshot = handle.snapshot
            guard let root = snapshot.downloadPath else { continue }
            if let file = snapshot.files.first(where: { LibraryPath.normalized(root.appendingPathComponent($0.path)) == key }) {
                return (handle, Int(file.index))
            }
        }
        return nil
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { previewURL == nil ? 0 : 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        (previewURL ?? TorrentService.downloadPath) as NSURL
    }

    // MARK: Options

    func showOptions(for item: LibraryStore.Item, in presenter: UIViewController) {
        guard item.isReady else { return }
        let height = SheetHeight()
        weak var sheet: UIViewController?
        weak var presenter = presenter
        // Every action closes the sheet first.
        let then: (@escaping (UIViewController) -> Void) -> () -> Void = { action in
            return {
                guard let presenter else { return }
                if let sheet {
                    sheet.dismiss(animated: true) { action(presenter) }
                } else {
                    action(presenter)
                }
            }
        }
        let playlist = store.playlist(for: item)
        let actions = LibraryVideoSheetActions(
            play: then { [weak self] in self?.play(item.url, playlist: playlist, in: $0) },
            playFromStart: then { [weak self] in self?.play(item.url, playlist: playlist, fromStart: true, in: $0) },
            setWatched: { [weak self] watched, duration in
                self?.setWatched(item.url, watched: watched, duration: duration)
                sheet?.dismiss(animated: true)
            },
            rename: then { [weak self] in self?.rename(item.url, in: $0) },
            move: then { [weak self] in self?.move(item.url, in: $0) },
            share: then { [weak self] in self?.share([item.url], in: $0) },
            delete: then { [weak self] in self?.delete([item.url], in: $0) }
        )
        let content = LibraryVideoSheet(video: item, source: sourceDescription(for: item.url), progress: progress,
                                        actions: actions, onHeight: { value in
            guard abs(height.value - value) > 0.5 else { return }
            height.value = value
            guard let controller = sheet?.sheetPresentationController else { return }
            controller.animateChanges { controller.invalidateDetents() }
        })
        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = SColor.s1
        if let controller = host.sheetPresentationController {
            controller.detents = [.custom(identifier: .init("hozon.video")) { context in
                min(height.value, context.maximumDetentValue)
            }]
            controller.prefersGrabberVisible = true
            controller.preferredCornerRadius = 28
        }
        sheet = host
        presenter?.present(host, animated: true)
    }

    /// The fitted height of the options sheet.
    private final class SheetHeight {
        var value: CGFloat = 560
    }

    func setWatched(_ url: URL, watched: Bool, duration: Double? = nil) {
        if watched {
            progress.markWatched(url, duration: duration)
        } else {
            progress.forget(url)
        }
    }

    /// "Torrent · Downloads": how it got here and the folder it's in.
    private func sourceDescription(for url: URL) -> String {
        var parts: [String] = []
        if !owningTorrents(of: [url]).isEmpty {
            parts.append("Torrent")
        } else if !managedDownloads(for: url).isEmpty {
            parts.append("Web download")
        }
        parts.append(folderName(for: url))
        return parts.joined(separator: " · ")
    }

    /// The folder at the top of storage it's in, or its location's name.
    private func folderName(for url: URL) -> String {
        let path = LibraryPath.normalized(url.deletingLastPathComponent())
        let root = LibraryPath.normalized(TorrentService.downloadPath)
        if path == root { return "Hozon" }
        if path.hasPrefix(root + "/") {
            return String(path.dropFirst(root.count + 1)).split(separator: "/").first.map(String.init) ?? "Hozon"
        }
        if let location = store.roots.first(where: { $0.isLocation && (path == $0.id || path.hasPrefix($0.id + "/")) }) {
            return location.name
        }
        return url.deletingLastPathComponent().lastPathComponent
    }

    // MARK: Files

    func share(_ urls: [URL], in presenter: UIViewController) {
        guard !urls.isEmpty else { return }
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = presenter.view
        controller.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
        presenter.present(controller, animated: true)
    }

    func rename(_ url: URL, in presenter: UIViewController) {
        if let reason = blockReason(for: url) {
            showMessage(reason.title, reason.message, in: presenter)
            return
        }
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        askForName(title: "Rename", initial: ext.isEmpty ? url.lastPathComponent : base,
                   message: ext.isEmpty ? nil : "It stays a .\(ext) file.", in: presenter) { [weak self] name in
            guard let self else { return }
            var newName = name
            if !ext.isEmpty, (newName as NSString).pathExtension.lowercased() != ext.lowercased() {
                newName += "." + ext
            }
            guard newName != url.lastPathComponent else { return }
            let destination = url.deletingLastPathComponent().appendingPathComponent(newName)
            guard !FileManager.default.fileExists(atPath: destination.path) else {
                self.showMessage("Name already exists", "Choose another name.", in: presenter)
                return
            }
            do {
                if let download = self.managedDownloads(for: url).first {
                    try FileDownloadService.shared.renameCompletedFile(download.id, to: newName)
                } else {
                    try FileManager.default.moveItem(at: url, to: destination)
                }
                self.progress.move(from: url, to: destination)
                self.store.reload()
            } catch {
                self.showMessage("Couldn't rename", error.localizedDescription, in: presenter)
            }
        }
    }

    /// Moves a file into one of the folders at the top of storage (or a new one).
    func move(_ url: URL, in presenter: UIViewController) {
        if let reason = blockReason(for: url) {
            showMessage(reason.title, reason.message, in: presenter)
            return
        }
        let current = LibraryPath.normalized(url.deletingLastPathComponent())
        let root = TorrentService.downloadPath
        let isDownload = !managedDownloads(for: url).isEmpty
        let sheet = UIAlertController(title: "Move to folder",
                                      message: isDownload ? "Moving a finished download takes it off the Downloads list." : nil,
                                      preferredStyle: .actionSheet)
        for folder in store.roots where !folder.isLocation && folder.id != current {
            sheet.addAction(UIAlertAction(title: folder.name, style: .default) { [weak self] _ in
                self?.perform(move: url, to: folder.url, in: presenter)
            })
        }
        if LibraryPath.normalized(root) != current {
            sheet.addAction(UIAlertAction(title: "Hozon (top level)", style: .default) { [weak self] _ in
                self?.perform(move: url, to: root, in: presenter)
            })
        }
        sheet.addAction(UIAlertAction(title: "New folder…", style: .default) { [weak self] _ in
            self?.newFolder(in: root, from: presenter) { folder in
                self?.perform(move: url, to: folder, in: presenter)
            }
        })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = presenter.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
        presenter.present(sheet, animated: true)
    }

    private func perform(move url: URL, to folder: URL, in presenter: UIViewController) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = uniqueDestination(for: url.lastPathComponent, in: folder)
            let downloads = managedDownloads(for: url)
            try FileManager.default.moveItem(at: url, to: destination)
            // A moved download is a file of yours now: it leaves the Downloads list.
            downloads.forEach { FileDownloadService.shared.remove($0.id, deleteFiles: false) }
            removeEmptyDownloadFolder(url.deletingLastPathComponent())
            progress.move(from: url, to: destination)
            store.reload()
        } catch {
            showMessage("Couldn't move", error.localizedDescription, in: presenter)
        }
    }

    /// Asks, then deletes. A torrent a file came from is removed from Downloads (its other files
    /// stay) so it isn't downloaded again.
    func delete(_ urls: [URL], in presenter: UIViewController) {
        guard !urls.isEmpty else { return }
        if urls.contains(where: { url in managedDownloads(for: url).contains { $0.state != .completed } }) {
            showMessage("Still downloading", "Finish or remove the download before deleting it.", in: presenter)
            return
        }
        let torrents = owningTorrents(of: urls)
        var message = urls.count == 1 ? "It's removed from this \(UIDevice.current.model)." : "\(urls.count) files are removed from this \(UIDevice.current.model)."
        if !torrents.isEmpty {
            message += "\n\nThe torrent it came from is removed from Downloads so it isn't downloaded again. Its other files are kept."
        }
        let title = urls.count == 1 ? "Delete \(urls[0].lastPathComponent)?" : "Delete \(urls.count) files?"
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            self?.performDelete(urls, torrents: torrents, in: presenter)
        })
        presenter.present(alert, animated: true)
    }

    private func performDelete(_ urls: [URL], torrents: [TorrentHashes], in presenter: UIViewController) {
        for hashes in torrents { TorrentService.shared.removeTorrent(by: hashes, deleteFiles: false) }
        var failures: [String] = []
        for url in urls {
            let downloads = managedDownloads(for: url)
            do {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                downloads.forEach { FileDownloadService.shared.remove($0.id, deleteFiles: false) }
                removeEmptyDownloadFolder(url.deletingLastPathComponent())
                progress.forget(url)
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        UINotificationFeedbackGenerator().notificationOccurred(failures.isEmpty ? .success : .error)
        store.reload()
        if !failures.isEmpty {
            var message = failures.prefix(4).joined(separator: "\n\n")
            if failures.count > 4 { message += "\n\nAnd \(failures.count - 4) more." }
            showMessage("Some files couldn't be deleted", message, in: presenter)
        }
    }

    // MARK: Folders

    func renameFolder(_ folder: LibraryStore.Folder, in presenter: UIViewController) {
        if let reason = folderBlockReason(folder.url) {
            showMessage(reason.title, reason.message, in: presenter)
            return
        }
        askForName(title: "Rename folder", initial: folder.name, message: nil, in: presenter) { [weak self] name in
            guard let self, name != folder.name else { return }
            let destination = folder.url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
            guard !FileManager.default.fileExists(atPath: destination.path) else {
                self.showMessage("Name already exists", "Choose another folder name.", in: presenter)
                return
            }
            do {
                try FileManager.default.moveItem(at: folder.url, to: destination)
                self.store.reload()
            } catch {
                self.showMessage("Couldn't rename", error.localizedDescription, in: presenter)
            }
        }
    }

    func deleteFolder(_ folder: LibraryStore.Folder, in presenter: UIViewController) {
        if let reason = folderBlockReason(folder.url) {
            showMessage(reason.title, reason.message, in: presenter)
            return
        }
        let message = folder.fileCount == 0
            ? "The folder is empty."
            : "Everything in it (\(LibraryFormat.folderSummary(folder))) is removed from this \(UIDevice.current.model)."
        let alert = UIAlertController(title: "Delete \(folder.name)?", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self else { return }
            do {
                let downloads = self.managedDownloads(under: folder.url)
                try FileManager.default.removeItem(at: folder.url)
                downloads.forEach { FileDownloadService.shared.remove($0.id, deleteFiles: false) }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                self.store.reload()
            } catch {
                self.showMessage("Couldn't delete", error.localizedDescription, in: presenter)
            }
        })
        presenter.present(alert, animated: true)
    }

    /// Torrents and downloads in progress keep their folders where they are.
    private func folderBlockReason(_ folder: URL) -> (title: String, message: String)? {
        let base = LibraryPath.normalized(folder)
        let hasTorrent = Array(TorrentService.shared.torrents.values).contains { handle in
            let snapshot = handle.snapshot
            guard let root = snapshot.downloadPath else { return false }
            return snapshot.files.contains {
                let path = LibraryPath.normalized(root.appendingPathComponent($0.path))
                return path.hasPrefix(base + "/")
            }
        }
        if hasTorrent {
            return ("Has torrent files", "Remove its torrents from Downloads and keep their files first.")
        }
        if managedDownloads(under: folder).contains(where: { $0.state != .completed }) {
            return ("Still downloading", "Finish or remove the downloads in it first.")
        }
        return nil
    }

    // MARK: Import and new folders

    func importFiles(into folder: URL, in presenter: UIViewController) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        importPresenter = presenter
        importFolder = folder
        pickingFolderToAdd = false
        presenter.present(picker, animated: true)
    }

    // MARK: Folders from the Files app

    /// Picks a folder in the Files app to show in the library, read where it is.
    func addLocation(in presenter: UIViewController) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        picker.delegate = self
        importPresenter = presenter
        pickingFolderToAdd = true
        presenter.present(picker, animated: true)
    }

    private func finishAddingLocation(_ url: URL) {
        let documents = LibraryPath.normalized(TorrentService.downloadPath)
        let path = LibraryPath.normalized(url)
        if path == documents || path.hasPrefix(documents + "/") {
            if let presenter = importPresenter {
                showMessage("Already in the Library", "This folder is part of Hozon's own storage.", in: presenter)
            }
            return
        }
        do {
            try LibraryLocations.shared.add(url)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            store.reload()
        } catch {
            if let presenter = importPresenter {
                showMessage("Couldn't add the folder", error.localizedDescription, in: presenter)
            }
        }
    }

    func removeLocation(_ folder: LibraryStore.Folder, in presenter: UIViewController) {
        guard let id = folder.locationID else { return }
        let alert = UIAlertController(title: "Remove \(folder.name) from the Library?",
                                      message: "The folder and its files stay where they are in the Files app.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Remove", style: .destructive) { [weak self] _ in
            LibraryLocations.shared.remove(id)
            self?.store.reload()
        })
        presenter.present(alert, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if pickingFolderToAdd {
            pickingFolderToAdd = false
            if let url = urls.first { finishAddingLocation(url) }
            return
        }
        let folder = importFolder ?? TorrentService.downloadPath.appendingPathComponent("Imported", isDirectory: true)
        var failures: [String] = []
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            failures.append(error.localizedDescription)
        }
        for source in urls where failures.isEmpty {
            let accessing = source.startAccessingSecurityScopedResource()
            defer { if accessing { source.stopAccessingSecurityScopedResource() } }
            do {
                // A copy (asCopy) is already ours to move; anything else is copied.
                let destination = uniqueDestination(for: source.lastPathComponent, in: folder)
                do {
                    try FileManager.default.moveItem(at: source, to: destination)
                } catch {
                    try FileManager.default.copyItem(at: source, to: destination)
                }
            } catch {
                failures.append("\(source.lastPathComponent): \(error.localizedDescription)")
            }
        }
        store.reload()
        if !failures.isEmpty, let presenter = importPresenter {
            showMessage("Some files couldn't be imported", failures.prefix(4).joined(separator: "\n\n"), in: presenter)
        }
    }

    /// Asks for a name and makes a folder in `parent`.
    func newFolder(in parent: URL, from presenter: UIViewController, then: ((URL) -> Void)? = nil) {
        askForName(title: "New folder", initial: "", message: nil, in: presenter) { [weak self] name in
            guard let self else { return }
            let url = parent.appendingPathComponent(name, isDirectory: true)
            guard !FileManager.default.fileExists(atPath: url.path) else {
                self.showMessage("Name already exists", "Choose another folder name.", in: presenter)
                return
            }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                self.store.reload()
                then?(url)
            } catch {
                self.showMessage("Couldn't make the folder", error.localizedDescription, in: presenter)
            }
        }
    }

    // MARK: Rules

    /// Why a file can't be renamed or moved here, if it can't.
    private func blockReason(for url: URL) -> (title: String, message: String)? {
        if !owningTorrents(of: [url]).isEmpty {
            return ("Part of a torrent", "Remove the torrent from Downloads and keep its files to rename or move them.")
        }
        if managedDownloads(for: url).contains(where: { $0.state != .completed }) {
            return ("Still downloading", "Finish or remove the download first.")
        }
        return nil
    }

    private func owningTorrents(of urls: [URL]) -> [TorrentHashes] {
        let paths = Set(urls.map { LibraryPath.normalized($0) })
        return Array(TorrentService.shared.torrents.values).compactMap { handle -> TorrentHashes? in
            let snapshot = handle.snapshot
            guard let root = snapshot.downloadPath,
                  snapshot.files.contains(where: { paths.contains(LibraryPath.normalized(root.appendingPathComponent($0.path))) })
            else { return nil }
            return snapshot.infoHashes
        }
    }

    private func managedDownloads(for url: URL) -> [FileDownload] {
        let target = LibraryPath.normalized(url)
        return FileDownloadService.shared.downloads.filter {
            FileDownloadService.shared.fileURL($0.id).map { LibraryPath.normalized($0) } == target
        }
    }

    private func managedDownloads(under folder: URL) -> [FileDownload] {
        let base = LibraryPath.normalized(folder)
        return FileDownloadService.shared.downloads.filter {
            guard let url = FileDownloadService.shared.fileURL($0.id) else { return false }
            return LibraryPath.normalized(url).hasPrefix(base + "/")
        }
    }

    /// File downloads live in their own folders; one that's left empty goes.
    private func removeEmptyDownloadFolder(_ folder: URL) {
        guard UUID(uuidString: folder.lastPathComponent) != nil,
              (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    private func uniqueDestination(for name: String, in folder: URL) -> URL {
        var destination = folder.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var number = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = folder.appendingPathComponent(ext.isEmpty ? "\(base) (\(number))" : "\(base) (\(number)).\(ext)")
            number += 1
        }
        return destination
    }

    // MARK: Alerts

    private func askForName(title: String, initial: String, message: String?, in presenter: UIViewController,
                            action: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField {
            $0.text = initial
            $0.autocapitalizationType = .sentences
            $0.autocorrectionType = .no
            $0.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self, weak alert] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty, name != ".", name != "..", !name.hasPrefix("."), !name.contains("/"),
                  !name.contains("\\"), !name.contains("\0") else {
                self?.showMessage("Invalid name", "Enter a name without slashes or a leading dot.", in: presenter)
                return
            }
            action(name)
        })
        presenter.present(alert, animated: true)
    }

    private func showMessage(_ title: String, _ message: String, in presenter: UIViewController) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presenter.present(alert, animated: true)
    }
}
