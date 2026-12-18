//
//  SubtitleViews.swift
//  Hozon
//
//  The player's subtitle pieces: generated subtitles drawn over the video, the subtitles panel
//  (the file's own tracks, generated ones, making new ones, and the text size), and a small
//  status pill.
//

import SwiftUI
import SwiftVLC

/// Generated subtitles over the video, in step with playback.
struct GeneratedSubtitleOverlay: View {
    let player: Player
    @ObservedObject var job: SubtitleJob
    var fontSize: CGFloat = 18

    var body: some View {
        SwiftUI.TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            WithPerceptionTracking {
                if let cue = job.cues.cue(at: seconds(player.currentTime)) {
                    Text(cue.text)
                        .font(.system(size: fontSize, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .shadow(color: .black.opacity(0.9), radius: 2, y: 1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}

/// While subtitles are being made: "Making subtitles · 35%"; if it failed, why.
struct SubtitleStatusPill: View {
    @ObservedObject var job: SubtitleJob

    var body: some View {
        Group {
            switch job.state {
            case .preparing:
                label("Getting subtitles ready…", icon: "waveform")
            case .transcribing:
                label("Making subtitles · \(Int(job.progress * 100))%", icon: "waveform")
            case let .failed(message):
                label(message, icon: "exclamationmark.triangle.fill")
            default:
                EmptyView()
            }
        }
        .animation(.easeOut(duration: 0.2), value: job.state)
    }

    private func label(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.sInter(12, .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(0.4), in: Capsule())
    }
}

/// How big subtitles are drawn, for the file's own tracks and generated ones.
enum SubtitleSize: Int, CaseIterable {
    case small, medium, large

    var scale: Float {
        switch self {
        case .small: return 0.8
        case .medium: return 1
        case .large: return 1.3
        }
    }

    var title: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    /// The size of the "A" on its button.
    var glyphSize: CGFloat {
        switch self {
        case .small: return 12
        case .medium: return 15
        case .large: return 18
        }
    }
}

/// Subtitles: off, the file's own tracks, generated subtitles (with their progress while they're
/// made), making new ones, and the text size.
struct PlayerSubtitlePanel: View {
    let player: Player
    @ObservedObject var job: SubtitleJob
    @ObservedObject var service = SubtitleGenerationService.shared
    /// Generated subtitles are showing (instead of one of the file's tracks).
    let showsGenerated: Bool
    let canGenerate: Bool
    @Binding var size: SubtitleSize
    let onOff: () -> Void
    let onTrack: (Track) -> Void
    let onGenerated: () -> Void
    let title: (Track) -> String
    let onClose: () -> Void

    var body: some View {
        WithPerceptionTracking {
            VStack(alignment: .leading, spacing: 16) {
                PlayerPanelHeader(title: "Subtitles", onClose: onClose)

                VStack(spacing: 0) {
                    choiceRow("Off", selected: !isOn, action: onOff)
                    ForEach(player.subtitleTracks) { track in
                        PlayerPanelDivider()
                        choiceRow(title(track),
                                  selected: !showsGenerated && player.selectedSubtitleTrack?.id == track.id) {
                            onTrack(track)
                        }
                    }
                    if job.hasSubtitles || job.isRunning {
                        PlayerPanelDivider()
                        generatedRow
                    }
                }
                .playerPanelCard()

                generateSection

                sizeRow
            }
            .onAppear { if canGenerate { service.loadLanguages() } }
        }
    }

    private var isOn: Bool {
        (showsGenerated && (job.hasSubtitles || job.isRunning)) || player.selectedSubtitleTrack != nil
    }

    private var generatedTitle: String {
        let language = job.languageName.map { " · \($0)" } ?? ""
        return "Generated\(language)"
    }

    private var progressLabel: String {
        job.state == .preparing ? "Getting ready…" : "Making · \(Int(job.progress * 100))%"
    }

    private func choiceRow(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                PlayerRadioMark(selected: selected)
                Text(text)
                    .font(.sInter(15, .medium))
                    .foregroundStyle(Color.sText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var generatedRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button(action: onGenerated) {
                    HStack(spacing: 12) {
                        PlayerRadioMark(selected: showsGenerated)
                        Text(generatedTitle)
                            .font(.sInter(15, .medium))
                            .foregroundStyle(Color.sText)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HozonPressStyle())
                .accessibilityAddTraits(showsGenerated ? .isSelected : [])

                if job.isRunning {
                    Button { service.cancel(job) } label: {
                        Text("Stop")
                            .font(.sInter(13, .semibold))
                            .foregroundStyle(Color.sText)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(HozonPressStyle())
                    .accessibilityLabel("Stop making subtitles")
                }
            }
            if job.isRunning {
                HStack(spacing: 10) {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.sS3)
                            Capsule()
                                .fill(Color.sMint)
                                .frame(width: geometry.size.width * CGFloat(min(max(job.progress, 0), 1)))
                        }
                    }
                    .frame(height: 4)
                    Text(progressLabel)
                        .font(.sMono(11, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.sText2)
                        .lineLimit(1)
                }
                .padding(.leading, 30)
                .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, 14)
    }

    @ViewBuilder
    private var generateSection: some View {
        if !SubtitleGenerationService.isAvailable {
            note("Generating subtitles needs iOS 26 or later.")
        } else if !canGenerate {
            note("Subtitles can be generated for saved MP4 and MOV videos.")
        } else if job.isRunning {
            note("Made on this iPhone from the video's speech. They show while the rest is made.")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Menu {
                    if service.languages.isEmpty {
                        Text("Loading languages…")
                    } else {
                        ForEach(service.languages, id: \.identifier) { locale in
                            Button(SubtitleGenerationService.languageName(identifier: locale.identifier)) {
                                service.generate(job, locale: locale)
                                onGenerated()
                            }
                        }
                    }
                } label: {
                    PlayerPanelRow(systemName: "waveform",
                                   title: job.hasSubtitles ? "Generate again" : "Generate subtitles")
                }
                .menuOrder(.fixed)
                .playerPanelCard()
                note("Made on this iPhone from the video's speech.")
            }
        }
    }

    private var sizeRow: some View {
        HStack(spacing: 12) {
            Text("Text size")
                .font(.sInter(15, .medium))
                .foregroundStyle(Color.sText)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                ForEach(SubtitleSize.allCases, id: \.self) { option in
                    Button { size = option } label: {
                        Text("A")
                            .font(.system(size: option.glyphSize, weight: .semibold))
                            .foregroundStyle(option == size ? Color.sOnAccent : Color.sText2)
                            .frame(width: 44, height: 34)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(option == size ? Color.sMint : Color.clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HozonPressStyle())
                    .accessibilityLabel("\(option.title) text")
                    .accessibilityAddTraits(option == size ? .isSelected : [])
                }
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.sS2))
        }
        .padding(.leading, 4)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.sInter(12))
            .foregroundStyle(Color.sText3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}

/// A round choice mark: an accent dot when chosen, a thin ring otherwise.
struct PlayerRadioMark: View {
    let selected: Bool

    var body: some View {
        ZStack {
            if selected {
                Circle().fill(Color.sMint)
                Circle().fill(Color.white).frame(width: 7, height: 7)
            } else {
                Circle().strokeBorder(Color.sText3.opacity(0.7), lineWidth: 1.5)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}
