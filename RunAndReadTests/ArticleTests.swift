//
//  ArticleTests.swift
//  RunAndReadTests
//

import Testing
@testable import RunAndRead
import Foundation
import WebKit

struct ArticleLinkTests {

    @Test func findsTheLinkInsideSharedText() {
        let url = ArticleLink.first(in: "Worth reading: https://x.com/user/status/1?s=46 (via X)")
        #expect(url?.absoluteString == "https://x.com/user/status/1?s=46")
    }

    @Test func addsTheSchemeAndUpgradesHttp() {
        #expect(ArticleLink.first(in: "example.com/story")?.absoluteString == "https://example.com/story")
        #expect(ArticleLink.first(in: "http://example.com/story")?.absoluteString == "https://example.com/story")
    }

    @Test func refusesTextWithoutAWebLink() {
        #expect(ArticleLink.first(in: "just some words") == nil)
        #expect(ArticleLink.first(in: "someone@example.com") == nil)
        #expect(ArticleLink.first(in: "") == nil)
    }
}

/// Runs the real script in a real web view, the way the app does.
@MainActor
struct ArticleExtractionTests {

    private final class LoadWaiter: NSObject, WKNavigationDelegate {
        var onFinish: (() -> Void)?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onFinish?() }
    }

    /// `extraSource` is JavaScript for one more entry in SOURCES, ahead of the real ones.
    private func extract(_ html: String, address: String, extraSource: String = "") async throws -> Article {
        let webView = WKWebView()
        let waiter = LoadWaiter()
        webView.navigationDelegate = waiter
        await withCheckedContinuation { continuation in
            waiter.onFinish = { continuation.resume() }
            webView.loadHTMLString(html, baseURL: URL(string: address))
        }
        let source = try #require(ArticleScript.source)
            .replacingOccurrences(of: "const SOURCES = [", with: "const SOURCES = [" + extraSource)
        let result: Any = try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(source, in: nil, in: .defaultClient) { continuation.resume(with: $0) }
        }
        return try #require(ArticleScript.decode(result))
    }

    private let sentence = "This is a long enough sentence, with a comma, to look like a real paragraph of an article."

    @Test func readsAnXArticleWithoutTheReplies() async throws {
        let article = try await extract("""
            <body><article><a href="/writer">Jane Writer</a><a href="/writer">@writer</a>
            <h1 data-article-part="title">The Title</h1><div data-article-part="byline">30 min read</div>
            <div data-article-part="body"><div data-article-body-html>
            <p><span>First paragraph.</span></p><h2>Part one</h2><ul><li><p>An item.</p></li></ul></div></div></article>
            <article><div lang="en" dir="auto">A reply nobody asked for.</div></article></body>
            """, address: "https://x.com/writer/status/123?s=46")
        #expect(article == Article(title: "The Title", author: "Jane Writer",
                                   paragraphs: ["First paragraph.", "Part one", "An item."]))
    }

    @Test func readsTheRequestedXPost() async throws {
        let article = try await extract("""
            <body><article><a href="/other/status/1">1h</a><div lang="en" dir="auto">Parent post.</div></article>
            <article><a href="/writer">Jane Writer</a><a href="/writer/status/123">2h</a>
            <div lang="en" dir="auto" style="white-space: pre-wrap">Line one.\n\nLine two.</div></article></body>
            """, address: "https://x.com/writer/status/123")
        #expect(article == Article(title: "Post by Jane Writer", author: "Jane Writer",
                                   paragraphs: ["Line one.", "Line two."]))
    }

    @Test func readsAnOrdinaryPageWithoutMenusAndReferences() async throws {
        let body = (1...8).map { "<p>Paragraph \($0). \(sentence)<sup>[\($0)]</sup></p>" }.joined()
        let article = try await extract("""
            <html><head><title>Story</title><meta name="author" content="By Jane Writer"></head>
            <body><nav><a href="/">Home</a></nav><article><h1>Story</h1>\(body)
            <ol class="references"><li>Some citation, 2020.</li></ol></article>
            <footer>Copyright notice</footer></body></html>
            """, address: "https://www.example.com/story")
        #expect(article.title == "Story")
        #expect(article.author == "Jane Writer")
        #expect(article.paragraphs.first == "Paragraph 1. \(sentence)")
        #expect(article.paragraphs.count == 8)
    }

    /// Wikipedia folds every section on a phone; the text is there, only closed.
    @Test func readsFoldedSections() async throws {
        let body = String(repeating: "<p>\(sentence)</p>", count: 8)
        let article = try await extract("""
            <html><head><title>Folded</title></head><body><main><div>\(body)
            <h2>History</h2><div hidden="until-found"><p>Folded text. \(sentence)</p>\(body)</div>
            <div hidden><p>Never shown. \(sentence)</p></div></div></main></body></html>
            """, address: "https://example.org/wiki/Folded")
        #expect(article.paragraphs.contains { $0.hasPrefix("Folded text.") })
        #expect(!article.paragraphs.contains { $0.hasPrefix("Never shown.") })
    }

    @Test func fallsBackWhenTheXMarkersAreGone() async throws {
        let body = (1...8).map { "<p>Paragraph \($0). \(sentence)</p>" }.joined()
        let article = try await extract("<body><main><h1>The Title</h1>\(body)</main></body>",
                                        address: "https://x.com/writer/status/123")
        #expect(article.approximate)
        #expect(article.paragraphs.contains("Paragraph 8. \(sentence)"))
    }

    @Test(arguments: [
        "{ matches: () => true, read() { throw new Error('changed') } },",
        "{ matches: () => true, read: () => null },",
        "{ matches() { throw new Error('changed') }, read: () => null },"
    ])
    func aBrokenSourceDoesNotAffectTheOthers(brokenSource: String) async throws {
        let article = try await extract("""
            <body><article><a href="/writer">Jane Writer</a><h1 data-article-part="title">The Title</h1>
            <div data-article-body-html><p>First paragraph.</p></div></article></body>
            """, address: "https://x.com/writer/status/123", extraSource: brokenSource)
        #expect(article == Article(title: "The Title", author: "Jane Writer", paragraphs: ["First paragraph."]))
    }

    @Test func takesTheWholePageWhenReadabilityFails() async throws {
        let article = try await extract("<html><head><title>Page</title></head><body><p>Some text.</p></body></html>",
                                        address: "https://example.com/",
                                        extraSource: "{ matches() { Readability.prototype.parse = () => { throw 1 } }, read: () => null },")
        #expect(article == Article(title: "Page", author: "example.com", paragraphs: ["Some text."], approximate: true))
    }

    @Test func readsMediumOnAPublicationDomainWithoutItsLabels() async throws {
        let body = (1...8).map { "<p>Paragraph \($0). \(sentence)</p>" }.joined()
        let article = try await extract("""
            <html><head><title>Story</title><meta property="al:android:package" content="com.medium.reader">
            <meta name="author" content="Jane Writer"></head><body><article><h1>Story</h1>
            <p>Member-only story</p><p>18 min read</p><p>11 hours ago</p>\(body)
            <p>Press enter or click to view image in full size</p><p>Two years ago</p></article></body></html>
            """, address: "https://blog.example.com/story")
        #expect(article.author == "Jane Writer")
        #expect(!article.approximate)
        #expect(article.paragraphs.first == "Paragraph 1. \(sentence)")
        #expect(article.paragraphs.last == "Two years ago")
        #expect(article.paragraphs.count == 9)
    }

    @Test func anEmptyPageHasNoArticle() async throws {
        let article = try await extract("<html><body></body></html>", address: "https://example.com/")
        #expect(article.isEmpty)
    }
}

struct ArticleBookTests {

    @Test func theTitleIsSpokenOnce() {
        let article = Article(title: "Title", author: "Author", paragraphs: ["One.", "Two."])
        #expect(article.bookFile.content == ["Title\nOne.\nTwo."])
        #expect(article.bookFile.title == "Title")
        #expect(!article.bookFile.isAudioBook)

        let titled = Article(title: "Title", author: "", paragraphs: ["Title", "One."])
        #expect(titled.bookFile.content == ["Title\nOne."])
    }

    @Test func estimatesListeningTime() {
        #expect(Article(title: "", author: "", paragraphs: ["One two.", "Three"]).wordCount == 3)
        #expect(Article(title: "", author: "", paragraphs: ["Three"]).listeningMinutes == 1)
        #expect(Article(title: "", author: "", paragraphs: [String(repeating: "a", count: 7500)]).listeningMinutes == 10)
    }
}
