//
//  BookSettingsViewModel.swift
//  RunAndRead
//
//  Created by Serge Nes on 2/4/25.
//

import AVFoundation
import SwiftUI

class BookSettingsViewModel: ObservableObject {
    @Binding var path: NavigationPath
    @Published var title: String = ""
    @Published var author: String = ""
    @Published var textPreview: String = "..."
    @Published var contextText: [String] = []
    @Published var contextParts: [TextPart] = []
    @Published var isPresentingConfirm: Bool = false
    @Published var selectedLanguage: Locale = Locale.current
    @Published var selectedVoice: AVSpeechSynthesisVoice = AVSpeechSynthesisVoice(language: Locale.current.identifier) ?? AVSpeechSynthesisVoice()
    @Published var defaultVoiceRate: Float = 0.5
    @Published var selectedPart: Int = 0
    @Published var showLanguagePicker: Bool = false
    @Published var showVoicePicker: Bool = false
    
    func getDefaultVoiceRate() -> Float {
        if (bookManager.currentBook is AudioBook) {
            return defaultVoiceRate
        } else {
            return defaultVoiceRate.playbackRateToSpeed()
        }
    }
    
    func onRateChanges(value: Float) {
        if (bookManager.currentBook is AudioBook) {
            defaultVoiceRate = value
        } else {
            defaultVoiceRate = value.speedToPlaybackRate()
        }
    }
    
    func invalidBook() -> Bool {
        if (title.isEmpty || author.isEmpty ) {
            return true
        }
        
        if (bookManager.currentBook is Book && contextText.isEmpty) {
            return true
        }
        
        return false
    }
    
    private func voiceRateDefault() -> Float {
        if (bookManager.currentBook is AudioBook) {
            return 1.0
        } else {
            return 0.5
        }
    }
    
    func onSelectVoice(voice: AVSpeechSynthesisVoice) {
        selectedVoice = voice
    }
    
    func onSelectLanguage(language: Locale) {
        selectedLanguage = language
        
        if let best = VoiceCatalog.bestVoice(for: language) {
            selectedVoice = best
        }
    }
    
    @MainActor func onShowLanguagePicker(){
        showLanguagePicker = true
    }
    
    @MainActor func onShowVoicePicker(){
        showVoicePicker = true
    }

    private var bookManager: BookManager
    private var simplePlayer: SimpleTTSPlayer
    private var audioPlayer: AVAudioPlayer?

    init(path: Binding<NavigationPath>, bookManager: BookManager, simplePlayer: SimpleTTSPlayer) {
        self.bookManager = bookManager
        self.simplePlayer = simplePlayer
        _path = path
        loadSelectedVoice()
    }

    func loadSelectedVoice() {
        if bookManager.currentBook == nil, let detected = bookManager.detectedLanguage {
            // New book: start with the language the text is written in.
            selectedLanguage = detected
        }
        if let book =  bookManager.currentBook as? Book {
            selectedVoice = book.voice
        } else if let best = VoiceCatalog.bestVoice(for: selectedLanguage) {
            // A new book starts with the best voice installed for its language,
            // not with the compact system default.
            selectedVoice = best
        }
        if let voiceRate = bookManager.currentBook?.settingsRate {
            if (bookManager.currentBook is AudioBook) {
                defaultVoiceRate = voiceRate
            } else {
                defaultVoiceRate = voiceRate.speedToPlaybackRate()
            }
        } else {
            defaultVoiceRate = voiceRateDefault()
        }
        if let language = bookManager.currentBook?.language {
            selectedLanguage = language
        }
    }
    
    func isAudioBook() -> Bool {
        return (bookManager.currentBook is AudioBook || bookManager.audioPath?.hasSuffix(".mp3") == true)
    }
    
    func audioBookVoice() -> String {
        return (bookManager.currentBook as? AudioBook)?.voice ?? "Unknown"
    }
    
    func audioBookModel() -> String {
        return (bookManager.currentBook as? AudioBook)?.model ?? "Unknown"
    }
    
    func audioBookSource() -> String {
        return (bookManager.currentBook as? AudioBook)?.book_source ?? "Unknown"
    }
    
    func audioBookLanguage() -> String {
        if let locale = (bookManager.currentBook as? AudioBook)?.language {
            return "\(locale.localizedString(forIdentifier: locale.identifier) ?? "Unknown")"
        }
        return "Unknown"
    }

    func saveBook() {
        audioPlayer?.stop()
        simplePlayer.stopTextToSpeech()
        let safeIndex = min(selectedPart, contextText.count)
        if let book = bookManager.currentBook as? Book {
            book.title = title
            book.author = author
            book.language = selectedLanguage
            book.voice = selectedVoice
            book.applySettingsRate(defaultVoiceRate.playbackRateToSpeed())
            // "Start from page N" on an existing book moves the reading position.
            // It used to delete every earlier page for good and left the saved
            // position and bookmarks pointing at the wrong words.
            if safeIndex > 0 {
                book.lastPosition = book.text.prefix(safeIndex).reduce(0) { count, page in
                    count + page.cleanedForTTS().components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.count
                }
            }

            // With the progress file: it wins over the book file on the next load.
            bookManager.persist { result in
                switch result {
                case .success(let fileURL):
                    print("Book saved successfully at: \(fileURL.path)")
                    self.showPlayer()
                case .failure(let error):
                    print("Failed to save book: \(error.localizedDescription)")
                }
            }
        } else if let book = bookManager.currentBook as? AudioBook {
            book.title = title
            book.author = author
//            book.language = selectedLanguage
            book.applySettingsRate(defaultVoiceRate)

            // With the progress file: it wins over the book file on the next load.
            bookManager.persist { result in
                switch result {
                case .success(let fileURL):
                    print("Book saved successfully at: \(fileURL.path)")
                    self.showPlayer()
                case .failure(let error):
                    print("Failed to save book: \(error.localizedDescription)")
                }
            }
        } else {
            if let fileURL = bookManager.audioPath {
                //TODO: This part is not implemented, opened audiobook opens in player
                let book = AudioBook(
                    title: title,
                    author: author,
                    language: selectedLanguage,
                    voiceRate: defaultVoiceRate,
                    parts: bookManager.plainTextPartData,
                    audioFilePath:fileURL,
                    voice: "",
                    model: "",
                    book_source: ""
                )
                
                bookManager.saveAudioBookToLibrary(book: book) { result in
                    switch result {
                    case .success(let fileURL):
                        print("Book saved successfully at: \(fileURL.path)")
                        self.bookManager.saveCurrentBook(book: book) {
                            self.showPlayer()
                        }
                    case .failure(let error):
                        print("Failed to save book: \(error.localizedDescription)")
                    }
                }
            } else {
                let book = Book(
                        title: title,
                        author: author,
                        language: selectedLanguage,
                        voiceIdentifier: selectedVoice.identifier,
                        voiceRate: defaultVoiceRate.playbackRateToSpeed(),
                        text: Array(contextText.suffix(from: safeIndex).map(Self.asSpokenPage)),
                        lastPosition: 0,
                        bookmarks: []
                )

                bookManager.saveBookToLibrary(book: book) { result in
                    switch result {
                    case .success(let fileURL):
                        print("Book saved successfully at: \(fileURL.path)")
                        self.bookManager.saveCurrentBook(book: book) {
                            self.showPlayer()
                        }
                    case .failure(let error):
                        print("Failed to save book: \(error.localizedDescription)")
                    }
                }
            }
            
        }
    }

    /// Ends a page with a pause for the voice. A page that already ends with punctuation
    /// is left alone: adding a period gave "at last?." and "a wife..".
    static func asSpokenPage(_ page: String) -> String {
        let trimmed = page.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.unicodeScalars.last else { return page }
        return CharacterSet.punctuationCharacters.contains(last) ? "\(trimmed) " : "\(trimmed). "
    }

    /// Library with the player on top. The player that may already be there is reused,
    /// so saving settings again and again does not pile up screens.
    private func showPlayer() {
        path = NavigationPath([AppScreen.home, AppScreen.player])
    }

    func loadBookData(isPreview: Bool = false) {
        if isPreview {
            bookManager.currentBook = Book(title: "This text has been narrated by the Run and Read app! We hope you enjoyed listening!", author: "Author", language: Locale.current, voiceIdentifier: AVSpeechSynthesisVoice(language: Locale.current.identifier)?.identifier, voiceRate: 0.5, text: ["lorem ipsum..."], lastPosition: 0, bookmarks: [])
            textPreview = ""
            contextText = ["With this approach, you can now have selectable text in your view without allowing the user to modify the content. The text will be fully selectable, and users will be able to copy it to the clipboard by selecting and using the standard copy commands.", "Lorem ipsum2", "Lorem ipsum3"]
        }
        if let book = bookManager.currentBook as? Book {
            textPreview = currentPart(parts: book.text)
            contextText = book.text
            title = book.title
            author = book.author
        } else if let book = bookManager.currentBook as? AudioBook {
            title = book.title
            author = book.author
            contextParts = bookManager.plainTextPartData
            textPreview = currentTextPart(parts: bookManager.plainTextPartData)
        } else {
            title = bookManager.titleData
            author = bookManager.authorData
            
            if bookManager.audioPath != nil {
                contextParts = bookManager.plainTextPartData
                textPreview = currentTextPart(parts: bookManager.plainTextPartData)
            } else {
                textPreview = currentPart(parts: bookManager.plainTextData)
                contextText = bookManager.plainTextData
            }
        }
    }
    
    private func currentTextPart(parts: [TextPart]) -> String {
        if parts.isEmpty {
            return ""
        }
        let safeIndex = min(selectedPart, contextParts.count)
        return parts[safeIndex].text
    }

    private func currentPart(parts: [String]) -> String {
        if parts.isEmpty {
            return ""
        }
        let safeIndex = min(selectedPart, contextText.count)
        return parts[safeIndex]
    }

    func onPageChanged(newPageIndex: Int) {
        if newPageIndex < contextText.count {
            textPreview = contextText[newPageIndex]
        }
    }

    func languageString() -> String {
        return selectedLanguage.localizedString(forLanguageCode: selectedLanguage.identifier) ?? "Unknown"
    }

    func onCancel() {
        audioPlayer?.stop()
        simplePlayer.stopTextToSpeech()
        path.removeLast()
    }

    //----- Player

    func onPlayPauseText() {
        if let book =  bookManager.currentBook as? AudioBook, let path = book.pathToAudio() {
            if audioPlayer?.isPlaying == true {
                audioPlayer?.stop()
            } else {
                    do {
                        if (audioPlayer == nil){
                            audioPlayer = try AVAudioPlayer(contentsOf: path)
                        }
                        audioPlayer?.enableRate = true
                        audioPlayer?.prepareToPlay()
//                        nprint("audioPlayer?.rate=>\(audioPlayer?.rate)")
//                        nprint("audioPlayer?.defaultVoiceRate=>\(defaultVoiceRate)")
//                        nprint("audioPlayer?.book.voiceRate)=>\(book.voiceRate)")
                        audioPlayer?.rate = Float(defaultVoiceRate)
                        audioPlayer?.play()
                    } catch {
                        print("Error playing file \(path.absoluteString): \(error.localizedDescription)")
                    }
            }
        } else if let path =  bookManager.audioPath{
            if audioPlayer?.isPlaying == true {
                audioPlayer?.stop()
            } else {
                    do {
                        if (audioPlayer == nil){
                            let fileManager = FileManager.default
                            
                            if let documentsDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
                                    let audioFileURL = documentsDirectory.appendingPathComponent(path)
                                    if fileManager.fileExists(atPath: audioFileURL.path), let url = URL(string: path) {
                                        audioPlayer = try AVAudioPlayer(contentsOf: url)
                                    }
                                }
                        }
                        audioPlayer?.enableRate = true
                        audioPlayer?.prepareToPlay()
                        audioPlayer?.rate = Float(defaultVoiceRate)
                        audioPlayer?.play()
                    } catch {
                        print("Error playing file \(path): \(error.localizedDescription)")
                    }
            }
        } else {
            let text = textPreview.substringTwoSentences()
            let r = defaultVoiceRate
            simplePlayer.startTextToSpeech(text: text, voice: selectedVoice, rate: r)
        }
    }
    
    /// Speaks a short sample with the selected voice at the book's rate.
    /// Always restarts, so tapping another voice switches the sample right away.
    func playVoicePreview() {
        var text = textPreview.substringTwoSentences()
        if text.trimmingCharacters(in: .whitespacesAndNewlines).count < 3 {
            text = title
        }
        simplePlayer.previewText(text: text, voice: selectedVoice, rate: defaultVoiceRate)
    }

    func stopVoicePreview() {
        simplePlayer.stopTextToSpeech()
    }

    //---Delete
    func isDeleteVisible() -> Bool {
        return !isPresentingConfirm && bookManager.currentBook != nil
    }

    func onDeleteBook() {
        if let book = bookManager.currentBook as? Book {
            bookManager.deleteBookFromLibrary(book: book) { result in
                switch result {
                case .success:
                    print("✅ Book deleted successfully.")
                    // Remove the book from the UI list
                    self.bookManager.library.removeAll {
                        $0.id == book.id
                    }
                    self.bookManager.deleteCurrentBook {
                        self.path.removeLast(self.path.count)
                        self.path.append(AppScreen.home)
                    }
                case .failure(let error):
                    print("❌ Failed to delete book: \(error.localizedDescription)")
                }
            }
        } else if let book = bookManager.currentBook as? AudioBook {
            bookManager.deleteAudioBookFromLibrary(book: book) { result in
                switch result {
                case .success:
                    print("✅ Audio Book deleted successfully.")
                    // Remove the book from the UI list
                    self.bookManager.library.removeAll {
                        $0.id == book.id
                    }
                    self.bookManager.deleteCurrentBook {
                        self.path.removeLast(self.path.count)
                        self.path.append(AppScreen.home)
                    }
                case .failure(let error):
                    print("❌ Failed to delete Audio book: \(error.localizedDescription)")
                }
            }
        }
    }
}
