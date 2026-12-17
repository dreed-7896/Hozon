//
//  TorrentDetailsViewController.swift
//  Drift
//
//  A torrent's details, in the same design as a file download's details: a hero with the
//  state, a status card with progress and speed, the main actions, then files, options and
//  details in rounded cards.
//

import Combine
import LibTorrent
import MvvmFoundation
import SwiftUI
import UIKit

class TorrentDetailsViewController<VM: TorrentDetailsViewModel>: BaseViewController<VM> {
    private lazy var host = UIHostingController(rootView: TorrentDetailsView(model: viewModel))

    override var useMarqueeLabel: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = viewModel.title
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = SColor.bg
        addChild(host)
        host.view.backgroundColor = SColor.bg
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)

        viewModel.shareTorrentFileAction = { [weak self] in self?.shareTorrentFile() }
        viewModel.shareAction = { [weak self] item in self?.share([item]) }
        disposeBag.bind {
            viewModel.$title.receive(on: DispatchQueue.main).sink { [weak self] title in self?.title = title }
            viewModel.dismissSignal.sink { [weak self] _ in
                guard let self else { return }
                if !((splitViewController as? BaseSplitViewController)?.showEmptyDetail() ?? false) { pop(animated: true, sender: self) }
            }
        }
    }

    private func share(_ items: [Any], cleanup: (() -> Void)? = nil) {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in cleanup?() }
        controller.popoverPresentationController?.sourceView = view
        controller.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        present(controller, animated: true)
    }

    private func shareTorrentFile() {
        guard let sourcePath = viewModel.torrentFilePath else { return }
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let shareURL = directory.appendingPathComponent(Self.torrentFileName(viewModel.title), isDirectory: false)
            try fileManager.copyItem(at: URL(fileURLWithPath: sourcePath), to: shareURL)
            share([shareURL]) { try? fileManager.removeItem(at: directory) }
        } catch {
            try? fileManager.removeItem(at: directory)
            let alert = UIAlertController(title: %"common.error", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(.init(title: %"common.close", style: .cancel))
            present(alert, animated: true)
        }
    }

    private static func torrentFileName(_ torrentName: String) -> String {
        var name = torrentName
        if name.lowercased().hasSuffix(".torrent") { name.removeLast(".torrent".count) }
        let forbidden = CharacterSet(charactersIn: "/\\?%*|\"<>:").union(.controlCharacters).union(.newlines)
        name = name.components(separatedBy: forbidden).joined(separator: "_")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".")))
        while name.utf8.count > 200 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".")))
        return (name.isEmpty ? "Torrent" : name) + ".torrent"
    }
}

// MARK: - View

struct TorrentDetailsView: View {
    @ObservedObject var model: TorrentDetailsViewModel

    var body: some View {
        let snapshot = model.snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                hero(snapshot)
                statusCard(snapshot)
                primaryActions
                if model.hasStorageError { storageErrorCard }
                contentSection(snapshot)
                optionsSection(snapshot)
                detailsSection(snapshot)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .animation(.easeInOut(duration: 0.2), value: model.stateTitle)
        }
        .background(Color.sBg.ignoresSafeArea())
    }

    // MARK: Helpers

    private var stateColor: Color {
        if model.isQueued { return .sAmber }
        switch model.state {
        case .finished, .seeding: return .sMint
        case .storageError: return .sCoral
        case .paused: return .sAmber
        default: return Brand.teal
        }
    }

    private func bytes(_ value: UInt64) -> String { value.bitrateToHumanReadable }

    private func percentText(_ snapshot: TorrentHandle.Snapshot) -> String {
        guard snapshot.hasMetadata else { return "—" }
        return String(format: "%.0f%%", min(1, snapshot.progress) * 100)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private func card(_ radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.sS1)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.sBorder, lineWidth: 1))
    }

    // MARK: Hero

    private func hero(_ snapshot: TorrentHandle.Snapshot) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Icon.magnet.view(28)
                .foregroundStyle(stateColor)
                .frame(width: 64, height: 64)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(stateColor.opacity(0.14)))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.sBorder, lineWidth: 1))
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Text(model.stateTitle)
                        .font(.sInter(12, .semibold))
                        .foregroundStyle(stateColor)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Capsule().fill(stateColor.opacity(0.15)))
                    HStack(spacing: 5) {
                        Icon.magnet.view(12)
                        Text("Torrent")
                    }
                    .font(.sInter(12, .medium))
                    .foregroundStyle(Color.sText2)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Capsule().fill(Color.sS2))
                    if model.torrentHandle.isPrivate {
                        HStack(spacing: 5) {
                            Icon.lock.view(12)
                            Text("Private")
                        }
                        .font(.sInter(12, .medium))
                        .foregroundStyle(Color.sText2)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Capsule().fill(Color.sS2))
                    }
                }
                Text(snapshot.name)
                    .font(.sDisplay(24, .heavy))
                    .tracking(-0.5)
                    .foregroundStyle(Color.sText)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if snapshot.hasMetadata {
                    Text("\(snapshot.files.count) file\(snapshot.files.count == 1 ? "" : "s") · \(bytes(snapshot.totalWanted))")
                        .font(.sInter(13))
                        .foregroundStyle(Color.sText3)
                }
            }
        }
    }

    // MARK: Status

    private func statusCard(_ snapshot: TorrentHandle.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(percentText(snapshot))
                    .font(.sDisplay(44, .heavy))
                    .monospacedDigit()
                    .foregroundStyle(Color.sText)
                Spacer(minLength: 8)
                statusTrailing(snapshot)
            }
            PieceBar(pieces: snapshot.pieces?.map(\.doubleValue) ?? [], progress: snapshot.progress, complete: model.isComplete)
                .frame(height: 8)
            HStack(alignment: .top, spacing: 12) {
                if model.isComplete {
                    stat(.drive, "Size", bytes(snapshot.totalWanted))
                    stat(.upload, "Uploaded", bytes(snapshot.totalUpload))
                    stat(.link, "Peers", "\(snapshot.numberOfPeers)")
                } else {
                    stat(.saveVideo, "Downloaded", snapshot.totalWanted > 0
                        ? "\(bytes(snapshot.totalWantedDone)) of \(bytes(snapshot.totalWanted))" : bytes(snapshot.totalWantedDone))
                    stat(.speed, "Speed", snapshot.downloadRate > 0 ? "\(snapshot.downloadRate.bitrateToHumanReadable)/s" : "—")
                    stat(.link, "Seeds", "\(snapshot.numberOfSeeds) of \(snapshot.numberOfTotalSeeds)")
                }
            }
        }
        .padding(18)
        .background(card(20))
    }

    @ViewBuilder
    private func statusTrailing(_ snapshot: TorrentHandle.Snapshot) -> some View {
        if model.isQueued {
            badge(.timer, "Queued", .sAmber)
        } else {
            switch model.state {
            case .downloading:
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(snapshot.downloadRate.bitrateToHumanReadable)/s")
                        .font(.sInter(15, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.sMint)
                    Text("\(model.timeRemaining) left")
                        .font(.sInter(12))
                        .monospacedDigit()
                        .foregroundStyle(Color.sText3)
                }
            case .seeding:
                VStack(alignment: .trailing, spacing: 2) {
                    Text("↑ \(snapshot.uploadRate.bitrateToHumanReadable)/s")
                        .font(.sInter(15, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.sMint)
                    Text("Seeding")
                        .font(.sInter(12))
                        .foregroundStyle(Color.sText3)
                }
            case .finished:
                badge(.checkCircle, "Done", .sMint)
            case .storageError:
                badge(.alert, "Storage missing", .sCoral)
            case .paused:
                badge(.pause, "Paused", .sAmber)
            default:
                HStack(spacing: 8) {
                    ProgressView().tint(Brand.teal)
                    Text(model.stateTitle).font(.sInter(14, .semibold)).foregroundStyle(Brand.teal).lineLimit(1)
                }
            }
        }
    }

    private func badge(_ icon: Icon, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            icon.view(18)
            Text(text).font(.sInter(14, .semibold))
        }
        .foregroundStyle(color)
    }

    private func stat(_ icon: Icon, _ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                icon.view(13)
                Text(title).font(.sInter(12, .medium)).lineLimit(1)
            }
            .foregroundStyle(Color.sText3)
            Text(value)
                .font(.sInter(14, .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.sText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Actions

    private var primaryActions: some View {
        HStack(spacing: 10) {
            if model.canPause {
                BoxButton(title: "Pause", systemImage: "pause.fill", prominent: true) { model.pause() }
            } else if model.canResume {
                BoxButton(title: model.isComplete ? "Seed" : "Resume", systemImage: "play.fill", prominent: true) { model.resume() }
            } else if model.hasStorageError {
                BoxButton(title: "Reconnect", systemImage: "arrow.clockwise", prominent: true) { model.refreshStorage() }
            } else {
                BoxLabel(title: model.stateTitle, systemImage: "clock").opacity(0.6)
            }
            Menu {
                if model.torrentFilePath?.isEmpty == false {
                    Button { model.shareTorrentFileAction?() } label: { Label(%"details.share.torrentFile", image: Icon.file.assetName) }
                }
                Button { model.shareAction?(model.snapshot.magnetLink) } label: { Label("Share magnet link", image: Icon.magnet.assetName) }
                Button { model.copyMagnet() } label: { Label("Copy magnet link", image: Icon.copy.assetName) }
            } label: {
                DetailCircleLabel(icon: .share)
            }
            .accessibilityLabel("Share")
            Menu {
                Button { model.rehash() } label: { Label(%"details.rehash", image: Icon.refresh.assetName) }
                Button { model.openTrackers() } label: { Label(%"details.actions.trackers", image: Icon.rss.assetName) }
            } label: {
                DetailCircleLabel(icon: .more)
            }
            .accessibilityLabel("More")
            DriftCircleButton(icon: .delete, label: "Delete", size: 48, tint: .sCoral) { model.remove() }
        }
    }

    private var storageErrorCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Icon.alert.view(20).foregroundStyle(Color.sCoral)
            VStack(alignment: .leading, spacing: 4) {
                Text("Storage not available").font(.sInter(15, .semibold)).foregroundStyle(Color.sText)
                Text("The folder this torrent saves to can't be reached. Reconnect it to continue.")
                    .font(.sInter(14)).foregroundStyle(Color.sText2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.sCoral.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.sCoral.opacity(0.35), lineWidth: 1))
    }

    // MARK: Sections

    private func contentSection(_ snapshot: TorrentHandle.Snapshot) -> some View {
        let filesEnabled = snapshot.hasMetadata && !model.hasStorageError
        return VStack(alignment: .leading, spacing: 8) {
            DetailSectionTitle("Content")
            VStack(spacing: 0) {
                row(icon: .folder, title: %"details.actions.files",
                    value: snapshot.hasMetadata ? "\(snapshot.files.count)" : "Waiting for metadata") { model.openFiles() }
                    .disabled(!filesEnabled)
                    .opacity(filesEnabled ? 1 : 0.5)
                Rectangle().fill(Color.sDivider).frame(height: 1).padding(.leading, 56)
                row(icon: .rss, title: %"details.actions.trackers", value: "\(snapshot.trackers.count)") { model.openTrackers() }
            }
            .background(card(18))
        }
    }

    private func row(icon: Icon, title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon.view(20)
                    .foregroundStyle(Color.sMint)
                    .frame(width: 28)
                Text(title)
                    .font(.sInter(15, .semibold))
                    .foregroundStyle(Color.sText)
                Spacer(minLength: 8)
                Text(value)
                    .font(.sInter(14))
                    .monospacedDigit()
                    .foregroundStyle(Color.sText3)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.sText3)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedOpacityStyle())
    }

    private func optionsSection(_ snapshot: TorrentHandle.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DetailSectionTitle("Download order")
            VStack(spacing: 0) {
                toggle(%"details.downloading.sequential", "Pieces download in order, so videos can play sooner.",
                       isOn: Binding(get: { model.snapshot.isSequential }, set: { model.setSequential($0) }))
                Rectangle().fill(Color.sDivider).frame(height: 1).padding(.leading, 16)
                toggle(%"details.downloading.firstAndLast", "The first and last pieces of each file come first.",
                       isOn: Binding(get: { model.snapshot.isFirstLastPiecePriority }, set: { model.setFirstAndLast($0) }))
            }
            .background(card(18))
        }
    }

    private func toggle(_ title: String, _ subtitle: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.sInter(15, .semibold)).foregroundStyle(Color.sText)
                Text(subtitle).font(.sInter(13)).foregroundStyle(Color.sText3).fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(Color.sMint)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func detailsSection(_ snapshot: TorrentHandle.Snapshot) -> some View {
        var rows: [(String, String)] = []
        if snapshot.hasMetadata {
            rows.append(("Size", snapshot.totalWanted == snapshot.total
                ? bytes(snapshot.total) : "\(bytes(snapshot.totalWanted)) of \(bytes(snapshot.total))"))
        }
        rows.append(("Downloaded", bytes(snapshot.totalDownload)))
        rows.append(("Uploaded", bytes(snapshot.totalUpload)))
        rows.append(("Seeds", "\(snapshot.numberOfSeeds) (\(snapshot.numberOfTotalSeeds))"))
        rows.append(("Peers", "\(snapshot.numberOfLeechers) (\(snapshot.numberOfTotalLeechers))"))
        rows.append(("Added", Self.dateFormatter.string(from: model.torrentHandle.metadata.dateAdded)))
        if let created = snapshot.creationDate { rows.append(("Created", Self.dateFormatter.string(from: created))) }
        if let creator = snapshot.creator, !creator.isEmpty { rows.append(("Created by", creator)) }
        if let comment = snapshot.comment, !comment.isEmpty { rows.append(("Comment", comment)) }
        if snapshot.infoHashes.hasV1 { rows.append((%"details.info.hash", snapshot.infoHashes.v1.hex)) }
        if snapshot.infoHashes.hasV2 { rows.append((%"details.info.hashV2", snapshot.infoHashes.v2.hex)) }
        if let storage = model.storageName { rows.append(("Storage", storage)) }
        if let path = snapshot.downloadPath?.path { rows.append(("Saved in", path)) }
        return VStack(alignment: .leading, spacing: 8) {
            DetailSectionTitle("Details")
            InfoGrid(rows: rows, copy: model.copy)
        }
    }
}

/// The torrent's pieces as one rounded bar: downloaded stretches in mint, missing ones in the track color.
private struct PieceBar: View {
    var pieces: [Double]
    var progress: Double
    var complete: Bool

    var body: some View {
        Canvas { context, size in
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            context.fill(track, with: .color(Color.sS3))
            context.clip(to: track)
            if complete || pieces.isEmpty {
                let width = size.width * CGFloat(complete ? 1 : min(1, max(0, progress)))
                context.fill(Path(CGRect(x: 0, y: 0, width: width, height: size.height)), with: .color(Color.sMint))
                return
            }
            // Group pieces into at most one bucket per point; a bucket's opacity is how much of it is done.
            let buckets = max(1, min(pieces.count, Int(size.width)))
            let bucketWidth = size.width / CGFloat(buckets)
            for bucket in 0..<buckets {
                let start = bucket * pieces.count / buckets
                let end = max(start + 1, (bucket + 1) * pieces.count / buckets)
                var done = 0.0
                for index in start..<min(end, pieces.count) { done += pieces[index] }
                let fraction = done / Double(end - start)
                guard fraction > 0 else { continue }
                let rect = CGRect(x: CGFloat(bucket) * bucketWidth, y: 0, width: bucketWidth + 0.5, height: size.height)
                context.fill(Path(rect), with: .color(Color.sMint.opacity(0.35 + 0.65 * fraction)))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(min(1, max(0, progress)) * 100)) percent")
    }
}
