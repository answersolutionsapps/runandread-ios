//
//  AudioBookPlayer.swift
//  RunAndRead
//
//  Created by Serge Nes on 3/9/25.
//

import AVFoundation
import Combine
import SwiftUI
import MediaPlayer


extension AudioBookPlayer {

    func setupRemoteTransportControls() {
        let commandCenter = MPRemoteCommandCenter.shared()
        
        // The interval shown on the lock screen must match what the buttons do.
        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: AudioBookPlayer.skipSeconds)]
        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: AudioBookPlayer.skipSeconds)]

        commandCenter.playCommand.addTarget { [weak self] _ in
            self?.play()
            return .success
        }
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            self?.pause()
            return .success
        }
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
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = title
        info[MPMediaItemPropertyArtist] = author
        if let artwork = artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        info[MPMediaItemPropertyPlaybackDuration] = totalTime
        // Duration and elapsed are both in the file's own time, and the rate tells the
        // system how fast that time moves, so the lock screen bar is right at any speed.
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsedSeconds
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying() ? Double(speed) : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func updateProgressNowPlayingInfo(progressValue: TimeInterval) {
        guard var nowPlayingInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo else {
            return
        }

        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = progressValue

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


@MainActor
class AudioBookPlayer: NSObject, AVAudioPlayerDelegate, ObservableObject {
    private var audioPlayer: AVAudioPlayer?
    private var defaultLanguage = Locale.current
    var speed: Float = 1.0
    @Published private var elapsedSeconds: TimeInterval = 0
    @Published var totalTime: TimeInterval = 0
    @Published var totalTimeString: String = "00:00"// In seconds
    @Published var totalDuration: Int = 0 // In seconds
    @Published var state: PlayerState = .undefined {
        didSet {
            if (oldValue == .playing) != (state == .playing) {
                onPlayingChanged?(state == .playing)
            }
        }
    }
    var onPlayingChanged: ((Bool) -> Void)?
    var parts: [TextPart] = []
    static let skipSeconds: TimeInterval = 30
    private var resumeAfterInterruption = false
    private var sessionObservers: [NSObjectProtocol] = []
    
    @Published var currentFrame: [String] = []
    @Published var currentWordIndexInFrame = 0

    private var progressCallback: ((String, TimeInterval, [String], Int) -> Void)? // Callback for progress updates
    private var onAddBookmarkCallback: (() -> Void)? // Callback for progress updates

    private var author: String = ""
    private var title: String = ""
    private var artwork: MPMediaItemArtwork? = nil
    
    private var timer: Timer?
    
    func getCurrentText(for elapsedSeconds: TimeInterval) -> (text: String, currentStartTime: Int, nextStartTime: Int?) {
        let elapsedMilliseconds = Int(elapsedSeconds * 1000) // Convert to ms

        guard !parts.isEmpty else {
            return ("", 0, nil) // Return empty if no parts exist
        }

        // Find the current `TextPart` where `start_time_ms` is ≤ elapsedMilliseconds
        for (index, part) in parts.enumerated().reversed() where part.start_time_ms <= elapsedMilliseconds {
            let nextStartTime = (index + 1) < parts.count ? parts[index + 1].start_time_ms : nil
            return (part.text, part.start_time_ms, nextStartTime)
        }

        return ("", 0, nil) // Default return if nothing matches
    }

    override init() {
        super.init()
        if let albumCoverImage = UIImage(named: "albumCover") {
            artwork = MPMediaItemArtwork(boundsSize: albumCoverImage.size) { size in
                return albumCoverImage
            }
        }
    }

    func setup(
            currentBook: AudioBook?,
            onSetUp: @escaping (Bool, String, TimeInterval, String, TimeInterval, [String], Int) -> Void,
            progressCallback: ((String, TimeInterval, [String], Int) -> Void)?,
            onAddBookmarkCallback: (() -> Void)?
    ) {
        if let book = currentBook, let file = book.pathToAudio() {

            self.progressCallback = nil
            self.progressCallback = progressCallback
            self.onAddBookmarkCallback = nil
            self.onAddBookmarkCallback = onAddBookmarkCallback

            self.defaultLanguage = book.language
            self.speed = book.voiceRate
            self.author = book.author
            self.title = book.title
            self.parts = book.parts
            self.elapsedSeconds = TimeInterval(book.lastPosition)
            
            do {
                audioPlayer = try AVAudioPlayer(contentsOf: file)
                audioPlayer?.delegate = self
                audioPlayer?.enableRate = true
                audioPlayer?.prepareToPlay()
//                nprint("audioPlayer?.rate=>\(audioPlayer?.rate)")
                audioPlayer?.rate = Float(speed)
//                nprint("speed=>\(speed)")
                
            } catch {
                print("Error playing file \(file.lastPathComponent): \(error.localizedDescription)")
            }
            guard let player = audioPlayer else { return }
            let newTime = min(Double(self.elapsedSeconds), player.duration)
            player.currentTime = newTime
            totalTime = player.duration
            totalTimeString = (player.duration / Double(speed)).formatSecondsToHMS()
            
            let (currentText, currentStartTime, nextStartTime) = getCurrentText(for: self.elapsedSeconds)
            
            currentFrame = currentText.components(separatedBy: .whitespacesAndNewlines)
            let wordIndex = getCurrentWordIndex(for: elapsedSeconds, words: self.currentFrame, currentStartTime: currentStartTime, nextStartTime: Int(nextStartTime ?? (currentStartTime + 30_000)))
            
            book.calculate {
                onSetUp(true,
                        book.totalTime,//player.duration.formatSecondsToHMS(),
                        player.duration,
                        book.progressTime,//.formatSecondsToHMS(),
                        player.currentTime,
                             self.currentFrame, wordIndex
                )
            }
            state = .idle
        }
        tearDownRemoteTransportControls()
        setupRemoteTransportControls()
        observeAudioSession()
    }
    
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.endTheBook()
        }
    }


    func isNotUndefined() -> Bool {
        return state != .undefined
    }
    
    private func startProgressTimer() {
        stopProgressTimer() // Ensure no duplicate timers
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            guard let self = self else { return }

            Task { @MainActor in
                self.updateProgress()
            }
        }
    }

    private func stopProgressTimer() {
        timer?.invalidate()
        timer = nil
    }

    func stop() {
        audioPlayer?.stop()
        state = .idle
        resumeAfterInterruption = false
        progressCallback = nil
        onAddBookmarkCallback = nil
        stopProgressTimer()
        stopObservingAudioSession()
        tearDownRemoteTransportControls()
    }

    func endTheBook() {
        guard let player = audioPlayer else { return }
        state = .idle
        stopProgressTimer()
        // Stay at the end so the library shows the book as finished.
        elapsedSeconds = player.duration
        reportProgress(player: player)
        updateNowPlayingInfo()
    }

    func defineElapsedTime(value: Int, updateLabel: ((String) -> Void)? = nil) {
        guard let player = audioPlayer else { return }
        elapsedSeconds = min(TimeInterval(value), player.duration)
        player.currentTime = elapsedSeconds
        updateLabel?((elapsedSeconds / Double(player.rate)).formatSecondsToHMS())
        updateProgress(force: true)
    }

    func playPause() {
        if state == .playing {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard state != .playing, let player = audioPlayer else { return }
        do {
            try configureAudioSession()
        } catch {
            nprint("Error configuring audio session: \(error.localizedDescription)")
            return
        }
        resumeAfterInterruption = false
        // Finished book: Play starts it again from the beginning.
        if elapsedSeconds >= player.duration - 0.5 {
            elapsedSeconds = 0
        }
        player.currentTime = elapsedSeconds
        player.play()
        state = .playing
        startProgressTimer()
        updateNowPlayingInfo()
    }

    func pause() {
        guard state == .playing else { return }
        audioPlayer?.pause()
        if let player = audioPlayer {
            elapsedSeconds = player.currentTime
        }
        state = .pause
        stopProgressTimer()
        updateNowPlayingInfo()
    }

    func isPlaying() -> Bool {
        return state == .playing
    }

    func fastForward() {
        guard let player = audioPlayer else { return }
        let newTime = min(player.currentTime + AudioBookPlayer.skipSeconds, player.duration)
        player.currentTime = newTime
        self.elapsedSeconds = newTime
        updateProgress(force: true)
        updateNowPlayingInfo()
    }

    func rewind() {
        guard let player = audioPlayer else { return }
        let newTime = max(player.currentTime - AudioBookPlayer.skipSeconds, 0)
        player.currentTime = newTime
        self.elapsedSeconds = newTime
        updateProgress(force: true)
        updateNowPlayingInfo()
    }
    
    func setSpeed(_ newSpeed: Float) {
        guard newSpeed != speed, let player = audioPlayer else { return }
        speed = newSpeed
        player.rate = newSpeed
        totalTimeString = (player.duration / Double(newSpeed)).formatSecondsToHMS()
        updateProgress(force: true)
        updateNowPlayingInfo()
    }

    func getProgress() -> Double {
        guard let player = audioPlayer else { return 0 }
        return player.currentTime / player.duration
    }

    func getElapsedTime() -> String {
        return audioPlayer?.currentTime.formatSecondsToHMS() ?? "00:00:00"
    }

    func getTotalDuration() -> String {
        return audioPlayer?.duration.formatSecondsToHMS() ?? "00:00:00"
    }
    
    func getCurrentBookmarkText(for elapsedSeconds: TimeInterval, currentText: String, currentStartTime: Int, nextStartTime: Int) -> String {
        // Convert start time difference to seconds
        let durationBetweenParts = TimeInterval(nextStartTime - currentStartTime) / 1000.0

        // Split text into words
        let words = currentText.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }

        // Ensure words are not empty to prevent division by zero
        guard !words.isEmpty else { return "" }

        // Approximate seconds per word
        let secondsPerWord = durationBetweenParts / Double(words.count)

        // Calculate relative elapsed time within the current segment
        let relativeTimeInSegment = elapsedSeconds - (TimeInterval(currentStartTime) / 1000.0)

        // Two parts with the same start time give a zero length segment: no division by zero.
        let rawIndex = secondsPerWord > 0 ? relativeTimeInSegment / secondsPerWord : 0
        let wordIndex = min(max(rawIndex.isFinite ? Int(rawIndex) : 0, 0), words.count - 1)
        
        let startIndex = max(wordIndex - TextToSpeechPlayer.BookmarkOffcet, 0)
        let endIndex = min(startIndex + TextToSpeechPlayer.BookmarkTextLength, words.count - 1)

        return words[startIndex...endIndex].joined(separator: " ")
    }


    func generateBookmarks(book: AudioBook) {
        for i in book.bookmarks.indices {
            nprint("bookmarks: \(i)")
            if book.bookmarks[i].text.isEmpty {
                let bookmarkTimeStampSeconds = TimeInterval(book.bookmarks[i].position)
                let (currentText, currentStartTime, nextStartTime) = self.getCurrentText(for: bookmarkTimeStampSeconds)
                let title = getCurrentBookmarkText(for: bookmarkTimeStampSeconds, currentText: currentText, currentStartTime: currentStartTime, nextStartTime: nextStartTime ?? currentStartTime + 30000)
                // Listening time, the same as the labels under the slider.
                book.bookmarks[i].text = "\((bookmarkTimeStampSeconds / Double(speed)).formatSecondsToHMS()) | \(title)"
            }
        }
    }

    var nextPartStartTime: TimeInterval = 0
    var currentStartTime: Int = 0
    
    func getCurrentWordIndex(for elapsedSeconds: TimeInterval, words: [String], currentStartTime: Int, nextStartTime: Int) -> Int {
        // Convert start time difference to seconds
        let durationBetweenParts = TimeInterval(nextStartTime - currentStartTime) / 1000.0

        // Ensure words are not empty to prevent division by zero
        guard !words.isEmpty else { return 0 }

        // Approximate seconds per word
        let secondsPerWord = durationBetweenParts / Double(words.count)

        // Calculate relative elapsed time within the current segment
        let relativeTimeInSegment = elapsedSeconds - (TimeInterval(currentStartTime) / 1000.0)

        let rawIndex = secondsPerWord > 0 ? relativeTimeInSegment / secondsPerWord : 0
        return min(max(rawIndex.isFinite ? Int(rawIndex) : 0, 0), words.count - 1)
    }


    @MainActor func updateProgress(force: Bool = false) {
        guard let player = audioPlayer else { return }

        if state == .playing {
            self.elapsedSeconds = player.currentTime
        }
        reportProgress(player: player, force: force)
    }

    private func reportProgress(player: AVAudioPlayer, force: Bool = false) {
        // Refresh the text when the position leaves the current part in either direction,
        // so a jump backwards shows the right words straight away.
        let leftCurrentPart = elapsedSeconds >= nextPartStartTime || elapsedSeconds < TimeInterval(currentStartTime) / 1000
        if force || leftCurrentPart {
            let (currentText, currentStartTime, nextStartTime) = self.getCurrentText(for: self.elapsedSeconds)
            self.currentFrame = currentText.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            self.currentStartTime = currentStartTime
            self.nextPartStartTime = TimeInterval(nextStartTime ?? (currentStartTime + 30_000)) / 1000
        }
        let wordIndex = getCurrentWordIndex(for: elapsedSeconds, words: self.currentFrame, currentStartTime: currentStartTime, nextStartTime: Int(nextPartStartTime * 1000))

        let rate = player.rate > 0 ? Double(player.rate) : 1.0
        self.progressCallback?(
            (elapsedSeconds / rate).formatSecondsToHMS(),
            self.elapsedSeconds,
            self.currentFrame,
            wordIndex
        )

        self.updateProgressNowPlayingInfo(progressValue: elapsedSeconds)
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
            // The system has already paused the audio for a call, Siri or an alarm.
            guard state == .playing else { return }
            pause()
            resumeAfterInterruption = true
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
