//
//  HozonDock.swift
//  Hozon
//
//  The floating bar at the bottom of the app's two homes, Library and Downloads: it switches
//  between them. Downloads shows how many are running.
//

import SwiftUI
import UIKit

/// The app's two homes.
enum HozonSection {
    case library, downloads
}

struct HozonDock: View {
    let selected: HozonSection
    var onLibrary: () -> Void
    var onDownloads: () -> Void

    @ObservedObject private var activity = DownloadActivity.shared

    /// The dock's height: its 52pt items and 6pt of padding around them.
    static let height: CGFloat = 64

    var body: some View {
        HStack(spacing: 6) {
            item("Library", icon: .film, section: .library, action: onLibrary)
            item("Downloads", icon: .downloads, section: .downloads, badge: activity.activeCount, action: onDownloads)
        }
        .padding(6)
        .frame(height: Self.height)
        .background(RoundedRectangle(cornerRadius: 32, style: .continuous).fill(Color.sS1))
        .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).strokeBorder(Color.sBorder, lineWidth: 1))
        .shadow(color: Color(uiColor: SColor.shadow), radius: 18, y: 6)
        .frame(maxWidth: 420)
    }

    private func item(_ title: String, icon: Icon, section: HozonSection, badge: Int = 0,
                      action: @escaping () -> Void) -> some View {
        let isSelected = selected == section
        return Button {
            if !isSelected { UISelectionFeedbackGenerator().selectionChanged() }
            action()
        } label: {
            VStack(spacing: 3) {
                icon.view(22)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            DockBadge(text: "\(badge)", fill: Color.sMint, foreground: Color.sOnAccent)
                                .offset(x: 9, y: -5)
                        }
                    }
                Text(title)
                    .font(.sInter(11, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(isSelected ? Color.sText : Color.sText3)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(isSelected ? Color.sS3 : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(badge > 0 ? "\(badge) running" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A count on a dock icon.
private struct DockBadge: View {
    let text: String
    let fill: Color
    let foreground: Color

    var body: some View {
        Text(text)
            .font(.sInter(10, .bold))
            .monospacedDigit()
            .foregroundStyle(foreground)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16)
            .background(Capsule().fill(fill))
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// How far a floating dock sits above the bottom edge: just over the home indicator, or a small
/// margin on screens without one.
enum DockMetrics {
    static func bottomGap(deviceSafeBottom: CGFloat) -> CGFloat {
        deviceSafeBottom > 0 ? max(8, deviceSafeBottom - 14) : 8
    }
}
