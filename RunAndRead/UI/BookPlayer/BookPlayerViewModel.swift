//
//  BookPlayerViewModel.swift
//  RunAndRead
//
//  Created by Serge Nes on 2/4/25.
//

import SwiftUI
import AVFoundation
import Combine

class BookPlayerViewModel: ObservableObject {
    @Binding var path: NavigationPath
    @Published var currentTime: Float = 0
    @Published var currentDuration: Float = 0
    @Published var currentDurationString: String = "00:00"
    @Published var currentTimeString: String = "00:00"
    @Published var currentFrame: [String] = ["Test 123", "Test 345", "Test 567"]
    @Published var currentWordIndexInFrame = 0
    @Published var isLoading: Bool = true
    @Published var isPlayingFlag: Bool = false
    @Published private(set) var speed: Float = 1.0
    @Published private(set) var settingsSpeed: Float = 1.0

    private var bookManager: BookManager
    private var bookPlayer: BookPlayer?
    
    init(path: Binding<NavigationPath>,
         bookManager: BookManager
    ) {
        self.bookManager = bookManager
        _path = path
    }

    func setupBook() {
        isLoading = true
        bookManager.loadCurrentBook {
            if let b = self.bookManager.currentBook as? Book {
                DispatchQueue.main.async {
                    let tts = TextToSpeechPlayer()
                    self.bookPlayer = tts
                    self.speed = b.voiceRate
                    self.settingsSpeed = b.settingsRate
                    tts.onPlayingChanged = { [weak self] playing in
                        self?.playingChanged(playing)
                    }
                    tts.setup(
                        currentBook: b,
                        onSetUp: { _, progress, currentWord, frame, indexInFrame in
                            self.currentDuration = Float(tts.totalWords)
                            self.currentDurationString = tts.totalTimeString
                            self.currentFrame = frame
                            self.currentTimeString = progress
                            self.currentWordIndexInFrame = indexInFrame
                            self.currentTime = Float(currentWord)
                            self.bookManager.updateLastPosition(for: b.id, newPosition: currentWord)
                            self.isLoading = false
                            self.fillBookmarkTexts()
                        },
                        progressCallback: { progress, currentWord, frame, indexInFrame in
                            DispatchQueue.main.async {
                                self.currentFrame = frame
                                self.currentTimeString = progress
                                self.currentWordIndexInFrame = indexInFrame
                                self.currentTime = Float(currentWord)
                                self.bookManager.updateLastPosition(for: b.id, newPosition: currentWord)
                                self.bookManager.saveProgress(throttled: true)
                            }
                        },
                        onAddBookmarkCallback: {
                            // Bookmark from the lock screen or a headset button.
                            self.bookManager.addABookmark()
                            self.fillBookmarkTexts()
                            self.bookManager.saveProgress()
                        }
                    )
                    self.currentFrame = []
                    self.currentWordIndexInFrame = -1
                }
            } else if let b = self.bookManager.currentBook as? AudioBook {
                DispatchQueue.main.async {
                    let audio = AudioBookPlayer()
                    self.bookPlayer = audio
                    self.speed = b.voiceRate
                    self.settingsSpeed = b.settingsRate
                    audio.onPlayingChanged = { [weak self] playing in
                        self?.playingChanged(playing)
                    }
                    audio.setup(
                        currentBook: b,
                        onSetUp: { _, durationString, duration, progress, elapsedTime, frame, indexInFrame in
                            self.currentDuration = Float(duration)
                            self.currentDurationString = durationString
                            self.currentFrame = frame
                            self.currentTimeString = progress
                            self.currentWordIndexInFrame = indexInFrame
                            self.currentTime = Float(elapsedTime)
                            self.bookManager.updateLastPosition(for: b.id, newPosition: Int(elapsedTime))
                            self.isLoading = false
                            self.fillBookmarkTexts()
                        },
                        progressCallback: { progress, elapsedTime, frame, indexInFrame in
                            DispatchQueue.main.async {
                                self.currentFrame = frame
                                self.currentTimeString = progress
                                self.currentWordIndexInFrame = indexInFrame
                                self.currentTime = Float(elapsedTime)
                                self.bookManager.updateLastPosition(for: b.id, newPosition: Int(elapsedTime))
                                self.bookManager.saveProgress(throttled: true)
                            }
                        },
                        onAddBookmarkCallback: {
                            // Bookmark from the lock screen or a headset button.
                            self.bookManager.addABookmark()
                            self.fillBookmarkTexts()
                            self.bookManager.saveProgress()
                        }
                    )
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoading = false
                }
            }
        }
    }
    
    @MainActor func setupForPreview() {
        let demoBook = Book(title: "This text has been narrated by the Run and Read app! We hope you enjoyed listening!", author: "Author", language: Locale.current, voiceIdentifier: AVSpeechSynthesisVoice(language: Locale.current.identifier)?.identifier, voiceRate: 0.5, text: ["lorem ipsum...","Test", "Test", "This text has been narrated", "This text has been narrated"], lastPosition: 0, bookmarks: [Bookmark(position: 1),Bookmark(position: 2),Bookmark(position: 3),Bookmark(position: 4)])
        let tts = TextToSpeechPlayer()
        self.bookPlayer = tts
        tts.setup(
            currentBook: demoBook
        ) { _, progress, currentWord, frame, indexInFrame in
            // onSetUp
            self.currentDuration = Float(tts.totalWords)
            self.currentDurationString = tts.totalTimeString
            self.currentFrame = frame
            self.currentTimeString = progress
            self.currentWordIndexInFrame = indexInFrame
            self.currentTime = Float(currentWord)
        } progressCallback: { _, _, _, _ in
            // ignore in preview
        } onAddBookmarkCallback: {
            self.bookManager.addABookmark()
        }
        self.currentFrame = []
        self.currentWordIndexInFrame = -1
    }

    /// Fires when "Open in" hands a file to the app.
    var openedFile: AnyPublisher<URL, Never> {
        bookManager.$openedFilePath.compactMap { $0 }.receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }

    @MainActor func stopPlayer() {
        self.bookPlayer?.stop()
        self.isPlayingFlag = false
        self.bookManager.saveProgress()
    }

    /// The play button follows the player, whoever started or stopped it:
    /// the lock screen, a headset, a phone call or the end of the book.
    private func playingChanged(_ playing: Bool) {
        DispatchQueue.main.async {
            self.isPlayingFlag = playing
            if !playing {
                // Paused or stopped is the moment a position is worth keeping.
                self.bookManager.saveProgress()
            }
        }
    }

    /// Gives bookmarks without a caption their time and a few words of text, then
    /// redraws the list. A bookmark made from the lock screen has no caption yet,
    /// and the list used to show it as an empty row.
    private func fillBookmarkTexts() {
        DispatchQueue.main.async {
            guard let book = self.bookManager.currentBook else { return }
            self.bookPlayer?.generateBookmarks(for: book)
            self.objectWillChange.send()
        }
    }

    /// The app is leaving the screen: it may be terminated without another chance to save.
    @MainActor func onMovedToBackground() {
        bookManager.saveProgress()
    }

    func onGoToLibrary() {
        self.currentFrame = []
        self.currentWordIndexInFrame = 0
        self.bookManager.saveProgress()
        self.bookManager.deleteCurrentBook {
            // Back to the library that is already on the stack. Pushing a new one each
            // time left every old screen alive and reloading in the background.
            self.path = NavigationPath([AppScreen.home])
        }
    }

    func onEditAction() {
        path.append(AppScreen.newBook)
    }

    @MainActor func updatePosition(book: any RunAndReadBook) {
        self.bookManager.updateLastPosition(for: book.id, newPosition: Int(currentTime))
        bookPlayer?.definePosition(value: Int(currentTime)) { label in
            self.currentTimeString = label
        }
    }

    func addBookmark() {
        self.bookManager.addABookmark()
        self.bookManager.saveProgress()
    }
    
    @MainActor func isInitializing() -> Bool {
        return isLoading
    }

    @MainActor func currentBook() -> (any RunAndReadBook)? {
        return bookManager.currentBook
    }

    //----Player

    @MainActor func onPlayPause() {
        bookPlayer?.playPause()
        // Reflect the latest playing state in a @Published flag so SwiftUI can re-render the play/pause icon
        self.isPlayingFlag = bookPlayer?.isPlaying() ?? false
    }

    @MainActor func onRewind() {
        bookPlayer?.rewind()
    }

    @MainActor func onFastForward() {
        bookPlayer?.fastForward()
    }

    /// The new speed is heard right away and kept for this book. The speed in settings stays.
    @MainActor func onSpeedSelected(_ newSpeed: Float) {
        guard !isLoading, newSpeed != speed,
              let bookPlayer, let book = bookManager.currentBook else { return }
        speed = newSpeed
        book.voiceRate = newSpeed
        bookPlayer.setSpeed(newSpeed)
        currentDurationString = bookPlayer.totalTimeString
        // Captions start with the listening time, which depends on the speed.
        for index in book.bookmarks.indices {
            book.bookmarks[index].text = ""
        }
        bookPlayer.generateBookmarks(for: book)
        bookManager.saveProgress()
    }

    @MainActor func playButtonIconName() -> String {
        return isPlayingFlag ? "pause.circle.fill" : "play.circle.fill"
    }

    @MainActor func isPlaying() -> Bool {
        return isPlayingFlag
    }
    
    @MainActor func generateBookmarks(book: any RunAndReadBook) {
        bookPlayer?.generateBookmarks(for: book)
    }

    @MainActor func onBookmarkSelect(bookmark: Bookmark) {
        bookPlayer?.definePosition(value: Int(bookmark.position))
        bookPlayer?.updateProgress()
        if bookPlayer?.isPlaying() == false {
            bookPlayer?.playPause()
        }
        self.isPlayingFlag = bookPlayer?.isPlaying() ?? false
    }
    
    /// A file was handed to the app while a book is open: close the book and let the
    /// library import it, the same way as any other new file.
    func onBackToForegraund() {
        if bookManager.openedFilePath != nil {
            onGoToLibrary()
        }
    }
}
