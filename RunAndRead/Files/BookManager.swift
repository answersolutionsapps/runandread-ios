//
//  BookManager.swift
//  RunAndRead
//
//  Created by Serge Nes on 1/28/25.
//

import Foundation
import Combine
import AVFoundation
import AVFAudio
import NaturalLanguage

class BookManager: ObservableObject {
    private let fileManager = FileManager.default
    private let rootDirectory: URL
    private let currentBookIdPath: URL
    private let libraryFolderPath: URL
    private let audioLibraryFolderPath: URL
    private let progressFolderPath: URL
    private var lastProgressSave = Date.distantPast
    private static let defaultLibrarySeededKey = "defaultLibrarySeeded"

    /// True while the library list is being read from disk. Separate from `inProgress`,
    /// which several unrelated operations switch on and off.
    @Published var isLibraryLoading = false

    @Published var library: [any RunAndReadBook] = []
    @Published var currentBookId: String?
    @Published var inProgress = false
    @Published var currentBook: (any RunAndReadBook)?

    @Published var plainTextData: [String] = []
    @Published var authorData: String = ""
    @Published var titleData: String = ""
    
    @Published var plainTextPartData: [TextPart] = []
    @Published var audioPath: String? = nil
    
    /// Takes the file handed over by "Open in", so it is imported exactly once.
    func takeOpenedFile() -> URL? {
        let url = openedFilePath
        if url != nil {
            openedFilePath = nil
        }
        return url
    }

    /// Language of the text being imported, as a locale the device has a voice for.
    @Published var detectedLanguage: Locale? = nil

    private func detectLanguage(of pages: [String]) -> Locale? {
        let sample = String(pages.joined(separator: " ").prefix(3000))
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let language = recognizer.dominantLanguage,
              let confidence = recognizer.languageHypotheses(withMaximum: 1)[language],
              confidence > 0.6 else {
            return nil
        }
        let detected = Locale(identifier: language.rawValue)
        // Same language as the device: keep the device's own region (en-GB stays en-GB).
        if detected.language.languageCode == Locale.current.language.languageCode {
            return Locale.current
        }
        // Otherwise the region of the best voice installed for that language.
        return VoiceCatalog.bestVoice(for: detected).map { Locale(identifier: $0.language) }
    }

    func defineTextBookFields(bookFile: BookFile) {
        detectedLanguage = detectLanguage(of: bookFile.content)
        audioPath = nil
        plainTextPartData = []
        plainTextData =  bookFile.content
        plainTextData.append("This text has been narrated by the Run and Read app! We hope you enjoyed listening!")
        titleData = bookFile.title
        authorData = bookFile.author
    }
    
    func defineAudioBookFields(bookFile: BookFile) {
        plainTextPartData =  bookFile.text
        audioPath =  bookFile.audioPath
        plainTextData = []
        titleData = bookFile.title
        authorData = bookFile.author
    }

    /// A file handed to the app by "Open in" or the Files app. Whoever imports it sets it back to nil.
    @Published var openedFilePath: URL? = nil

    init() {
        rootDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        currentBookIdPath = rootDirectory.appendingPathComponent("currentBookId.json")
        libraryFolderPath = rootDirectory.appendingPathComponent("library")
        audioLibraryFolderPath = rootDirectory.appendingPathComponent("audiobooks")
        progressFolderPath = rootDirectory.appendingPathComponent("progress")

        if !fileManager.fileExists(atPath: libraryFolderPath.path) {
            _ = FileIO.createDirectoryIfNeeded(at: libraryFolderPath)
        }
        if !fileManager.fileExists(atPath: audioLibraryFolderPath.path) {
            _ = FileIO.createDirectoryIfNeeded(at: audioLibraryFolderPath)
        }
    }

    func saveCurrentBook(book: any RunAndReadBook, onSave: @escaping () -> Void) {
        inProgress = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                if let b = book as? Book {
                    let data = try JSONEncoder().encode(book.id)
                    try FileIO.writeAtomic(data: data, to: self.currentBookIdPath)
                    DispatchQueue.main.async {
                        self.currentBookId = b.id
                        self.currentBook = b
                        onSave()
                        self.inProgress = false
                    }
                } else if let b = book as? AudioBook {
                    let data = try JSONEncoder().encode(b.id)
                    try FileIO.writeAtomic(data: data, to: self.currentBookIdPath)
                    DispatchQueue.main.async {
                        self.currentBookId = b.id
                        self.currentBook = b
                        onSave()
                        self.inProgress = false
                    }
                }
            } catch {
                AppLogger.persistence.error("Failed to save current book ID at \(self.currentBookIdPath.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                DispatchQueue.main.async {
                    self.inProgress = false
                }
            }
        }
    }

    func reset() {
        DispatchQueue.main.async {
            self.currentBook = nil
            self.currentBookId = nil
            self.plainTextData = []
            self.authorData = ""
            self.titleData = ""
        }
    }

    func deleteCurrentBook(onDelete: @escaping () -> Void) {
        DispatchQueue.main.async {
            self.inProgress = true
        }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                if fileManager.fileExists(atPath: self.currentBookIdPath.path) {
                    try FileIO.removeItem(at: currentBookIdPath)
                }
            } catch {
                AppLogger.persistence.error("Failed to delete current book ID at \(self.currentBookIdPath.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            DispatchQueue.main.async {
                self.currentBook = nil
                self.currentBookId = nil
                self.audioPath = nil
                self.plainTextData = []
                self.authorData = ""
                self.titleData = ""
                onDelete()
                self.inProgress = false
            }
        }

    }

    // Issue 1 fix: converted from AnyPublisher (subscribed on background thread, data race on cancellables)
    // to async — runs on the cooperative thread pool, no Combine subscription needed.
    private func loadCurrentBookId() async -> String? {
        do {
            let data = try FileIO.readData(at: currentBookIdPath)
            return try JSONDecoder().decode(String?.self, from: data)
        } catch {
            AppLogger.persistence.error("Failed to load current book ID at \(self.currentBookIdPath.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func saveBookToLibrary(book: Book, completion: @escaping (Result<URL, Error>) -> Void) {
        inProgress = true
        DispatchQueue.global(qos: .userInitiated).async {
            let bookFilePath = self.libraryFolderPath.appendingPathComponent("\(book.id).json")
            do {
                let data = try JSONEncoder().encode(book)
                try FileIO.writeAtomic(data: data, to: bookFilePath)
                DispatchQueue.main.async {
                    completion(.success(bookFilePath))
                    self.inProgress = false
                }
            } catch {
                AppLogger.persistence.error("Failed to save book to library at \(bookFilePath.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                DispatchQueue.main.async {
                    completion(.failure(error))
                    self.inProgress = false
                }
            }
        }
    }
    
    func saveAudioBookToLibrary(book: AudioBook, completion: @escaping (Result<URL, Error>) -> Void) {
        inProgress = true
        DispatchQueue.global(qos: .userInitiated).async {
            let bookFilePath = self.audioLibraryFolderPath.appendingPathComponent("\(book.id).json")
            do {
                let data = try JSONEncoder().encode(book)
                try FileIO.writeAtomic(data: data, to: bookFilePath)
                DispatchQueue.main.async {
                    completion(.success(bookFilePath))
                    self.inProgress = false
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                    self.inProgress = false
                }
            }
        }
    }

    func deleteBookFromLibrary(book: any RunAndReadBook, completion: @escaping (Result<Void, Error>) -> Void) {
        inProgress = true
        DispatchQueue.global(qos: .userInitiated).async {
            let bookFilePath = if book.playerType() == .audio {
                 self.audioLibraryFolderPath.appendingPathComponent("\(book.id).json")
            } else {
                 self.libraryFolderPath.appendingPathComponent("\(book.id).json")
            }
            do {
                if FileManager.default.fileExists(atPath: bookFilePath.path) {
                    try FileIO.removeItem(at: bookFilePath)
                }
                self.deleteSavedProgress(for: book.id)
                //TODO: remove audio file
                self.deleteCurrentBook {
                    DispatchQueue.main.async {
                        completion(.success(()))
                        self.inProgress = false
                    }
                }
            } catch {
                AppLogger.persistence.error("Failed to delete book from library at \(bookFilePath.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                DispatchQueue.main.async {
                    completion(.failure(error))
                    self.inProgress = false
                }
            }
        }
    }
    
    func deleteAudioBookFromLibrary(book: AudioBook, completion: @escaping (Result<Void, Error>) -> Void) {
        inProgress = true
        DispatchQueue.global(qos: .userInitiated).async {
            let fileManager = FileManager.default
            let bookFilePath = self.audioLibraryFolderPath.appendingPathComponent("\(book.id).json")
            
            do {
                // Remove the JSON metadata file
                if fileManager.fileExists(atPath: bookFilePath.path) {
                    try FileIO.removeItem(at: bookFilePath)
                }
                
                self.deleteSavedProgress(for: book.id)

                // Remove the audio file
                if let audioFilePath = book.pathToAudio(), fileManager.fileExists(atPath: audioFilePath.path) {
                    try FileIO.removeItem(at: audioFilePath)
                }
                
                DispatchQueue.main.async {
                    completion(.success(()))
                    self.inProgress = false
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                    self.inProgress = false
                }
            }
        }
    }

    // Issue 1 fix: converted from AnyPublisher to async.
    private func loadBookFromLibrary(id: String) async -> (any RunAndReadBook)? {
        let bookFilePath1 = libraryFolderPath.appendingPathComponent("\(id).json")
        let bookFilePath2 = audioLibraryFolderPath.appendingPathComponent("\(id).json")
        if fileManager.fileExists(atPath: bookFilePath1.path) {
            do {
                let data = try FileIO.readData(at: bookFilePath1)
                let book = try JSONDecoder().decode(Book.self, from: data)
                applySavedProgress(to: book)
                return book
            } catch {
                AppLogger.persistence.error("Failed to load text book at \(bookFilePath1.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return nil
            }
        } else if fileManager.fileExists(atPath: bookFilePath2.path) {
            do {
                let data = try FileIO.readData(at: bookFilePath2)
                let book = try JSONDecoder().decode(AudioBook.self, from: data)
                applySavedProgress(to: book)
                return book
            } catch {
                AppLogger.persistence.error("Failed to load audio book at \(bookFilePath2.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        return nil
    }

    // Issue 1 fix: converted from AnyPublisher to async.
    private func loadLibrary() async -> [any RunAndReadBook] {
        do {
            let file1URLs = try fileManager.contentsOfDirectory(at: libraryFolderPath, includingPropertiesForKeys: nil)
            let file2URLs = try fileManager.contentsOfDirectory(at: audioLibraryFolderPath, includingPropertiesForKeys: nil)
            var books: [any RunAndReadBook] = []

            // Only book files: a crashed atomic write can leave a hidden ".tmp_" copy behind.
            for fileURL in file1URLs where fileURL.pathExtension == "json" {
                do {
                    let data = try FileIO.readData(at: fileURL)
                    if let book = try? JSONDecoder().decode(Book.self, from: data) {
                        applySavedProgress(to: book)
                        books.append(book)
                    } else {
                        AppLogger.persistence.debug("Skipping unreadable text book at \(fileURL.lastPathComponent, privacy: .public)")
                    }
                } catch {
                    // readData logs already; continue
                }
            }
            for fileURL in file2URLs where fileURL.pathExtension == "json" {
                do {
                    let data = try FileIO.readData(at: fileURL)
                    if let book = try? JSONDecoder().decode(AudioBook.self, from: data) {
                        applySavedProgress(to: book)
                        books.append(book)
                    } else {
                        AppLogger.persistence.debug("Skipping unreadable audio book at \(fileURL.lastPathComponent, privacy: .public)")
                    }
                } catch {
                    // readData logs already; continue
                }
            }
            return books
        } catch {
            AppLogger.persistence.error("Failed to enumerate library folders: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func addABookmark() {
        if let book = self.currentBook {
            book.bookmarks.insert(Bookmark(position: book.lastPosition), at: 0)
        }
    }

    func updateLastPosition(for bookId: String, newPosition: Int) {
        self.currentBook?.lastPosition = newPosition
        self.currentBook?.created = Date.now
    }

    // MARK: - Reading progress

    // Position, bookmarks and speed live in a small file next to the library, so they can
    // be saved often while a book plays. The book file itself holds the whole text (up to
    // a few MB) and is only rewritten when the book is edited.
    private struct BookProgress: Codable {
        let lastPosition: Int
        let bookmarks: [Bookmark]
        let created: Date
        // Missing in files saved before the player had its own speed control.
        let voiceRate: Float?
    }

    // One queue for these files: saves land in order, and a load that follows a save sees it.
    private let progressQueue = DispatchQueue(label: "com.answersolutions.runandread.progress", qos: .userInitiated)

    private func progressFilePath(for bookId: String) -> URL {
        progressFolderPath.appendingPathComponent("\(bookId).json")
    }

    /// Saves the current book's position, bookmarks and speed. Call on the main thread.
    /// With `throttled`, does nothing if the last save was under 15 seconds ago.
    func saveProgress(throttled: Bool = false) {
        guard let book = currentBook else { return }
        if throttled && Date().timeIntervalSince(lastProgressSave) < 15 {
            return
        }
        lastProgressSave = Date()
        // Snapshot on the main thread, write off it: the book keeps changing while it plays.
        let snapshot = BookProgress(lastPosition: book.lastPosition, bookmarks: book.bookmarks, created: book.created, voiceRate: book.voiceRate)
        let url = progressFilePath(for: book.id)
        progressQueue.async {
            do {
                let data = try JSONEncoder().encode(snapshot)
                try FileIO.writeAtomic(data: data, to: url)
            } catch {
                AppLogger.persistence.error("Failed to save progress at \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func applySavedProgress(to book: any RunAndReadBook) {
        let url = progressFilePath(for: book.id)
        let saved = progressQueue.sync {
            fileManager.fileExists(atPath: url.path) ? try? Data(contentsOf: url) : nil
        }
        guard let data = saved,
              let progress = try? JSONDecoder().decode(BookProgress.self, from: data) else {
            return
        }
        book.lastPosition = progress.lastPosition
        book.bookmarks = progress.bookmarks
        book.created = progress.created
        if let voiceRate = progress.voiceRate {
            book.voiceRate = voiceRate
        }
    }

    private func deleteSavedProgress(for bookId: String) {
        progressQueue.sync {
            try? fileManager.removeItem(at: progressFilePath(for: bookId))
        }
    }

    func persist(completion: @escaping (Result<URL, Error>) -> Void) {
        saveProgress()
        if let b = currentBook as? Book{
            saveBookToLibrary(book: b, completion: completion)
        } else if let b = currentBook as? AudioBook{
            saveAudioBookToLibrary(book: b, completion: completion)
        }
    }

    func updateBookMetadata(for bookId: String, title: String, author: String, language: Locale, voice: AVSpeechSynthesisVoice, voiceRate: Float, onSave: @escaping () -> Void) {
        guard let index = library.firstIndex(where: { $0.id == bookId }) else {
            return
        }
        
        if let book = library[index] as? Book { // Safely downcast to TextBook
            book.title = title
            book.author = author
            book.language = language
            book.voice = voice
            book.applySettingsRate(voiceRate)
            
            saveBookToLibrary(book: book) { _ in
                onSave()
            }
        } else if let audioBook = library[index] as? AudioBook {
            audioBook.title = title
            audioBook.author = author
            audioBook.applySettingsRate(voiceRate)
            saveAudioBookToLibrary(book: audioBook) { _ in
                onSave()
            }
        }
    }

    // Issue 1 fix: cancellables removed — all five methods below now use Task.detached
    // so nothing is ever stored in a shared Set from a background thread.

    func loadBooks(onLoaded: @escaping () -> Void) {
        isLibraryLoading = true
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            var books = await self.loadLibrary()
            // The sample books are offered once. A reader who deleted them all keeps an empty library.
            if books.isEmpty && !UserDefaults.standard.bool(forKey: BookManager.defaultLibrarySeededKey) {
                self.seedDefaultLibrary()
                UserDefaults.standard.set(true, forKey: BookManager.defaultLibrarySeededKey)
                books = await self.loadLibrary()
            }
            let sorted = books.sorted(by: { $0.created > $1.created })
            await MainActor.run {
                self.library = sorted
                self.isLibraryLoading = false
                onLoaded()
            }
        }
    }

    /// Copies the bundled sample books into the library folder.
    private func seedDefaultLibrary() {
        guard let folderURL = Bundle.main.resourceURL,
              let contents = try? fileManager.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil) else {
            AppLogger.persistence.error("Bundle resources not found, sample books were not added")
            return
        }
        for fileURL in contents where fileURL.pathExtension == "json" {
            // Bundled books are named after their id, so the file can be copied as is.
            let destination = libraryFolderPath.appendingPathComponent(fileURL.lastPathComponent)
            guard !fileManager.fileExists(atPath: destination.path) else { continue }
            do {
                try fileManager.copyItem(at: fileURL, to: destination)
            } catch {
                AppLogger.persistence.error("Failed to add sample book \(fileURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // Issue 1 fix: no more nested Combine sinks from background thread.
    // Issue 2 fix: onLoaded() is now always called regardless of whether a saved book ID exists.
    func loadCurrentBook(onLoaded: @escaping () -> Void) {
        inProgress = true
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let bookId = await self.loadCurrentBookId()
            let book: (any RunAndReadBook)? = if let id = bookId {
                await self.loadBookFromLibrary(id: id)
            } else {
                nil
            }
            await MainActor.run {
                self.audioPath = nil
                self.currentBookId = bookId
                self.currentBook = book
                onLoaded()
                self.inProgress = false
            }
        }
    }

    func loadText(from fileURL: URL, onLoaded: @escaping (BookFile?, String?) -> Void) {
        Task.detached(priority: .userInitiated) {
            do {
                let bookFile = try await FileTextExtractor.extractText(from: fileURL)
                await MainActor.run { onLoaded(bookFile, nil) }
            } catch {
                let message = error.localizedDescription
                await MainActor.run { onLoaded(nil, message) }
            }
        }
    }
}
