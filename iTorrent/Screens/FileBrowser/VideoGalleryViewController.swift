import AVFoundation
import Combine
@preconcurrency import LibTorrent
import MvvmFoundation
import UIKit
import UniformTypeIdentifiers

private struct GalleryVideo: Sendable {
    let url: URL
    let size: Int64
    let modified: Date
}

final class VideoGalleryViewController: UICollectionViewController, ToolbarHidingProtocol {
    private var videos: [GalleryVideo] = []
    private var filtered: [GalleryVideo] = []
    private var scopedURLs: [URL] = []
    private var subscriptions = Set<AnyCancellable>()
    private var scanGeneration = UUID()
    private let selectButton = UIBarButtonItem(title: "Select")
    private let deleteAllButton = UIBarButtonItem(title: "Delete all", image: Icon.delete.image(22))
    private let optionsButton = UIBarButtonItem(title: "Options", image: Icon.more.image(22))
    private let selectAllButton = UIBarButtonItem(title: "Select all")
    private let selectionCount = UIBarButtonItem(title: "Select videos")
    private let shareButton = UIBarButtonItem(title: "Share", image: Icon.share.image(22))
    private let deleteButton = UIBarButtonItem(title: "Delete", image: Icon.delete.image(22))
    private var selectedURLs = Set<URL>()
    private var isSelecting = false
    private var isSharing = false
    private var newestFirst = false
    /// The folder whose videos (and its subfolders' videos) are shown; nil shows every folder.
    private let folder: URL?
    var isToolbarItemsHidden: Bool { !isSelecting }

    init(folder: URL? = nil, folderName: String? = nil) {
        self.folder = folder
        // 16pt page margins and 12pt gutters; each card is a 16:9 thumbnail plus two lines of text.
        let layout = UICollectionViewCompositionalLayout { _, environment in
            let width = environment.container.effectiveContentSize.width
            let count = width > 600 ? 3 : 2
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(count)), heightDimension: .fractionalHeight(1)))
            item.contentInsets = .init(top: 6, leading: 6, bottom: 6, trailing: 6)
            let cardWidth = (width - 20) / CGFloat(count) - 12
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(cardWidth * 9 / 16 + 12 + 66)), subitem: item, count: count)
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = .init(top: 8, leading: 10, bottom: 24, trailing: 10)
            return section
        }
        super.init(collectionViewLayout: layout)
        title = folderName.map { "Videos in \($0)" } ?? "Videos"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() } }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.backgroundColor = SColor.bg
        collectionView.register(VideoGalleryCell.self, forCellWithReuseIdentifier: "video")
        definesPresentationContext = true
        navigationItem.largeTitleDisplayMode = .never
        selectButton.primaryAction = UIAction(title: "Select") { [weak self] _ in self?.toggleSelection() }
        deleteAllButton.tintColor = .systemRed
        deleteAllButton.accessibilityLabel = "Delete all videos"
        deleteAllButton.primaryAction = UIAction(title: "Delete all", image: Icon.delete.image(22)) { [weak self] _ in
            guard let self else { return }
            self.confirmDelete(self.videos, all: true)
        }
        selectAllButton.primaryAction = UIAction(title: "Select all") { [weak self] _ in self?.toggleSelectAll() }
        selectionCount.isEnabled = false
        shareButton.primaryAction = UIAction(title: "Share", image: Icon.share.image(22)) { [weak self] _ in self?.shareSelected() }
        deleteButton.tintColor = .systemRed
        deleteButton.primaryAction = UIAction(title: "Delete", image: Icon.delete.image(22)) { [weak self] _ in
            guard let self else { return }
            self.confirmDelete(self.selectedVideos, all: false)
        }
        toolbarItems = [selectAllButton, .flexibleSpace(), selectionCount, .flexibleSpace(), shareButton, deleteButton]
        navigationItem.rightBarButtonItems = [selectButton, deleteAllButton, optionsButton]
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(reloadGallery), for: .valueChanged)
        collectionView.refreshControl = refresh
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.reloadGallery() }.store(in: &subscriptions)
        FileDownloadService.shared.$downloads.map { $0.filter { $0.state == .completed }.map(\.id) }
            .removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reloadGallery() }.store(in: &subscriptions)
        reloadGallery()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden(!isSelecting, animated: false)
    }

    @objc private func reloadGallery() {
        guard !isSharing else { return }
        scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        scopedURLs = []
        var roots: [URL]
        if let folder {
            roots = [folder]
        } else {
            roots = [TorrentService.downloadPath]
            for scope in PreferencesStorage.shared.storageScopes.values where scope.allowed {
                if scope.url.startAccessingSecurityScopedResource() { scopedURLs.append(scope.url) }
                roots.append(scope.url)
            }
        }
        var incomplete = Set<String>()
        for handle in Array(TorrentService.shared.torrents.values) {
            let snapshot = handle.snapshot
            guard let root = snapshot.downloadPath else { continue }
            for file in snapshot.files where file.downloaded < file.size {
                incomplete.insert(root.appendingPathComponent(file.path).standardizedFileURL.path)
            }
        }
        for file in FileDownloadService.shared.downloads where file.state != .completed {
            if let url = FileDownloadService.shared.fileURL(file.id) { incomplete.insert(url.standardizedFileURL.path) }
        }
        let generation = UUID()
        scanGeneration = generation
        let scanRoots = roots
        let excluded = incomplete
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = Self.scan(roots: scanRoots, excluded: excluded)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scanGeneration == generation else { return }
                self.videos = found
                self.selectedURLs.formIntersection(found.map { $0.url.standardizedFileURL })
                self.applyFilter()
                self.collectionView.refreshControl?.endRefreshing()
            }
        }
    }

    nonisolated private static func scan(roots: [URL], excluded: Set<String>) -> [GalleryVideo] {
        var result: [GalleryVideo] = []
        var seen = Set<String>()
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator {
                if url.lastPathComponent == "config" || (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                    enumerator.skipDescendants()
                    continue
                }
                let ext = url.pathExtension.lowercased()
                guard UTType(filenameExtension: ext)?.conforms(to: .movie) == true
                    || ["mp4", "m4v", "mov", "mkv", "avi", "webm", "flv", "wmv", "ts", "mts", "m2ts", "vob", "ogv", "mpeg", "mpg", "3gp"].contains(ext) else { continue }
                let path = url.standardizedFileURL.path
                guard !excluded.contains(path), seen.insert(path).inserted,
                      let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                      info.isRegularFile == true else { continue }
                result.append(GalleryVideo(url: url, size: Int64(info.fileSize ?? 0), modified: info.contentModificationDate ?? .distantPast))
            }
        }
        return result
    }

    private func applyFilter() {
        filtered = videos.sorted {
            if newestFirst, $0.modified != $1.modified { return $0.modified > $1.modified }
            return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
        updateActions()
        collectionView.reloadData()
        if filtered.isEmpty {
            collectionView.backgroundView = StashEmptyView(icon: .film, title: "No videos yet",
                                                           message: folder == nil ? "Finished videos from every download folder appear here."
                                                               : "Finished videos in this folder and its subfolders appear here.")
        } else { collectionView.backgroundView = nil }
    }

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { filtered.count }
    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "video", for: indexPath) as! VideoGalleryCell
        let video = filtered[indexPath.item]
        cell.configure(url: video.url, size: video.size)
        cell.setSelectionMode(isSelecting, selected: selectedURLs.contains(video.url.standardizedFileURL))
        return cell
    }
    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard isSelecting else { play(at: indexPath.item); return }
        let url = filtered[indexPath.item].url.standardizedFileURL
        if !selectedURLs.insert(url).inserted { selectedURLs.remove(url) }
        (collectionView.cellForItem(at: indexPath) as? VideoGalleryCell)?.setSelectionMode(true, selected: selectedURLs.contains(url))
        updateActions()
    }

    private var selectedVideos: [GalleryVideo] {
        videos.filter { selectedURLs.contains($0.url.standardizedFileURL) }
    }

    private func toggleSelection() {
        isSelecting.toggle()
        selectedURLs.removeAll()
        navigationController?.setToolbarHidden(!isSelecting, animated: true)
        applyFilter()
    }

    private func toggleSelectAll() {
        let visible = Set(filtered.map { $0.url.standardizedFileURL })
        if visible.isSubset(of: selectedURLs) { selectedURLs.subtract(visible) }
        else { selectedURLs.formUnion(visible) }
        applyFilter()
    }

    private func updateActions() {
        selectButton.title = isSelecting ? "Done" : "Select"
        selectButton.isEnabled = isSelecting || !videos.isEmpty
        deleteAllButton.isEnabled = !videos.isEmpty
        selectAllButton.isEnabled = !filtered.isEmpty
        let visible = Set(filtered.map { $0.url.standardizedFileURL })
        selectAllButton.title = !visible.isEmpty && visible.isSubset(of: selectedURLs) ? "Deselect all" : "Select all"
        selectionCount.title = selectedURLs.isEmpty ? "Select videos" : "\(selectedURLs.count) selected"
        shareButton.isEnabled = !selectedURLs.isEmpty
        deleteButton.isEnabled = !selectedURLs.isEmpty
        optionsButton.menu = UIMenu(children: [
            UIAction(title: "Play all", image: Icon.play.image(22), attributes: filtered.isEmpty || isSelecting ? .disabled : []) { [weak self] _ in self?.play(at: 0) },
            UIMenu(title: "Sort", image: Icon.sort.image(22), children: [
                UIAction(title: "Name", state: newestFirst ? .off : .on) { [weak self] _ in self?.newestFirst = false; self?.applyFilter() },
                UIAction(title: "Newest first", state: newestFirst ? .on : .off) { [weak self] _ in self?.newestFirst = true; self?.applyFilter() }
            ])
        ])
    }

    private func shareSelected() {
        let urls = selectedVideos.map(\.url)
        guard !urls.isEmpty else { return }
        isSharing = true
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.popoverPresentationController?.barButtonItem = shareButton
        controller.completionWithItemsHandler = { [weak self] _, _, _, _ in
            DispatchQueue.main.async { [weak self] in
                self?.isSharing = false
                self?.reloadGallery()
            }
        }
        present(controller, animated: true)
    }

    private func confirmDelete(_ targets: [GalleryVideo], all: Bool) {
        guard !targets.isEmpty else { return }
        let paths = Set(targets.map { $0.url.standardizedFileURL })
        let hasTorrents = Array(TorrentService.shared.torrents.values).contains { handle in
            let snapshot = handle.snapshot
            guard let root = snapshot.downloadPath else { return false }
            return snapshot.files.contains { paths.contains(root.appendingPathComponent($0.path).standardizedFileURL) }
        }
        var message = all
            ? "Permanently delete all \(targets.count) videos shown here?"
            : "Permanently delete \(targets.count) selected video\(targets.count == 1 ? "" : "s") from your device?"
        if hasTorrents {
            message += "\n\nTorrents containing these videos will be removed from Downloads to prevent them being downloaded again. Any in-progress downloads in those torrents will stop. Other files in those torrents will be kept."
        }
        let alert = UIAlertController(title: all ? "Delete all videos?" : "Delete selected videos?", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: all ? "Delete all" : "Delete", style: .destructive) { [weak self] _ in
            self?.deleteVideos(targets)
        })
        present(alert, animated: true)
    }

    private func deleteVideos(_ targets: [GalleryVideo]) {
        let paths = Set(targets.map { $0.url.standardizedFileURL })
        // Detach owning torrents before deleting individual files. Keeping their
        // other files avoids deleting an entire series for one selected episode.
        let hashes = Array(TorrentService.shared.torrents.values).compactMap { handle in
            let snapshot = handle.snapshot
            guard let root = snapshot.downloadPath,
                  snapshot.files.contains(where: { paths.contains(root.appendingPathComponent($0.path).standardizedFileURL) }) else { return nil as TorrentHashes? }
            return snapshot.infoHashes
        }
        for hash in hashes { TorrentService.shared.removeTorrent(by: hash, deleteFiles: false) }
        var failures: [String] = []
        for video in targets {
            let url = video.url.standardizedFileURL
            let downloads = FileDownloadService.shared.downloads.filter {
                FileDownloadService.shared.fileURL($0.id)?.standardizedFileURL == url
            }
            do {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                downloads.forEach { FileDownloadService.shared.remove($0.id, deleteFiles: false) }
                selectedURLs.remove(url)
                videos.removeAll { $0.url.standardizedFileURL == url }
                let parent = url.deletingLastPathComponent()
                if UUID(uuidString: parent.lastPathComponent) != nil,
                   (try? FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty) == true {
                    try? FileManager.default.removeItem(at: parent)
                }
            } catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        if failures.isEmpty && isSelecting { toggleSelection() }
        else { applyFilter() }
        reloadGallery()
        if !failures.isEmpty {
            var message = failures.prefix(4).joined(separator: "\n\n")
            if failures.count > 4 { message += "\n\nAnd \(failures.count - 4) more." }
            let alert = UIAlertController(title: "Some videos could not be deleted", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

    private func play(at index: Int) {
        guard filtered.indices.contains(index) else { return }
        let model = VLCPlayerViewModel(with: .init(url: filtered[index].url, torrentPair: nil, playlist: filtered.map(\.url)))
        let navigation = BaseNavigationController()
        navigation.viewControllers = [model.resolveVC()]
        navigation.modalPresentationStyle = .fullScreen
        present(navigation, animated: true)
    }
}

/// Darkens the bottom of a thumbnail so the duration pill reads on any frame.
private final class GalleryShadeView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        if let gradient = layer as? CAGradientLayer {
            gradient.colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.withAlphaComponent(0.5).cgColor]
            gradient.locations = [0, 1]
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A label with padding: the duration pill.
private final class GalleryPillLabel: UILabel {
    var insets = UIEdgeInsets(top: 2, left: 7, bottom: 2, right: 7)

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }
}

private final class VideoGalleryCell: UICollectionViewCell {
    private let thumbnail = UIImageView()
    private let placeholder = UIImageView(image: Icon.film.image(28))
    private let shade = GalleryShadeView()
    private let duration = GalleryPillLabel()
    private let name = UILabel()
    private let detail = UILabel()
    private let selectionBadge = UIView()
    private let selectionCheck = UIImageView(image: Icon.tick.image(16))
    private var representedURL: URL?
    private var loadTask: Task<Void, Never>?
    private var durationTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        thumbnail.backgroundColor = SColor.s2
        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = 12
        thumbnail.layer.cornerCurve = .continuous
        thumbnail.layer.borderColor = SColor.mint.cgColor
        placeholder.tintColor = SColor.text3
        placeholder.contentMode = .center
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        thumbnail.addSubview(placeholder)
        shade.isHidden = true
        shade.translatesAutoresizingMaskIntoConstraints = false
        thumbnail.addSubview(shade)
        duration.font = SFont.ui(11, .semibold) ?? .systemFont(ofSize: 11, weight: .semibold)
        duration.textColor = .white
        duration.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        duration.textAlignment = .center
        duration.layer.cornerRadius = 6
        duration.layer.cornerCurve = .continuous
        duration.layer.masksToBounds = true
        duration.isHidden = true
        duration.translatesAutoresizingMaskIntoConstraints = false
        thumbnail.addSubview(duration)

        name.font = SFont.ui(14, .semibold) ?? .systemFont(ofSize: 14, weight: .semibold)
        name.textColor = SColor.text
        name.numberOfLines = 2
        detail.font = SFont.ui(12) ?? .systemFont(ofSize: 12)
        detail.textColor = SColor.text3
        let stack = UIStackView(arrangedSubviews: [thumbnail, name, detail])
        stack.axis = .vertical
        stack.spacing = 3
        stack.setCustomSpacing(8, after: thumbnail)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        selectionBadge.layer.cornerRadius = 13
        selectionBadge.layer.borderColor = UIColor.white.cgColor
        selectionBadge.isHidden = true
        selectionBadge.translatesAutoresizingMaskIntoConstraints = false
        selectionCheck.contentMode = .center
        selectionCheck.translatesAutoresizingMaskIntoConstraints = false
        selectionBadge.addSubview(selectionCheck)
        contentView.addSubview(selectionBadge)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
            thumbnail.heightAnchor.constraint(equalTo: thumbnail.widthAnchor, multiplier: 9 / 16),
            placeholder.centerXAnchor.constraint(equalTo: thumbnail.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: thumbnail.centerYAnchor),
            shade.leadingAnchor.constraint(equalTo: thumbnail.leadingAnchor),
            shade.trailingAnchor.constraint(equalTo: thumbnail.trailingAnchor),
            shade.bottomAnchor.constraint(equalTo: thumbnail.bottomAnchor),
            shade.heightAnchor.constraint(equalTo: thumbnail.heightAnchor, multiplier: 0.45),
            duration.trailingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: -7),
            duration.bottomAnchor.constraint(equalTo: thumbnail.bottomAnchor, constant: -7),
            duration.heightAnchor.constraint(equalToConstant: 20),
            selectionBadge.topAnchor.constraint(equalTo: thumbnail.topAnchor, constant: 8),
            selectionBadge.trailingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: -8),
            selectionBadge.widthAnchor.constraint(equalToConstant: 26),
            selectionBadge.heightAnchor.constraint(equalToConstant: 26),
            selectionCheck.centerXAnchor.constraint(equalTo: selectionBadge.centerXAnchor),
            selectionCheck.centerYAnchor.constraint(equalTo: selectionBadge.centerYAnchor)
        ])
        thumbnail.setContentHuggingPriority(.defaultLow, for: .vertical)
        name.setContentCompressionResistancePriority(.required, for: .vertical)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// A light press: the card sinks a little, like Photos.
    override var isHighlighted: Bool {
        didSet {
            let pressed = isHighlighted
            UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.contentView.transform = pressed ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        durationTask?.cancel()
        durationTask = nil
        representedURL = nil
        thumbnail.image = nil
        placeholder.isHidden = false
        duration.isHidden = true
        shade.isHidden = true
        contentView.transform = .identity
        setSelectionMode(false, selected: false)
    }

    func setSelectionMode(_ enabled: Bool, selected: Bool) {
        selectionBadge.isHidden = !enabled
        selectionBadge.backgroundColor = selected ? SColor.mint : UIColor.black.withAlphaComponent(0.25)
        selectionBadge.layer.borderWidth = selected ? 0 : 2
        selectionCheck.isHidden = !selected
        selectionCheck.tintColor = SColor.onAccent
        thumbnail.layer.borderWidth = selected ? 3 : 0
        thumbnail.layer.borderColor = SColor.mint.cgColor
        accessibilityTraits = selected ? [.button, .selected] : [.button]
        accessibilityHint = enabled ? "Double tap to \(selected ? "deselect" : "select") video" : "Double tap to play video"
    }

    func configure(url: URL, size: Int64) {
        loadTask?.cancel()
        durationTask?.cancel()
        representedURL = url
        name.text = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.uppercased()
        let bytes = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        detail.text = ext.isEmpty ? bytes : "\(ext) · \(bytes)"
        isAccessibilityElement = true
        accessibilityLabel = url.lastPathComponent
        let side = CGSize(width: 320, height: 180)
        if let cached = ThumbnailProvider.shared.cached(for: url, size: side) {
            thumbnail.image = cached
            placeholder.isHidden = true
        } else {
            let scale = traitCollection.displayScale
            loadTask = Task { [weak self] in
                let image = await ThumbnailProvider.shared.thumbnail(for: url, size: side, scale: scale)
                guard !Task.isCancelled, let self, self.representedURL == url, let image else { return }
                self.placeholder.isHidden = true
                UIView.transition(with: self.thumbnail, duration: 0.2, options: .transitionCrossDissolve) {
                    self.thumbnail.image = image
                }
            }
        }
        durationTask = Task { [weak self] in
            guard let seconds = await ThumbnailProvider.shared.duration(of: url), seconds.isFinite, seconds > 0 else { return }
            guard !Task.isCancelled, let self, self.representedURL == url else { return }
            let total = Int(seconds.rounded())
            self.duration.text = total >= 3600
                ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
                : String(format: "%d:%02d", total / 60, total % 60)
            self.duration.isHidden = false
            self.shade.isHidden = false
            self.accessibilityValue = self.duration.text
        }
    }
}
