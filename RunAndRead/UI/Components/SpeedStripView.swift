//
//  SpeedStripView.swift
//  RunAndRead
//
//  Playback speeds on the player screen, each one tap away.
//

import SwiftUI

struct SpeedStripView: View {
    let selectedSpeed: Float
    let onSpeedSelected: (Float) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SpeechSpeedSelector.speeds, id: \.self) { speed in
                        speedButton(speed)
                            .id(speed)
                    }
                }
            }
            .onAppear {
                proxy.scrollTo(selectedSpeed, anchor: .center)
            }
            .onChange(of: selectedSpeed) { speed in
                withAnimation {
                    proxy.scrollTo(speed, anchor: .center)
                }
            }
        }
    }

    private func speedButton(_ speed: Float) -> some View {
        let isSelected = speed == selectedSpeed
        return Button(action: { onSpeedSelected(speed) }) {
            Text(SpeedStripView.label(for: speed))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(minWidth: 48, minHeight: 34)
                .foregroundColor(isSelected ? .surface : .primary)
                .background(Capsule().fill(isSelected ? Color.accentColor : Color.gray.opacity(0.2)))
                // The capsule is lower than a comfortable touch target.
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Speed \(SpeedStripView.label(for: speed))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// 1 is "1×", 1.25 is "1.25×".
    static func label(for speed: Float, locale: Locale = .current) -> String {
        speed.formatted(.number.precision(.fractionLength(0...2)).locale(locale)) + "×"
    }
}

#Preview {
    SpeedStripView(selectedSpeed: 1.0) { _ in }
        .padding()
}
