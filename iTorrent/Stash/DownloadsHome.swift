//
//  DownloadsHome.swift
//  Hozon
//
//  The pieces of the Downloads screen, the app's home: the header above the list (what's
//  transferring now and the filter chips), the first-run empty state, and the floating dock
//  at the bottom with Files, Add download (in the middle) and the Browser.
//

import Combine
import SwiftUI
import UIKit

/// State shared by the Downloads screen's SwiftUI pieces.
final class DownloadsHomeState: ObservableObject {
    @Published var category: DownloadsCategory = .all
    @Published var counts: [DownloadsCategory: Int] = [:]
    /// The selected chip has nothing to show (the list itself is empty).
    @Published var isCategoryEmpty = false
    /// The site the browser is on (nothing on the start page), read out with the dock's Browser button.
    @Published var browserSubtitle: String?
    @Published var tabCount = 1
    /// The list rows' side margin, so the header lines up with them.
    @Published var horizontalInset: CGFloat = 16

    var onSelectCategory: (DownloadsCategory) -> Void = { _ in }

    func count(_ category: DownloadsCategory) -> Int { counts[category] ?? 0 }
}

// MARK: - Header

struct DownloadsHeaderView: View {
    @ObservedObject var state: DownloadsHomeState
    @ObservedObject private var activity = DownloadActivity.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if activity.activeCount > 0 {
                Button { state.onSelectCategory(.active) } label: {
                    ActivityCard(count: activity.activeCount, speed: activity.speed, progress: activity.progress)
                }
                .buttonStyle(HozonPressStyle())
                .padding(.horizontal, state.horizontalInset)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if state.count(.all) > 0 {
                chips
            }
            if state.isCategoryEmpty {
                emptyCategory
                    .padding(.horizontal, state.horizontalInset)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.25), value: activity.activeCount > 0)
    }

    private var visibleCategories: [DownloadsCategory] {
        // "Failed" only shows up when something failed (or it is the selected chip).
        DownloadsCategory.allCases.filter { $0 != .failed || state.count(.failed) > 0 || state.category == .failed }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(visibleCategories, id: \.self) { category in
                    FilterChip(title: category.title, count: state.count(category),
                               isSelected: state.category == category,
                               alert: category == .failed) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        state.onSelectCategory(category)
                    }
                }
            }
            .padding(.horizontal, state.horizontalInset)
        }
        .bounceOnlyWhenScrollable(.horizontal)
    }

    private static func emptyCopy(for category: DownloadsCategory) -> (icon: Icon, title: String, detail: String) {
        switch category {
        case .active: return (Icon.downloads, "Nothing downloading", "Downloads in progress or paused show up here.")
        case .completed: return (Icon.checkCircle, "Nothing finished yet", "Finished downloads show up here.")
        case .failed: return (Icon.checkCircle, "No failed downloads", "Downloads that stop with an error show up here.")
        case .all: return (Icon.inbox, "No downloads", "")
        }
    }

    private var emptyCategory: some View {
        let copy = Self.emptyCopy(for: state.category)
        let icon = copy.icon
        let title = copy.title
        let detail = copy.detail
        let showsAll = state.category != .all
        return VStack(spacing: 10) {
            icon.view(30)
                .foregroundStyle(Color.sText3)
                .frame(width: 64, height: 64)
                .background(Circle().fill(Color.sS2))
            Text(title)
                .font(.sDisplay(19, .bold))
                .foregroundStyle(Color.sText)
            if !detail.isEmpty {
                Text(detail)
                    .font(.sInter(14))
                    .foregroundStyle(Color.sText3)
                    .multilineTextAlignment(.center)
            }
            if showsAll {
                Button("Show all downloads") { state.onSelectCategory(.all) }
                    .font(.sInter(14, .semibold))
                    .foregroundStyle(Color.sMint)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
        .padding(.bottom, 24)
    }
}

/// What is downloading right now: how many, how fast, how far along.
private struct ActivityCard: View {
    let count: Int
    let speed: UInt64
    let progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(Color.sMint.opacity(0.18), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: CGFloat(max(0.03, progress ?? 0)))
                        .stroke(Color.sMint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .opacity(progress == nil ? 0 : 1)
                    Icon.downloads.view(18)
                        .foregroundStyle(Color.sMint)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text(count == 1 ? "1 download running" : "\(count) downloads running")
                        .font(.sInter(15, .semibold))
                        .foregroundStyle(Color.sText)
                        .lineLimit(1)
                    Text(progress.map { "\(Int(($0 * 100).rounded(.down)))% overall" } ?? "Getting ready…")
                        .font(.sInter(13))
                        .monospacedDigit()
                        .foregroundStyle(Color.sText3)
                }

                Spacer(minLength: 8)

                if speed > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 11, weight: .bold))
                        Text(DownloadActivity.compactSpeed(speed))
                            .font(.sMono(14, .bold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Color.sMint)
                    .fixedSize()
                }
            }

            if let progress {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.sS3)
                        Capsule()
                            .fill(Color.sMint)
                            .frame(width: max(geometry.size.height, geometry.size.width * CGFloat(progress)))
                    }
                }
                .frame(height: 5)
                .animation(.easeOut(duration: 0.4), value: progress)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.sS1))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.sBorder, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count == 1 ? "1 download running" : "\(count) downloads running")
        .accessibilityValue([progress.map { "\(Int($0 * 100)) percent" }, speed > 0 ? "\(DownloadActivity.compactSpeed(speed))" : nil]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Shows active downloads")
    }
}

private struct FilterChip: View {
    let title: String
    let count: Int
    let isSelected: Bool
    var alert = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.sInter(14, .semibold))
                if count > 0 {
                    Text("\(count)")
                        .font(.sInter(12, .bold))
                        .monospacedDigit()
                        .foregroundStyle(badgeForeground)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(Capsule().fill(badgeBackground))
                }
            }
            .foregroundStyle(isSelected ? Color.sBg : Color.sText2)
            .padding(.leading, 14)
            .padding(.trailing, count > 0 ? 7 : 14)
            .frame(height: 34)
            .background(Capsule().fill(isSelected ? Color.sText : Color.sS2))
            .overlay(Capsule().strokeBorder(isSelected ? Color.clear : Color.sBorder, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityLabel(title)
        .accessibilityValue("\(count)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }

    private var badgeBackground: Color {
        if alert { return Color.sCoral }
        return isSelected ? Color.sBg.opacity(0.16) : Color.sS3
    }

    private var badgeForeground: Color {
        if alert { return .white }
        return isSelected ? Color.sBg : Color.sText2
    }
}

private extension View {
    /// Content that fits doesn't bounce (iOS 16.4+).
    @ViewBuilder
    func bounceOnlyWhenScrollable(_ axes: Axis.Set = .vertical) -> some View {
        if #available(iOS 16.4, *) {
            scrollBounceBehavior(.basedOnSize, axes: axes)
        } else {
            self
        }
    }
}

// MARK: - Empty state

/// The first run: nothing downloaded yet.
struct DownloadsEmptyView: View {
    var onPaste: () -> Void
    var onBrowse: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                ZStack {
                    Circle()
                        .fill(Color.sMint.opacity(0.10))
                        .frame(width: 132, height: 132)
                    Circle()
                        .fill(Color.sMint.opacity(0.16))
                        .frame(width: 96, height: 96)
                    Icon.downloads.view(42)
                        .foregroundStyle(Color.sMint)
                }
                .accessibilityHidden(true)

                VStack(spacing: 8) {
                    Text("No downloads yet")
                        .font(.sDisplay(26, .heavy))
                        .tracking(-0.5)
                        .foregroundStyle(Color.sText)
                    Text("Paste a link to a video, file or magnet, or find a video in the browser and save it.")
                        .font(.sInter(15))
                        .foregroundStyle(Color.sText3)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 10) {
                    HozonCapsuleButton(title: "Paste a link", icon: .link, prominent: true, action: onPaste)
                    HozonCapsuleButton(title: "Open browser", icon: .globe, action: onBrowse)
                }
                .frame(maxWidth: 320)

                VStack(alignment: .leading, spacing: 14) {
                    step(.globe, "Open a page in the browser and play the video")
                    step(.saveVideo, "Tap the save button that appears")
                    step(.playCircle, "Watch it here, offline, any time")
                }
                .padding(16)
                .frame(maxWidth: 360, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.sS1))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.sBorder, lineWidth: 1))
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .bounceOnlyWhenScrollable()
    }

    private func step(_ icon: Icon, _ text: String) -> some View {
        HStack(spacing: 12) {
            icon.view(17)
                .foregroundStyle(Color.sMint)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.sMint.opacity(0.12)))
            Text(text)
                .font(.sInter(14, .medium))
                .foregroundStyle(Color.sText2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Dock

/// The floating bar at the bottom of Downloads: Files, the Browser, and New download.
struct DownloadsDockView: View {
    @ObservedObject var state: DownloadsHomeState
    var onFiles: () -> Void
    var onBrowser: () -> Void
    var onNew: () -> Void

    /// The dock's height: its 50pt buttons and 7pt of padding around them.
    static let height: CGFloat = 64

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onFiles) {
                Icon.folder.view(22)
                    .foregroundStyle(Color.sText)
                    .frame(width: 50, height: 50)
                    .background(Circle().fill(Color.sS2))
                    .contentShape(Circle())
            }
            .buttonStyle(HozonPressStyle())
            .accessibilityLabel("Files")

            // The main action, in the middle.
            Button(action: onNew) {
                HStack(spacing: 8) {
                    Icon.add.view(22)
                    Text("Add download")
                        .font(.sInter(16, .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(Color.sOnAccent)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Capsule().fill(Color.sMint))
                .contentShape(Capsule())
            }
            .buttonStyle(HozonPressStyle())
            .accessibilityLabel("Add download")
            .accessibilityHint("Paste a link to a web page, file or magnet")

            Button(action: onBrowser) {
                Icon.globe.view(22)
                    .foregroundStyle(Color.sText)
                    .frame(width: 50, height: 50)
                    .background(Circle().fill(Color.sS2))
                    .overlay(alignment: .topTrailing) {
                        // How many tabs are open, when there's more than one.
                        if state.tabCount > 1 {
                            Text("\(state.tabCount)")
                                .font(.sInter(10, .bold))
                                .monospacedDigit()
                                .foregroundStyle(Color.sBg)
                                .padding(.horizontal, 4)
                                .frame(minWidth: 18, minHeight: 18)
                                .background(Capsule().fill(Color.sText))
                                .offset(x: 3, y: -3)
                        }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(HozonPressStyle())
            .accessibilityLabel("Browser")
            .accessibilityValue(browserValue)
            .accessibilityHint("Opens the browser")
        }
        .padding(7)
        .frame(height: Self.height)
        .background(RoundedRectangle(cornerRadius: 32, style: .continuous).fill(Color.sS1))
        .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).strokeBorder(Color.sBorder, lineWidth: 1))
        .shadow(color: Color(uiColor: SColor.shadow), radius: 18, y: 6)
        .frame(maxWidth: 560)
        .ignoresSafeArea()
    }

    /// The Browser button's VoiceOver value: the site it's on and how many tabs are open.
    private var browserValue: String {
        var parts: [String] = []
        if let subtitle = state.browserSubtitle { parts.append(subtitle) }
        if state.tabCount > 1 { parts.append("\(state.tabCount) tabs") }
        return parts.joined(separator: ", ")
    }
}

/// How far a floating dock sits above the bottom edge: just over the home indicator, or a small
/// margin on screens without one.
enum DockMetrics {
    static func bottomGap(deviceSafeBottom: CGFloat) -> CGFloat {
        deviceSafeBottom > 0 ? max(8, deviceSafeBottom - 14) : 8
    }
}
