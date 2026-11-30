//
//  VoicePicker.swift
//  RunAndRead
//
//  Created by Serge Nes on 1/28/25.
//

import SwiftUI
import AVFoundation

struct VoicePicker: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: BookSettingsViewModel
    @State private var oldVoice: AVSpeechSynthesisVoice? = nil
    @State private var voices: [AVSpeechSynthesisVoice] = []
    @State private var canAskForPersonalVoice = false

    /// Where the user downloads better voices. Apple renamed the section in iOS 26.
    private var voicesSettingsPath: String {
        if #available(iOS 26.0, *) {
            return "Settings > Accessibility > Read & Speak > Voices"
        }
        return "Settings > Accessibility > Spoken Content > Voices"
    }

    private var hasHighQualityVoice: Bool {
        voices.contains(where: VoiceCatalog.isHighQuality)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(voices, id: \.identifier) { voice in
                        voiceRow(voice)
                    }
                } footer: {
                    betterVoicesHint
                }
            }
            .listStyle(.plain)
            .onAppear {
                oldVoice = viewModel.selectedVoice
                reloadVoices()
                refreshPersonalVoiceState()
            }
            .onReceive(NotificationCenter.default.publisher(for: voicesDidChange)) { _ in
                // Fires when a voice finishes downloading in Settings.
                reloadVoices()
            }
            .navigationTitle("Select Voice")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if let oldVoice {
                            viewModel.onSelectVoice(voice: oldVoice)
                        }
                        viewModel.stopVoicePreview()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        viewModel.stopVoicePreview()
                        dismiss()
                    }
                    .disabled(oldVoice == viewModel.selectedVoice)
                }
            }
        }
        .accentColor(Color("AccentColor"))
    }

    private func voiceRow(_ voice: AVSpeechSynthesisVoice) -> some View {
        let isSelected = voice == viewModel.selectedVoice
        return HStack(spacing: UIConfig.smallSpace) {
            VStack(alignment: .leading, spacing: UIConfig.minimalSpace) {
                Text(voice.name)
                    .font(.title2)
                Text(regionName(of: voice))
                    .font(.subheadline)
                    .opacity(0.8)
            }
            Spacer(minLength: UIConfig.smallSpace)
            if VoiceCatalog.isHighQuality(voice) {
                Text(VoiceCatalog.qualityLabel(voice))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, UIConfig.smallSpace)
                    .padding(.vertical, UIConfig.minimalSpace)
                    .overlay(
                        Capsule().stroke(lineWidth: 1)
                    )
                    .accessibilityLabel("\(VoiceCatalog.qualityLabel(voice)) quality")
            }
            Image(systemName: "play.circle.fill")
                .imageScale(.large)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        }
        .foregroundColor(isSelected ? .surface : .accent)
        .padding(12)
        .background(isSelected ? .accent : .surface)
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.onSelectVoice(voice: voice)
            viewModel.playVoicePreview()
        }
        .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 8))
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Selects this voice and plays a sample")
    }

    private var betterVoicesHint: some View {
        VStack(alignment: .leading, spacing: UIConfig.smallSpace) {
            Text(hasHighQualityVoice ? "Want more voices?" : "Want a more natural voice?")
                .font(.headline)
                .foregroundColor(.primary)
            Text("Enhanced and Premium voices sound much closer to a human narrator. They are free: download them in \(voicesSettingsPath), then come back here.")
                .font(.footnote)
                .foregroundColor(.secondary)
            if canAskForPersonalVoice {
                Button("Use my Personal Voice") {
                    requestPersonalVoice()
                }
                .font(.footnote.weight(.semibold))
            }
        }
        .padding(.vertical, UIConfig.normalSpace)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var voicesDidChange: Notification.Name {
        if #available(iOS 17.0, *) {
            return AVSpeechSynthesizer.availableVoicesDidChangeNotification
        }
        return UIApplication.willEnterForegroundNotification
    }

    private func regionName(of voice: AVSpeechSynthesisVoice) -> String {
        Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
    }

    private func reloadVoices() {
        voices = VoiceCatalog.voices(for: viewModel.selectedLanguage)
    }

    private func refreshPersonalVoiceState() {
        if #available(iOS 17.0, *) {
            canAskForPersonalVoice = AVSpeechSynthesizer.personalVoiceAuthorizationStatus == .notDetermined
        }
    }

    private func requestPersonalVoice() {
        if #available(iOS 17.0, *) {
            AVSpeechSynthesizer.requestPersonalVoiceAuthorization { _ in
                DispatchQueue.main.async {
                    refreshPersonalVoiceState()
                    reloadVoices()
                }
            }
        }
    }
}


#Preview {
    let path = State(initialValue: NavigationPath())
    return VoicePicker(
        viewModel: BookSettingsViewModel(
            path: path.projectedValue,
            bookManager: BookManager(),
            simplePlayer: SimpleTTSPlayer()))
}
