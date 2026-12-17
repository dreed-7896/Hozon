//
//  SubtitleViews.swift
//  Hozon
//
//  The player's subtitle pieces: generated subtitles drawn over the video, the subtitles menu
//  (the file's own tracks, generated ones, and making new ones), and a small status pill.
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

/// Subtitles: off, the file's own tracks, generated subtitles, and making new ones.
struct PlayerSubtitleMenu: View {
    let player: Player
    @ObservedObject var job: SubtitleJob
    @ObservedObject var service = SubtitleGenerationService.shared
    /// Generated subtitles are showing (instead of one of the file's tracks).
    let showsGenerated: Bool
    let canGenerate: Bool
    let onOff: () -> Void
    let onTrack: (Track) -> Void
    let onGenerated: () -> Void
    let title: (Track) -> String

    var body: some View {
        WithPerceptionTracking {
            Menu {
                Section("Subtitles") {
                    Toggle("Off", isOn: Binding(get: { !isOn }, set: { if $0 { onOff() } }))
                    ForEach(player.subtitleTracks) { track in
                        Toggle(title(track), isOn: Binding(
                            get: { !showsGenerated && player.selectedSubtitleTrack?.id == track.id },
                            set: { if $0 { onTrack(track) } }
                        ))
                    }
                    if job.hasSubtitles || job.isRunning {
                        Toggle(generatedTitle, isOn: Binding(get: { showsGenerated }, set: { if $0 { onGenerated() } }))
                    }
                }
                generateSection
            } label: {
                Image(systemName: isOn ? "captions.bubble.fill" : "captions.bubble")
                    .frame(width: 44, height: 44)
            }
            .menuOrder(.fixed)
            .accessibilityLabel("Subtitles")
            .onAppear { if canGenerate { service.loadLanguages() } }
        }
    }

    private var isOn: Bool {
        (showsGenerated && (job.hasSubtitles || job.isRunning)) || player.selectedSubtitleTrack != nil
    }

    private var generatedTitle: String {
        let language = job.languageName.map { " (\($0))" } ?? ""
        return job.isRunning ? "Generated\(language) · \(Int(job.progress * 100))%" : "Generated\(language)"
    }

    @ViewBuilder
    private var generateSection: some View {
        if !SubtitleGenerationService.isAvailable {
            Section("Generate subtitles") { Text("Needs iOS 26 or later") }
        } else if !canGenerate {
            Section("Generate subtitles") { Text("Works with saved MP4 and MOV videos") }
        } else if job.isRunning {
            Section("Making subtitles") {
                Button(role: .destructive) { service.cancel(job) } label: {
                    Label("Stop making subtitles", systemImage: "stop.circle")
                }
            }
        } else {
            Section {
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
                    Label(job.hasSubtitles ? "Generate again…" : "Generate subtitles…", systemImage: "waveform")
                }
            } footer: {
                Text("Made on this iPhone from the video's speech.")
            }
        }
    }
}
