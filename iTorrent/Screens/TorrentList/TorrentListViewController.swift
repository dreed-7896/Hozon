//
//  TorrentListViewController.swift
//  Hozon
//
//  Downloads, the app's home screen: what's running now and filter chips above the list of
//  downloads, and a floating dock at the bottom with Files, the Browser and New download.
//  Select (Edit) swaps the dock for a toolbar with batch actions.
//
//  Created by Daniil Vinogradov on 29/10/2023.
//

import Combine
import CombineCocoa
import LibTorrent
import MvvmFoundation
import SwiftUI
import UIKit

/// The element kind of the header above the downloads list.
private let downloadsHeaderKind = "hozon.downloads.header"

class TorrentListViewController<VM: TorrentListViewModel>: BaseViewController<VM> {
    @IBOutlet private var collectionView: MvvmCollectionView!

    private let sortButton = UIBarButtonItem(title: %"list.sort", image: Icon.sort.image(22))
    private lazy var settingsButton: UIBarButtonItem = {
        let item = UIBarButtonItem(image: Icon.settings.image(22), primaryAction: UIAction { [weak self] _ in
            self?.viewModel.preferencesAction()
        })
        item.accessibilityLabel = %"preferences"
        return item
    }()

    private let playButton = UIBarButtonItem()
    private let pauseButton = UIBarButtonItem()
    private let rehashButton = UIBarButtonItem()
    private let deleteButton = UIBarButtonItem()

    private let homeState = DownloadsHomeState()
    private var cancellables = Set<AnyCancellable>()

    private lazy var dockBottom: NSLayoutConstraint = self.dockHost.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
    private lazy var dockHost: UIHostingController<DownloadsDockView> = {
        let dock = DownloadsDockView(state: self.homeState, onFiles: { [weak self] in
            self?.openFiles()
        }, onBrowser: { [weak self] in
            self?.openBrowser()
        }, onNew: { [weak self] in
            self?.newDownload()
        })
        let host = UIHostingController(rootView: dock)
        // The dock is placed from the window's inset (updateDockBottom). Left to itself, the hosting
        // view pads its content by any safe area it overlaps and grows taller, leaving a gap below.
        if #available(iOS 16.4, *) { host.safeAreaRegions = [] }
        return host
    }()

    private lazy var emptyHost: UIHostingController<DownloadsEmptyView> = {
        let empty = DownloadsEmptyView(onPaste: { [weak self] in
            self?.newDownload()
        }, onBrowse: { [weak self] in
            self?.openBrowser()
        })
        return UIHostingController(rootView: empty)
    }()

    private var editingToolbarItems: [UIBarButtonItem] {
        [playButton, fixedSpacing, pauseButton, fixedSpacing, rehashButton, .flexibleSpace(), deleteButton].compactMap { $0 }
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = viewModel.title
        navigationItem.largeTitleDisplayMode = .always
        collectionView.allowsMultipleSelectionDuringEditing = true
        if #available(iOS 27.0, visionOS 27, *) {
            collectionView.topEdgeEffect.style = .photos
        }

        setupBarItems()
        installHeader()
        setupDock()
        setupEmptyState()
        setupContextMenu()
        binding()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // A large "Downloads" title, like Apple's own apps. Every screen pushed from here opts out (.never).
        navigationController?.navigationBar.prefersLargeTitles = true
        smoothlyDeselectRows(in: collectionView)
        updateBrowserSummary()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateDockBottom()
        updateContentInsets()
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        editButtonItem.title = editing ? "Done" : "Select"
        collectionView.isEditing = editing
        toolbarItems = editing ? editingToolbarItems : []
        navigationController?.setToolbarHidden(!editing, animated: animated)
        setDockHidden(editing, animated: animated)
    }

    override func viewLayoutMarginsDidChange() {
        super.viewLayoutMarginsDidChange()
        // Rows sit inside the safe area and inset their content by the margin beyond it.
        let inset = max(16, view.layoutMargins.left - view.safeAreaInsets.left)
        if homeState.horizontalInset != inset { homeState.horizontalInset = inset }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateDockBottom()
        updateContentInsets()

        if #available(iOS 26, *),
           let splitViewController
        {
            if !splitViewController.isCollapsed {
                view.backgroundColor = .clear
            } else {
                view.backgroundColor = .systemBackground
            }
        }
    }
}

// MARK: - Setup

private extension TorrentListViewController {
    func setupBarItems() {
        editButtonItem.title = "Select"
        navigationItem.leftBarButtonItem = editButtonItem
        sortButton.accessibilityLabel = %"list.sort"
        // The first item sits at the trailing edge.
        navigationItem.rightBarButtonItems = [settingsButton, sortButton]

        playButton.primaryAction = .init(title: %"details.start", image: Icon.play.image(22), handler: { [unowned self] _ in
            viewModel.resumeAllSelected(at: collectionView.indexPathsForSelectedItems ?? [])
        })
        pauseButton.primaryAction = .init(title: %"details.pause", image: Icon.pause.image(22), handler: { [unowned self] _ in
            viewModel.pauseAllSelected(at: collectionView.indexPathsForSelectedItems ?? [])
        })
        rehashButton.primaryAction = .init(title: %"details.rehash", image: Icon.refresh.image(22), handler: { [unowned self] _ in
            viewModel.rehashAllSelected(at: collectionView.indexPathsForSelectedItems ?? [])
        })
        deleteButton.primaryAction = .init(title: %"common.delete", image: Icon.delete.image(22), handler: { [unowned self] _ in
            viewModel.deleteAllSelected(at: collectionView.indexPathsForSelectedItems ?? [])
        })
        toolbarItems = []
    }

    /// The header (activity card and filter chips) scrolls with the list, above its first row.
    func installHeader() {
        let state = homeState
        let registration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(elementKind: downloadsHeaderKind) { cell, _, _ in
            cell.contentConfiguration = UIHostingConfiguration { DownloadsHeaderView(state: state) }
                .margins(.all, 0)
            cell.backgroundConfiguration = .clear()
        }
        let dataSource = collectionView.diffDataSource!
        let fallback = dataSource.supplementaryViewProvider
        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            if kind == downloadsHeaderKind {
                return collectionView.dequeueConfiguredReusableSupplementary(using: registration, for: indexPath)
            }
            return fallback?(collectionView, kind, indexPath)
        }

        let header = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(60)),
            elementKind: downloadsHeaderKind,
            alignment: .top
        )
        guard let layout = collectionView.mvvmCollectionViewLayout else { return }
        let configuration = layout.configuration
        configuration.boundarySupplementaryItems = [header]
        layout.configuration = configuration
    }

    func setupDock() {
        addChild(dockHost)
        let dock: UIView = dockHost.view
        dockHost.sizingOptions = .intrinsicContentSize
        dock.backgroundColor = .clear
        dock.translatesAutoresizingMaskIntoConstraints = false
        // Exactly as tall as its content (see the height constraint below). Sized by its content alone,
        // the dock tied with the empty state (also sized by its content), and the spare height could
        // go to the dock, whose card is centered in it: that lifted the card far above the bottom edge.
        dock.setContentHuggingPriority(.required, for: .vertical)
        dock.setContentCompressionResistancePriority(.required, for: .vertical)
        view.addSubview(dock)
        let leading = dock.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 10)
        leading.priority = .defaultHigh
        updateDockBottom()
        NSLayoutConstraint.activate([
            leading,
            dock.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 10),
            dock.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            dock.widthAnchor.constraint(lessThanOrEqualToConstant: 560),
            dock.heightAnchor.constraint(equalToConstant: DownloadsDockView.height),
            dockBottom
        ])
        dockHost.didMove(toParent: self)
    }

    /// The first-run screen, shown instead of the list while there are no downloads at all.
    func setupEmptyState() {
        addChild(emptyHost)
        let empty: UIView = emptyHost.view
        empty.backgroundColor = .clear
        empty.translatesAutoresizingMaskIntoConstraints = false
        // It scrolls, so it takes whatever height is left between the title and the dock.
        empty.setContentHuggingPriority(.fittingSizeLevel, for: .vertical)
        empty.setContentCompressionResistancePriority(.fittingSizeLevel, for: .vertical)
        empty.isHidden = true
        view.insertSubview(empty, aboveSubview: collectionView)
        NSLayoutConstraint.activate([
            empty.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            empty.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            empty.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            empty.bottomAnchor.constraint(equalTo: dockHost.view.topAnchor, constant: -8)
        ])
        emptyHost.didMove(toParent: self)
        view.bringSubviewToFront(dockHost.view)
    }

    func setupContextMenu() {
        collectionView.contextMenuConfigurationForItemsAt = { [unowned self] indexPaths, _ in
            let items = indexPaths.compactMap { viewModel.sections[$0.section].items[$0.item] as? TorrentListItemViewModel }
            guard !items.isEmpty else { return nil }
            return UIContextMenuConfiguration {
                items.count == 1 ? items.first?.previewController() : nil
            } actionProvider: { _ in
                let start = UIAction(title: %"details.start", image: Icon.play.image(22),
                                     attributes: items.contains(where: \.canResume) ? [] : .hidden) { _ in
                    items.filter(\.canResume).forEach { $0.resume() }
                }
                let pause = UIAction(title: %"details.pause", image: Icon.pause.image(22),
                                     attributes: items.contains(where: \.canPause) ? [] : .hidden) { _ in
                    items.filter(\.canPause).forEach { $0.pause() }
                }
                let delete = UIAction(title: %"common.delete", image: Icon.delete.image(22), attributes: .destructive) { [unowned self] _ in
                    viewModel.deleteAllSelected(at: indexPaths)
                }
                return UIMenu(title: items.count == 1 ? items[0].title : "Downloads", children: [start, pause, delete])
            }
        }

        collectionView.willPerformPreviewActionForMenuWith = { [unowned self] _, animator in
            animator.addCompletion { [self] in
                if let preview = animator.previewViewController {
                    viewModel.navigationService?()?.navigate(to: preview, by: .detail(asRoot: true))
                    if let nav = preview.navigationController as? SANavigationController,
                       nav.viewControllers.last == preview
                    {
                        nav.locker = false
                    }
                }
            }
        }
    }

    func updateSortingMenu(with selected: ViewModel.Sort, reverced: Bool, isGrouped: Bool) {
        sortButton.menu = .init(title: %"list.sort.title", children:
            [
                UIMenu(options: .displayInline, children: ViewModel.Sort.allCases.map { type in UIAction(title: type.name, image: selected == type ? (reverced ? .init(systemName: "chevron.up") : .init(systemName: "chevron.down")) : nil) { [unowned self] _ in
                    if viewModel.sortingType.value == type {
                        viewModel.sortingReverced.value.toggle()
                    } else {
                        viewModel.sortingType.value = type
                        viewModel.sortingReverced.value = false
                    }
                }}),
                UIMenu(options: .displayInline, children:
                    [
                        UIAction(title: %"list.sort.grouped", image: isGrouped ? .init(systemName: "checkmark") : nil) { [unowned self] _ in
                            viewModel.isGroupedByState.value.toggle()
                        }
                    ])
            ])
    }
}

// MARK: - Actions

private extension TorrentListViewController {
    func openBrowser() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        AppRootController.current?.showBrowser()
    }

    func openFiles() {
        navigationController?.pushViewController(FileBrowserViewController(), animated: true)
    }

    func newDownload() {
        presentAddDownloadSheet { [weak self] in
            // Show the new download: every filter but "All" or "Active" would hide it.
            guard let self, ![.all, .active].contains(self.viewModel.category) else { return }
            self.viewModel.category = .all
        }
    }

    func selectCategory(_ category: DownloadsCategory) {
        guard viewModel.category != category else { return }
        viewModel.category = category
    }

    /// The dock's Browser button names the page the browser is on.
    func updateBrowserSummary() {
        guard let session = AppRootController.current?.browser.session else { return }
        homeState.tabCount = session.tabs.count
        if let tab = session.selected, !tab.isHome, var host = tab.url?.host, !host.isEmpty {
            if host.hasPrefix("www.") { host.removeFirst(4) }
            homeState.browserSubtitle = tab.isPrivate ? "Private · \(host)" : host
        } else {
            homeState.browserSubtitle = nil
        }
    }

    func setDockHidden(_ hidden: Bool, animated: Bool) {
        let dock: UIView = dockHost.view
        dock.isUserInteractionEnabled = !hidden
        let changes = {
            dock.alpha = hidden ? 0 : 1
            dock.transform = hidden ? CGAffineTransform(translationX: 0, y: 40) : .identity
        }
        if animated {
            UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState], animations: changes)
        } else {
            changes()
        }
        updateContentInsets()
    }

    /// The dock floats just above the home indicator. It goes by the window's inset, which is the
    /// device's own: this screen's can also count bars.
    func updateDockBottom() {
        let deviceBottom = view.window?.safeAreaInsets.bottom ?? view.safeAreaInsets.bottom
        let constant = -DockMetrics.bottomGap(deviceSafeBottom: deviceBottom)
        if dockBottom.constant != constant { dockBottom.constant = constant }
    }

    /// The last rows scroll clear of the dock. The list already insets by the safe area, so only the
    /// rest (which can be less than nothing) is added.
    func updateContentInsets() {
        let dockTop = view.bounds.height + dockBottom.constant - DownloadsDockView.height
        let bottom: CGFloat = isEditing ? 0 : view.bounds.height - dockTop + 14 - view.safeAreaInsets.bottom
        guard collectionView.contentInset.bottom != bottom else { return }
        collectionView.contentInset.bottom = bottom
        collectionView.verticalScrollIndicatorInsets.bottom = bottom
    }

    func setEmptyStateVisible(_ visible: Bool) {
        let empty: UIView = emptyHost.view
        editButtonItem.isEnabled = !visible
        if visible, isEditing { setEditing(false, animated: true) }
        guard empty.isHidden == visible else { return }
        if visible {
            empty.alpha = 0
            empty.isHidden = false
        }
        UIView.animate(withDuration: 0.25, animations: {
            empty.alpha = visible ? 1 : 0
            self.collectionView.alpha = visible ? 0 : 1
        }, completion: { _ in
            if !visible, empty.alpha == 0 { empty.isHidden = true }
        })
    }
}

// MARK: - Binding

private extension TorrentListViewController {
    func binding() {
        homeState.onSelectCategory = { [weak self] category in
            self?.selectCategory(category)
        }

        // Applied after the header has been installed and the collection view has laid out once.
        Task {
            disposeBag.bind {
                viewModel.$sections.uiSink { [unowned self] sections in
                    collectionView.sections.send(sections)
                }
            }
        }

        disposeBag.bind {
            viewModel.$category.uiSink { [unowned self] category in
                homeState.category = category
            }

            viewModel.$categoryCounts.uiSink { [unowned self] counts in
                homeState.counts = counts
            }

            collectionView.$selectedIndexPaths.uiSink { [unowned self] indexPaths in
                let items = indexPaths.compactMap { (viewModel.sections[$0.section].items[$0.item] as? TorrentListItemViewModel) }
                playButton.isEnabled = items.contains(where: \.canResume)
                pauseButton.isEnabled = items.contains(where: \.canPause)
                rehashButton.isEnabled = items.contains { !$0.isFile }
                deleteButton.isEnabled = !items.isEmpty
            }

            viewModel.sortingType.combineLatest(viewModel.sortingReverced, viewModel.isGroupedByState).uiSink { [unowned self] type, reverced, grouped in
                updateSortingMenu(with: type, reverced: reverced, isGrouped: grouped)
            }

            viewModel.emptyContentType.uiSink { [unowned self] emptyType in
                var noData = false
                var categoryEmpty = false
                switch emptyType {
                case .noData: noData = true
                case .emptyCategory, .badFilter, .badSearch: categoryEmpty = true
                case nil: break
                }
                if homeState.isCategoryEmpty != categoryEmpty { homeState.isCategoryEmpty = categoryEmpty }
                // Everything was removed: start over from "All" when downloads come back.
                if noData, viewModel.category != .all { viewModel.category = .all }
                setEmptyStateVisible(noData)
            }
        }

        // The header changes height when the activity card, the chips or the empty message come and go.
        let failedChip = homeState.$counts.map { ($0[.failed] ?? 0) > 0 }
        let hasDownloads = homeState.$counts.map { ($0[.all] ?? 0) > 0 }
        Publishers.CombineLatest4(DownloadActivity.shared.$activeCount.map { $0 > 0 }, homeState.$isCategoryEmpty, hasDownloads, failedChip)
            .map { "\($0.0)\($0.1)\($0.2)\($0.3)" }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // After SwiftUI has laid out the new content.
                DispatchQueue.main.async {
                    UIView.animate(withDuration: 0.25) {
                        self?.collectionView.collectionViewLayout.invalidateLayout()
                        self?.collectionView.layoutIfNeeded()
                    }
                }
            }
            .store(in: &cancellables)

        if let root = AppRootController.current {
            let session = root.browser.session
            Publishers.CombineLatest3(session.$tabs, session.$selectedID, root.$isBrowserVisible)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _, _, _ in self?.updateBrowserSummary() }
                .store(in: &cancellables)
        }
    }
}

private extension TorrentListViewController {
    var fixedSpacing: UIBarButtonItem? {
        if #available(iOS 26, *) {
            return nil
        } else {
            return UIBarButtonItem.fixedSpace(44)
        }
    }
}

private extension TorrentListViewModel.Sort {
    var name: String {
        switch self {
        case .alphabetically:
            return %"list.sort.name"
        case .creationDate:
            return %"list.sort.creationDate"
        case .addedDate:
            return %"list.sort.addedDate"
        case .size:
            return %"list.sort.size"
        }
    }
}

extension TorrentHandle.State {
    static var filterArray: [TorrentHandle.State] {
        [
            .finished,
            .downloading,
            .seeding,
            .paused,
            .checkingFiles,
            .downloadingMetadata,
            .checkingResumeData,

            // Custom state for storage error
            .storageError
        ]
    }
}
