//
//  FileTextExtractor.swift
//  RunAndRead
//
//  Created by Serge Nes on 1/29/25.
//

import Foundation
import EPUBKit
import SwiftSoup
import PDFKit
import ZIPFoundation

struct AudioBookFileJson: Codable {
    let title: String
    let author: String
    let text: [TextPart]

    let language: String
    let rate: Float
    let voice: String
    let model: String
    let book_source: String
}


struct BookFile: Codable {
    /// True for a .randr audiobook, false for a book the app reads aloud itself.
    var isAudioBook: Bool { !audioPath.isEmpty }

    let title: String
    let author: String
    let content: [String]
    let audioPath: String
    let text: [TextPart]

    let language: String
    let rate: Float
    let voice: String
    let model: String
    let book_source: String
}

enum ExtractionError: LocalizedError {
    case invalidFileName
    case zipExtractionFailed
    case missingFiles
    case invalidJSON
    case fileCopyFailed
    case unsupportedFormat
    case unreadableText
    case noText
    case brokenEPUB
    case unreadablePDF

    var errorDescription: String? {
        switch self {
        case .invalidFileName: return "The file name could not be read."
        case .zipExtractionFailed: return "The file could not be unpacked. It may be damaged."
        case .missingFiles: return "This is not a complete Run & Read audiobook: book.json or audio.mp3 is missing."
        case .invalidJSON: return "The audiobook description (book.json) could not be read."
        case .fileCopyFailed: return "The audio could not be saved. Check the free space on the device."
        case .unsupportedFormat: return "This file type is not supported. Open a TXT, EPUB, PDF or RANDR file."
        case .unreadableText: return "The text encoding of this file could not be recognized."
        case .noText: return "No readable text was found in this file. A scanned PDF or a picture book has no text to read aloud."
        case .brokenEPUB: return "This EPUB could not be read. It may be damaged or protected."
        case .unreadablePDF: return "This PDF could not be opened. It may be damaged or password protected."
        }
    }
}

class FileTextExtractor {

    // MARK: - Issue 3 fix: replaced DispatchSemaphore+dataTask with async URLSession.data(from:)
    static func extractTextFromWeb(from fileURL: URL) async throws -> BookFile {
        return try await extractTextFromHTML(url: fileURL)
    }

    static func extractText(from fileURL: URL) async throws -> BookFile {
        // A file opened in place from Files or another app is only readable inside this scope.
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        let book: BookFile
        switch fileURL.pathExtension.lowercased() {
        case "randr":
            return try extractAudioBookFromRANDR(fileURL)
        case "epub":
            book = try extractTextFromEPUB(fileURL)
        case "txt":
            book = try extractTextFromTXT(fileURL)
        case "pdf":
            book = try extractTextFromPDF(fileURL)
        default:
            throw ExtractionError.unsupportedFormat
        }
        // Without this check an empty result was saved as a broken audiobook.
        guard book.content.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw ExtractionError.noText
        }
        return book
    }

    /// A fresh folder under the system temp directory. Archives are unpacked here, never
    /// into Documents: a folder named after the file could collide with the app's own
    /// "library" or "audio" folders.
    private static func makeScratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func findFile(named name: String, under directory: URL) -> URL? {
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            // macOS zip tools add a __MACOSX folder with shadow copies of every file.
            if url.lastPathComponent == name && !url.pathComponents.contains("__MACOSX") {
                return url
            }
        }
        return nil
    }

    static func extractAudioBookFromRANDR(_ fileURL: URL) throws -> BookFile {
        let fileManager = FileManager.default
        let extractionDirectory: URL
        do {
            extractionDirectory = try makeScratchDirectory()
            try fileManager.unzipItem(at: fileURL, to: extractionDirectory)
        } catch {
            throw ExtractionError.zipExtractionFailed
        }
        defer {
            try? fileManager.removeItem(at: extractionDirectory)
        }

        // Found by name wherever they are, so a renamed .randr file still imports.
        guard let bookJSONURL = findFile(named: "book.json", under: extractionDirectory),
              let audioFileURL = findFile(named: "audio.mp3", under: extractionDirectory) else {
            throw ExtractionError.missingFiles
        }

        let book: AudioBookFileJson
        do {
            book = try JSONDecoder().decode(AudioBookFileJson.self, from: Data(contentsOf: bookJSONURL))
        } catch {
            throw ExtractionError.invalidJSON
        }

        // One folder per import. Keyed by file name, two books called the same
        // shared one audio file and deleting either removed the audio of both.
        let rootDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let relativeAudioPath = "audio/\(UUID().uuidString)/audio.mp3"
        let finalAudioPath = rootDirectory.appendingPathComponent(relativeAudioPath)
        do {
            try fileManager.createDirectory(at: finalAudioPath.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: audioFileURL, to: finalAudioPath)
        } catch {
            throw ExtractionError.fileCopyFailed
        }

        return BookFile(
            title: book.title,
            author: book.author,
            content: [],
            audioPath: relativeAudioPath,
            text: book.text,
            language: book.language,
            rate: book.rate,
            voice: book.voice,
            model: book.model,
            book_source: book.book_source
        )
    }

    // Front and back matter that is not worth reading aloud. Whole file names only:
    // matching "section" or "title" anywhere in the name dropped every chapter of
    // books whose files are called Section0001.xhtml.
    private static let skippedEPUBFiles: Set<String> = [
        "cover", "titlepage", "title", "halftitlepage", "colophon", "imprint",
        "copyright", "uncopyright", "endnotes", "toc", "nav"
    ]

    static func extractContent(document: EPUBDocument) -> [String] {
        let contentFiles: [URL] = document.spine.items.compactMap { item in
            guard let manifestItem = document.manifest.items.first(where: { $0.value.id == item.idref })?.value else {
                return nil
            }
            let path = manifestItem.path.removingPercentEncoding ?? manifestItem.path
            return document.contentDirectory.appendingPathComponent(path)
        }

        return contentFiles
                .filter { url in
                    !skippedEPUBFiles.contains(url.deletingPathExtension().lastPathComponent.lowercased())
                }
                .flatMap { url -> [String] in
                    guard let html = try? readText(at: url) else {
                        return []
                    }
                    do {
                        return try SwiftSoup
                                .parse(html)
                                .select("p,h1,h2,h3,h4,h5,h6,pre")
                                .compactMap {
                                    try $0.text().trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                                .filter {
                                    !$0.isEmpty
                                }
                    } catch {
                        return []
                    }
                }
    }

    static func extractTextFromEPUB(_ fileURL: URL) throws -> BookFile {
        let fileManager = FileManager.default
        // Unpacked here with ZIPFoundation, which refuses entries that point outside
        // the destination folder, then parsed from the folder.
        let extractionDirectory: URL
        do {
            extractionDirectory = try makeScratchDirectory()
            try fileManager.unzipItem(at: fileURL, to: extractionDirectory)
        } catch {
            throw ExtractionError.zipExtractionFailed
        }
        defer {
            try? fileManager.removeItem(at: extractionDirectory)
        }

        guard let document = EPUBDocument(url: extractionDirectory) else {
            throw ExtractionError.brokenEPUB
        }
        return BookFile(
                title: document.title ?? "Unknown",
                author: document.author ?? "Unknown",
                content: extractContent(document: document),
                audioPath: "",
                text: [],
                language: "en_US",
                rate: 1.0,
                voice: "Unknown",
                model: "Unknown",
                book_source: "Unknown"
        )
    }

    /// Reads a text file whatever its encoding: UTF-8 first, then whatever Foundation detects
    /// (UTF-16, Windows-1251, Latin-1 and others).
    static func readText(at url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        var converted: NSString?
        let encoding = NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &converted, usedLossyConversion: nil)
        if encoding != 0, let converted {
            return converted as String
        }
        throw ExtractionError.unreadableText
    }

    /// Splits plain text into pages of whole paragraphs, about `pageLength` characters each.
    static func pages(from text: String, pageLength: Int = 2000) -> [String] {
        var pages: [String] = []
        var current = ""
        for paragraph in text.components(separatedBy: .newlines) {
            let trimmed = paragraph.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                continue
            }
            if !current.isEmpty && current.count + trimmed.count > pageLength {
                pages.append(current)
                current = ""
            }
            current += current.isEmpty ? trimmed : "\n" + trimmed
        }
        if !current.isEmpty {
            pages.append(current)
        }
        return pages
    }

    static func extractTextFromTXT(_ fileURL: URL) throws -> BookFile {
        let text = try readText(at: fileURL)
        return BookFile(
            title: fileURL.deletingPathExtension().lastPathComponent,
            author: "",
            content: pages(from: text),
            audioPath: "",
            text: [],
            language: "en_US",
            rate: 1.0,
            voice: "Unknown",
            model: "Unknown",
            book_source: "Unknown"
        )
    }

    static func extractTextFromPDF(_ fileURL: URL) throws -> BookFile {
        guard let document = PDFDocument(url: fileURL), !document.isLocked else {
            throw ExtractionError.unreadablePDF
        }
        var content = [String]()
        let pageCount = document.pageCount
        for pageIndex in 0..<pageCount {
            if let page = document.page(at: pageIndex) {
                let pageText = page.string ?? ""
                content.append(pageText)
            }
        }
        let title = document.documentAttributes?[AnyHashable("Title")] as? String ?? "Unknown"
        let author = document.documentAttributes?[AnyHashable("Author")] as? String ?? "Unknown"

        return BookFile(
                title: title,
                author: author,
                content: content, audioPath: "", text: [],
                language: "en_US",
                rate: 1.0,
                voice: "Unknown",
                model: "Unknown",
                book_source: "Unknown"
        )
    }

    // MARK: - Issue 3 fix: replaced DispatchSemaphore + dataTask with async URLSession.data(from:)
    static func extractTextFromHTML(url: URL) async throws -> BookFile {
        let (data, _) = try await URLSession.shared.data(from: url)

        let htmlContent: String
        if let decoded = String(data: data, encoding: .utf8) {
            htmlContent = decoded
        } else {
            htmlContent = String(data: data, encoding: .isoLatin1) ?? ""
        }

        if htmlContent.isEmpty {
            print("Failed to decode HTML content.")
            return BookFile(
                title: "Unknown", author: "Unknown", content: [],
                audioPath: "", text: [], language: "en_US",
                rate: 1.0, voice: "Unknown", model: "Unknown", book_source: "Unknown"
            )
        }

        var content = [String]()
        var title = "Unknown"
        var author = "Unknown"

        do {
            let document = try SwiftSoup.parse(htmlContent)
            let parsedTitle = try document.title()
            if !parsedTitle.isEmpty { title = parsedTitle }
            let parsedAuthor = try document.select("meta[name=author]").attr("content")
            if !parsedAuthor.isEmpty { author = parsedAuthor }
            content = try document
                    .select("p,h1,h2,h3,h4,h5,h6,pre")
                    .compactMap {
                        try? $0.text().trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    .filter {
                        !$0.isEmpty
                    }
        } catch {
            print("Failed to parse HTML: \(error.localizedDescription)")
        }

        return BookFile(
                title: title,
                author: author,
                content: content,
                audioPath: "",
                text: [],
                language: "en_US",
                rate: 1.0,
                voice: "Unknown",
                model: "Unknown",
                book_source: "Unknown"
        )
    }
}
