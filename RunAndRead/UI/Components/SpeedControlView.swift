//
//  SpeedControlView.swift
//  RunAndRead
//
//  Playback speed on the player screen: one button for the next speed, one to return.
//

import SwiftUI

struct SpeedControlView: View {
    let speed: Float
    /// The speed chosen in the settings of the book.
    let settingsSpeed: Float
    let onSpeedSelected: (Float) -> Void

    var body: some View {
        HStack(spacing: 12) {
            let next = SpeedControlView.speed(after: speed)
            Button(action: { onSpeedSelected(next) }) {
                capsule(isProminent: true) {
                    Text(SpeedControlView.label(for: speed))
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Speed \(SpeedControlView.label(for: speed))")
            .accessibilityHint("Changes to \(SpeedControlView.label(for: next))")

            let isReturned = speed == settingsSpeed
            Button(action: { onSpeedSelected(settingsSpeed) }) {
                capsule(isProminent: false) {
                    // One text, so that VoiceOver does not read the symbol on its own.
                    Text("\(Image(systemName: "arrow.counterclockwise")) \(SpeedControlView.label(for: settingsSpeed))")
                }
            }
            .buttonStyle(.plain)
            .disabled(isReturned)
            .opacity(isReturned ? 0.4 : 1)
            .accessibilityLabel("Return to speed \(SpeedControlView.label(for: settingsSpeed))")
        }
    }

    private func capsule<Content: View>(isProminent: Bool, @ViewBuilder content: () -> Content) -> some View {
        content()
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .fixedSize()
            .padding(.horizontal, 12)
            // Wide enough for the longest label, so the buttons stay in place between taps.
            .frame(minWidth: 76, minHeight: 34)
            .foregroundColor(isProminent ? .surface : .primary)
            .background(Capsule().fill(isProminent ? Color.accentColor : Color.gray.opacity(0.2)))
            // The capsule is lower than a comfortable touch target.
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    /// The next faster speed. The slowest one follows the fastest.
    static func speed(after speed: Float) -> Float {
        SpeechSpeedSelector.speeds.first { $0 > speed } ?? SpeechSpeedSelector.speeds[0]
    }

    /// 1 is "1×", 1.25 is "1.25×".
    static func label(for speed: Float, locale: Locale = .current) -> String {
        speed.formatted(.number.precision(.fractionLength(0...2)).locale(locale)) + "×"
    }
}

#Preview {
    SpeedControlView(speed: 1.5, settingsSpeed: 1.0) { _ in }
        .padding()
}
