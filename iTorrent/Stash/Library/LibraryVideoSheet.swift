//
//  LibraryVideoSheet.swift
//  Hozon
//
//  A video's options, from holding it in the library: resume or start over, mark it watched,
//  rename, move, share or delete it, and what it is (resolution, codecs, size, where it's from).
//

import AVFoundation
import CoreMedia
import SwiftUI
import UIKit

struct LibraryVideoSheetActions {
    var play: () -> Void
    var playFromStart: () -> Void
    var setWatched: (_ watched: Bool, _ duration: Double?) -> Void
    var rename: () -> Void
    var move: () -> Void
    var share: () -> Void
    var delete: () -> Void
}

struct LibraryVideoSheet: View {
    let video: LibraryStore.Video
    /// "Torrent · Downloads".
    let source: String
    @ObservedObject var progress: PlaybackProgress
    let actions: LibraryVideoSheetActions
    /// The content's height, so the sheet can fit it.
    var onHeight: (CGFloat) -> Void = { _ in }

    @State private var info = LibraryMediaInfo.Info()

    private var entry: PlaybackProgress.Entry? { progress.entry(for: video.url) }
    private var resumeAt: Double? { progress.resumePosition(for: video.url) }
    private var isWatched: Bool { progress.isWatched(video.url) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                playButtons
                actionList
                infoList
                deleteButton
            }
            .padding(.horizontal, 20)
            .padding(.top, 26)
            .padding(.bottom, 12)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { onHeight(proxy.size.height) }
                        .onChange(of: proxy.size.height) { onHeight($0) }
                }
            )
        }
        .background(Color.sS1.ignoresSafeArea())
        .task(id: video.url) {
            info = await LibraryMediaInfo.load(video.url)
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            VideoArt(url: video.url, showsDuration: false)
                .frame(width: 112, height: 63)
                .overlay(alignment: .bottom) {
                    if let entry, resumeAt != nil { ProgressStrip(fraction: entry.fraction) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(video.title)
                    .font(.sInter(17, .semibold))
                    .foregroundStyle(Color.sText)
                    .lineLimit(2)
                if let detail = detailLine {
                    Text(detail)
                        .font(.sInter(13))
                        .foregroundStyle(Color.sText3)
                        .lineLimit(1)
                }
                if let entry, resumeAt != nil {
                    Text(LibraryFormat.watched(entry))
                        .font(.sMono(12, .semibold))
                        .foregroundStyle(Color.sText2)
                } else if isWatched {
                    Text("Watched")
                        .font(.sMono(12, .semibold))
                        .foregroundStyle(Color.sText2)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// "2025 · 1080p · 42:10".
    private var detailLine: String? {
        let parts = [video.detail, info.duration.map(LibraryFormat.duration)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var playButtons: some View {
        if let resumeAt {
            HStack(spacing: 8) {
                sheetButton("Resume \(LibraryFormat.duration(resumeAt))", systemImage: "play.fill", prominent: true, action: actions.play)
                sheetButton("From start", systemImage: "arrow.counterclockwise", prominent: false, action: actions.playFromStart)
            }
        } else {
            sheetButton(isWatched ? "Play again" : "Play", systemImage: "play.fill", prominent: true, action: actions.play)
        }
    }

    private func sheetButton(_ title: String, systemImage: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .bold))
                Text(title)
                    .font(.sInter(15, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(prominent ? Color.sOnAccent : Color.sText)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(prominent ? Color.sMint : Color.sS2))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(prominent ? Color.clear : Color.sBorder, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(HozonPressStyle())
    }

    private var actionList: some View {
        VStack(spacing: 0) {
            actionRow(isWatched ? "Mark as unwatched" : "Mark as watched", icon: .checkCircle) {
                actions.setWatched(!isWatched, info.duration)
            }
            divider
            actionRow("Rename", icon: .edit, action: actions.rename)
            divider
            actionRow("Move to folder", icon: .folderOpen, action: actions.move)
            divider
            actionRow("Share", icon: .share, action: actions.share)
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.sS2))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.sDivider, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.sDivider)
            .frame(height: 1)
            .padding(.leading, 46)
    }

    private func actionRow(_ title: String, icon: Icon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon.view(20)
                    .foregroundStyle(Color.sText2)
                Text(title)
                    .font(.sInter(15, .medium))
                    .foregroundStyle(Color.sText)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(LibraryRowStyle())
    }

    private var infoList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let videoInfo = info.video { infoRow("Video", videoInfo) }
            if let audioInfo = info.audio { infoRow("Audio", audioInfo) }
            infoRow("Size", "\(LibraryFormat.bytes(video.size)) · Added \(LibraryFormat.day(video.added).lowercasedFirstWordIfRelative)")
            infoRow("From", source)
            infoRow("File", video.fileName)
        }
        .padding(.horizontal, 4)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label.uppercased())
                .font(.sMono(11, .semibold))
                .tracking(0.6)
                .foregroundStyle(Color.sText3)
                .frame(width: 84, alignment: .leading)
            Text(value)
                .font(.sInter(13))
                .foregroundStyle(Color.sText2)
                .lineLimit(2)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var deleteButton: some View {
        Button(action: actions.delete) {
            HStack(spacing: 8) {
                Icon.delete.view(18)
                Text("Delete video")
                    .font(.sInter(15, .semibold))
            }
            .foregroundStyle(Color.sCoral)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.sCoral.opacity(0.14)))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(HozonPressStyle())
    }
}

private extension String {
    /// "Today" reads as "today" after "Added"; dates stay as they are.
    var lowercasedFirstWordIfRelative: String {
        self == "Today" || self == "Yesterday" ? lowercased() : self
    }
}

/// What a video file is: its picture size and codec, its sound, and its length.
enum LibraryMediaInfo {
    struct Info: Equatable {
        var video: String?
        var audio: String?
        var duration: Double?
    }

    static func load(_ url: URL) async -> Info {
        var info = Info()
        info.duration = await ThumbnailProvider.shared.duration(of: url)
        // AVFoundation reads MP4, MOV and M4V; other containers just show their length.
        let asset = AVURLAsset(url: url)
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let values = try? await track.load(.naturalSize, .preferredTransform, .formatDescriptions) {
            let frame = CGRect(origin: .zero, size: values.0).applying(values.1)
            var parts = ["\(Int(abs(frame.width).rounded())) × \(Int(abs(frame.height).rounded()))"]
            if let format = values.2.first { parts.append(codecName(CMFormatDescriptionGetMediaSubType(format))) }
            info.video = parts.joined(separator: " · ")
        }
        if let track = try? await asset.loadTracks(withMediaType: .audio).first {
            var parts: [String] = []
            if let formats = try? await track.load(.formatDescriptions), let format = formats.first {
                parts.append(codecName(CMFormatDescriptionGetMediaSubType(format)))
                if let description = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
                    parts.append(channelName(Int(description.pointee.mChannelsPerFrame)))
                }
            }
            if let code = try? await track.load(.languageCode), code != "und",
               let language = Locale.current.localizedString(forLanguageCode: code) {
                parts.append(language)
            }
            if !parts.isEmpty { info.audio = parts.joined(separator: " · ") }
        }
        return info
    }

    private static func codecName(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> UInt32($0)) }
        let text = String(bytes: bytes, encoding: .ascii) ?? ""
        let names: [String: String] = [
            "avc1": "H.264", "avc3": "H.264", "hvc1": "HEVC", "hev1": "HEVC", "dvh1": "Dolby Vision",
            "dvhe": "Dolby Vision", "av01": "AV1", "vp09": "VP9", "vp08": "VP8", "mp4v": "MPEG-4",
            "jpeg": "Motion JPEG", "apch": "ProRes", "apcn": "ProRes", "apcs": "ProRes", "apco": "ProRes",
            "ap4h": "ProRes", "aac ": "AAC", "mp4a": "AAC", "ac-3": "Dolby Digital", "ec-3": "Dolby Digital Plus",
            "alac": "ALAC", ".mp3": "MP3", "opus": "Opus", "fLaC": "FLAC", "lpcm": "PCM"
        ]
        return names[text] ?? text.trimmingCharacters(in: .whitespaces).uppercased()
    }

    private static func channelName(_ channels: Int) -> String {
        switch channels {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(channels) channels"
        }
    }
}
