//
//  HozonControls.swift
//  Hozon
//
//  Shared button pieces: the press feedback used across the app, and round and capsule buttons.
//

import SwiftUI

/// Slight press feedback: fades and shrinks a touch.
struct HozonPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A round icon button on a soft surface (close, share, clear…).
struct HozonCircleButton: View {
    let icon: Icon
    var label: String
    var size: CGFloat = 38
    var tint: Color = .sText
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            icon.view(size * 0.48)
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.sS2))
                .overlay(Circle().strokeBorder(Color.sBorder, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(HozonPressStyle())
        .accessibilityLabel(label)
    }
}

/// A capsule button: accent-filled when prominent, soft surface otherwise.
struct HozonCapsuleButton: View {
    let title: String
    var icon: Icon?
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let icon { icon.view(18) }
                Text(title).font(.sInter(15, .semibold)).lineLimit(1)
            }
            .foregroundStyle(prominent ? Color.sOnAccent : Color.sText)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(Capsule().fill(prominent ? Color.sMint : Color.sS2))
            .overlay(Capsule().strokeBorder((prominent ? Color.clear : Color.sBorder), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(HozonPressStyle())
    }
}
