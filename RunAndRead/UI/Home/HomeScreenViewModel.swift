//
//  HomeScreenViewModel.swift
//  RunAndRead
//
//  Created by Serge Nes on 2/4/25.
//

import SwiftUI
import UniformTypeIdentifiers
import UIKit
import Combine

class HomeScreenViewModel: ObservableObject {
    
    @Published var showFilePicker = false
    @Published var searchText = "" {
        didSet {
            updateFilteredBooks() // Recalculate filtered books when searchText changes
        }
    }
    @Published var filteredBooks: [any RunAndReadBook] = []
    @Published var errorMessage: String? = nil
    @Published var showErrorMessage = false
    
    @Binding var path: NavigationPath
    var bookManager: BookManager

    init(bookManager: BookManager, path: Binding<NavigationPath>) {
        self.bookManager = bookManager
        _path = path
    }
    
    var dataSource: [any RunAndReadBook] {
        return bookManager.library
    }
    
    private func updateFilteredBooks() {
        filteredBooks = dataSource.sorted(by: { b1, b2 in
            b1.created > b2.created
        }).filter {
            searchText.isEmpty ||
            $0.title.localizedCaseInsensitiveContains(searchText) ||
            $0.author.localizedCaseInsensitiveContains(searchText)
        }
    }

    func loadBooks() {
        self.bookManager.loadBooks() {
            self.updateFilteredBooks()
        }
    }

//    func handleFileSelection(fileURL: URL) {
//        DispatchQueue.main.async {
//            self.bookManager.inProgress = true
//        }
//        bookManager.loadText(from: fileURL) { bookFile, error in
//            guard let bookFile = bookFile else {
//                DispatchQueue.main.async {
//                    self.errorMessage = error
//                    self.showErrorMessage = true
//                    self.bookManager.inProgress = false
//                }
//                return
//            }
//            
//            self.bookManager.plainTextData = bookFile.content
//            self.bookManager.plainTextData.append(". This text has been narrated by the Run and Read app! We hope you enjoyed listening!")
//            
//            self.bookManager.titleData = bookFile.title
//            self.bookManager.authorData = bookFile.author
//
//            DispatchQueue.main.async {
//                self.showFilePicker = false
//            }
//        }
//    }

    func handleClipboard() {
        if let text = UIPasteboard.general.string {
            bookManager.plainTextData = [text, ". Narrated by Run and Read!"]
        }
    }
    
    func handleClipboardWebLink() {
        if let text = UIPasteboard.general.string, let url = URL(string: text) {
            bookManager.loadText2(from: url) { bookFile, error in
                guard let bookFile = bookFile else {
                    DispatchQueue.main.async {
                        self.errorMessage = error
                        self.showErrorMessage = true
                        self.bookManager.inProgress = false
                    }
                    return
                }
                
                self.bookManager.plainTextData = bookFile.content
                self.bookManager.plainTextData.append(". This text has been narrated by the Run and Read app! We hope you enjoyed listening!")
                
                self.bookManager.titleData = bookFile.title
                self.bookManager.authorData = bookFile.author
                DispatchQueue.main.async {
                    self.showFilePicker = false
                }
            }
        }
    }
    
    /// Fires when "Open in" hands a file to the app.
    var openedFile: AnyPublisher<URL, Never> {
        bookManager.$openedFilePath.compactMap { $0 }.receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }

    /// A new book is being created: forget the book that was open, or the settings
    /// screen would show and overwrite that one instead.
    private func startNewBook() {
        bookManager.currentBook = nil
        bookManager.currentBookId = nil
    }

    func onSelectBook(book: any RunAndReadBook) {
        bookManager.saveCurrentBook(book: book) {
            DispatchQueue.main.async {
                self.path.append(AppScreen.player)
            }
        }
    }
    
    func onFileSelected(fileURL: URL) {
        DispatchQueue.main.async {
            self.bookManager.inProgress = true
        }
        bookManager.loadText(from: fileURL) { bookFile, error in
            guard let bookFile = bookFile else {
                DispatchQueue.main.async {
                    self.errorMessage = error
                    self.showErrorMessage = true
                    self.bookManager.inProgress = false
                }
                return
            }
            
            if bookFile.isAudioBook {
//                self.bookManager.plainTextPartData =  bookFile.text
//                self.bookManager.audioPath =  bookFile.audioPath
//                self.bookManager.plainTextData = []
//                self.bookManager.titleData = bookFile.title
//                self.bookManager.authorData = bookFile.author
                
                self.bookManager.defineAudioBookFields(bookFile: bookFile)
                
                    let book = AudioBook(
                        title: bookFile.title,
                        author: bookFile.author,
                        language: Locale(identifier: bookFile.language),
                        voiceRate: bookFile.rate,
                        parts: bookFile.text,
                        audioFilePath: bookFile.audioPath,
                        voice: bookFile.voice,
                        model: bookFile.model,
                        book_source: bookFile.book_source
                    )
                    
                    self.bookManager.saveAudioBookToLibrary(book: book) { result in
                        switch result {
                        case .success(let fileURL):
                            print("Book saved successfully at: \(fileURL.path)")
                            self.bookManager.saveCurrentBook(book: book) {
                                DispatchQueue.main.async {
                                    self.path.append(AppScreen.player)
                                }
                            }
                        case .failure(let error):
                            print("Failed to save book: \(error.localizedDescription)")
                        }
                    }
            } else {
                self.startNewBook()
                self.bookManager.defineTextBookFields(bookFile: bookFile)
                
//                self.bookManager.audioPath = nil
//                self.bookManager.plainTextPartData = []
//                self.bookManager.plainTextData =  bookFile.content
//                self.bookManager.plainTextData.append("This text has been narrated by the Run and Read app! We hope you enjoyed listening!")
//                self.bookManager.titleData = bookFile.title
//                self.bookManager.authorData = bookFile.author
                
                DispatchQueue.main.async {
                    self.path.append(AppScreen.newBook)
                    
                    DispatchQueue.main.async {
                        self.bookManager.inProgress = false
                    }
                    
                }
            }
        }
    }
    
    func onBackToForegraund() {
        if let url = bookManager.takeOpenedFile() {
            onFileSelected(fileURL: url)
            
//            if url.absoluteString.hasSuffix(".randr") {
//                //TODO: Open Audiobook
//                
//            } else {
//                bookManager.loadText(from: url) { bookFile, error in
//                    self.bookManager.openedFilePath?.stopAccessingSecurityScopedResource()
//                    self.bookManager.openedFilePath = nil
//                    guard let bookFile = bookFile else {
//                        DispatchQueue.main.async {
//                            self.errorMessage = error
//                            self.showErrorMessage = true
//                            self.bookManager.inProgress = false
//                        }
//                        return
//                    }
//                    
//                    if bookFile.isAudioBook {
//                        self.bookManager.plainTextPartData =  bookFile.text
//                        self.bookManager.audioPath =  bookFile.audioPath
//                        self.bookManager.plainTextData = []
//                    } else {
//                        self.bookManager.audioPath = ""
//                        self.bookManager.plainTextPartData = []
//                        self.bookManager.plainTextData =  bookFile.content
//                        self.bookManager.plainTextData.append("This text has been narrated by the Run and Read app! We hope you enjoyed listening!")
//                    }
//                    self.bookManager.titleData = bookFile.title
//                    self.bookManager.authorData = bookFile.author
//
//                    DispatchQueue.main.async {
//                        print("loadText.title => \(bookFile.title)")
//                        print("loadText.author => \(bookFile.author)")
//                        self.path.append(AppScreen.newBook)
//                        self.bookManager.inProgress = false
//                    }
//                }
//            }
        }
    }
    
    func onPasteFromClipboard(text: String) {
        startNewBook()
        // Through the same path as a file, so stale title, author and audio fields
        // from an earlier import are cleared and the language is detected.
        bookManager.defineTextBookFields(bookFile: BookFile(
            title: "", author: "", content: FileTextExtractor.pages(from: text),
            audioPath: "", text: [], language: "en_US", rate: 1.0,
            voice: "Unknown", model: "Unknown", book_source: "Unknown"))
        path.append(AppScreen.newBook)
    }
    
    func onShowAbout() {
        self.path.append(AppScreen.about)
    }
    
    func isLoading() -> Bool {
        return bookManager.inProgress
    }
    
    @MainActor func onShowFilePicker(){
        showFilePicker = true
    }
}

