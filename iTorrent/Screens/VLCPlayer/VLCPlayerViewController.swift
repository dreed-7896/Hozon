//
//  VLCPlayerViewController.swift
//  IDownloader
//
//  Created by Даниил Виноградов on 21.03.2026.
//
//  The player: the video edge to edge, with controls that fade in on a tap. Landscape lays them
//  over the picture with play controls at the bottom; portrait keeps them above and below it.
//  Swipes (seek, brightness, volume) clear the screen and show only a small readout; a double
//  tap on either side skips 10 seconds.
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
    private var isClosing = false
    /// While closing from landscape: turn back upright before going, so the screen underneath
    /// never turns (turning as it came back left its top under the status bar).
    private var turnsUprightToClose = false
    private var didFinishClose = false

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if turnsUprightToClose { return originalOrientation.isLandscape ? .landscape : .portrait }
        return viewModel.isLandscape ? .landscape : .portrait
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
            close()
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
            viewModel.closeSignal.sink { [weak self] _ in self?.close() }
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

    /// Closes with a fade. Sliding away while the screen also turns back upright swung the picture
    /// into a corner first, so in that case the player fades out before it goes.
    private func close() {
        guard !isClosing else { return }
        isClosing = true
        let turnsBack = (view.window?.windowScene?.interfaceOrientation.isLandscape ?? false) != originalOrientation.isLandscape
        if turnsBack {
            let container: UIView = navigationController?.view ?? view
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseIn]) {
                container.alpha = 0
            } completion: { [weak self] _ in
                guard let self else { return }
                // Turn upright while out of sight, then go.
                self.turnsUprightToClose = true
                self.setNeedsUpdateOfSupportedInterfaceOrientations()
                self.navigationController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                let mask: UIInterfaceOrientationMask = self.originalOrientation.isLandscape ? .landscape : .portrait
                self.view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { [weak self] _ in
                    self?.finishClose()
                }
                // Done turning (or it couldn't): close.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.finishClose() }
            }
        } else {
            (navigationController ?? self).modalTransitionStyle = .crossDissolve
            dismiss(animated: true)
        }
    }

    private func finishClose() {
        guard isClosing, !didFinishClose else { return }
        didFinishClose = true
        dismiss(animated: false)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        guard turnsUprightToClose else { return }
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.finishClose() }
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
        /// The side a brightness (left) or volume (right) swipe is on, while it lasts.
        @State private var verticalSide: VerticalSide?
        @State private var gestureHUD: String?
        @State private var gestureHUDIcon = "sun.max.fill"
        /// Brightness or volume while a vertical swipe adjusts it, drawn as a level line.
        @State private var gestureLevel: Double?
        /// The side indicator for double-tap skips; repeated taps add up.
        @State private var tapSkip: TapSkip?
        /// Bumped whenever a control is used, so the controls stay up a little longer.
        @State private var interactionTick = 0
        @State private var clock = PlaybackClock()
        @State private var wasPlayingBeforeBackground = false
        @State private var playbackError: String?
        /// The fit you picked; until then, the picture fits the screen's height in landscape and its width in portrait.
        @State private var fitChoice: VideoFitMode? = nil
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
        /// Picture in Picture, once the video view has set it up.
        @State private var pipController: PiPController?
        /// Settings › Player › Picture in Picture. Read once: the video view is chosen when the player opens.
        @AppStorage("player.pictureInPicture") private var pictureInPictureEnabled = true
        /// Playback settings or subtitles, beside the picture (landscape) or under it (portrait).
        @State private var panel: PlayerPanel?
        /// Locked controls: a tap only brings up the Unlock button.
        @State private var isLocked = false
        @State private var showsUnlock = false
        @State private var deleteRequest: DeleteRequest?
        @State private var sleepTimer: SleepTimer = .off
        @State private var sleepDeadline: Date?
        /// A web video was sent to Downloads from here.
        @State private var didSave = false
        @AppStorage("player.subtitleSize") private var subtitleSizeRaw = SubtitleSize.medium.rawValue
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
            .task(id: sleepDeadline) {
                await runSleepTimer()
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
            .onChange(of: fitChoice) { _ in interactionTick += 1 }
            .onChange(of: isSeeking) { seeking in
                // Quiet while dragging: the quick seeks would otherwise stutter out bits of sound.
                if seeking {
                    player.isMuted = true
                } else {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        if !isSeeking { player.isMuted = isMuted }
                    }
                }
            }
            .onChange(of: subtitleSizeRaw) { _ in applySubtitleSize() }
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
                // Picture in Picture keeps playing outside the app.
                guard pipController?.isActive != true else { return }
                wasPlayingBeforeBackground = wasPlayingBeforeBackground || player.isPlaying
                resetGestures()
                player.pause()
                saveProgress()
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

    var fitMode: VideoFitMode {
        fitChoice ?? (viewModel.isLandscape ? .fullHeight : .fullWidth)
    }

    var showsPlayingState: Bool {
        isRestoringPlayback ? false : player.isPlaying
    }

    /// A horizontal swipe on the video is seeking.
    var isSwipeSeeking: Bool { swipeSeekStart != nil }

    /// The playback bar is being dragged.
    var isScrubbingTimeline: Bool { isSeeking && !isSwipeSeeking }

    /// Swipes (seek, brightness, volume) clear the screen so the picture shows; locked controls
    /// and open panels put the controls away too.
    var isOverlayVisible: Bool { showOverlay && !isSwipeSeeking && verticalSide == nil && !isLocked && panel == nil }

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

private enum VerticalSide: Equatable {
    case left, right
}

private enum PlayerPanel: Equatable {
    case settings, subtitles
}

/// Pauses playback after a while, or when the video ends.
private enum SleepTimer: Hashable {
    case off
    case minutes(Int)
    case endOfVideo

    static let choices: [SleepTimer] = [.off, .minutes(15), .minutes(30), .minutes(45), .minutes(60), .endOfVideo]

    var title: String {
        switch self {
        case .off: return "Off"
        case let .minutes(minutes): return minutes == 60 ? "1 hour" : "\(minutes) minutes"
        case .endOfVideo: return "End of video"
        }
    }
}

private struct DeleteRequest: Equatable {
    var title: String
    var message: String
    /// False when the video can't be deleted from here; the dialog only says why.
    var canDelete: Bool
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
    /// The saved video whose place is being kept (nil for web streams and before playback starts).
    var progressURL: URL?
    var progressSavedAt: CFTimeInterval = 0
    /// Where a drag's seek should land, checked against the first reports after it.
    var landingTarget: TimeInterval?
    var landingSince: CFTimeInterval = 0
    var landingRetried = false
    /// How far this file's seeks land from where they're aimed (some files are off by a fixed amount).
    var seekCorrection: TimeInterval = 0
    /// Where a saved file starts (where it was left), once it can seek.
    var pendingStart: TimeInterval?
}

// MARK: - Layout
private extension VLCPlayerViewController.VLCPlayerView {
    var content: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                Color.black
                videoOutput(in: size)
                pictureInPicturePlaceholder
                generatedSubtitles(in: size)
                gestureSurface
                overlayLayer(in: size)
                    .opacity(isOverlayVisible ? 1 : 0)
                    .allowsHitTesting(isOverlayVisible)
                    .animation(.easeInOut(duration: 0.22), value: isOverlayVisible)
                lockLayer
                panelLayer(in: size)
                deleteDialog
                gestureIndicators(in: size)
            }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(name: "playerSurface")
            .onPreferenceChange(PlayerControlAreaKey.self) { controlRegions = $0 }
            .clipped()
        }
        .ignoresSafeArea()
        .task(id: autoHideKey) { await autoHideOverlay() }
        .task(id: showsUnlock) { await autoHideUnlock() }
    }

    /// The controls stay in place and fade, so menus keep their anchor and nothing is rebuilt.
    func overlayLayer(in size: CGSize) -> some View {
        let wide = size.width > size.height
        let insets = viewModel.playerSafeAreaInsets
        return ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.62), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: insets.top + (wide ? 120 : 170))
                    .opacity(isScrubbingTimeline ? 0 : 1)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                    .frame(height: insets.bottom + (wide ? 170 : 280))
            }
            .allowsHitTesting(false)

            if wide {
                landscapeControls
            } else {
                portraitControls
            }
        }
        .foregroundStyle(.white)
        .tint(.white)
        .animation(.easeInOut(duration: 0.2), value: isScrubbingTimeline)
        .simultaneousGesture(TapGesture().onEnded { interactionTick += 1 })
    }

    /// Landscape: title and buttons at the top; at the bottom the timeline, then previous,
    /// play/pause and next (left, within reach of a thumb) and the quick actions (right). The
    /// middle of the picture stays clear.
    var landscapeControls: some View {
        let insets = viewModel.playerSafeAreaInsets
        let side = max(insets.left, insets.right, 16) + 4
        return VStack(spacing: 0) {
            // Landscape has no status bar: the time sits at the top with the other controls.
            VStack(spacing: 4) {
                clockLabel
                HStack(alignment: .center, spacing: 12) {
                    closeButton
                    titleBlock(large: false)
                    trailingButtons
                }
            }
            .playerControlArea()
            .opacity(isScrubbingTimeline ? 0 : 1)

            Spacer(minLength: 0)

            VStack(spacing: 2) {
                timeline(layout: .inline)
                // Previous, play/pause and next in the middle; Fit and Rotate at the end.
                ZStack {
                    transportRow(large: false)
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        fitButton(stacked: false)
                        rotateButton(stacked: false)
                    }
                }
                // The buttons' own padding lines their edges up with the times above.
                .padding(.horizontal, -10)
                .opacity(isScrubbingTimeline ? 0 : 1)
            }
            .playerControlArea()
        }
        .padding(.top, insets.top + 6)
        .padding(.bottom, insets.bottom + 4)
        .padding(.horizontal, side)
    }

    /// The time of day, updated each minute.
    var clockLabel: some View {
        SwiftUI.TimelineView(.everyMinute) { context in
            Text(context.date, format: .dateTime.hour().minute())
                .font(.sMono(13, .semibold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.9))
                .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
        }
        .accessibilityLabel("Time")
    }

    /// Portrait: the controls sit in the space above and below the picture instead of covering it.
    var portraitControls: some View {
        let insets = viewModel.playerSafeAreaInsets
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    closeButton
                    Spacer(minLength: 8)
                    trailingButtons
                }
                titleBlock(large: true)
            }
            .playerControlArea()
            .opacity(isScrubbingTimeline ? 0 : 1)

            Spacer(minLength: 0)

            VStack(spacing: 16) {
                timeline(layout: .stacked)
                transportRow(large: true)
                    .opacity(isScrubbingTimeline ? 0 : 1)
                HStack(spacing: 0) {
                    fitButton(stacked: true)
                    rotateButton(stacked: true)
                }
                .opacity(isScrubbingTimeline ? 0 : 1)
            }
            .playerControlArea()
        }
        .padding(.top, insets.top + 8)
        .padding(.bottom, insets.bottom + 2)
        .padding(.leading, insets.left + 20)
        .padding(.trailing, insets.right + 20)
    }

    // MARK: Header

    var closeButton: some View {
        PlayerCircleButton(systemName: "chevron.down", label: "Close video") {
            viewModel.closeSignal.send()
        }
    }

    func titleBlock(large: Bool) -> some View {
        VStack(alignment: .leading, spacing: large ? 6 : 3) {
            Text(viewModel.displayTitle)
                .font(.sInter(large ? 20 : 17, .semibold))
                .lineLimit(large ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
            if let meta = headerSubtitle {
                Text(meta.uppercased())
                    .font(.sMono(11, .medium))
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            if let subtitleJob { SubtitleStatusPill(job: subtitleJob) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
    }

    /// Save (web videos), Picture in Picture, settings, and Delete (saved videos) in the corner.
    var trailingButtons: some View {
        HStack(spacing: 8) {
            if let download = viewModel.downloadAction {
                saveButton(download)
            }
            if let pipController, pictureInPictureEnabled || pipController.isActive,
               pipController.isPossible || pipController.isActive {
                PlayerCircleButton(systemName: pipController.isActive ? "pip.exit" : "pip.enter",
                                   label: pipController.isActive ? "Stop Picture in Picture" : "Picture in Picture") {
                    pipController.toggle()
                }
            }
            PlayerCircleButton(systemName: "slider.horizontal.3", label: "Playback settings") {
                showPanel(.settings)
            }
            if viewModel.offersDelete {
                PlayerCircleButton(systemName: "trash", label: "Delete video") {
                    requestDelete()
                }
            }
        }
    }

    func saveButton(_ download: @escaping () -> Void) -> some View {
        Button {
            guard !didSave else { return }
            download()
            didSave = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showHUD("Saving to Downloads", icon: "arrow.down.circle.fill")
        } label: {
            HStack(spacing: 6) {
                Image(systemName: didSave ? "checkmark" : "arrow.down.to.line")
                    .font(.system(size: 14, weight: .bold))
                Text(didSave ? "Saved" : "Save")
                    .font(.sInter(15, .semibold))
            }
            .foregroundStyle(didSave ? Color.white : Color.sOnAccent)
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .frame(height: 44)
            .background(Capsule().fill(didSave ? Color.white.opacity(0.16) : Color.sMint))
            .contentShape(Capsule())
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityLabel(didSave ? "Saved to Downloads" : "Save video to Downloads")
    }

    // MARK: Play controls

    /// Previous, play/pause and next; previous and next show when there's more than one video.
    /// Skipping 10 seconds is a double tap on either side of the picture.
    func transportRow(large: Bool) -> some View {
        let hasPlaylist = viewModel.playlist.count > 1
        return HStack(spacing: large ? 28 : 4) {
            if hasPlaylist {
                transportButton("backward.end.fill", size: large ? 24 : 20, frame: large ? 56 : 44,
                                label: "Previous video", enabled: viewModel.hasPrevious) {
                    viewModel.moveInPlaylist(by: -1)
                }
            }
            playPauseButton(size: large ? 68 : 52)
            if hasPlaylist {
                transportButton("forward.end.fill", size: large ? 24 : 20, frame: large ? 56 : 44,
                                label: "Next video", enabled: viewModel.hasNext) {
                    viewModel.moveInPlaylist(by: 1)
                }
            }
        }
    }

    func transportButton(_ symbol: String, size: CGFloat, frame: CGFloat, label: String, enabled: Bool,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .frame(width: frame, height: frame)
                .contentShape(Rectangle())
        }
        .buttonStyle(HozonPressStyle())
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.45), radius: 6, y: 1)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }

    func playPauseButton(size: CGFloat) -> some View {
        Button {
            guard !isRestoringPlayback, !isLoadingMedia else { return }
            togglePlayback()
        } label: {
            ZStack {
                Circle().fill(Color.white)
                if isLoadingMedia {
                    ProgressView().tint(Color(white: 0.12))
                } else {
                    playPauseSymbol(size: (size * 0.38).rounded())
                }
            }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.3), radius: 12, y: 5)
            .contentShape(Circle())
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityLabel(isLoadingMedia ? "Loading" : (showsPlayingState ? "Pause" : "Play"))
    }

    @ViewBuilder
    func playPauseSymbol(size: CGFloat) -> some View {
        let symbol = Image(systemName: showsPlayingState ? "pause.fill" : "play.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(Color(red: 0.043, green: 0.043, blue: 0.059))
            // The play triangle looks centered a little right of the middle.
            .offset(x: showsPlayingState ? 0 : (size * 0.08).rounded())
        if #available(iOS 17.0, *) {
            symbol.contentTransition(.symbolEffect(.replace.downUp, options: .speed(3)))
        } else {
            symbol
        }
    }

    // MARK: Timeline and quick actions

    func timeline(layout: TimelineView.Layout) -> some View {
        TimelineView(
            mediaLengthTime: mediaTimeDuration,
            currentPlaybackTime: $currentPlaybackTime,
            isSeeking: $isSeeking,
            availability: viewModel.segmentedProgress,
            layout: layout,
            onScrubChanged: { scrub(to: $0) },
            onScrubEnded: { finishScrub(at: $0) }
        )
    }

    func fitButton(stacked: Bool) -> some View {
        Button {
            fitChoice = fitMode.next
            showHUD(fitMode.title, icon: "aspectratio")
        } label: {
            PlayerActionLabel(systemName: "aspectratio", title: "Fit", stacked: stacked)
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityLabel("Video fit: \(fitMode.title). Tap for \(fitMode.next.title).")
    }

    func rotateButton(stacked: Bool) -> some View {
        Button { viewModel.isLandscape.toggle() } label: {
            PlayerActionLabel(systemName: "rotate.right", title: stacked ? "Landscape" : "Rotate", stacked: stacked)
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityLabel(viewModel.isLandscape ? "Rotate to portrait" : "Rotate to landscape")
    }

    // MARK: Layers

    @ViewBuilder
    var pictureInPicturePlaceholder: some View {
        if pipController?.isActive == true {
            VStack(spacing: 10) {
                Image(systemName: "pip")
                    .font(.system(size: 34, weight: .regular))
                Text("Playing in Picture in Picture")
                    .font(.sInter(15, .medium))
            }
            .foregroundStyle(.white.opacity(0.6))
            .allowsHitTesting(false)
        }
    }

    /// Locked: the screen ignores swipes and taps, except a tap that shows the Unlock button.
    @ViewBuilder
    var lockLayer: some View {
        if isLocked {
            ZStack(alignment: .bottom) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.2)) { showsUnlock.toggle() }
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Controls locked")
                    .accessibilityAction(named: "Unlock") { unlockControls() }
                if showsUnlock {
                    Button { unlockControls() } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 14, weight: .semibold))
                            Text("Tap to unlock")
                                .font(.sInter(15, .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(height: 46)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(HozonPressStyle())
                    .padding(.bottom, viewModel.playerSafeAreaInsets.bottom + 28)
                    .transition(.opacity)
                }
            }
        }
    }

    /// Settings or subtitles: a panel at the side in landscape, at the bottom in portrait.
    @ViewBuilder
    func panelLayer(in size: CGSize) -> some View {
        let wide = size.width > size.height
        let insets = viewModel.playerSafeAreaInsets
        ZStack(alignment: wide ? .topTrailing : .bottom) {
            if panel != nil {
                Color.black.opacity(0.45)
                    .contentShape(Rectangle())
                    .onTapGesture { closePanel() }
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
            if let panel {
                PlayerPanelContainer {
                    switch panel {
                    case .settings: settingsPanel
                    case .subtitles: subtitlesPanel
                    }
                }
                .frame(width: wide ? 344 : nil)
                .padding(.top, wide ? insets.top + 12 : insets.top + 60)
                .padding(.bottom, insets.bottom + 12)
                .padding(.leading, wide ? 0 : insets.left + 12)
                .padding(.trailing, insets.right + 12)
                .transition(.move(edge: wide ? .trailing : .bottom).combined(with: .opacity))
            }
        }
        .frame(width: size.width, height: size.height, alignment: wide ? .topTrailing : .bottom)
    }

    var settingsPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            PlayerPanelHeader(title: "Playback") { closePanel() }

            VStack(alignment: .leading, spacing: 8) {
                PlayerPanelLabel(text: "Speed")
                HStack(spacing: 4) {
                    ForEach(playbackRates, id: \.self) { rate in
                        speedPill(rate)
                    }
                }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.sS2))
            }

            VStack(spacing: 0) {
                if player.audioTracks.count > 1 {
                    Menu {
                        ForEach(player.audioTracks) { track in
                            Toggle(subtitleTitle(track), isOn: Binding(
                                get: { player.selectedAudioTrack?.id == track.id },
                                set: { if $0 { player.selectedAudioTrack = track } }
                            ))
                        }
                    } label: {
                        PlayerPanelRow(systemName: "waveform", title: "Audio",
                                       value: player.selectedAudioTrack.map(subtitleTitle) ?? "Off")
                    }
                    .menuOrder(.fixed)
                    PlayerPanelDivider()
                }
                Menu {
                    Picker("Video fit", selection: Binding(get: { fitMode }, set: { fitChoice = $0 })) {
                        ForEach(VideoFitMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                } label: {
                    PlayerPanelRow(systemName: "aspectratio", title: "Video fit", value: fitMode.title)
                }
                .menuOrder(.fixed)
                PlayerPanelDivider()
                Menu {
                    Picker("Sleep timer", selection: Binding(get: { sleepTimer }, set: { setSleepTimer($0) })) {
                        ForEach(SleepTimer.choices, id: \.self) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                } label: {
                    PlayerPanelRow(systemName: "moon.zzz", title: "Sleep timer", value: sleepTimerValue)
                }
                .menuOrder(.fixed)
                PlayerPanelDivider()
                Toggle(isOn: $isMuted) {
                    HStack(spacing: 12) {
                        Image(systemName: "speaker.slash")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color.sText2)
                            .frame(width: 22)
                        Text("Mute")
                            .font(.sInter(15, .medium))
                            .foregroundStyle(Color.sText)
                    }
                }
                .tint(Color.sMint)
                .padding(.horizontal, 14)
                .frame(minHeight: 50)
            }
            .playerPanelCard()

            VStack(spacing: 0) {
                Button { showPanel(.subtitles) } label: {
                    PlayerPanelRow(systemName: subtitlesOn ? "captions.bubble.fill" : "captions.bubble", title: "Subtitles",
                                   value: subtitlesOn ? "On" : "Off", accessory: "chevron.right")
                }
                .buttonStyle(.plain)
                PlayerPanelDivider()
                Button {
                    closePanel()
                    lockControls()
                } label: {
                    PlayerPanelRow(systemName: "lock", title: "Lock controls", accessory: nil)
                }
                .buttonStyle(.plain)
            }
            .playerPanelCard()
        }
    }

    func speedPill(_ rate: Float) -> some View {
        let selected = rate == playbackRate
        return Button { playbackRate = rate } label: {
            Text(rate.formattedRate)
                .font(.sMono(12, .semibold))
                .foregroundStyle(selected ? Color.sOnAccent : Color.sText2)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? Color.sMint : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityLabel("\(rate.formattedRate) speed")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    var subtitlesPanel: some View {
        if let subtitleJob {
            PlayerSubtitlePanel(
                player: player,
                job: subtitleJob,
                showsGenerated: showsGeneratedSubtitles,
                canGenerate: SubtitleGenerationService.canGenerate(for: viewModel.url),
                size: Binding(get: { SubtitleSize(rawValue: subtitleSizeRaw) ?? .medium },
                              set: { subtitleSizeRaw = $0.rawValue }),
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
                title: subtitleTitle,
                onClose: { closePanel() }
            )
        } else {
            PlayerPanelHeader(title: "Subtitles") { closePanel() }
        }
    }

    /// Delete this video? (or why it can't be deleted from here).
    @ViewBuilder
    var deleteDialog: some View {
        if let request = deleteRequest {
            ZStack {
                Color.black.opacity(0.55)
                    .contentShape(Rectangle())
                    .onTapGesture { dismissDeleteDialog() }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 16) {
                    Image(systemName: request.canDelete ? "trash" : "info.circle")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(request.canDelete ? Color.sCoral : Color.sText2)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(request.canDelete ? Color.sCoral.opacity(0.15) : Color.sS3))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(request.title)
                            .font(.sDisplay(20, .bold))
                            .foregroundStyle(Color.sText)
                            .accessibilityAddTraits(.isHeader)
                        Text(request.message)
                            .font(.sInter(14))
                            .foregroundStyle(Color.sText2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if request.canDelete {
                        HStack(spacing: 8) {
                            dialogButton("Cancel") { dismissDeleteDialog() }
                            dialogButton("Delete", destructive: true) { confirmDelete() }
                        }
                    } else {
                        dialogButton("OK") { dismissDeleteDialog() }
                    }
                }
                .padding(20)
                .frame(maxWidth: 340, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.sS1))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 30, y: 12)
                .padding(24)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
            }
            .transition(.opacity)
        }
    }

    func dialogButton(_ title: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.sInter(15, .semibold))
                .foregroundStyle(destructive ? Color.sCoral : Color.sText)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(destructive ? Color.sCoral.opacity(0.16) : Color.sS3))
                .contentShape(Rectangle())
        }
        .buttonStyle(HozonPressStyle())
    }

    var gestureSurface: some View {
        PlayerGestureSurface(
            protectedRegions: isOverlayVisible ? controlRegions : [],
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

    // MARK: Gesture feedback

    /// Small and brief, without boxes, so the picture stays clear: the time while seeking, a level
    /// line at the edge for brightness and volume, a ripple on the side for double-tap skips.
    func gestureIndicators(in size: CGSize) -> some View {
        ZStack {
            VStack(spacing: 8) {
                if isSwipeSeeking { seekReadout.transition(.opacity) }
                if isHoldingDoubleSpeed {
                    readout(icon: "forward.fill", text: "2× speed").transition(.opacity)
                }
                if let gestureHUD, verticalSide == nil {
                    readout(icon: gestureHUDIcon, text: gestureHUD).transition(.opacity)
                }
            }
            .padding(.top, viewModel.playerSafeAreaInsets.top + 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            if let verticalSide { levelIndicator(on: verticalSide).transition(.opacity) }
            if let tapSkip { tapSkipIndicator(tapSkip, in: size).transition(.opacity) }
            if isLoadingMedia, !isOverlayVisible, panel == nil {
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
        .animation(.easeOut(duration: 0.18), value: verticalSide)
    }

    /// Where a swipe will land, and how far it moves.
    var seekReadout: some View {
        VStack(spacing: 2) {
            Text(playbackTimeLabel(currentPlaybackTime))
                .font(.sMono(20, .semibold))
            Text(seekOffsetLabel(swipeSeekOffset))
                .font(.sMono(12, .semibold))
                .foregroundStyle(.white.opacity(0.86))
        }
        .monospacedDigit()
        .shadow(color: .black.opacity(0.7), radius: 8, y: 1)
        .accessibilityElement(children: .combine)
    }

    func readout(icon: String, text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
            Text(text)
                .font(.sInter(15, .semibold))
                .monospacedDigit()
        }
        .shadow(color: .black.opacity(0.7), radius: 6, y: 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    /// Brightness (left) or volume (right): an icon over a thin level line at that edge.
    func levelIndicator(on side: VerticalSide) -> some View {
        let insets = viewModel.playerSafeAreaInsets
        return VStack(spacing: 10) {
            Image(systemName: gestureHUDIcon)
                .font(.system(size: 15, weight: .semibold))
            if let gestureLevel {
                GeometryReader { geometry in
                    ZStack(alignment: .bottom) {
                        Capsule().fill(Color.white.opacity(0.3))
                        Capsule()
                            .fill(Color.white)
                            .frame(height: geometry.size.height * min(max(gestureLevel, 0), 1))
                    }
                }
                .frame(width: 4, height: 130)
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 6, y: 1)
        .padding(.leading, side == .left ? insets.left + 24 : 0)
        .padding(.trailing, side == .right ? insets.right + 24 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side == .left ? .leading : .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(gestureHUD ?? "")
    }

    /// Double tap on a side: a soft ripple over that third of the screen, adding up with each tap.
    func tapSkipIndicator(_ skip: TapSkip, in size: CGSize) -> some View {
        let width = min(size.width * 0.34, 280)
        let height = size.height
        return ZStack {
            Ellipse()
                .fill(Color.white.opacity(0.14))
                .frame(width: width * 2, height: height * 1.4)
                .position(x: skip.forward ? width : 0, y: height / 2)
            VStack(spacing: 6) {
                Image(systemName: skip.forward ? "forward.fill" : "backward.fill")
                    .font(.system(size: 20, weight: .semibold))
                Text("\(skip.forward ? "+" : "−")\(skip.seconds)s")
                    .font(.sMono(14, .semibold))
                    .monospacedDigit()
            }
            .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
            .position(x: skip.forward ? width * 0.58 : width * 0.42, y: height / 2)
        }
        .frame(width: width, height: height)
        .clipped()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: skip.forward ? .trailing : .leading)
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
        switch sleepTimer {
        case .off: break
        case .minutes: parts.append("Sleep in \(sleepMinutesLeft) min")
        case .endOfVideo: parts.append("Sleep at end")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Panels, Lock, Delete and Sleep Timer
private extension VLCPlayerViewController.VLCPlayerView {
    func showPanel(_ newPanel: PlayerPanel) {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) { panel = newPanel }
    }

    func closePanel() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) {
            panel = nil
            viewModel.showOverlay = true
        }
        interactionTick += 1
    }

    func lockControls() {
        withAnimation(.easeOut(duration: 0.2)) {
            isLocked = true
            showsUnlock = true
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func unlockControls() {
        withAnimation(.easeOut(duration: 0.2)) {
            isLocked = false
            showsUnlock = false
            viewModel.showOverlay = true
        }
        interactionTick += 1
    }

    /// The Unlock button goes away again after a few seconds.
    func autoHideUnlock() async {
        guard showsUnlock, isLocked else { return }
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled, isLocked else { return }
        withAnimation(.easeOut(duration: 0.3)) { showsUnlock = false }
    }

    func requestDelete() {
        interactionTick += 1
        if let reason = viewModel.deleteBlockReason() {
            withAnimation(.easeOut(duration: 0.2)) {
                deleteRequest = DeleteRequest(title: reason.title, message: reason.message, canDelete: false)
            }
            return
        }
        var name = viewModel.displayTitle
        if let bytes = viewModel.currentFileSize {
            name += " (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))"
        }
        let next = viewModel.playlist.count > 1 ? " The next video starts playing." : ""
        withAnimation(.easeOut(duration: 0.2)) {
            deleteRequest = DeleteRequest(title: "Delete this video?",
                                          message: "\(name) is removed from this iPhone.\(next)",
                                          canDelete: true)
        }
    }

    func dismissDeleteDialog() {
        withAnimation(.easeOut(duration: 0.2)) { deleteRequest = nil }
    }

    func confirmDelete() {
        dismissDeleteDialog()
        player.pause()
        let deleted = viewModel.url
        do {
            // A deleted video has no place to keep.
            clock.progressURL = nil
            let continues = try viewModel.deleteCurrentVideo()
            if let deleted { PlaybackProgress.shared.forget(deleted) }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if continues {
                showHUD("Video deleted", icon: "trash")
            } else {
                viewModel.closeSignal.send()
            }
        } catch {
            clock.progressURL = deleted.flatMap { $0.isFileURL ? $0 : nil }
            showHUD("Couldn't delete the video", icon: "exclamationmark.triangle.fill")
        }
    }

    func setSleepTimer(_ timer: SleepTimer) {
        sleepTimer = timer
        switch timer {
        case .off:
            sleepDeadline = nil
            showHUD("Sleep timer off", icon: "moon.zzz")
        case let .minutes(minutes):
            sleepDeadline = Date().addingTimeInterval(TimeInterval(minutes * 60))
            showHUD("Pauses in \(timer.title)", icon: "moon.zzz.fill")
        case .endOfVideo:
            sleepDeadline = nil
            showHUD("Pauses at the end of this video", icon: "moon.zzz.fill")
        }
    }

    /// Pauses playback when the sleep timer runs out.
    func runSleepTimer() async {
        guard let deadline = sleepDeadline else { return }
        let wait = deadline.timeIntervalSinceNow
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard !Task.isCancelled, sleepDeadline == deadline else { return }
        sleepDeadline = nil
        sleepTimer = .off
        player.pause()
        saveProgress()
        updateNowPlayingPlaybackState()
        withAnimation(.easeInOut(duration: 0.2)) { viewModel.showOverlay = true }
    }

    var sleepMinutesLeft: Int {
        let remaining = sleepDeadline?.timeIntervalSinceNow ?? 0
        return max(1, Int((remaining / 60).rounded(.up)))
    }

    var sleepTimerValue: String {
        switch sleepTimer {
        case .off: return "Off"
        case .minutes: return "\(sleepMinutesLeft) min left"
        case .endOfVideo: return "End of video"
        }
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
            let wide = screen.width > screen.height
            let picture = videoRect(in: screen).intersection(CGRect(origin: .zero, size: screen))
            let safeBottom = viewModel.playerSafeAreaInsets.bottom
            let controls: CGFloat = isOverlayVisible ? safeBottom + (wide ? 100 : 236) : safeBottom + 8
            let bottom = min(picture.maxY - max(picture.height * 0.06, 12), screen.height - controls)
            let scale = CGFloat((SubtitleSize(rawValue: subtitleSizeRaw) ?? .medium).scale)
            GeneratedSubtitleOverlay(player: player, job: subtitleJob, fontSize: (wide ? 21 : 17) * scale)
                .frame(maxWidth: max(picture.width * 0.9, 200))
                .frame(width: screen.width, height: max(bottom, 1), alignment: .bottom)
                .frame(width: screen.width, height: screen.height, alignment: .top)
                .animation(.easeOut(duration: 0.2), value: isOverlayVisible)
        }
    }

    /// With Picture in Picture off (Settings › Player) the video draws in a plain view, so iOS has
    /// nothing to float when you leave the app.
    @ViewBuilder
    var videoSurface: some View {
        if pictureInPictureEnabled {
            PiPVideoView(player, controller: $pipController, startsAutomaticallyFromInline: false, managesAudioSession: false)
        } else {
            SwiftVLC.VideoView(player)
        }
    }

    func videoOutput(in screen: CGSize) -> some View {
        let insets = viewModel.playerSafeAreaInsets
        let safe = fitMode == .safeWidth
        let width = max(1, screen.width - (safe ? insets.left + insets.right : 0))
        let height = max(1, screen.height - (safe ? insets.top + insets.bottom : 0))
        let videoWidth = fitMode == .fullHeight ? height * videoAspect : width
        let videoHeight = fitMode == .fullHeight ? height : width / videoAspect
        return videoSurface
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

// MARK: - Subtitle State
private extension VLCPlayerViewController.VLCPlayerView {
    /// Some subtitles are showing: generated ones or one of the file's tracks.
    var subtitlesOn: Bool {
        showsGeneratedNow || player.selectedSubtitleTrack != nil
    }

    /// The text size setting for the file's own subtitle tracks.
    func applySubtitleSize() {
        let size = SubtitleSize(rawValue: subtitleSizeRaw) ?? .medium
        player.setSubtitleScale(SubtitleScale(size.scale))
    }
}

// MARK: - Playback Lifecycle
private extension VLCPlayerViewController.VLCPlayerView {
    func preparePlaybackIfNeeded() async {
        // The video before this one (next, previous or a deleted one's neighbour) keeps its place.
        saveProgress()
        clock.progressURL = nil
        clock.pendingStart = nil
        clock.landingTarget = nil
        clock.seekCorrection = 0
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
            var start = viewModel.consumeStartTime()
            var resumed = false
            // A saved video picks up where it was left.
            if viewModel.consumeResumeAllowed(), start <= 1, url.isFileURL,
               let position = PlaybackProgress.shared.resumePosition(for: url) {
                start = position
                resumed = true
            }
            if start > 1 {
                // A saved file starts at the beginning and seeks once it can: libVLC's start-time
                // option shifted every later seek of some files by the start position.
                if url.isFileURL {
                    clock.pendingStart = start
                } else {
                    media.addOption(":start-time=\(Int(start))")
                }
            }
            try Task.checkCancellation()
            guard viewModel.url == url else { return }
            try player.play(media)
            didStartPlayback = true
            if url.isFileURL {
                clock.progressURL = url
                clock.progressSavedAt = CACurrentMediaTime()
            }
            if resumed {
                clock.time = start
                currentPlaybackTime = start
                showHUD("Resumed at \(playbackTimeLabel(start))", icon: "clock.arrow.circlepath")
            }
            player.isMuted = isMuted
            setPlaybackRate(playbackRate)
            applySubtitlePreference()
            applySubtitleSize()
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
                if clock.pendingStart != nil {
                    applyPendingStart()
                    // Still can't seek a few seconds in: it plays from the start.
                    if clock.pendingStart != nil, time.timeInterval > 3 { clock.pendingStart = nil }
                    continue
                }
                let newPlaybackTime = max(time.timeInterval, 0)
                // Just after a seek the player can still report the old position; skip those.
                if CACurrentMediaTime() - clock.lastSeekAt < 0.6, abs(newPlaybackTime - clock.lastSeekTarget) > 1.5 { continue }
                clock.time = newPlaybackTime
                checkSeekLanding(at: newPlaybackTime)
                // Redraw only as often as the controls need it: rarely while they're hidden.
                let step = showOverlay ? min(0.25, max(mediaTimeDuration / 1_000, 0.05)) : 1
                if abs(currentPlaybackTime - newPlaybackTime) >= step {
                    currentPlaybackTime = newPlaybackTime
                }
                // The lock screen counts on from the rate, so once a second is enough.
                if CACurrentMediaTime() - clock.nowPlayingUpdatedAt >= 1 { updateNowPlaying() }
                // Where it was left, for Continue watching and the next time it's opened.
                if CACurrentMediaTime() - clock.progressSavedAt >= 5 { saveProgress() }
            case .lengthChanged(let duration):
                updateMediaTimeDuration(duration.timeInterval)
                updateNowPlaying(duration: duration.timeInterval)
                applyPendingStart()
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
                // Played to the end: watched.
                saveProgress()
                updateNowPlayingPlaybackState()
                if sleepTimer == .endOfVideo {
                    sleepTimer = .off
                    withAnimation(.easeInOut(duration: 0.2)) { viewModel.showOverlay = true }
                } else if viewModel.hasNext {
                    viewModel.moveInPlaylist(by: 1)
                }
            default:
                break
            }
        }
    }

    func tearDownPlayback(force: Bool = false) {
        saveProgress()
        clock.progressURL = nil
        resetGestures()
        clock.scrubFlush?.cancel()
        clock.scrubFlush = nil
        pipController?.stop()
        player.stop()
        remoteCommands.tearDown()
    }

    private func updateMediaTimeDuration(_ duration: TimeInterval) {
        guard mediaTimeDuration != duration else { return }
        mediaTimeDuration = duration
    }

    /// Remembers where the saved video is: the library's Continue watching and Watched marks,
    /// and where it starts next time.
    func saveProgress() {
        guard let url = clock.progressURL else { return }
        clock.progressSavedAt = CACurrentMediaTime()
        PlaybackProgress.shared.record(url: url, position: clock.time, duration: mediaTimeDuration)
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
            // libVLC plays out what it has already queued at 2× before it slows down (about a second);
            // seeking to where it is drops that, so normal speed starts on release.
            if !viewModel.isRemote, player.isPlaying, player.isSeekable {
                seek(to: clock.time)
            }
        }
    }

    func resetGestures() {
        endSwipeSeek()
        setHoldingDoubleSpeed(false)
        gestureHUD = nil
        gestureLevel = nil
        verticalSide = nil
    }

    func beginVerticalGesture(isLeft: Bool) {
        setHoldingDoubleSpeed(false)
        verticalSide = isLeft ? .left : .right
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
        verticalSide = nil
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
        saveProgress()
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

        let aimed = max(0, clampedTime - clock.seekCorrection)
        try? player.seek(to: .milliseconds(Int64((aimed * 1_000).rounded())), fast: fast)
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
        let wait = 0.1 - (CACurrentMediaTime() - clock.lastScrubSeekAt)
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
        clock.landingTarget = time
        clock.landingSince = CACurrentMediaTime()
        clock.landingRetried = false
    }

    /// Starts a saved file where it was left, once it knows its length and can seek.
    func applyPendingStart() {
        guard let start = clock.pendingStart, mediaTimeDuration > 0, player.isSeekable else { return }
        clock.pendingStart = nil
        seek(to: start)
        clock.landingTarget = start
        clock.landingSince = CACurrentMediaTime()
        clock.landingRetried = false
    }

    /// Some files land every seek the same distance from where it was aimed. The reports after a
    /// drag's seek show how far; seeks then aim that much the other way. If the corrected seek
    /// misses too, it goes back to plain seeks.
    func checkSeekLanding(at time: TimeInterval) {
        guard let target = clock.landingTarget else { return }
        let elapsed = CACurrentMediaTime() - clock.landingSince
        if abs(time - target) <= 3 {
            clock.landingTarget = nil
            return
        }
        // Still settling.
        guard elapsed > 1.2 else { return }
        clock.landingTarget = nil
        guard elapsed <= 6, mediaTimeDuration > 0 else { return }
        if clock.landingRetried {
            clock.seekCorrection = 0
            return
        }
        clock.seekCorrection += time - target
        seek(to: target)
        clock.landingTarget = target
        clock.landingSince = CACurrentMediaTime()
        clock.landingRetried = true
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

// MARK: - Player Pieces

/// A round button on a soft blurred circle: close, Picture in Picture, settings, delete.
struct PlayerCircleButton: View {
    let systemName: String
    let label: String
    let action: () -> Void

    init(systemName: String, label: String, action: @escaping () -> Void) {
        self.systemName = systemName
        self.label = label
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(.ultraThinMaterial))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityLabel(label)
    }
}

/// A quick action under the timeline: icon and label side by side (landscape) or stacked
/// (portrait, five across).
struct PlayerActionLabel: View {
    let systemName: String
    let title: String
    var stacked = false

    var body: some View {
        if stacked {
            VStack(spacing: 6) {
                icon(size: 20)
                label(size: 12)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .contentShape(Rectangle())
        } else {
            HStack(spacing: 7) {
                icon(size: 16)
                label(size: 13)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
    }

    private func icon(size: CGFloat) -> some View {
        Image(systemName: systemName)
            .font(.system(size: size, weight: .medium))
            .frame(height: size + 4)
    }

    private func label(size: CGFloat) -> some View {
        Text(title)
            .font(.sInter(size, .medium))
            .monospacedDigit()
            .lineLimit(1)
    }
}

/// The settings and subtitles panels' card: it hugs its content and scrolls when that's taller
/// than the room it has.
struct PlayerPanelContainer<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
                .padding(16)
            ScrollView(.vertical, showsIndicators: false) {
                content
                    .padding(16)
            }
        }
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.sS1.opacity(0.97)))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
    }
}

/// A panel's title with its close button.
struct PlayerPanelHeader: View {
    let title: String
    let onClose: () -> Void

    init(title: String, onClose: @escaping () -> Void) {
        self.title = title
        self.onClose = onClose
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.sDisplay(21, .bold))
                .foregroundStyle(Color.sText)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.sText)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.sS3))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(HozonPressStyle())
            .accessibilityLabel("Close")
        }
        .padding(.leading, 4)
        .padding(.trailing, -6)
    }
}

/// A small uppercase label above a group of controls.
struct PlayerPanelLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.sMono(11, .semibold))
            .tracking(0.8)
            .foregroundStyle(Color.sText3)
            .padding(.leading, 4)
    }
}

/// A row in a panel card that opens a menu: icon, title, current value.
struct PlayerPanelRow: View {
    let systemName: String
    let title: String
    var value: String?
    /// The mark at the end: a menu's by default.
    var accessory: String? = "chevron.up.chevron.down"

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.sText2)
                .frame(width: 22)
            Text(title)
                .font(.sInter(15, .medium))
                .foregroundStyle(Color.sText)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(.sInter(14))
                    .foregroundStyle(Color.sText3)
                    .lineLimit(1)
            }
            if let accessory {
                Image(systemName: accessory)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.sText3)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
    }
}

/// A hairline between rows of a panel card.
struct PlayerPanelDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.sDivider)
            .frame(height: 1)
            .padding(.leading, 14)
    }
}

extension View {
    /// A grouped card inside a player panel.
    func playerPanelCard() -> some View {
        background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.sS2))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.sBorder, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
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
