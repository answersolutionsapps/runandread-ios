//
//  VoiceCatalog.swift
//  RunAndRead
//
//  One place that decides which system voices the app offers and which one is the best
//  default for a language. iOS exposes three quality tiers to third-party apps:
//  Default (compact, preinstalled), Enhanced and Premium (both downloaded by the user in
//  Settings). Siri's own voices are not available through AVSpeechSynthesizer, so Premium
//  is the closest tier to Siri quality an app can use.
//

import AVFoundation

enum VoiceCatalog {

    /// Voices that can read `locale`, best first.
    /// Order: quality, then the system's own default voice, then voices from the
    /// book's region, then name. Legacy robotic voices come last.
    static func voices(for locale: Locale) -> [AVSpeechSynthesisVoice] {
        let language = languageCode(of: locale.identifier)
        let region = regionCode(of: locale.identifier)

        // The voice iOS itself would use for this language: the best of the standard tier.
        let systemDefault = AVSpeechSynthesisVoice(language: locale.identifier.replacingOccurrences(of: "_", with: "-"))?.identifier
        func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
            let base = qualityRank(voice)
            if base < 3 {
                return base
            }
            if voice.identifier == systemDefault {
                return 3
            }
            return isLegacy(voice) ? 5 : 4
        }

        return AVSpeechSynthesisVoice.speechVoices()
            .filter { languageCode(of: $0.language) == language && !isNovelty($0) }
            .sorted { a, b in
                if rank(a) != rank(b) {
                    return rank(a) < rank(b)
                }
                let aRegion = regionCode(of: a.language) == region
                let bRegion = regionCode(of: b.language) == region
                if aRegion != bRegion {
                    return aRegion
                }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
    }

    /// The best installed voice for `locale`, or nil when the device has no voice for it.
    static func bestVoice(for locale: Locale) -> AVSpeechSynthesisVoice? {
        voices(for: locale).first
    }

    static func isPersonal(_ voice: AVSpeechSynthesisVoice) -> Bool {
        if #available(iOS 17.0, *) {
            return voice.voiceTraits.contains(.isPersonalVoice)
        }
        return false
    }

    static func isNovelty(_ voice: AVSpeechSynthesisVoice) -> Bool {
        if #available(iOS 17.0, *) {
            return voice.voiceTraits.contains(.isNoveltyVoice)
        }
        return false
    }

    /// Short label for the quality badge in the voice list.
    static func qualityLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        if isPersonal(voice) {
            return "Personal"
        }
        switch voice.quality {
        case .premium:
            return "Premium"
        case .enhanced:
            return "Enhanced"
        default:
            return "Standard"
        }
    }

    /// True for the tiers that sound clearly better than the preinstalled compact voices.
    static func isHighQuality(_ voice: AVSpeechSynthesisVoice) -> Bool {
        isPersonal(voice) || voice.quality == .premium || voice.quality == .enhanced
    }

    /// Old robotic synthesizers (Fred, Eloquence): still offered, but listed last
    /// and never picked as a default while anything else is installed.
    static func isLegacy(_ voice: AVSpeechSynthesisVoice) -> Bool {
        let id = voice.identifier.lowercased()
        return id.contains("eloquence") || id.contains("speech.synthesis.voice")
    }

    // Personal voices first: the user made one on purpose, so it is the voice they want.
    private static func qualityRank(_ voice: AVSpeechSynthesisVoice) -> Int {
        if isPersonal(voice) {
            return 0
        }
        switch voice.quality {
        case .premium:
            return 1
        case .enhanced:
            return 2
        default:
            return 3
        }
    }

    // "en-US", "en_US" and "en" all give "en".
    private static func languageCode(of identifier: String) -> String {
        let parts = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" })
        return parts.first.map { $0.lowercased() } ?? identifier.lowercased()
    }

    // "en-US" gives "US", "zh-Hans-CN" gives "CN", "en" gives nil.
    private static func regionCode(of identifier: String) -> String? {
        let parts = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" })
        guard parts.count > 1, let last = parts.last, last.count <= 3 else {
            return nil
        }
        return last.uppercased()
    }
}
