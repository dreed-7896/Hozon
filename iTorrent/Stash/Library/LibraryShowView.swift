//
//  LibraryShowView.swift
//  Hozon
//
//  A show: its next episode's picture, a button that continues where you are, seasons, and the
//  episodes with what's watched and what's left. Hold an episode for its options.
//

import SwiftUI
import UIKit

/// What the show page asks its controller to do.
struct LibraryShowActions {
    var back: () -> Void
    var play: (LibraryStore.Video) -> Void
    var options: (LibraryStore.Video) -> Void
    var markAll: (LibraryStore.Show, _ watched: Bool) -> Void
    var deleteAll: (LibraryStore.Show) -> Void
}

struct LibraryShowScreen: View {
    let showID: String
    @ObservedObject var store: LibraryStore
    @ObservedObject var progress: PlaybackProgress
    let actions: LibraryShowActions

    @State private var season: Int? = nil

    private var show: LibraryStore.Show? { store.shows.first { $0.id == showID } }

    var body: some View {
        ZStack(alignment: .top) {
            Color.sBg.ignoresSafeArea()
            if let show {
                ScrollView {
                    page(show)
                }
                .ignoresSafeArea(edges: .top)
                topBar(show)
            } else {
                // Every episode is gone (deleted elsewhere).
                Text("No episodes left")
                    .font(.sInter(15))
                    .foregroundStyle(Color.sText3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: show == nil) { gone in
            if gone { actions.back() }
        }
    }

    private func page(_ show: LibraryStore.Show) -> some View {
        let next = show.upNext(progress)
        let seasons = show.seasons
        let selectedSeason = season ?? next?.season ?? seasons.first
        let episodes = show.episodes.filter { selectedSeason == nil || $0.season == selectedSeason }
        return VStack(alignment: .leading, spacing: 0) {
            hero(next ?? show.episodes[0])
            VStack(alignment: .leading, spacing: 18) {
                titleBlock(show)
                if let next { playButton(next, show: show) }
                if seasons.count > 1 { seasonChips(seasons, selected: selectedSeason) }
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(episodes) { episode in
                        LibraryEpisodeRow(video: episode, entry: progress.entry(for: episode.url),
                                          isNext: episode.id == next?.id)
                            .libraryTile(onTap: { actions.play(episode) }, onHold: { actions.options(episode) })
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, -78)
            .padding(.bottom, 40)
            .frame(maxWidth: 760, alignment: .leading)
        }
    }

    private func hero(_ episode: LibraryStore.Video) -> some View {
        VideoArt(url: episode.url, showsDuration: false, renderSize: VideoArt.heroSize)
            .frame(height: 300)
            .frame(maxWidth: .infinity)
            .overlay(
                LinearGradient(stops: [
                    .init(color: Color.sBg.opacity(0.35), location: 0),
                    .init(color: Color.sBg.opacity(0), location: 0.3),
                    .init(color: Color.sBg.opacity(0), location: 0.5),
                    .init(color: Color.sBg, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            )
            .clipped()
    }

    private func titleBlock(_ show: LibraryStore.Show) -> some View {
        let seasons = show.seasons
        var parts: [String] = []
        if seasons.count == 1, let first = seasons.first { parts.append("Season \(first)") }
        if seasons.count > 1 { parts.append("\(seasons.count) seasons") }
        parts.append(show.episodes.count == 1 ? "1 episode" : "\(show.episodes.count) episodes")
        parts.append(LibraryFormat.bytes(show.size))
        let subtitle = parts.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 4) {
            Text(show.title)
                .font(.sDisplay(34, .heavy))
                .tracking(-0.7)
                .foregroundStyle(Color.sText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.sInter(14))
                .foregroundStyle(Color.sText2)
        }
    }

    private func playButton(_ episode: LibraryStore.Video, show: LibraryStore.Show) -> some View {
        let label = episode.episodeLabel ?? episode.title
        let title: String
        if let entry = progress.entry(for: episode.url), progress.isInProgress(episode.url) {
            title = "Continue \(label) · \(LibraryFormat.timeLeft(entry.remaining))"
        } else if show.isFullyWatched(progress) {
            title = "Play again from \(label)"
        } else {
            title = "Play \(label)"
        }
        return Button {
            actions.play(episode)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "play.fill")
                    .font(.system(size: 15, weight: .bold))
                Text(title)
                    .font(.sInter(16, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(Color.sOnAccent)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Capsule().fill(Color.sMint))
            .contentShape(Capsule())
        }
        .buttonStyle(HozonPressStyle())
    }

    private func seasonChips(_ seasons: [Int], selected: Int?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(seasons, id: \.self) { number in
                    LibraryChip(title: "Season \(number)", isSelected: number == selected) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        season = number
                    }
                }
            }
            .padding(.horizontal, 20)
        }
        .padding(.horizontal, -20)
    }

    private func topBar(_ show: LibraryStore.Show) -> some View {
        HStack {
            Button {
                actions.back()
            } label: {
                LibraryCircleIcon(icon: .back, overImage: true)
            }
            .buttonStyle(HozonPressStyle())
            .accessibilityLabel("Back to Library")
            Spacer()
            Menu {
                if show.isFullyWatched(progress) {
                    Button { actions.markAll(show, false) } label: { Label("Mark all as unwatched", systemImage: "arrow.uturn.backward") }
                } else {
                    Button { actions.markAll(show, true) } label: { Label("Mark all as watched", systemImage: "checkmark.circle") }
                }
                Button(role: .destructive) { actions.deleteAll(show) } label: { Label("Delete all episodes", systemImage: "trash") }
            } label: {
                LibraryCircleIcon(icon: .more, overImage: true)
            }
            .accessibilityLabel("More")
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }
}

/// An episode: picture with its length (or how far in), number and name, and Watched or what's left.
private struct LibraryEpisodeRow: View {
    let video: LibraryStore.Video
    let entry: PlaybackProgress.Entry?
    let isNext: Bool

    private var inProgress: Bool { entry.map { !$0.watched && $0.position >= 10 } ?? false }

    private var title: String {
        let name = MediaTitle.episodeTitle(in: video.url.deletingPathExtension().lastPathComponent)
        guard let number = video.episode else { return name ?? video.title }
        return name.map { "\(number) · \($0)" } ?? "Episode \(number)"
    }

    var body: some View {
        HStack(spacing: 14) {
            VideoArt(url: video.url, showsDuration: !inProgress)
                .frame(width: 128, height: 72)
                .overlay(alignment: .bottom) {
                    if inProgress, let entry { ProgressStrip(fraction: entry.fraction) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.sMint, lineWidth: isNext && inProgress ? 2 : 0)
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.sInter(15, .semibold))
                    .foregroundStyle(Color.sText)
                    .lineLimit(2)
                status
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var status: some View {
        if entry?.watched == true {
            HStack(spacing: 5) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                Text("Watched")
                    .font(.sInter(13))
            }
            .foregroundStyle(Color.sText3)
        } else if inProgress, let entry {
            Text(LibraryFormat.timeLeft(entry.remaining))
                .font(.sMono(12, .semibold))
                .foregroundStyle(Color.sText2)
        } else {
            Text([LibraryFormat.detailWithoutEpisode(video.detail), LibraryFormat.bytes(video.size)].compactMap { $0 }.joined(separator: " · "))
                .font(.sInter(13))
                .foregroundStyle(Color.sText3)
                .lineLimit(1)
        }
    }
}
