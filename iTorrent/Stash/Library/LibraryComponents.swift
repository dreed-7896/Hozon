//
//  LibraryComponents.swift
//  Hozon
//
//  The pieces the library's screens are built from: video pictures with their length, progress
//  and watched marks; the cards, tiles and rows; section titles, chips and formatting.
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

    /// Year and resolution, without the episode number ("S01E03 · 720p" → "720p").
    static func detailWithoutEpisode(_ detail: String?) -> String? {
        guard let detail else { return nil }
        let parts = detail.components(separatedBy: " · ").filter {
            $0.range(of: #"^S\d{2}E\d{2,3}$"#, options: .regularExpression) == nil
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension LibraryStore.Show {
    /// The episode to play next: the one in progress, else the first unwatched one after the last
    /// watched one, else the first unwatched one, else the first.
    @MainActor
    func upNext(_ progress: PlaybackProgress) -> LibraryStore.Video? {
        let started = episodes.filter { progress.isInProgress($0.url) }
        if let current = started.max(by: { (progress.entry(for: $0.url)?.updated ?? .distantPast) < (progress.entry(for: $1.url)?.updated ?? .distantPast) }) {
            return current
        }
        if let lastWatched = episodes.lastIndex(where: { progress.isWatched($0.url) }),
           let next = episodes[(lastWatched + 1)...].first(where: { !progress.isWatched($0.url) }) {
            return next
        }
        return episodes.first { !progress.isWatched($0.url) } ?? episodes.first
    }

    @MainActor
    func isFullyWatched(_ progress: PlaybackProgress) -> Bool {
        episodes.allSatisfy { progress.isWatched($0.url) }
    }

    /// "Season 1 · 5 left", "2 seasons · Watched".
    @MainActor
    func summary(_ progress: PlaybackProgress) -> String {
        let seasons = self.seasons
        var parts: [String] = []
        if seasons.count == 1, let season = seasons.first {
            parts.append("Season \(season)")
        } else if seasons.count > 1 {
            parts.append("\(seasons.count) seasons")
        } else {
            parts.append(episodes.count == 1 ? "1 episode" : "\(episodes.count) episodes")
        }
        let watched = episodes.filter { progress.isWatched($0.url) }.count
        if watched == episodes.count {
            parts.append("Watched")
        } else if watched > 0 || episodes.contains(where: { progress.isInProgress($0.url) }) {
            parts.append("\(episodes.count - watched) left")
        }
        return parts.joined(separator: " · ")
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
    static let heroSize = CGSize(width: 440, height: 300)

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
                    Icon.film.view(22)
                        .foregroundStyle(Color.sText3.opacity(0.5))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if showsDuration, let duration {
                    DurationLabel(seconds: duration)
                        .padding(7)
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
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.6)))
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

struct WatchedBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "checkmark")
                .font(.system(size: 8, weight: .heavy))
            Text("Watched")
                .font(.sInter(10, .semibold))
        }
        .foregroundStyle(.white)
        .padding(.leading, 5)
        .padding(.trailing, 7)
        .frame(height: 20)
        .background(Capsule().fill(Color.black.opacity(0.6)))
    }
}

/// Added lately and not played yet.
struct NewDot: View {
    var body: some View {
        Circle()
            .fill(Color.sMint)
            .frame(width: 8, height: 8)
            .padding(2)
            .background(Circle().fill(Color.black.opacity(0.35)))
    }
}

// MARK: - Cards and tiles

/// Continue watching: a wide card with what's left.
struct ContinueCard: View {
    let video: LibraryStore.Video
    let entry: PlaybackProgress.Entry

    static let width: CGFloat = 272

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VideoArt(url: video.url, showsDuration: false)
                .frame(width: Self.width, height: Self.width * 9 / 16)
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: UnitPoint(x: 0.5, y: 0.5), endPoint: .bottom))
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color(white: 0.04))
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(.white))
                        Text(LibraryFormat.timeLeft(entry.remaining))
                            .font(.sMono(12, .semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.leading, 12)
                    .padding(.bottom, 14)
                }
                .overlay(alignment: .bottom) { ProgressStrip(fraction: entry.fraction, height: 4) }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(video.title)
                    .font(.sInter(15, .semibold))
                    .foregroundStyle(Color.sText)
                    .lineLimit(1)
                if let detail = video.detail {
                    Text(detail)
                        .font(.sInter(13))
                        .foregroundStyle(Color.sText3)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: Self.width, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(video.title)
        .accessibilityValue(LibraryFormat.timeLeft(entry.remaining))
    }
}

/// A show in the Shows row: its next episode's picture and how many episodes.
struct ShowCard: View {
    let show: LibraryStore.Show
    let cover: LibraryStore.Video?
    let summary: String

    static let width: CGFloat = 164

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VideoArt(url: (cover ?? show.episodes[0]).url, showsDuration: false)
                .frame(width: Self.width, height: Self.width * 9 / 16)
                .overlay(alignment: .topTrailing) {
                    Text("\(show.episodes.count) EP")
                        .font(.sMono(10, .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.55)))
                        .padding(7)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(show.title)
                    .font(.sInter(14, .semibold))
                    .foregroundStyle(Color.sText)
                    .lineLimit(1)
                Text(summary)
                    .font(.sInter(12))
                    .foregroundStyle(Color.sText3)
                    .lineLimit(1)
            }
        }
        .frame(width: Self.width, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(show.title)
        .accessibilityValue("\(show.episodes.count) episodes, \(summary)")
    }
}

/// A video in a grid: picture, length, progress or Watched, title and details.
struct VideoTile: View {
    let video: LibraryStore.Video
    let entry: PlaybackProgress.Entry?

    private var isWatched: Bool { entry?.watched == true }
    private var inProgress: Bool { entry.map { !$0.watched && $0.position >= 10 } ?? false }
    private var isNew: Bool { entry == nil && Date().timeIntervalSince(video.added) < 2 * 24 * 3600 }

    private var detail: String {
        [video.detail, LibraryFormat.bytes(video.size)].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VideoArt(url: video.url)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .topLeading) {
                    if isWatched {
                        WatchedBadge().padding(7)
                    } else if isNew {
                        NewDot().padding(5)
                    }
                }
                .overlay(alignment: .bottom) {
                    if inProgress, let entry { ProgressStrip(fraction: entry.fraction) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(video.title)
                    .font(.sInter(14, .semibold))
                    .foregroundStyle(Color.sText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.sInter(12))
                    .foregroundStyle(Color.sText3)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(video.title)
        .accessibilityValue(spokenDetail)
    }

    private var spokenDetail: String {
        var parts = [detail]
        if isWatched {
            parts.append("Watched")
        } else if inProgress, let entry {
            parts.append(LibraryFormat.timeLeft(entry.remaining))
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Rows

/// A folder: its picture (or icon), name, and what's inside.
struct LibraryFolderRow: View {
    let folder: LibraryStore.Folder

    private var subtitle: String {
        if folder.isLocation {
            let count = folder.videoCount > 0
                ? (folder.videoCount == 1 ? "1 video" : "\(folder.videoCount) videos")
                : (folder.fileCount == 1 ? "1 item" : "\(folder.fileCount) items")
            return "Added location · \(count)"
        }
        if folder.fileCount == 0 { return "Empty" }
        let count = folder.videoCount == folder.fileCount
            ? (folder.videoCount == 1 ? "1 video" : "\(folder.videoCount) videos")
            : (folder.fileCount == 1 ? "1 item" : "\(folder.fileCount) items")
        return "\(count) · \(LibraryFormat.bytes(folder.size))"
    }

    var body: some View {
        HStack(spacing: 14) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .font(.sInter(15, .semibold))
                    .foregroundStyle(Color.sText)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.sInter(13))
                    .foregroundStyle(Color.sText3)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.sText3)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 66)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(folder.name)
        .accessibilityValue(subtitle)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var icon: some View {
        if folder.isLocation {
            LibraryIconTile(icon: .drive, tint: Color.sText2, fill: Color.sS3)
        } else if folder.name == "Downloads" {
            LibraryIconTile(icon: .downloads, tint: Color.sMint, fill: Color.sMint.opacity(0.18))
        } else if folder.name == "Imported" {
            LibraryIconTile(icon: .upload, tint: Brand.violet, fill: Brand.violet.opacity(0.2))
        } else if let cover = folder.coverVideo, folder.videoCount == folder.fileCount {
            VideoArt(url: cover, showsDuration: false)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            LibraryIconTile(icon: .folder, tint: Brand.teal, fill: Brand.teal.opacity(0.16))
        }
    }
}

/// A file: its picture (videos and images) or kind icon, name, kind, size and date.
struct LibraryFileRow: View {
    let file: LibraryStore.File

    private var kindName: String {
        switch file.kind {
        case .video: return "Video"
        case .audio: return "Audio"
        case .image: return "Image"
        case .document: return "Document"
        case .archive: return "Archive"
        }
    }

    private var subtitle: String {
        "\(kindName) · \(LibraryFormat.bytes(file.size)) · \(LibraryFormat.day(file.modified))"
    }

    var body: some View {
        HStack(spacing: 14) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                    .font(.sInter(15, .semibold))
                    .foregroundStyle(Color.sText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.sInter(13))
                    .foregroundStyle(Color.sText3)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 66)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(file.name)
        .accessibilityValue(subtitle)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var icon: some View {
        switch file.kind {
        case .video, .image:
            VideoArt(url: file.url, showsDuration: false, renderSize: CGSize(width: 88, height: 88))
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        case .audio:
            LibraryIconTile(icon: .music, tint: Brand.ember, fill: Brand.ember.opacity(0.16))
        case .archive:
            LibraryIconTile(icon: .fileZip, tint: Color.sAmber, fill: Color.sAmber.opacity(0.16))
        case .document:
            LibraryIconTile(icon: .file, tint: Color.sText2, fill: Color.sS3)
        }
    }
}

/// A tinted square with an icon, at the start of a row.
struct LibraryIconTile: View {
    let icon: Icon
    let tint: Color
    let fill: Color

    var body: some View {
        icon.view(22)
            .foregroundStyle(tint)
            .frame(width: 44, height: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fill))
    }
}

/// Rows in a rounded card, with dividers between them.
struct LibraryRowGroup<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder var row: (Item) -> Row

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Rectangle()
                        .fill(Color.sDivider)
                        .frame(height: 1)
                        .padding(.leading, 72)
                }
                row(item)
            }
        }
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.sS1))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.sDivider, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// A row that darkens while pressed.
struct LibraryRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.sS2 : Color.clear)
    }
}

// MARK: - Titles and chips

struct LibrarySectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center) {
            Text(title)
                .font(.sDisplay(21, .bold))
                .foregroundStyle(Color.sText)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            trailing()
        }
    }
}

extension LibrarySectionHeader where Trailing == EmptyView {
    init(title: String) {
        self.init(title: title, trailing: { EmptyView() })
    }
}

struct LibraryChip: View {
    let title: String
    var count: Int?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.sInter(14, .semibold))
                    .lineLimit(1)
                if let count {
                    Text("\(count)")
                        .font(.sInter(12, .bold))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(Capsule().fill(isSelected ? Color.sBg.opacity(0.12) : Color.sS3))
                }
            }
            .foregroundStyle(isSelected ? Color.sBg : Color.sText2)
            .padding(.leading, 14)
            .padding(.trailing, count == nil ? 14 : 8)
            .frame(height: 34)
            .background(Capsule().fill(isSelected ? Color.sText : Color.sS2))
            .overlay(Capsule().strokeBorder(isSelected ? Color.clear : Color.sBorder, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(count.map { "\($0)" } ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A round 44pt button with an icon, for the tops of library screens.
struct LibraryCircleIcon: View {
    let icon: Icon
    var overImage = false

    var body: some View {
        icon.view(20)
            .foregroundStyle(overImage ? Color.white : Color.sText)
            .frame(width: 44, height: 44)
            .background(Circle().fill(overImage ? Color.black.opacity(0.45) : Color.sS2))
            .overlay(Circle().strokeBorder(overImage ? Color.white.opacity(0.12) : Color.sBorder, lineWidth: 1))
            .contentShape(Circle())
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
            .scaleEffect(isPressed ? 0.97 : 1)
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
