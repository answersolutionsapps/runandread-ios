//
//  TextToSpeechPlayer.swift
//  RunAndRead
//
//  Created by Serge Nes on 1/31/25.
//

import AVFoundation
import Combine
import SwiftUI
import MediaPlayer

enum PlayerState: String, CaseIterable {
    case undefined = "Undefined"
    case idle = "Idle"
    case playing = "Playing"
    case pause = "Pause"
}

extension String {
    private static let ttsAllowedCharacters = CharacterSet
        .letters
        .union(.decimalDigits)
        .union(.whitespacesAndNewlines)
        .union(CharacterSet(charactersIn: ".,?!'\"-"))

    func cleanedForTTS() -> String {
        var cleaned = String.UnicodeScalarView()
        for scalar in unicodeScalars where String.ttsAllowedCharacters.contains(scalar) {
            cleaned.append(scalar)
        }
        return String(cleaned)
    }
}

extension TextToSpeechPlayer {

    func setupRemoteTransportControls() {
        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: TextToSpeechPlayer.SkipCountSeconds)]
        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: TextToSpeechPlayer.SkipCountSeconds)]

        // Play and pause are separate commands: a "pause" that arrives while already
        // paused must not start playback.
        commandCenter.playCommand.addTarget { [weak self] _ in
            self?.play()
            return .success
        }
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            self?.pause()
            return .success
        }
        // Wired headsets and some car stereos only send the toggle.
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.playPause()
            return .success
        }
        commandCenter.skipForwardCommand.addTarget { [weak self] _ in
            self?.fastForward()
            return .success
        }
        commandCenter.skipBackwardCommand.addTarget { [weak self] _ in
            self?.rewind()
            return .success
        }
        // AirPods double and triple tap, steering wheel buttons.
        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            self?.fastForward()
            return .success
        }
        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            self?.rewind()
            return .success
        }
        commandCenter.bookmarkCommand.addTarget { [weak self] _ in
            self?.onAddBookmarkCallback?()
            return .success
        }
    }

    func updateNowPlayingInfo() {
        var nowPlayingInfo = [String: Any]()
        nowPlayingInfo[MPMediaItemPropertyTitle] = title
        nowPlayingInfo[MPMediaItemPropertyArtist] = author
        if let artwork {
            nowPlayingInfo[MPMediaItemPropertyArtwork] = artwork
        }
        nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = totalTime
        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = indexToElapsedSeconds()
        // Rate 0 while paused, otherwise the lock screen bar keeps moving.
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = state == .playing ? 1.0 : 0.0

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }

    func updateProgressNowPlayingInfo() {
        guard var nowPlayingInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo else {
            return
        }

        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = indexToElapsedSeconds()

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }
    
    func tearDownRemoteTransportControls() {
        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.togglePlayPauseCommand.removeTarget(nil)
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)
        commandCenter.nextTrackCommand.removeTarget(nil)
        commandCenter.previousTrackCommand.removeTarget(nil)
        commandCenter.bookmarkCommand.removeTarget(nil)

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

extension TextToSpeechPlayer {
    static let SkipCountSeconds: Int = 30
    static let SkipCountWords: Int = 60
    static let WordFrameSize: Int = 100
    static let BookmarkTextLength: Int = 30
    static let BookmarkOffcet: Int = 5
}

/// Maps a character position reported by the speech synthesizer to a word of the
/// utterance. Words are joined with one space, so word i starts at the sum of the
/// lengths before it plus i.
struct SpokenFrame {
    let startIndex: Int
    let words: [String]
    private let offsets: [Int]

    init(startIndex: Int, words: [String]) {
        self.startIndex = startIndex
        self.words = words
        var offsets: [Int] = []
        offsets.reserveCapacity(words.count)
        var offset = 0
        for word in words {
            offsets.append(offset)
            // NSRange counts UTF-16 units, so the offsets do too.
            offset += word.utf16.count + 1
        }
        self.offsets = offsets
    }

    var text: String {
        words.joined(separator: " ")
    }

    /// Index after the last word of this frame, in whole-book word indices.
    var endIndex: Int {
        startIndex + words.count
    }

    /// The word of the frame that contains UTF-16 position `location`.
    func wordIndex(atUTF16 location: Int) -> Int {
        guard !offsets.isEmpty else { return 0 }
        var low = 0
        var high = offsets.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if offsets[mid] <= location {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }
}

@MainActor
class TextToSpeechPlayer: NSObject, ObservableObject, Sendable {
    private let synthesizer = AVSpeechSynthesizer()
    private var words: [String] = []
    // charactersBefore[i]: length of words[0..<i] joined with spaces. Makes elapsed time O(1)
    // instead of joining the whole prefix of the book for every spoken word.
    private var charactersBefore: [Int] = [0]
    private var defaultLanguage = Locale.current
    private var selectedVoice: AVSpeechSynthesisVoice = AVSpeechSynthesisVoice(language: Locale.current.identifier) ?? AVSpeechSynthesisVoice()
    var speed: Float = 0.5

    @Published var currentFrame: [String] = []
    @Published private var currentWordIndex = 0
    @Published var currentWordIndexInFrame = 0
    @Published var totalTime: TimeInterval = 0
    @Published var totalTimeString: String = "00:00"// In seconds
    @Published var totalWords: Int = 0 // In seconds
    @Published var state: PlayerState = .undefined {
        didSet {
            if (oldValue == .playing) != (state == .playing) {
                onPlayingChanged?(state == .playing)
            }
        }
    }

    /// Called whenever playback starts or stops, whatever caused it: the button,
    /// the lock screen, a phone call, the end of the book.
    var onPlayingChanged: ((Bool) -> Void)?

    private var progressCallback: ((String, Int, [String], Int) -> Void)? // Callback for progress updates
    private var onAddBookmarkCallback: (() -> Void)? // Callback for progress updates

    private var author: String = ""
    private var title: String = ""
    private var artwork: MPMediaItemArtwork? = nil

    private var frame = SpokenFrame(startIndex: 0, words: [])
    // Callbacks of an utterance that was stopped can still arrive. Only this one counts.
    private var activeUtterance: AVSpeechUtterance?
    private var resumeAfterInterruption = false
    private var sessionObservers: [NSObjectProtocol] = []

    override init() {
        super.init()
        AVSpeechSynthesisVoice.speechVoices() // <--  fetch voice dependencies
        if let albumCoverImage = UIImage(named: "albumCover") {
            artwork = MPMediaItemArtwork(boundsSize: albumCoverImage.size) { size in
                return albumCoverImage
            }
        }
    }

    func setup(
            currentBook: Book?,
            onSetUp: (Bool, String, Int, [String], Int) -> Void,
            progressCallback: ((String, Int, [String], Int) -> Void)?,
            onAddBookmarkCallback: (() -> Void)?
    ) {
        if let book = currentBook {
            stop()
            words = book.text.flatMap {
                        $0.cleanedForTTS().components(separatedBy: .whitespacesAndNewlines)
                    }
                    .filter {
                        !$0.isEmpty
                    }
            charactersBefore = [0]
            charactersBefore.reserveCapacity(words.count + 1)
            var total = 0
            for (index, word) in words.enumerated() {
                total += word.count + (index > 0 ? 1 : 0)
                charactersBefore.append(total)
            }

            synthesizer.delegate = self

            self.progressCallback = progressCallback
            self.onAddBookmarkCallback = onAddBookmarkCallback

            self.defaultLanguage = book.language
            self.selectedVoice = book.voice
            self.speed = book.voiceRate
            self.author = book.author
            self.title = book.title

            defineCurrentWordIndex(value: book.lastPosition)

            self.totalWords = words.count
            updateTotalTime()

            onSetUp(true, indexToElapsedSeconds().formatSecondsToHMS(), currentWordIndex, currentFrame, currentWordIndexInFrame)
            state = .idle
        } else {
            nprint("setup.error currentBook is not defined.")
            onSetUp(false, indexToElapsedSeconds().formatSecondsToHMS(), currentWordIndex, currentFrame, currentWordIndexInFrame)
        }
        tearDownRemoteTransportControls()
        setupRemoteTransportControls()
        observeAudioSession()
    }

    func isNotUndefined() -> Bool {
        return state != .undefined && !words.isEmpty
    }

    func stop() {
        state = .idle
        activeUtterance = nil
        resumeAfterInterruption = false
        words.removeAll()
        charactersBefore = [0]
        synthesizer.stopSpeaking(at: .immediate)
        currentFrame.removeAll()
        currentWordIndexInFrame = 0
        synthesizer.delegate = nil
        progressCallback = nil
        onAddBookmarkCallback = nil
        stopObservingAudioSession()
        tearDownRemoteTransportControls()
    }

    func endTheBook() {
        state = .idle
        activeUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        currentFrame.removeAll()
        currentWordIndexInFrame = 0
        updateNowPlayingInfo()
    }

    func onPrepareForPlayFromNewPosition() {
        state = .idle
        activeUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        currentFrame.removeAll()
        currentWordIndexInFrame = 0
    }

    func playPause() {
        if state == .playing {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard state != .playing, !words.isEmpty else { return }
        do {
            try configureAudioSession()
        } catch {
            nprint("Error configuring audio session: \(error.localizedDescription)")
            return
        }
        resumeAfterInterruption = false
        if state == .pause && synthesizer.isPaused && activeUtterance != nil {
            synthesizer.continueSpeaking()
        } else {
            // Finished book: Play starts it again from the first word.
            if currentWordIndex >= words.count - 1 {
                currentWordIndex = 0
            }
            speak(from: currentWordIndex)
        }
        state = .playing
        updateNowPlayingInfo()
    }

    func pause() {
        guard state == .playing else { return }
        synthesizer.pauseSpeaking(at: .immediate)
        state = .pause
        updateNowPlayingInfo()
    }

    func isPlaying() -> Bool {
        return state == .playing
    }

    func defineCurrentWordIndex(value: Int, updateLabel: ((String) -> Void)? = nil) {
        currentWordIndex = min(value, words.count - 1)
        currentWordIndex = max(currentWordIndex, 0)
        updateLabel?(indexToElapsedSeconds().formatSecondsToHMS())
    }

    func fastForward() {
        jump(to: min(currentWordIndex + TextToSpeechPlayer.SkipCountWords, words.count - 1)) //about 30 seconds
    }

    func rewind() {
        jump(to: max(currentWordIndex - TextToSpeechPlayer.SkipCountWords, 0))
    }

    /// Moves to `index`. A book that was being read keeps being read from the new place:
    /// a skip from the lock screen or a headset must not silence it.
    func jump(to index: Int) {
        let wasPlaying = state == .playing
        activeUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        currentFrame.removeAll()
        currentWordIndexInFrame = 0
        currentWordIndex = max(min(index, words.count - 1), 0)
        if wasPlaying && !words.isEmpty {
            speak(from: currentWordIndex)
        } else {
            state = .idle
        }
        updateProgress()
        updateNowPlayingInfo()
    }

    private func speak(from wordIndex: Int) {
        let end = min(wordIndex + TextToSpeechPlayer.WordFrameSize, words.count)
        frame = SpokenFrame(startIndex: wordIndex, words: Array(words[wordIndex..<end]))
        currentFrame = frame.words
        currentWordIndexInFrame = 0

        let utterance = AVSpeechUtterance(string: frame.text)
        utterance.rate = speed.speedToPlaybackRate()
        utterance.volume = 1.0
        utterance.voice = selectedVoice
        activeUtterance = utterance
        synthesizer.speak(utterance)
        // A synthesizer stopped while paused can stay paused and never start the new utterance.
        if synthesizer.isPaused {
            synthesizer.continueSpeaking()
        }
    }

    func setSpeed(_ newSpeed: Float) {
        guard newSpeed != speed, !words.isEmpty else { return }
        speed = newSpeed
        updateTotalTime()
        // The rate of an utterance is fixed once it is made, so a new one starts from the
        // current word: now if the book is being read, or on the next Play if it is paused.
        if state == .playing {
            activeUtterance = nil
            synthesizer.stopSpeaking(at: .immediate)
            speak(from: currentWordIndex)
        } else if state == .pause {
            activeUtterance = nil
            synthesizer.stopSpeaking(at: .immediate)
            state = .idle
        }
        updateProgress()
        updateNowPlayingInfo()
    }

    /// Approximate, from the number of characters and the speed.
    private func updateTotalTime() {
        totalTime = elapsedSeconds(atWord: words.count)
        totalTimeString = totalTime.formatSecondsToHMS()
    }

    func generateBookmarks(book: Book) {
        if words.isEmpty {
            return
        }

        for i in book.bookmarks.indices {
            if book.bookmarks[i].text.isEmpty {
                // A bookmark can point past the end if the text was shortened after it was made.
                let position = min(max(book.bookmarks[i].position, 0), words.count - 1)
                let startIndex = max(position - TextToSpeechPlayer.BookmarkOffcet, 0)
                let endIndex = min(startIndex + TextToSpeechPlayer.BookmarkTextLength, words.count - 1)
                let elapsedSeconds = elapsedSeconds(atWord: startIndex)

                book.bookmarks[i].text = "\(elapsedSeconds.formatSecondsToHMS()) | \(words[startIndex...endIndex].joined(separator: " "))"
            }
        }
    }

    private func elapsedSeconds(atWord index: Int) -> TimeInterval {
        let safeIndex = min(max(index, 0), charactersBefore.count - 1)
        return (Double(charactersBefore[safeIndex]) * Book.SECONDS_PER_CHARACTER) / Double(self.speed)
    }

    func elapsedTimeLabel() -> String {
        indexToElapsedSeconds().formatSecondsToHMS()
    }

    private func indexToElapsedSeconds() -> TimeInterval {
        elapsedSeconds(atWord: currentWordIndex)
    }

    func updateProgress() {
        if currentWordIndex < words.count && currentWordIndex > -1 {
            progressCallback?(indexToElapsedSeconds().formatSecondsToHMS(), currentWordIndex, currentFrame, currentWordIndexInFrame)
        }
        updateProgressNowPlayingInfo()
    }

    private func configureAudioSession() throws {
        let audioSession = AVAudioSession.sharedInstance()
        // spokenAudio: navigation and workout prompts pause the book instead of talking over it.
        try audioSession.setCategory(.playback, mode: .spokenAudio, options: [])
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Interruptions and route changes

    private func observeAudioSession() {
        stopObservingAudioSession()
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        sessionObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] notification in
            let info = notification.userInfo
            let type = (info?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            Task { @MainActor in
                self?.handleInterruption(type: type, shouldResume: options.contains(.shouldResume))
            }
        })
        sessionObservers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] notification in
            let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            Task { @MainActor in
                // Headphones unplugged or Bluetooth gone: do not carry on through the speaker.
                if reason == .oldDeviceUnavailable {
                    self?.pause()
                }
            }
        })
    }

    private func stopObservingAudioSession() {
        sessionObservers.forEach(NotificationCenter.default.removeObserver)
        sessionObservers.removeAll()
    }

    private func handleInterruption(type: AVAudioSession.InterruptionType?, shouldResume: Bool) {
        switch type {
        case .began:
            // A call, Siri or an alarm took the audio. The synthesizer does not survive that
            // reliably, so stop here and start again from the current word afterwards.
            guard state == .playing else { return }
            resumeAfterInterruption = true
            activeUtterance = nil
            synthesizer.stopSpeaking(at: .immediate)
            state = .idle
            updateNowPlayingInfo()
        case .ended:
            guard resumeAfterInterruption else { return }
            resumeAfterInterruption = false
            if shouldResume {
                play()
            }
        default:
            break
        }
    }
}

extension TextToSpeechPlayer: @preconcurrency AVSpeechSynthesizerDelegate {

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard utterance === activeUtterance else { return }
        if frame.endIndex < words.count {
            currentWordIndex = frame.endIndex
            speak(from: currentWordIndex)
            updateProgress()
        } else {
            currentWordIndex = max(words.count - 1, 0)
            updateProgress()
            endTheBook()
        }
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        guard utterance === activeUtterance else { return }
        // The synthesizer splits text its own way (hyphens, numbers, languages without
        // spaces), so the position comes from the character range, not from counting callbacks.
        let indexInFrame = frame.wordIndex(atUTF16: characterRange.location)
        currentWordIndexInFrame = indexInFrame
        currentWordIndex = frame.startIndex + indexInFrame
        updateProgress()
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didPause utterance: AVSpeechUtterance) {
        guard utterance === activeUtterance else { return }
        state = .pause
        updateNowPlayingInfo()
    }
}
