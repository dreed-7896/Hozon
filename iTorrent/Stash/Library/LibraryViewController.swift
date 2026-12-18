//
//  LibraryViewController.swift
//  Hozon
//
//  The Library's screens in UIKit's navigation: the Library itself (the app's first screen) and
//  a show's page, both with their own tops instead of a bar, and what they do with files:
//  playing, options, renaming, moving, sharing, deleting, importing and new folders.
//

import LibTorrent
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A screen that draws its own top: the navigation bar hides while it's in front.
@MainActor
protocol HidesNavigationBar: AnyObject {}

extension HidesNavigationBar where Self: UIViewController {
    /// No bar on top, and no toolbar a pushed screen (Files) left behind.
    func hideNavigationBar(animated: Bool) {
        navigationController?.setNavigationBarHidden(true, animated: animated)
        navigationController?.setToolbarHidden(true, animated: animated)
    }

    /// Brings the bar back for a pushed screen that has one.
    func restoreNavigationBarIfNeeded(animated: Bool) {
        guard let navigation = navigationController, let top = navigation.topViewController,
              top !== self, !(top is HidesNavigationBar) else { return }
        navigation.setNavigationBarHidden(false, animated: animated)
    }
}

// MARK: - Library

final class LibraryViewController: UIViewController, HidesNavigationBar {
    private let store = LibraryStore.shared
    private let progress = PlaybackProgress.shared
    private let operations = LibraryOperations.shared
    private let model = LibraryModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Library"
        view.backgroundColor = SColor.bg
        connectModel()

        let host = UIHostingController(rootView: LibraryScreen(store: store, progress: progress, model: model))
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
        hideNavigationBar(animated: animated)
        HozonDockState.shared.refresh()
        // Back from the player, a folder or the browser: pick up what changed.
        if store.isLoaded { store.scheduleReload() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        restoreNavigationBarIfNeeded(animated: animated)
    }

    private func connectModel() {
        let operations = self.operations
        model.play = { [weak self] video in
            guard let self else { return }
            operations.play(video, in: self)
        }
        model.showOptions = { [weak self] video in
            guard let self else { return }
            operations.showOptions(for: video, in: self)
        }
        model.openShow = { [weak self] show in
            self?.navigationController?.pushViewController(LibraryShowViewController(showID: show.id), animated: true)
        }
        model.openFolder = { [weak self] folder in
            self?.open(folder)
        }
        model.openFile = { [weak self] file in
            guard let self else { return }
            operations.open(file, in: self)
        }
        model.shareFile = { [weak self] url in
            guard let self else { return }
            operations.share([url], in: self)
        }
        model.renameFile = { [weak self] url in
            guard let self else { return }
            operations.rename(url, in: self)
        }
        model.moveFile = { [weak self] url in
            guard let self else { return }
            operations.move(url, in: self)
        }
        model.deleteFile = { [weak self] url in
            guard let self else { return }
            operations.delete([url], in: self)
        }
        model.importFiles = { [weak self] in
            guard let self else { return }
            operations.importFiles(in: self)
        }
        model.newFolder = { [weak self] in
            guard let self else { return }
            operations.newFolder(in: self)
        }
        model.pasteLink = { [weak self] in
            self?.presentAddDownloadSheet {
                // Show it downloading.
                AppRootController.current?.select(.downloads)
            }
        }
        model.openBrowser = {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            AppRootController.current?.showBrowser()
        }
        model.openDownloads = {
            AppRootController.current?.select(.downloads)
        }
        model.openSettings = { [weak self] in
            self?.navigationController?.pushViewController(PreferencesViewModel().resolveVC(), animated: true)
        }
    }

    private func open(_ folder: LibraryStore.Folder) {
        let browser = folder.isLocation
            ? FileBrowserViewController(rootDirectory: folder.url, directory: folder.url, title: folder.name)
            : FileBrowserViewController(rootDirectory: TorrentService.downloadPath, directory: folder.url)
        navigationController?.pushViewController(browser, animated: true)
    }
}

// MARK: - Show

final class LibraryShowViewController: UIViewController, HidesNavigationBar {
    private let showID: String

    init(showID: String) {
        self.showID = showID
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = SColor.bg
        title = LibraryStore.shared.shows.first { $0.id == showID }?.title
        // The round back button stands in for the bar's; the edge swipe still goes back.
        navigationItem.hidesBackButton = true

        let operations = LibraryOperations.shared
        let actions = LibraryShowActions(back: { [weak self] in
            self?.navigationController?.popViewController(animated: true)
        }, play: { [weak self] video in
            guard let self else { return }
            operations.play(video, in: self)
        }, options: { [weak self] video in
            guard let self else { return }
            operations.showOptions(for: video, in: self)
        }, markAll: { show, watched in
            operations.setWatched(show.episodes.map(\.url), watched: watched)
        }, deleteAll: { [weak self] show in
            guard let self else { return }
            operations.delete(show.episodes.map(\.url), in: self, title: "Delete all of \(show.title)?")
        })
        let screen = LibraryShowScreen(showID: showID, store: LibraryStore.shared, progress: PlaybackProgress.shared, actions: actions)
        let host = UIHostingController(rootView: screen)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hideNavigationBar(animated: animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        restoreNavigationBarIfNeeded(animated: animated)
    }
}

// MARK: - Operations

/// What the library does with videos and files. Shared by its screens; each call names the
/// screen to present from.
@MainActor
final class LibraryOperations: NSObject, UIDocumentPickerDelegate, QLPreviewControllerDataSource {
    static let shared = LibraryOperations()

    private var store: LibraryStore { .shared }
    private var progress: PlaybackProgress { .shared }
    private var previewURL: URL?
    private weak var importPresenter: UIViewController?

    // MARK: Playing

    /// Plays a video with the rest of its show (or folder) as next and previous. It picks up
    /// where it was left unless `fromStart`.
    func play(_ video: LibraryStore.Video, fromStart: Bool = false, in presenter: UIViewController) {
        var config = VLCPlayerViewModel.Config(url: video.url, torrentPair: nil, playlist: store.playlist(for: video))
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

    /// Opens a file: videos and audio play, others open in Quick Look (or the share sheet).
    func open(_ file: LibraryStore.File, in presenter: UIViewController) {
        if let video = store.videos.first(where: { $0.url == file.url }) {
            play(video, in: presenter)
        } else if VLCPlayerViewModel.isMediaFile(file.url) {
            presentPlayer(.init(url: file.url, torrentPair: nil), in: presenter)
        } else if QLPreviewController.canPreview(file.url as NSURL) {
            previewURL = file.url
            let preview = QLPreviewController()
            preview.dataSource = self
            presenter.present(preview, animated: true)
        } else {
            share([file.url], in: presenter)
        }
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { previewURL == nil ? 0 : 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        (previewURL ?? TorrentService.downloadPath) as NSURL
    }

    // MARK: Options

    func showOptions(for video: LibraryStore.Video, in presenter: UIViewController) {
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
        let actions = LibraryVideoSheetActions(
            play: then { [weak self] in self?.play(video, in: $0) },
            playFromStart: then { [weak self] in self?.play(video, fromStart: true, in: $0) },
            setWatched: { [weak self] watched, duration in
                self?.setWatched([video.url], watched: watched, duration: duration)
                sheet?.dismiss(animated: true)
            },
            rename: then { [weak self] in self?.rename(video.url, in: $0) },
            move: then { [weak self] in self?.move(video.url, in: $0) },
            share: then { [weak self] in self?.share([video.url], in: $0) },
            delete: then { [weak self] in self?.delete([video.url], in: $0, title: "Delete this video?") }
        )
        let content = LibraryVideoSheet(video: video, source: sourceDescription(for: video.url), progress: progress,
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

    func setWatched(_ urls: [URL], watched: Bool, duration: Double? = nil) {
        for url in urls {
            if watched {
                progress.markWatched(url, duration: urls.count == 1 ? duration : nil)
            } else {
                progress.forget(url)
            }
        }
    }

    /// "Torrent · Downloads": how it got here and the folder it's in.
    func sourceDescription(for url: URL) -> String {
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
        let path = url.deletingLastPathComponent().standardizedFileURL.path
        let root = TorrentService.downloadPath.standardizedFileURL.path
        if path == root { return "Hozon" }
        if path.hasPrefix(root + "/") {
            return String(path.dropFirst(root.count + 1)).split(separator: "/").first.map(String.init) ?? "Hozon"
        }
        if let location = store.folders.first(where: {
            let base = $0.url.standardizedFileURL.path
            return $0.isLocation && (path == base || path.hasPrefix(base + "/"))
        }) {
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
        let current = url.deletingLastPathComponent().standardizedFileURL
        let root = TorrentService.downloadPath
        let isDownload = !managedDownloads(for: url).isEmpty
        let sheet = UIAlertController(title: "Move to folder",
                                      message: isDownload ? "Moving a finished download takes it off the Downloads list." : nil,
                                      preferredStyle: .actionSheet)
        for folder in store.folders where !folder.isLocation && folder.url.standardizedFileURL != current {
            sheet.addAction(UIAlertAction(title: folder.name, style: .default) { [weak self] _ in
                self?.perform(move: url, to: folder.url, in: presenter)
            })
        }
        if root.standardizedFileURL != current {
            sheet.addAction(UIAlertAction(title: "Hozon (top level)", style: .default) { [weak self] _ in
                self?.perform(move: url, to: root, in: presenter)
            })
        }
        sheet.addAction(UIAlertAction(title: "New folder…", style: .default) { [weak self] _ in
            self?.newFolder(in: presenter) { folder in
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

    /// Asks, then deletes. A torrent a video came from is removed from Downloads (its other files
    /// stay) so it isn't downloaded again.
    func delete(_ urls: [URL], in presenter: UIViewController, title: String? = nil) {
        guard !urls.isEmpty else { return }
        if urls.contains(where: { url in managedDownloads(for: url).contains { $0.state != .completed } }) {
            showMessage("Still downloading", "Finish or remove the download before deleting it.", in: presenter)
            return
        }
        let torrents = owningTorrents(of: urls)
        var message = urls.count == 1 ? "It's removed from this \(UIDevice.current.model)." : "\(urls.count) files are removed from this \(UIDevice.current.model)."
        if !torrents.isEmpty {
            message += "\n\nThe torrent \(urls.count == 1 ? "it" : "they") came from is removed from Downloads so it isn't downloaded again. Its other files are kept."
        }
        let defaultTitle = urls.count == 1 ? "Delete \(urls[0].lastPathComponent)?" : "Delete \(urls.count) files?"
        let alert = UIAlertController(title: title ?? defaultTitle, message: message, preferredStyle: .alert)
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

    func importFiles(in presenter: UIViewController) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        importPresenter = presenter
        presenter.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let folder = TorrentService.downloadPath.appendingPathComponent("Imported", isDirectory: true)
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

    /// Asks for a name and makes a folder at the top of storage.
    func newFolder(in presenter: UIViewController, then: ((URL) -> Void)? = nil) {
        askForName(title: "New folder", initial: "", message: nil, in: presenter) { [weak self] name in
            guard let self else { return }
            let url = TorrentService.downloadPath.appendingPathComponent(name, isDirectory: true)
            guard !FileManager.default.fileExists(atPath: url.path) else {
                self.showMessage("Name already exists", "Choose another folder name.", in: presenter)
                return
            }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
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
        let paths = Set(urls.map { $0.standardizedFileURL })
        return Array(TorrentService.shared.torrents.values).compactMap { handle -> TorrentHashes? in
            let snapshot = handle.snapshot
            guard let root = snapshot.downloadPath,
                  snapshot.files.contains(where: { paths.contains(root.appendingPathComponent($0.path).standardizedFileURL) })
            else { return nil }
            return snapshot.infoHashes
        }
    }

    private func managedDownloads(for url: URL) -> [FileDownload] {
        let target = url.standardizedFileURL
        return FileDownloadService.shared.downloads.filter {
            FileDownloadService.shared.fileURL($0.id)?.standardizedFileURL == target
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
