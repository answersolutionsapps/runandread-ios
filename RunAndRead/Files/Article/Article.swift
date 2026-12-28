//
//  Article.swift
//  RunAndRead
//

import Foundation

/// The readable part of a web page, as ArticleExtractor.js returns it.
struct Article: Decodable, Equatable {
    let title: String
    let author: String
    let paragraphs: [String]
    /// Found by a fallback: menus or comments may be mixed in.
    var approximate = false

    var isEmpty: Bool { paragraphs.isEmpty }

    var wordCount: Int {
        var count = 0
        for paragraph in paragraphs {
            // Unlike splitting by spaces, this also counts Chinese and Japanese words.
            paragraph.enumerateSubstrings(in: paragraph.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in
                count += 1
            }
        }
        return count
    }

    /// Estimated the same way as the length of a book in the library, so both agree.
    var listeningMinutes: Int {
        let characters = paragraphs.reduce(0) { $0 + $1.count + 1 }
        return max(1, Int((Double(characters) * Book.SECONDS_PER_CHARACTER / 60).rounded()))
    }

    var bookFile: BookFile {
        // The title is spoken first, unless the text already opens with it.
        let spoken = title.isEmpty || paragraphs.first == title ? paragraphs : [title] + paragraphs
        return BookFile(
            title: title,
            author: author,
            content: FileTextExtractor.pages(from: spoken.joined(separator: "\n")),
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

enum ArticleLink {
    /// The first web link in a text. Apps often share a link together with a title or a
    /// comment, and people type "example.com" without the scheme.
    static func first(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, options: [], range: range) {
            guard let url = match.url,
                  var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                continue
            }
            // The system blocks plain http pages.
            components.scheme = "https"
            return components.url
        }
        return nil
    }
}

enum ArticleScript {
    /// Readability and the extractor in one function, so nothing leaks into the page.
    static let source: String? = {
        guard let readability = resource("Readability"), let extractor = resource("ArticleExtractor") else {
            return nil
        }
        return "(() => { let module;\n\(readability)\n\(extractor)\nreturn extractArticle(); })()"
    }()

    private static func resource(_ name: String) -> String? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "js") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    static func decode(_ result: Any?) -> Article? {
        guard let json = result as? String else {
            return nil
        }
        return try? JSONDecoder().decode(Article.self, from: Data(json.utf8))
    }
}
