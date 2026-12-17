//
//  VLCPlayerViewController.swift
//  IDownloader
//
//  Created by Даниил Виноградов on 21.03.2026.
//

import Combine
import MvvmFoundation
import SwiftUI
import UIKit
import AVKit
import MediaPlayer
import SwiftVLC

private extension Float {
    /// "1×", "1.25×", "0.5×".
    var formattedRate: String {
        String(format: "%g", self) + "×"
    }
}

class VLCPlayerViewController: BaseHostingController<VLCPlayerViewController.Body>, MvvmViewControllerProtocol {
    var viewModel: VLCPlayerViewModel
    private var disposeBag = DisposeBag() // [AnyCancellable] = []
    private let volumeView = MPVolumeView(frame: CGRect(x: -200, y: -200, width: 160, height: 40))
    private var originalBrightness: CGFloat?
    private var originalIdleTimerDisabled = false
    private var originalOrientation: UIInterfaceOrientation = .portrait

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        viewModel.isLandscape ? .landscape : .portrait
    }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        viewModel.isLandscape ? .landscapeRight : .portrait
    }

    override var useMarqueeLabel: Bool { true }

    required init(viewModel: VLCPlayerViewModel) {
        self.viewModel = viewModel
        super.init(rootView: Body(viewModel: viewModel))
    }

    @available(*, unavailable)
    @MainActor @preconcurrency dynamic required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = viewModel.displayTitle
        navigationItem.largeTitleDisplayMode = .never
        overrideUserInterfaceStyle = .dark

        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: [])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {}

        navigationItem.rightBarButtonItem = .init(systemItem: .close, primaryAction: .init { [unowned self] _ in
            dismiss()
        })

        volumeView.alpha = 0.01
        view.addSubview(volumeView)
        disposeBag.bind {
            viewModel.$showOverlay.sink { [weak self] _ in
                self?.navigationController?.setNavigationBarHidden(true, animated: false)
            }
            viewModel.$url.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.title = self?.viewModel.displayTitle }
            // Keep the chosen orientation when moving to the next or previous video.
            viewModel.$url.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.rotatePlayer() }
            viewModel.$isLandscape.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.rotatePlayer() }
            viewModel.closeSignal.sink { [weak self] _ in self?.dismiss(animated: true) }
            viewModel.volumeSignal.sink { [weak self] volume in
                guard let slider = self?.volumeView.subviews.compactMap({ $0 as? UISlider }).first else { return }
                slider.setValue(volume, animated: false)
                slider.sendActions(for: .valueChanged)
                slider.sendActions(for: .touchUpInside)
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
        navigationController?.setToolbarHidden(true, animated: false)
        originalBrightness = view.window?.windowScene?.screen.brightness ?? UIScreen.main.brightness
        originalOrientation = presentingViewController?.view.window?.windowScene?.interfaceOrientation
            ?? navigationController?.presentingViewController?.view.window?.windowScene?.interfaceOrientation ?? .portrait
        originalIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        rotatePlayer()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let insets = view.window?.safeAreaInsets ?? .zero
        guard viewModel.playerSafeAreaInsets != insets else { return }
        // Publish outside UIKit's layout pass to avoid invalidating SwiftUI mid-layout.
        DispatchQueue.main.async { [weak self] in
            self?.viewModel.playerSafeAreaInsets = insets
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if let originalBrightness { UIScreen.main.brightness = originalBrightness }
        UIApplication.shared.isIdleTimerDisabled = originalIdleTimerDisabled
        #if !os(visionOS)
        if let scene = presentingViewController?.view.window?.windowScene ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let orientation: UIInterfaceOrientationMask = originalOrientation.isLandscape ? .landscape : .portrait
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation))
        }
        #endif
    }

    private func rotatePlayer() {
        #if !os(visionOS)
        setNeedsUpdateOfSupportedInterfaceOrientations()
        navigationController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: supportedInterfaceOrientations))
        #endif
    }

    struct Body: View {
        @ObservedObject var viewModel: VLCPlayerViewModel
        var body: some View { VLCPlayerView(viewModel: viewModel).environment(\.colorScheme, .dark) }
    }

    struct VLCPlayerView: View {
        @ObservedObject var viewModel: VLCPlayerViewModel
        @State private var player = Player()
        @State private var currentPlaybackTime: TimeInterval = 0
        @State private var mediaTimeDuration: TimeInterval = 0
        @State private var isSeeking: Bool = false
        @State private var swipeSeekStart: TimeInterval?
        @State private var swipeSeekOffset: TimeInterval = 0
        @State private var isHoldingDoubleSpeed = false
        @State private var isMuted = false
        @State private var verticalStartValue: CGFloat = 0
        @State private var gestureHUD: String?
        @State private var gestureHUDIcon = "sun.max.fill"
        /// Brightness or volume while a vertical swipe adjusts it, drawn as a level bar.
        @State private var gestureLevel: Double?
        /// The side indicator for double-tap skips; repeated taps add up.
        @State private var tapSkip: TapSkip?
        /// Bumped whenever a control is used, so the controls stay up a little longer.
        @State private var interactionTick = 0
        @State private var clock = PlaybackClock()
        @State private var wasPlayingBeforeBackground = false
        @State private var playbackError: String?
        @State private var fitMode: VideoFitMode = .fullWidth
        @State private var subtitlesDisabled = false
        @State private var preferredSubtitleLanguage: String?
        /// Generated subtitles for the current video (saved or being made).
        @State private var subtitleJob: SubtitleJob?
        /// Show generated subtitles rather than one of the file's own tracks.
        @State private var showsGeneratedSubtitles = true
        @State private var controlRegions: [CGRect] = []
        @State private var playbackRate: Float = 1
        @State private var didStartPlayback = false
        @State private var isRestoringPlayback = false
        @State private var pendingPausedSeekRefreshTime: TimeInterval?
        @State private var remoteCommands = RemoteCommandController()
        @Namespace private var glassNamespace
        private let playbackRates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
        private let nowPlayingCenter = MPNowPlayingInfoCenter.default()

        var body: some View {
            WithPerceptionTracking {
                content
            }
            .task(id: viewModel.url) {
                await preparePlaybackIfNeeded()
            }
            .task {
                await observePlayerEvents()
            }
            .onAppear {
                configureRemoteCommandCenter()
            }
            .onDisappear {
                tearDownPlayback()
            }
            .onChange(of: playbackRate) { newRate in
                setPlaybackRate(isHoldingDoubleSpeed ? 2 : newRate)
                interactionTick += 1
            }
            .onChange(of: isMuted) {
                player.isMuted = $0
                interactionTick += 1
            }
            .onChange(of: fitMode) { _ in interactionTick += 1 }
            .onChange(of: viewModel.showOverlay) { visible in
                // While the controls are hidden the clock is refreshed rarely; catch up when they show.
                if visible, !isSeeking { currentPlaybackTime = clock.time }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                restorePlaybackAfterForeground()
            }
            .onReceive(NotificationCenter.default.publisher(for: .appDidUnlock)) { _ in
                restorePlaybackAfterForeground()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                wasPlayingBeforeBackground = wasPlayingBeforeBackground || player.isPlaying
                resetGestures()
                player.pause()
                updateNowPlayingPlaybackState()
            }
            .alert("Unable to play video", isPresented: Binding(get: { playbackError != nil }, set: { if !$0 { playbackError = nil } })) {
                Button("Close") { viewModel.closeSignal.send() }
                if viewModel.hasNext { Button("Next video") { viewModel.moveInPlaylist(by: 1) } }
            } message: {
                Text(playbackError ?? "")
            }
        }
    }
}

private enum VideoFitMode: Int, CaseIterable {
    case fullWidth, safeWidth, fullHeight

    var title: String {
        switch self {
        case .fullWidth: return "Full width"
        case .safeWidth: return "Safe width"
        case .fullHeight: return "Full height"
        }
    }

    var next: VideoFitMode {
        Self(rawValue: (rawValue + 1) % Self.allCases.count) ?? .fullWidth
    }
}

// MARK: - Overlay State
private extension VLCPlayerViewController.VLCPlayerView {
    var showOverlay: Bool { viewModel.showOverlay }

    var showsPlayingState: Bool {
        isRestoringPlayback ? false : player.isPlaying
    }

    /// A horizontal swipe on the video is seeking.
    var isSwipeSeeking: Bool { swipeSeekStart != nil }

    /// The playback bar is being dragged.
    var isScrubbingTimeline: Bool { isSeeking && !isSwipeSeeking }

    /// Swiping to seek clears the screen so the picture shows.
    var isOverlayVisible: Bool { showOverlay && !isSwipeSeeking }

    var autoHideKey: AutoHideKey {
        AutoHideKey(visible: showOverlay, playing: showsPlayingState, busy: isSeeking, tick: interactionTick)
    }

    /// Controls fade out after a few seconds of playback without a touch.
    func autoHideOverlay() async {
        guard showOverlay, showsPlayingState, !isSeeking else { return }
        try? await Task.sleep(for: .seconds(3.5))
        guard !Task.isCancelled, showOverlay, showsPlayingState, !isSeeking else { return }
        withAnimation(.easeOut(duration: 0.3)) { viewModel.showOverlay = false }
    }
}

private struct AutoHideKey: Equatable {
    var visible: Bool
    var playing: Bool
    var busy: Bool
    var tick: Int
}

private struct TapSkip: Equatable {
    var forward: Bool
    var seconds: Int
    var token: Int
}

/// Playback bookkeeping that changes many times a second but isn't drawn directly. It lives
/// outside SwiftUI state so updating it doesn't redraw the player.
private final class PlaybackClock {
    /// The latest playback time, from the player or from a seek.
    var time: TimeInterval = 0
    /// The last seek, to ignore stale time reports that arrive just after it.
    var lastSeekAt: CFTimeInterval = 0
    var lastSeekTarget: TimeInterval = 0
    /// When the lock screen's now-playing info was last refreshed.
    var nowPlayingUpdatedAt: CFTimeInterval = 0
    /// Dragging: the last quick seek sent to the player and the newest target waiting its turn.
    var lastScrubSeekAt: CFTimeInterval = 0
    var pendingScrubTarget: TimeInterval?
    var scrubFlush: Task<Void, Never>?
}

// MARK: - Layout
private extension VLCPlayerViewController.VLCPlayerView {
    var content: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                videoOutput(in: geometry.size)
                generatedSubtitles(in: geometry.size)
                gestureSurface
                overlayLayer
                    .opacity(isOverlayVisible ? 1 : 0)
                    .allowsHitTesting(isOverlayVisible)
                    .animation(.easeInOut(duration: 0.22), value: isOverlayVisible)
                gestureIndicators
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .coordinateSpace(name: "playerSurface")
            .onPreferenceChange(PlayerControlAreaKey.self) { controlRegions = $0 }
            .clipped()
        }
        .ignoresSafeArea()
        .task(id: autoHideKey) { await autoHideOverlay() }
    }

    /// The controls stay in place and fade, so menus keep their anchor and nothing is rebuilt.
    var overlayLayer: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .center)
                .opacity(isScrubbingTimeline ? 0 : 1)
                .allowsHitTesting(false)
            LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            overlayHeader
                .playerControlArea()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .opacity(isScrubbingTimeline ? 0 : 1)
            CompatibilityGlassContainer(spacing: 24) { overlayButtons.playerControlArea() }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .opacity(isScrubbingTimeline ? 0 : 1)
            bottomControls
                .playerControlArea()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .animation(.easeInOut(duration: 0.2), value: isScrubbingTimeline)
        .simultaneousGesture(TapGesture().onEnded { interactionTick += 1 })
    }

    var gestureSurface: some View {
        PlayerGestureSurface(
            protectedRegions: showOverlay ? controlRegions : [],
            onTap: {
                withAnimation(.easeInOut(duration: 0.2)) { viewModel.showOverlay.toggle() }
            },
            onSeekBegan: beginSwipeSeek,
            onSeekChanged: updateSwipeSeek,
            onSeekEnded: endSwipeSeek,
            onHoldChanged: setHoldingDoubleSpeed,
            onVerticalBegan: beginVerticalGesture,
            onVerticalChanged: updateVerticalGesture,
            onVerticalEnded: endVerticalGesture,
            onDoubleTap: doubleTapSkip,
            onClose: { viewModel.closeSignal.send() }
        )
    }

    var overlayHeader: some View {
        HStack(alignment: .top, spacing: 10) {
            Button { viewModel.closeSignal.send() } label: {
                Icon.close.view(22)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close video")
            .compatibilityGlassEffect(isClear: true, interactive: true)

            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.displayTitle)
                    .font(.sInter(17, .semibold))
                    .lineLimit(1)
                if let subtitle = headerSubtitle {
                    Text(subtitle)
                        .font(.sInter(12, .medium))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }
                if let subtitleJob { SubtitleStatusPill(job: subtitleJob) }
            }
            .padding(.top, 3)
            .frame(maxWidth: .infinity, alignment: .leading)

            if let download = viewModel.downloadAction {
                Button {
                    download()
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    showHUD("Saving to Downloads", icon: "arrow.down.circle.fill")
                } label: {
                    Icon.downloads.view(20)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Download video")
                .compatibilityGlassEffect(isClear: true, interactive: true)
            }
            if let subtitleJob {
                PlayerSubtitleMenu(
                    player: player,
                    job: subtitleJob,
                    showsGenerated: showsGeneratedSubtitles,
                    canGenerate: SubtitleGenerationService.canGenerate(for: viewModel.url),
                    onOff: {
                        subtitlesDisabled = true
                        preferredSubtitleLanguage = nil
                        showsGeneratedSubtitles = false
                        player.selectedSubtitleTrack = nil
                    },
                    onTrack: { track in
                        subtitlesDisabled = false
                        showsGeneratedSubtitles = false
                        preferredSubtitleLanguage = track.language
                        player.selectedSubtitleTrack = track
                    },
                    onGenerated: {
                        subtitlesDisabled = false
                        showsGeneratedSubtitles = true
                        player.selectedSubtitleTrack = nil
                    },
                    title: subtitleTitle
                )
                .compatibilityGlassEffect(isClear: true, interactive: true)
            }
            moreMenu
        }
        .foregroundStyle(.white)
        .tint(.white)
        .padding(.leading, viewModel.playerSafeAreaInsets.left + 16)
        .padding(.trailing, viewModel.playerSafeAreaInsets.right + 16)
        .padding(.top, viewModel.playerSafeAreaInsets.top + 10)
    }

    /// Speed, audio track, video fit and mute.
    var moreMenu: some View {
        Menu {
            Menu {
                Picker("Playback Speed", selection: $playbackRate) {
                    ForEach(playbackRates, id: \.self) { rate in
                        Text(rate.formattedRate).tag(rate)
                    }
                }
            } label: {
                Label("Speed: \(playbackRate.formattedRate)", systemImage: "speedometer")
            }
            if player.audioTracks.count > 1 {
                Menu {
                    ForEach(player.audioTracks) { track in
                        Toggle(subtitleTitle(track), isOn: Binding(
                            get: { player.selectedAudioTrack?.id == track.id },
                            set: { if $0 { player.selectedAudioTrack = track } }
                        ))
                    }
                } label: {
                    Label("Audio: \(player.selectedAudioTrack.map(subtitleTitle) ?? "Off")", systemImage: "waveform")
                }
            }
            Menu {
                Picker("Video Fit", selection: $fitMode) {
                    ForEach(VideoFitMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            } label: {
                Label("Fit: \(fitMode.title)", systemImage: "aspectratio")
            }
            Toggle(isOn: $isMuted) {
                Label("Mute", systemImage: "speaker.slash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: 44, height: 44)
        }
        .menuOrder(.fixed)
        .accessibilityLabel("More")
        .compatibilityGlassEffect(isClear: true, interactive: true)
    }

    var bottomControls: some View {
        CompatibilityGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                TimelineView(
                    mediaLengthTime: mediaTimeDuration,
                    currentPlaybackTime: $currentPlaybackTime,
                    isSeeking: $isSeeking,
                    availability: viewModel.segmentedProgress,
                    onScrubChanged: { scrub(to: $0) },
                    onScrubEnded: { finishScrub(at: $0) }
                )
                .compatibilityGlassID("timeline", in: glassNamespace)

                Button {
                    fitMode = fitMode.next
                    showHUD(fitMode.title, icon: "aspectratio")
                } label: {
                    Image(systemName: "aspectratio").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Video fit: \(fitMode.title). Tap for \(fitMode.next.title).")
                .compatibilityGlassEffect(isClear: true, interactive: true)

                Button { viewModel.isLandscape.toggle() } label: {
                    Image(systemName: "rotate.right").frame(width: 44, height: 44)
                }
                .accessibilityLabel(viewModel.isLandscape ? "Rotate to portrait" : "Rotate to landscape")
                .compatibilityGlassEffect(isClear: true, interactive: true)
            }
            .foregroundStyle(.white)
            .font(.system(size: 17, weight: .medium))
        }
        .padding(.leading, viewModel.playerSafeAreaInsets.left + 16)
        .padding(.trailing, viewModel.playerSafeAreaInsets.right + 16)
        .padding(.bottom, viewModel.playerSafeAreaInsets.bottom + 10)
    }

    var gestureIndicators: some View {
        ZStack {
            VStack(spacing: 8) {
                if isSwipeSeeking { swipeSeekPill.transition(.opacity) }
                if isHoldingDoubleSpeed {
                    Label("2× Speed", systemImage: "forward.fill")
                        .font(.sInter(14, .semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.45), in: Capsule())
                        .transition(.opacity)
                }
                if gestureHUD != nil { hudPill.transition(.opacity) }
            }
            .padding(.top, viewModel.playerSafeAreaInsets.top + 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            if isSwipeSeeking { swipeSeekProgressLine.transition(.opacity) }
            if let tapSkip { tapSkipIndicator(tapSkip).transition(.opacity) }
            if isLoadingMedia, !isOverlayVisible {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
            }
        }
        .foregroundStyle(.white)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.18), value: isSwipeSeeking)
        .animation(.easeOut(duration: 0.18), value: isHoldingDoubleSpeed)
        .animation(.easeOut(duration: 0.18), value: gestureHUD)
        .animation(.easeOut(duration: 0.18), value: tapSkip)
    }

    /// Where a swipe will land: small and at the top, so the picture stays clear.
    var swipeSeekPill: some View {
        VStack(spacing: 2) {
            Text("\(playbackTimeLabel(currentPlaybackTime)) / \(playbackTimeLabel(mediaTimeDuration))")
                .font(.sInter(17, .semibold))
            Text(seekOffsetLabel(swipeSeekOffset))
                .font(.sInter(13, .medium))
                .foregroundStyle(.white.opacity(0.7))
        }
        .monospacedDigit()
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// A thin bar along the bottom edge while swiping.
    var swipeSeekProgressLine: some View {
        let fraction = mediaTimeDuration > 0 ? min(max(currentPlaybackTime / mediaTimeDuration, 0), 1) : 0
        return GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(.white).frame(width: geometry.size.width * fraction)
            }
        }
        .frame(height: 4)
        .padding(.leading, viewModel.playerSafeAreaInsets.left + 20)
        .padding(.trailing, viewModel.playerSafeAreaInsets.right + 20)
        .padding(.bottom, viewModel.playerSafeAreaInsets.bottom + 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    /// Brightness and volume as a level bar; other messages as text.
    var hudPill: some View {
        HStack(spacing: 10) {
            Image(systemName: gestureHUDIcon)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 22)
            if let gestureLevel {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white).frame(width: geometry.size.width * min(max(gestureLevel, 0), 1))
                    }
                }
                .frame(width: 120, height: 5)
            } else if let gestureHUD {
                Text(gestureHUD)
                    .font(.sInter(15, .semibold))
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(.black.opacity(0.45), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(gestureHUD ?? "")
    }

    /// Double tap on a side: a round badge on that side, adding up with each tap.
    func tapSkipIndicator(_ skip: TapSkip) -> some View {
        VStack(spacing: 6) {
            Image(systemName: skip.forward ? "forward.fill" : "backward.fill")
                .font(.system(size: 22, weight: .semibold))
            Text("\(skip.forward ? "+" : "−")\(skip.seconds)s")
                .font(.sInter(14, .semibold))
                .monospacedDigit()
        }
        .frame(width: 92, height: 92)
        .background(.black.opacity(0.35), in: Circle())
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: skip.forward ? .trailing : .leading)
        .padding(.leading, viewModel.playerSafeAreaInsets.left + 36)
        .padding(.trailing, viewModel.playerSafeAreaInsets.right + 36)
    }

    var overlayButtons: some View {
        HStack(spacing: viewModel.playlist.count > 1 ? 16 : 28) {
            if viewModel.playlist.count > 1 {
                PlayerButton(size: .small, imageName: "backward.end.fill") {
                    viewModel.moveInPlaylist(by: -1)
                }
                .disabled(!viewModel.hasPrevious)
                .opacity(viewModel.hasPrevious ? 1 : 0.35)
                .accessibilityLabel("Previous video")
                .compatibilityGlassID("previous", in: glassNamespace)
            }

            PlayerButton(size: .small, imageName: "gobackward.10") {
                skip(by: -10)
            }
            .disabled(mediaTimeDuration <= 0)
            .accessibilityLabel("Back 10 seconds")
            .compatibilityGlassID("skipBack", in: glassNamespace)

            ZStack {
                PlayerButton(size: .big, imageName: showsPlayingState ? "pause.fill" : "play.fill") {
                    guard !isRestoringPlayback else { return }
                    togglePlayback()
                }
                .opacity(isLoadingMedia ? 0 : 1)
                if isLoadingMedia {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                        .frame(width: 70, height: 70)
                }
            }
            .accessibilityLabel(isLoadingMedia ? "Loading" : (showsPlayingState ? "Pause" : "Play"))
            .compatibilityGlassID("playPause", in: glassNamespace)

            PlayerButton(size: .small, imageName: "goforward.10") {
                skip(by: 10)
            }
            .disabled(mediaTimeDuration <= 0)
            .accessibilityLabel("Forward 10 seconds")
            .compatibilityGlassID("skipForward", in: glassNamespace)

            if viewModel.playlist.count > 1 {
                PlayerButton(size: .small, imageName: "forward.end.fill") {
                    viewModel.moveInPlaylist(by: 1)
                }
                .disabled(!viewModel.hasNext)
                .opacity(viewModel.hasNext ? 1 : 0.35)
                .accessibilityLabel("Next video")
                .compatibilityGlassID("next", in: glassNamespace)
            }
        }
    }

    /// Opening or buffering before the first frame (web streams take a moment).
    var isLoadingMedia: Bool {
        guard playbackError == nil else { return false }
        return player.state == .opening || player.state == .buffering
    }

    var headerSubtitle: String? {
        var parts: [String] = []
        if let detail = viewModel.displayDetail { parts.append(detail) }
        if viewModel.playlist.count > 1 { parts.append("\(viewModel.playlistIndex + 1) of \(viewModel.playlist.count)") }
        if viewModel.isRemote, let host = viewModel.url.host {
            parts.append(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
        }
        if playbackRate != 1 { parts.append(playbackRate.formattedRate) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Video Fit and Subtitles
private extension VLCPlayerViewController.VLCPlayerView {
    var videoAspect: CGFloat {
        if let size = player.videoSize, size.width > 0, size.height > 0 {
            return size.width / size.height
        }
        if let track = player.videoTracks.first, let width = track.width, let height = track.height, width > 0, height > 0 {
            return CGFloat(width) / CGFloat(height)
        }
        return 16 / 9
    }

    /// Where the picture is drawn, in screen points (it can extend past the screen when filling).
    func videoRect(in screen: CGSize) -> CGRect {
        let insets = viewModel.playerSafeAreaInsets
        let safe = fitMode == .safeWidth
        let width = max(1, screen.width - (safe ? insets.left + insets.right : 0))
        let height = max(1, screen.height - (safe ? insets.top + insets.bottom : 0))
        let videoWidth = fitMode == .fullHeight ? height * videoAspect : width
        let videoHeight = fitMode == .fullHeight ? height : width / videoAspect
        let centerX = (safe ? insets.left : 0) + width / 2
        let centerY = (safe ? insets.top : 0) + height / 2
        return CGRect(x: centerX - videoWidth / 2, y: centerY - videoHeight / 2, width: videoWidth, height: videoHeight)
    }

    /// Generated subtitles near the bottom of the picture, lifted above the controls when they show.
    @ViewBuilder
    func generatedSubtitles(in screen: CGSize) -> some View {
        if let subtitleJob, showsGeneratedSubtitles {
            let picture = videoRect(in: screen).intersection(CGRect(origin: .zero, size: screen))
            let controls: CGFloat = isOverlayVisible ? viewModel.playerSafeAreaInsets.bottom + 76 : viewModel.playerSafeAreaInsets.bottom + 8
            let bottom = min(picture.maxY - max(picture.height * 0.06, 12), screen.height - controls)
            GeneratedSubtitleOverlay(player: player, job: subtitleJob, fontSize: screen.width > screen.height ? 21 : 17)
                .frame(maxWidth: max(picture.width * 0.9, 200))
                .frame(width: screen.width, height: max(bottom, 1), alignment: .bottom)
                .frame(width: screen.width, height: screen.height, alignment: .top)
                .animation(.easeOut(duration: 0.2), value: isOverlayVisible)
        }
    }

    func videoOutput(in screen: CGSize) -> some View {
        let insets = viewModel.playerSafeAreaInsets
        let safe = fitMode == .safeWidth
        let width = max(1, screen.width - (safe ? insets.left + insets.right : 0))
        let height = max(1, screen.height - (safe ? insets.top + insets.bottom : 0))
        let videoWidth = fitMode == .fullHeight ? height * videoAspect : width
        let videoHeight = fitMode == .fullHeight ? height : width / videoAspect
        return VideoView(player)
            .frame(width: videoWidth, height: videoHeight)
            .frame(width: width, height: height, alignment: .center)
            .clipped()
            .position(x: (safe ? insets.left : 0) + width / 2, y: (safe ? insets.top : 0) + height / 2)
    }

    func subtitleTitle(_ track: Track) -> String {
        let name = track.trackDescription ?? track.name
        guard let language = track.language,
              let title = Locale.current.localizedString(forLanguageCode: language),
              !name.localizedCaseInsensitiveContains(title) else { return name }
        return "\(name) · \(title)"
    }

    /// Generated subtitles are showing, so the file's own track stays off.
    var showsGeneratedNow: Bool {
        showsGeneratedSubtitles && (subtitleJob.map { $0.hasSubtitles || $0.isRunning } ?? false)
    }

    func applySubtitlePreference() {
        if subtitlesDisabled || showsGeneratedNow {
            if player.selectedSubtitleTrack != nil { player.selectedSubtitleTrack = nil }
        } else if let language = preferredSubtitleLanguage,
                  player.selectedSubtitleTrack?.language != language,
                  let track = player.subtitleTracks.first(where: { $0.language == language }) {
            player.selectedSubtitleTrack = track
        }
    }
}

// MARK: - Playback Lifecycle
private extension VLCPlayerViewController.VLCPlayerView {
    func preparePlaybackIfNeeded() async {
        resetGestures()
        didStartPlayback = false
        await player.stopAndWait()
        currentPlaybackTime = 0
        clock.time = 0
        mediaTimeDuration = 0
        pendingPausedSeekRefreshTime = nil
        playbackError = nil
        let url = viewModel.url!
        subtitleJob = SubtitleGenerationService.shared.job(for: url)
        configureNowPlayingMetadata()

        do {
            let media = try Media(url: url)
            if url.isFileURL {
                if let metadata = try? await media.parse(timeout: .seconds(1)), let duration = metadata.duration {
                    updateMediaTimeDuration(duration.timeInterval)
                    updateNowPlaying(duration: duration.timeInterval)
                }
            } else {
                // Web streams: the page's Referer and User-Agent, and a bigger network buffer.
                if let referer = viewModel.headers["Referer"] { media.addOption(":http-referrer=\(referer)") }
                if let agent = viewModel.headers["User-Agent"] { media.addOption(":http-user-agent=\(agent)") }
                media.addOption(":network-caching=1500")
            }
            let start = viewModel.consumeStartTime()
            if start > 1 { media.addOption(":start-time=\(Int(start))") }
            try Task.checkCancellation()
            guard viewModel.url == url else { return }
            try player.play(media)
            didStartPlayback = true
            player.isMuted = isMuted
            setPlaybackRate(playbackRate)
            applySubtitlePreference()
            updateNowPlayingPlaybackState()
        } catch is CancellationError {
            if viewModel.url == url { player.stop() }
        } catch {
            guard viewModel.url == url else { return }
            didStartPlayback = false
            playbackError = error.localizedDescription
        }
    }

    func observePlayerEvents() async {
        for await event in player.events {
            switch event {
            case .timeChanged(let time):
                guard !isSeeking else { continue }
                let newPlaybackTime = max(time.timeInterval, 0)
                // Just after a seek the player can still report the old position; skip those.
                if CACurrentMediaTime() - clock.lastSeekAt < 0.6, abs(newPlaybackTime - clock.lastSeekTarget) > 1.5 { continue }
                clock.time = newPlaybackTime
                // Redraw only as often as the controls need it: rarely while they're hidden.
                let step = showOverlay ? min(0.25, max(mediaTimeDuration / 1_000, 0.05)) : 1
                if abs(currentPlaybackTime - newPlaybackTime) >= step {
                    currentPlaybackTime = newPlaybackTime
                }
                // The lock screen counts on from the rate, so once a second is enough.
                if CACurrentMediaTime() - clock.nowPlayingUpdatedAt >= 1 { updateNowPlaying() }
            case .lengthChanged(let duration):
                updateMediaTimeDuration(duration.timeInterval)
                updateNowPlaying(duration: duration.timeInterval)
            case .tracksChanged, .mediaChanged:
                applySubtitlePreference()
            case .stateChanged:
                applySubtitlePreference()
                updateNowPlayingPlaybackState()
            case .encounteredError:
                playbackError = viewModel.isRemote
                    ? "This video could not be played. The site may not allow playing it outside the page."
                    : "This file could not be played. It may be incomplete or use an unsupported format."
                updateNowPlayingPlaybackState()
            case .endReached:
                currentPlaybackTime = mediaTimeDuration
                clock.time = mediaTimeDuration
                updateNowPlayingPlaybackState()
                if viewModel.hasNext { viewModel.moveInPlaylist(by: 1) }
            default:
                break
            }
        }
    }

    func tearDownPlayback(force: Bool = false) {
        resetGestures()
        clock.scrubFlush?.cancel()
        clock.scrubFlush = nil
        player.stop()
        remoteCommands.tearDown()
    }

    private func updateMediaTimeDuration(_ duration: TimeInterval) {
        guard mediaTimeDuration != duration else { return }
        mediaTimeDuration = duration
    }
}

// MARK: - Playback Gestures
private extension VLCPlayerViewController.VLCPlayerView {
    func beginSwipeSeek() {
        guard !isRestoringPlayback, mediaTimeDuration > 0,
              player.isSeekable || player.duration != nil else { return }
        setHoldingDoubleSpeed(false)
        gestureHUD = nil
        gestureLevel = nil
        tapSkip = nil
        swipeSeekStart = clock.time
        swipeSeekOffset = 0
        currentPlaybackTime = clock.time
        isSeeking = true
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func updateSwipeSeek(translation: CGFloat, width: CGFloat) {
        guard let start = swipeSeekStart, width > 0 else { return }
        // A full-width swipe seeks up to two minutes; short clips use their full duration.
        let time = min(max(start + Double(translation / width) * min(mediaTimeDuration, 120), 0), mediaTimeDuration)
        swipeSeekOffset = time - start
        scrub(to: time)
    }

    func endSwipeSeek() {
        guard swipeSeekStart != nil else { return }
        let time = currentPlaybackTime
        swipeSeekStart = nil
        swipeSeekOffset = 0
        isSeeking = false
        finishScrub(at: time)
        // Playing video stays clean after a swipe; paused video gets its controls back.
        if player.isPlaying { viewModel.showOverlay = false }
    }

    func setHoldingDoubleSpeed(_ holding: Bool) {
        if holding {
            guard player.isPlaying, !isSeeking, !isRestoringPlayback else { return }
            isHoldingDoubleSpeed = true
            setPlaybackRate(2)
        } else if isHoldingDoubleSpeed {
            isHoldingDoubleSpeed = false
            setPlaybackRate(playbackRate)
        }
    }

    func resetGestures() {
        endSwipeSeek()
        setHoldingDoubleSpeed(false)
        gestureHUD = nil
        gestureLevel = nil
    }

    func beginVerticalGesture(isLeft: Bool) {
        setHoldingDoubleSpeed(false)
        verticalStartValue = isLeft ? UIScreen.main.brightness : CGFloat(AVAudioSession.sharedInstance().outputVolume)
    }

    func updateVerticalGesture(isLeft: Bool, translation: CGFloat, height: CGFloat) {
        let value = min(max(verticalStartValue - translation / max(height, 1) * 1.5, 0), 1)
        if isLeft {
            UIScreen.main.brightness = value
            gestureHUDIcon = value < 0.5 ? "sun.min.fill" : "sun.max.fill"
            gestureLevel = Double(value)
            gestureHUD = "Brightness \(Int(value * 100))%"
        } else if isMuted {
            gestureHUDIcon = "speaker.slash.fill"
            gestureLevel = nil
            gestureHUD = "Muted"
        } else {
            viewModel.volumeSignal.send(Float(value))
            gestureHUDIcon = value == 0 ? "speaker.fill" : (value < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
            gestureLevel = Double(value)
            gestureHUD = "Volume \(Int(value * 100))%"
        }
    }

    func endVerticalGesture() {
        gestureHUD = nil
        gestureLevel = nil
    }

    func doubleTapSkip(forward: Bool) {
        guard mediaTimeDuration > 0, !isRestoringPlayback else { return }
        skip(by: forward ? 10 : -10)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let previous = tapSkip?.forward == forward ? tapSkip?.seconds ?? 0 : 0
        let badge = TapSkip(forward: forward, seconds: previous + 10, token: (tapSkip?.token ?? 0) + 1)
        tapSkip = badge
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            if tapSkip == badge { tapSkip = nil }
        }
    }

    /// A short message at the top of the video.
    func showHUD(_ text: String, icon: String) {
        gestureHUDIcon = icon
        gestureLevel = nil
        gestureHUD = text
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1_200))
            if gestureHUD == text { gestureHUD = nil }
        }
    }

    /// "+15s" or "−1:05".
    func seekOffsetLabel(_ offset: TimeInterval) -> String {
        let seconds = Int(abs(offset).rounded())
        let sign = offset < 0 ? "−" : "+"
        return seconds < 60 ? "\(sign)\(seconds)s" : "\(sign)\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }

    func playbackTimeLabel(_ time: TimeInterval) -> String {
        let seconds = max(0, Int(time))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct PlayerControlAreaKey: PreferenceKey {
    static let defaultValue: [CGRect] = []

    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

private extension View {
    func playerControlArea() -> some View {
        background {
            GeometryReader { geometry in
                Color.clear
                    .preference(key: PlayerControlAreaKey.self, value: [geometry.frame(in: .named("playerSurface"))])
                    .allowsHitTesting(false)
            }
        }
    }
}

/// UIKit reports release and cancellation reliably, so temporary 2× never sticks.
private struct PlayerGestureSurface: UIViewRepresentable {
    let protectedRegions: [CGRect]
    let onTap: () -> Void
    let onSeekBegan: () -> Void
    let onSeekChanged: (CGFloat, CGFloat) -> Void
    let onSeekEnded: () -> Void
    let onHoldChanged: (Bool) -> Void
    let onVerticalBegan: (Bool) -> Void
    let onVerticalChanged: (Bool, CGFloat, CGFloat) -> Void
    let onVerticalEnded: () -> Void
    /// Double tap on the left or right third: skip back or forward.
    let onDoubleTap: (_ forward: Bool) -> Void
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold(_:)))
        hold.minimumPressDuration = 0.15
        hold.allowableMovement = 8
        hold.delegate = context.coordinator
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.require(toFail: hold)
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = context.coordinator
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        tap.delegate = context.coordinator
        tap.require(toFail: pan)
        tap.require(toFail: hold)
        tap.require(toFail: doubleTap)
        view.addGestureRecognizer(hold)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.surface = self }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.surface.onSeekEnded()
        coordinator.surface.onHoldChanged(false)
        coordinator.surface.onVerticalEnded()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var surface: PlayerGestureSurface
        private enum Mode { case seek, brightness, volume, close }
        private var mode: Mode?
        init(_ surface: PlayerGestureSurface) { self.surface = surface }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            let point = touch.location(in: gestureRecognizer.view)
            return !surface.protectedRegions.contains { $0.contains(point) }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) + abs(velocity.y) > 0
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            if gesture.state == .ended { surface.onTap() }
        }

        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let view = gesture.view, view.bounds.width > 0 else { return }
            let fraction = gesture.location(in: view).x / view.bounds.width
            if fraction < 0.4 {
                surface.onDoubleTap(false)
            } else if fraction > 0.6 {
                surface.onDoubleTap(true)
            } else {
                surface.onTap()
            }
        }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began:
                let velocity = gesture.velocity(in: gesture.view)
                if abs(velocity.x) > abs(velocity.y) {
                    mode = .seek
                    surface.onSeekBegan()
                } else {
                    let position = gesture.location(in: gesture.view)
                    let translation = gesture.translation(in: gesture.view)
                    let fraction = (position.x - translation.x) / max(gesture.view?.bounds.width ?? 1, 1)
                    mode = fraction < 0.35 ? .brightness : (fraction > 0.65 ? .volume : .close)
                    if mode == .brightness || mode == .volume { surface.onVerticalBegan(mode == .brightness) }
                }
                updatePan(gesture)
            case .changed:
                updatePan(gesture)
            case .ended, .cancelled, .failed:
                if mode == .seek { surface.onSeekEnded() }
                if mode == .brightness || mode == .volume { surface.onVerticalEnded() }
                if mode == .close, gesture.state == .ended {
                    let distance = gesture.translation(in: gesture.view).y
                    if distance > 100 || (distance > 50 && gesture.velocity(in: gesture.view).y > 700) { surface.onClose() }
                }
                mode = nil
            default: break
            }
        }

        private func updatePan(_ gesture: UIPanGestureRecognizer) {
            let translation = gesture.translation(in: gesture.view)
            switch mode {
            case .seek:
                surface.onSeekChanged(translation.x, gesture.view?.bounds.width ?? 0)
            case .brightness, .volume:
                surface.onVerticalChanged(mode == .brightness, translation.y, gesture.view?.bounds.height ?? 0)
            default: break
            }
        }

        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began: surface.onHoldChanged(true)
            case .ended, .cancelled, .failed: surface.onHoldChanged(false)
            default: break
            }
        }
    }
}

// MARK: - Remote Commands
private extension VLCPlayerViewController.VLCPlayerView {
    func configureRemoteCommandCenter() {
        remoteCommands.configure(
            supportedPlaybackRates: playbackRates,
            play: {
                guard !AppLockController.isAnySceneLocked else { return }
                try? player.play()
                refreshVideoAfterPausedSeekIfNeeded()
                updateNowPlayingPlaybackState()
            },
            pause: {
                player.pause()
                updateNowPlayingPlaybackState()
            },
            toggle: {
                guard !AppLockController.isAnySceneLocked else { return }
                togglePlayback()
            },
            seek: { time in
                seek(to: time)
            },
            skip: { interval in
                skip(by: interval)
            },
            rate: { rate in
                playbackRate = rate
                setPlaybackRate(rate)
            }
        )
    }
}

// MARK: - Transport Controls
private extension VLCPlayerViewController.VLCPlayerView {
    func setPlaybackRate(_ rate: Float) {
        try? player.setPlaybackRate(PlaybackRate(rate))
        updateNowPlayingPlaybackState()
    }

    func togglePlayback() {
        interactionTick += 1
        player.togglePlayPause()
        refreshVideoAfterPausedSeekIfNeeded()
        updateNowPlayingPlaybackState()
    }

    func refreshVideoAfterPausedSeekIfNeeded() {
        guard let time = pendingPausedSeekRefreshTime else { return }

        Task { @MainActor in
            for _ in 0..<5 {
                try? await Task.sleep(for: .milliseconds(80))
                guard pendingPausedSeekRefreshTime == time else { return }
                guard player.isPlaying else { continue }
                pendingPausedSeekRefreshTime = nil
                seek(to: time)
                return
            }
        }
    }

    func seek(to time: TimeInterval, fast: Bool = false) {
        let duration = max(mediaTimeDuration, 0)
        let clampedTime = min(max(time, 0), duration)
        let wasPlaying = player.isPlaying
        currentPlaybackTime = clampedTime
        clock.time = clampedTime
        clock.lastSeekAt = CACurrentMediaTime()
        clock.lastSeekTarget = clampedTime

        guard player.isSeekable || player.duration != nil else {
            updateNowPlaying()
            return
        }

        try? player.seek(to: .milliseconds(Int64((clampedTime * 1_000).rounded())), fast: fast)
        if wasPlaying {
            pendingPausedSeekRefreshTime = nil
        } else if !fast {
            pendingPausedSeekRefreshTime = clampedTime
        }
        if !fast { updateNowPlaying() }
    }

    func skip(by interval: TimeInterval) {
        interactionTick += 1
        seek(to: clock.time + interval)
    }

    /// While a finger drags, the picture follows with at most one quick seek every 80 ms (the
    /// newest position last), so libVLC isn't flooded and the frame keeps up.
    func scrub(to time: TimeInterval) {
        let target = min(max(time, 0), max(mediaTimeDuration, 0))
        currentPlaybackTime = target
        clock.pendingScrubTarget = target
        let wait = 0.08 - (CACurrentMediaTime() - clock.lastScrubSeekAt)
        if wait <= 0 {
            flushScrub()
        } else if clock.scrubFlush == nil {
            clock.scrubFlush = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int(wait * 1_000) + 1))
                guard !Task.isCancelled else { return }
                clock.scrubFlush = nil
                flushScrub()
            }
        }
    }

    func flushScrub() {
        guard let target = clock.pendingScrubTarget else { return }
        clock.pendingScrubTarget = nil
        clock.lastScrubSeekAt = CACurrentMediaTime()
        seek(to: target, fast: true)
    }

    /// The drag ended: one precise seek to where it stopped.
    func finishScrub(at time: TimeInterval) {
        clock.scrubFlush?.cancel()
        clock.scrubFlush = nil
        clock.pendingScrubTarget = nil
        interactionTick += 1
        seek(to: time)
    }
}

// MARK: - Foreground Restore
private extension VLCPlayerViewController.VLCPlayerView {
    func restorePlaybackAfterForeground() {
        guard didStartPlayback, !isRestoringPlayback, wasPlayingBeforeBackground else { return }
        guard !AppLockController.isAnySceneLocked else { return }
        wasPlayingBeforeBackground = false
        try? player.play()
        player.isMuted = isMuted
        setPlaybackRate(playbackRate)
        refreshVideoAfterPausedSeekIfNeeded()
        updateNowPlayingPlaybackState()
    }

}

// MARK: - Now Playing
private extension VLCPlayerViewController.VLCPlayerView {
    func configureNowPlayingMetadata() {
        var info = nowPlayingCenter.nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = viewModel.displayTitle
        info[MPMediaItemPropertyPlaybackDuration] = max(mediaTimeDuration, 0)
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.video.rawValue

        let artworkImage = UIImage.icon(forFileURL: viewModel.url, size: 512)
        info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artworkImage.size) { _ in artworkImage }

        nowPlayingCenter.nowPlayingInfo = info
        updateNowPlayingPlaybackState()
    }

    func updateNowPlaying(duration: TimeInterval? = nil) {
        var info = nowPlayingCenter.nowPlayingInfo ?? [:]
        if let duration {
            info[MPMediaItemPropertyPlaybackDuration] = max(duration, 0)
        }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(clock.time, 0)
        info[MPNowPlayingInfoPropertyPlaybackRate] = player.isPlaying ? Double(isHoldingDoubleSpeed ? 2 : playbackRate) : 0
        nowPlayingCenter.nowPlayingInfo = info
        clock.nowPlayingUpdatedAt = CACurrentMediaTime()
    }

    func updateNowPlayingPlaybackState() {
        nowPlayingCenter.playbackState = player.isPlaying ? .playing : .paused
        updateNowPlaying()
    }
}

// MARK: - Player Button
private extension VLCPlayerViewController.VLCPlayerView {
    struct PlayerButton: View {
        enum Size {
            case small
            case big

            var view: Double {
                switch self {
                case .small:
                    50
                case .big:
                    70
                }
            }

            var font: Double {
                switch self {
                case .small:
                    22
                case .big:
                    30
                }
            }
        }

        var size: Size
        var imageName: String
        var action: () -> Void

        var body: some View {
            let button = Button {
                action()
            } label: {
                let image = Image(systemName: imageName)
                    .frame(width: size.view, height: size.view)
                    .font(.system(size: size.font, weight: .medium))
                    .foregroundStyle(Color.white)
                    .contentShape(Rectangle())

                if #available(iOS 17.0, *) {
                    image.contentTransition(.symbolEffect(.replace.downUp, options: .speed(3)))
                } else {
                    image
                }
            }

            button
                .buttonStyle(.plain)
                .compatibilityGlassEffect(isClear: true, interactive: true)
                .compatibilityGlassTransition()
        }
    }
}

private final class RemoteCommandController {
    private var remoteCommandTargets: [Any] = []
    private let remoteCommandCenter = MPRemoteCommandCenter.shared()
    private let nowPlayingCenter = MPNowPlayingInfoCenter.default()

    func configure(
        supportedPlaybackRates: [Float],
        play: @escaping @MainActor @Sendable () -> Void,
        pause: @escaping @MainActor @Sendable () -> Void,
        toggle: @escaping @MainActor @Sendable () -> Void,
        seek: @escaping @MainActor @Sendable (TimeInterval) -> Void,
        skip: @escaping @MainActor @Sendable (TimeInterval) -> Void,
        rate: @escaping @MainActor @Sendable (Float) -> Void
    ) {
        guard remoteCommandTargets.isEmpty else { return }

        let playTarget = remoteCommandCenter.playCommand.addTarget { _ in
            Self.perform(play)
        }
        let pauseTarget = remoteCommandCenter.pauseCommand.addTarget { _ in
            Self.perform(pause)
        }
        let toggleTarget = remoteCommandCenter.togglePlayPauseCommand.addTarget { _ in
            Self.perform(toggle)
        }
        let seekTarget = remoteCommandCenter.changePlaybackPositionCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let positionTime = event.positionTime
            return Self.perform { seek(positionTime) }
        }
        let skipForwardTarget = remoteCommandCenter.skipForwardCommand.addTarget { _ in
            Self.perform { skip(10) }
        }
        let skipBackwardTarget = remoteCommandCenter.skipBackwardCommand.addTarget { _ in
            Self.perform { skip(-10) }
        }
        let rateTarget = remoteCommandCenter.changePlaybackRateCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            let playbackRate = Float(event.playbackRate)
            return Self.perform { rate(playbackRate) }
        }

        remoteCommandTargets = [playTarget, pauseTarget, toggleTarget, seekTarget, skipForwardTarget, skipBackwardTarget, rateTarget]
        remoteCommandCenter.playCommand.isEnabled = true
        remoteCommandCenter.pauseCommand.isEnabled = true
        remoteCommandCenter.togglePlayPauseCommand.isEnabled = true
        remoteCommandCenter.changePlaybackPositionCommand.isEnabled = true
        remoteCommandCenter.skipForwardCommand.isEnabled = true
        remoteCommandCenter.skipForwardCommand.preferredIntervals = [10]
        remoteCommandCenter.skipBackwardCommand.isEnabled = true
        remoteCommandCenter.skipBackwardCommand.preferredIntervals = [10]
        remoteCommandCenter.changePlaybackRateCommand.isEnabled = true
        remoteCommandCenter.changePlaybackRateCommand.supportedPlaybackRates = supportedPlaybackRates.map(NSNumber.init(value:))
    }

    func tearDown() {
        remoteCommandTargets.forEach { target in
            remoteCommandCenter.playCommand.removeTarget(target)
            remoteCommandCenter.pauseCommand.removeTarget(target)
            remoteCommandCenter.togglePlayPauseCommand.removeTarget(target)
            remoteCommandCenter.changePlaybackPositionCommand.removeTarget(target)
            remoteCommandCenter.skipForwardCommand.removeTarget(target)
            remoteCommandCenter.skipBackwardCommand.removeTarget(target)
            remoteCommandCenter.changePlaybackRateCommand.removeTarget(target)
        }
        remoteCommandTargets.removeAll()
        nowPlayingCenter.nowPlayingInfo = nil
        nowPlayingCenter.playbackState = .stopped
    }

    private static func perform(_ action: @escaping @MainActor @Sendable () -> Void) -> MPRemoteCommandHandlerStatus {
        Task { @MainActor in
            action()
        }
        return .success
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        TimeInterval(milliseconds) / 1_000
    }
}

#Preview {
    UINavigationController(rootViewController: VLCPlayerViewController(viewModel: .init(with: .init(url: URL(string: "ttest.com")!, torrentPair: nil))))
        .asView
        .ignoresSafeArea()
}
