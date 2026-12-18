//
//  LibraryComponents.swift
//  Hozon
//
//  The pieces the library's screens are built from: folder cards (pictures of what's inside,
//  what's downloading, how much is watched), file rows (picture, title, and where you are in it
//  or how far it has downloaded), video pictures, and formatting.
//

import SwiftUI
import UIKit

// MARK: - Formatting

enum LibraryFormat {
    /// "48:12" or "1:32:08".
    static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "24 min left", "1 hr 5 min left".
    static func timeLeft(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes) min left" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) hr left" : "\(hours) hr \(rest) min left"
    }

    /// "18 of 42 min watched".
    static func watched(_ entry: PlaybackProgress.Entry) -> String {
        let done = Int((entry.position / 60).rounded(.down))
        let total = max(1, Int((entry.duration / 60).rounded()))
        return "\(done) of \(total) min watched"
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// "Today", "Yesterday", "Dec 12" (with the year when it isn't this one).
    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    /// "12 videos · 38.2 GB", "24 items · 1.1 GB", "Empty".
    static func folderSummary(_ folder: LibraryStore.Folder) -> String {
        guard folder.fileCount > 0 else { return "Empty" }
        let count: String
        if folder.videoCount == folder.fileCount {
            count = folder.videoCount == 1 ? "1 video" : "\(folder.videoCount) videos"
        } else {
            count = folder.fileCount == 1 ? "1 item" : "\(folder.fileCount) items"
        }
        return folder.size > 0 ? "\(count) · \(bytes(folder.size))" : count
    }
}

// MARK: - Video pictures

/// A video's picture, filling its frame, with its length in the corner.
struct VideoArt: View {
    let url: URL
    var showsDuration = true
    /// The size the picture is made for. Tiles share one size, so one picture serves them all.
    var renderSize = VideoArt.tileSize

    static let tileSize = CGSize(width: 320, height: 180)

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage? = nil
    @State private var duration: Double? = nil

    var body: some View {
        Color.sS2
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    Icon.film.view(20)
                        .foregroundStyle(Color.sText3.opacity(0.5))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if showsDuration, let duration {
                    DurationLabel(seconds: duration)
                        .padding(6)
                }
            }
            .clipped()
            .task(id: url) {
                let provider = ThumbnailProvider.shared
                if let cached = provider.cached(for: url, size: renderSize) {
                    image = cached
                } else {
                    let loaded = await provider.thumbnail(for: url, size: renderSize, scale: displayScale)
                    withAnimation(.easeOut(duration: 0.2)) { image = loaded }
                }
                if showsDuration { duration = await provider.duration(of: url) }
            }
            .accessibilityHidden(true)
    }
}

/// A video's length, on its picture.
struct DurationLabel: View {
    let seconds: Double

    var body: some View {
        Text(LibraryFormat.duration(seconds))
            .font(.sMono(10, .semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.black.opacity(0.62)))
    }
}

/// How far into a video you are, along the bottom of its picture.
struct ProgressStrip: View {
    let fraction: Double
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(Color.sMint)
                .frame(width: geometry.size.width * CGFloat(min(max(fraction, 0), 1)))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.25))
        }
        .frame(height: height)
    }
}

/// A thin bar for how far a download is.
struct DownloadBar: View {
    let fraction: Double
    let isMoving: Bool

    var body: some View {
        GeometryReader { geometry in
            Capsule()
                .fill(isMoving ? Color.sMint : Color.sText3)
                .frame(width: max(4, geometry.size.width * CGFloat(min(max(fraction, 0), 1))))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Capsule().fill(Color.sS3))
        }
        .frame(height: 4)
        .animation(.easeOut(duration: 0.4), value: fraction)
    }
}

/// A tinted square with an icon.
struct LibraryIconTile: View {
    let icon: Icon
    let tint: Color
    var size: CGFloat = 22

    var body: some View {
        LinearGradient(colors: [tint.opacity(0.24), tint.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                icon.view(size)
                    .foregroundStyle(tint)
            }
    }
}

// MARK: - Folder cards

/// A folder: pictures of the videos inside (or its icon), what's downloading in it, how much of
/// it is watched, its name and what it holds.
struct LibraryFolderCard: View {
    let folder: LibraryStore.Folder
    /// Finished videos inside that are watched.
    let watched: Int

    private var tint: Color {
        if folder.isLocation { return Color.sText2 }
        if folder.isDownloads { return Color.sMint }
        if folder.name == "Imported" { return Brand.violet }
        return Brand.teal
    }

    private var icon: Icon {
        if folder.isLocation { return .drive }
        if folder.isDownloads { return .downloads }
        if folder.name == "Imported" { return .upload }
        return .folder
    }

    private var watchedFraction: Double {
        folder.videoCount > 0 ? Double(watched) / Double(folder.videoCount) : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            cover
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay(alignment: .topLeading) { badge.padding(8) }
                .overlay(alignment: .bottom) {
                    if watched > 0 { ProgressStrip(fraction: watchedFraction) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.sBorder, lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .font(.sInter(15, .semibold))
                    .foregroundStyle(Color.sText)
                    .lineLimit(1)
                Text(LibraryFormat.folderSummary(folder))
                    .font(.sInter(13))
                    .foregroundStyle(Color.sText3)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(folder.name)
        .accessibilityValue(spokenValue)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var cover: some View {
        let covers = folder.covers
        if covers.count >= 4 {
            Color.sS2.overlay {
                VStack(spacing: 2) {
                    HStack(spacing: 2) {
                        VideoArt(url: covers[0], showsDuration: false)
                        VideoArt(url: covers[1], showsDuration: false)
                    }
                    HStack(spacing: 2) {
                        VideoArt(url: covers[2], showsDuration: false)
                        VideoArt(url: covers[3], showsDuration: false)
                    }
                }
            }
        } else if let first = covers.first {
            VideoArt(url: first, showsDuration: false)
        } else {
            LibraryIconTile(icon: icon, tint: tint, size: 34)
        }
    }

    @ViewBuilder
    private var badge: some View {
        if folder.downloading > 0 {
            HStack(spacing: 3) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 10, weight: .bold))
                Text("\(folder.downloading)")
                    .font(.sInter(11, .bold))
                    .monospacedDigit()
            }
            .foregroundStyle(Color.sOnAccent)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Capsule().fill(Color.sMint))
        } else if folder.isLocation {
            Text("Location")
                .font(.sInter(11, .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule().fill(Color.black.opacity(0.55)))
        }
    }

    private var spokenValue: String {
        var parts = [LibraryFormat.folderSummary(folder)]
        if folder.downloading > 0 { parts.append("\(folder.downloading) downloading") }
        if watched > 0 { parts.append("\(watched) of \(folder.videoCount) watched") }
        if folder.isLocation { parts.append("Added location") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - File rows

/// A file: its picture, title, and where you are in it, or how far it has downloaded.
struct LibraryItemRow: View {
    let item: LibraryStore.Item
    /// Where you are in it (videos).
    let entry: PlaybackProgress.Entry?
    /// How far it has downloaded, while it's downloading.
    let status: LibraryDownloadStatus?

    static let artSize = CGSize(width: 120, height: 68)

    private var inProgress: Bool { entry.map { !$0.watched && $0.position >= 5 } ?? false }
    private var isWatched: Bool { entry?.watched == true }
    private var isNew: Bool { item.isVideo && entry == nil && Date().timeIntervalSince(item.added) < 2 * 24 * 3600 }

    var body: some View {
        HStack(spacing: 14) {
            art
                .frame(width: Self.artSize.width, height: Self.artSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(.sInter(15, .semibold))
                    .foregroundStyle(item.isReady ? Color.sText : Color.sText2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                statusLine
                if !item.isReady {
                    DownloadBar(fraction: status?.progress ?? 0, isMoving: status?.state == .downloading)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(spokenStatus)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var art: some View {
        if !item.isReady {
            LibraryIconTile(icon: .downloads, tint: status?.state == .downloading ? Color.sMint : Color.sText3, size: 24)
        } else if item.isVideo {
            VideoArt(url: item.url, showsDuration: !inProgress)
                .overlay(alignment: .bottom) {
                    if inProgress, let entry { ProgressStrip(fraction: entry.fraction) }
                }
                .overlay(alignment: .topLeading) {
                    if isWatched {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Color.black.opacity(0.6)))
                            .padding(5)
                    }
                }
        } else if item.kind == .image {
            VideoArt(url: item.url, showsDuration: false)
        } else {
            LibraryIconTile(icon: Self.icon(for: item.kind), tint: Self.tint(for: item.kind))
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if !item.isReady {
            Text(status?.summary ?? (item.isPending ? "Waiting" : "Downloading"))
                .font(.sMono(12, .semibold))
                .foregroundStyle(statusColor)
                .lineLimit(1)
        } else if item.isVideo {
            HStack(spacing: 5) {
                if isWatched {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                    Text(["Watched", LibraryFormat.bytes(item.size)].joined(separator: " · "))
                } else if inProgress, let entry {
                    Text(LibraryFormat.timeLeft(entry.remaining))
                        .font(.sMono(12, .semibold))
                        .foregroundStyle(Color.sText2)
                    Text("· \(LibraryFormat.bytes(item.size))")
                } else {
                    if isNew {
                        Circle().fill(Color.sMint).frame(width: 7, height: 7)
                    }
                    Text(([isNew ? "New" : nil, item.detail, LibraryFormat.bytes(item.size)] as [String?]).compactMap { $0 }.joined(separator: " · "))
                }
            }
            .font(.sInter(13))
            .foregroundStyle(Color.sText3)
            .lineLimit(1)
        } else {
            Text("\(item.kind.name) · \(LibraryFormat.bytes(item.size)) · \(LibraryFormat.day(item.added))")
                .font(.sInter(13))
                .foregroundStyle(Color.sText3)
                .lineLimit(1)
        }
    }

    private var statusColor: Color {
        switch status?.state {
        case .downloading: return Color.sMint
        case .failed: return Color.sCoral
        default: return Color.sText2
        }
    }

    private var spokenStatus: String {
        if !item.isReady { return status?.summary ?? "Downloading" }
        if isWatched { return "Watched" }
        if inProgress, let entry { return LibraryFormat.timeLeft(entry.remaining) }
        return [item.kind.name, item.detail, LibraryFormat.bytes(item.size)].compactMap { $0 }.joined(separator: ", ")
    }

    static func icon(for kind: LibraryStore.FileKind) -> Icon {
        switch kind {
        case .video: return .film
        case .audio: return .music
        case .image: return .image
        case .archive: return .fileZip
        case .document: return .file
        }
    }

    static func tint(for kind: LibraryStore.FileKind) -> Color {
        switch kind {
        case .video: return Color.sMint
        case .audio: return Brand.ember
        case .image: return Brand.teal
        case .archive: return Color.sAmber
        case .document: return Color.sText2
        }
    }
}

/// A row's "more" button.
struct LibraryMoreLabel: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Color.sText3)
            .frame(width: 36, height: 44)
            .contentShape(Rectangle())
    }
}

// MARK: - Titles and buttons

struct LibrarySectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.sDisplay(20, .bold))
            .foregroundStyle(Color.sText)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A round 44pt button with an icon, for the top of the library.
struct LibraryCircleIcon: View {
    let icon: Icon

    var body: some View {
        icon.view(20)
            .foregroundStyle(Color.sText)
            .frame(width: 44, height: 44)
            .background(Circle().fill(Color.sS2))
            .overlay(Circle().strokeBorder(Color.sBorder, lineWidth: 1))
            .contentShape(Circle())
    }
}

/// A row that darkens while pressed.
struct LibraryRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

// MARK: - Gestures

extension View {
    /// Tap to open; press and hold for the options. Works inside scroll views.
    func libraryTile(onTap: @escaping () -> Void, onHold: @escaping () -> Void) -> some View {
        modifier(LibraryTileGestures(onTap: onTap, onHold: onHold))
    }
}

private struct LibraryTileGestures: ViewModifier {
    let onTap: () -> Void
    let onHold: () -> Void
    @State private var isPressed = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(isPressed ? 0.98 : 1)
            .opacity(isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.15), value: isPressed)
            .contentShape(Rectangle())
            // The tap first, so the hold doesn't hold up scrolling.
            .onTapGesture(perform: onTap)
            .onLongPressGesture(minimumDuration: 0.4, maximumDistance: 12, perform: {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onHold()
            }, onPressingChanged: { pressing in
                isPressed = pressing
            })
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Options", onHold)
    }
}
