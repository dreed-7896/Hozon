//
//  TimelineView.swift
//  IDownloader
//
//  Created by Даниил Виноградов on 26.03.2026.
//

import SwiftUI
import UIKit

/// The playback bar with the time played and the time left. Landscape puts the times at its
/// ends; portrait puts them under it. Dragging anywhere along it moves the position by how far
/// the finger moves, so small adjustments are easy.
struct TimelineView: View {
    enum Layout {
        /// Played time, bar, time left in one row.
        case inline
        /// The bar on top, the times under its ends.
        case stacked
    }

    let mediaLengthTime: TimeInterval
    @Binding var currentPlaybackTime: TimeInterval
    @Binding var isSeeking: Bool
    let availability: [Double]?
    let layout: Layout
    let onScrubChanged: (TimeInterval) -> Void
    let onScrubEnded: (TimeInterval) -> Void
    @State private var dragScrubState: DragScrubState?

    init(
        mediaLengthTime: TimeInterval,
        currentPlaybackTime: Binding<TimeInterval>,
        isSeeking: Binding<Bool>,
        availability: [Double]?,
        layout: Layout = .inline,
        onScrubChanged: @escaping (TimeInterval) -> Void = { _ in },
        onScrubEnded: @escaping (TimeInterval) -> Void = { _ in }
    ) {
        self.mediaLengthTime = mediaLengthTime
        _currentPlaybackTime = currentPlaybackTime
        _isSeeking = isSeeking
        self.availability = availability
        self.layout = layout
        self.onScrubChanged = onScrubChanged
        self.onScrubEnded = onScrubEnded
    }

    var body: some View {
        GeometryReader { geometry in
            timelineContent(width: geometry.size.width)
        }
        .frame(height: layout == .inline ? 34 : 48)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(played) of \(formattedTime(mediaLengthTime, maxTime: mediaLengthTime))")
        .accessibilityAdjustableAction { direction in
            let step: TimeInterval = direction == .increment ? 10 : -10
            let target = min(max(currentPlaybackTime + step, 0), mediaLengthTime)
            onScrubEnded(target)
        }
    }
}

private struct DragScrubState {
    var playbackTime: TimeInterval
    var translationX: Double
}

private extension TimelineView {
    var dragActivationDistance: Double { 4 }

    var isScrubbing: Bool { dragScrubState != nil }

    @ViewBuilder
    func timelineContent(width: Double) -> some View {
        Group {
            switch layout {
            case .inline:
                HStack(spacing: 14) {
                    Text(played)
                        .frame(minWidth: 44, alignment: .leading)
                    AVProgressView(value: progress, availability: availability, isActive: isScrubbing)
                    Text("−\(timeLeft)")
                        .foregroundStyle(Color.white.opacity(isScrubbing ? 1 : 0.72))
                        .frame(minWidth: 52, alignment: .trailing)
                }
            case .stacked:
                VStack(spacing: 4) {
                    AVProgressView(value: progress, availability: availability, isActive: isScrubbing)
                    HStack {
                        Text(played)
                        Spacer(minLength: 8)
                        Text("−\(timeLeft)")
                            .foregroundStyle(Color.white.opacity(isScrubbing ? 1 : 0.72))
                    }
                }
            }
        }
        .font(.sMono(12, .semibold))
        .monospacedDigit()
        .foregroundStyle(Color.white)
        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: dragActivationDistance)
                .onChanged { gesture in
                    guard var scrubState = dragScrubState else {
                        dragScrubState = DragScrubState(
                            playbackTime: currentPlaybackTime,
                            translationX: gesture.translation.width
                        )
                        isSeeking = true
                        UISelectionFeedbackGenerator().selectionChanged()
                        return
                    }

                    let translationDeltaX = gesture.translation.width - scrubState.translationX
                    scrubState.translationX = gesture.translation.width
                    scrubState.playbackTime = playbackTime(
                        currentTime: scrubState.playbackTime,
                        translationDeltaX: translationDeltaX,
                        width: width
                    )
                    dragScrubState = scrubState
                    currentPlaybackTime = scrubState.playbackTime
                    onScrubChanged(scrubState.playbackTime)
                }
                .onEnded { _ in
                    let playbackTime = dragScrubState?.playbackTime ?? currentPlaybackTime
                    dragScrubState = nil
                    isSeeking = false
                    onScrubEnded(playbackTime)
                }
        )
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: isScrubbing)
    }

    var progress: Double {
        guard mediaLengthTime > 0 else { return 0 }
        return min(max(currentPlaybackTime / mediaLengthTime, 0), 1)
    }

    func playbackTime(currentTime: TimeInterval, translationDeltaX: Double, width: Double) -> TimeInterval {
        guard width > 0, mediaLengthTime > 0 else { return currentPlaybackTime }
        let secondsPerPoint = mediaLengthTime / width
        return min(max(currentTime + translationDeltaX * secondsPerPoint, 0), mediaLengthTime)
    }

    var played: String {
        formattedTime(currentPlaybackTime, maxTime: mediaLengthTime)
    }

    var timeLeft: String {
        formattedTime(max(mediaLengthTime - currentPlaybackTime, 0), maxTime: mediaLengthTime)
    }

    func formattedTime(_ time: TimeInterval, maxTime: TimeInterval) -> String {
        let totalSeconds = max(Int(time.rounded(.down)), 0)
        let maxTotalSeconds = max(Int(maxTime.rounded(.down)), 0)

        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        let maxHours = maxTotalSeconds / 3600
        let maxMinutes = maxTotalSeconds / 60

        let paddedSeconds = String(format: "%02d", seconds)

        if maxHours > 0 {
            let hourWidth = max(String(maxHours).count, 1)
            let paddedHours = String(format: "%0*d", hourWidth, hours)
            let paddedMinutes = String(format: "%02d", minutes)
            return "\(paddedHours):\(paddedMinutes):\(paddedSeconds)"
        } else {
            let minuteWidth = max(String(maxMinutes).count, 1)
            let paddedMinutes = String(format: "%0*d", minuteWidth, minutes)
            return "\(paddedMinutes):\(paddedSeconds)"
        }
    }
}

/// The playback bar: thin with a small knob while playing, thicker with a bigger knob while it's
/// dragged. Torrent files show the pieces that haven't downloaded yet in coral.
struct AVProgressView: View {
    var value: Double
    var availability: [Double]?
    var isActive: Bool = false
    var tint: Color = .white

    var body: some View {
        let clampedValue = min(max(value, 0), 1)
        let barHeight: Double = isActive ? 8 : 4
        let knobSize: Double = isActive ? 20 : 14

        GeometryReader { geometry in
            let width = geometry.size.width
            let played = width * clampedValue

            ZStack(alignment: .leading) {
                track
                    .frame(height: barHeight)
                    .clipShape(Capsule())

                Capsule()
                    .fill(tint)
                    .frame(width: played, height: barHeight)

                Circle()
                    .fill(Color.white)
                    .frame(width: knobSize, height: knobSize)
                    .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                    .offset(x: min(max(played - knobSize / 2, 0), max(width - knobSize, 0)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(height: 22)
    }

    @ViewBuilder
    var track: some View {
        let available = Color.white.opacity(0.26)
        if let availability, !availability.isEmpty {
            HStack(spacing: 0) {
                ForEach(Array(availability.enumerated()), id: \.offset) { _, piece in
                    Rectangle()
                        .fill(piece == 1 ? available : Color.sCoral.opacity(0.55))
                }
            }
        } else {
            Rectangle().fill(available)
        }
    }
}
