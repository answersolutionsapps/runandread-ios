//
//  BookTests.swift
//  RunAndReadTests
//
//  Created by Serge Nes on 2/3/25.
//

import Testing
@testable import RunAndRead
import Foundation

struct BookTests {

    private func makeBook(text: [String], lastPosition: Int) -> Book {
        Book(
            id: UUID().uuidString,
            title: "Test Book",
            author: "Test Author",
            language: Locale(identifier: "en"),
            voiceIdentifier: nil,
            voiceRate: 1.0,
            text: text,
            lastPosition: lastPosition,
            created: Date(),
            bookmarks: []
        )
    }

    // calculate() reports through a callback on the main queue. The tests wait for it:
    // before, they returned first and passed whatever the result was.
    private func calculated(_ book: Book) async {
        await withCheckedContinuation { continuation in
            book.calculate {
                continuation.resume()
            }
        }
    }

    @Test func calculatesProgressAndTotalTime() async {
        let book = makeBook(text: [
            "This is a sample text for testing purposes.",
            "We will check the time and position calculations.",
            "This is a sample text for testing purposes.",
            "We will check the time and position calculations."
        ], lastPosition: 15)

        await calculated(book)

        // 187 characters at 0.08 s each is 14.96 s, 86 characters before word 15 is 6.88 s.
        #expect(book.totalTime == "00:14")
        #expect(book.progressTime == "00:06")
        // 15 of 30 words, but a book counts as finished within 25 words of its end.
        #expect(book.isCompleted == true)
        #expect(book.isCalculating == false)
    }

    @Test func aBookReadToTheEndIsCompleted() async {
        let book = makeBook(text: ["This is a longer book text for testing."], lastPosition: 7)
        await calculated(book)
        #expect(book.isCompleted == true)
    }

    @Test func aLongBookAtTheStartIsNotCompleted() async {
        let book = makeBook(text: Array(repeating: "one two three four five six seven eight nine ten", count: 20), lastPosition: 0)
        await calculated(book)
        #expect(book.isCompleted == false)
    }

    @Test func aBookWithoutASavedVoiceStillDecodes() throws {
        // The bundled sample books carry no voice: the best installed one is chosen on load.
        let json = #"{"id":"a","title":"T","author":"A","language":"en-US","voiceRate":1.0,"text":["Hello."],"lastPosition":0,"created":760241396.0,"bookmarks":[]}"#
        let book = try JSONDecoder().decode(Book.self, from: Data(json.utf8))
        #expect(book.title == "T")
        #expect(book.text == ["Hello."])
    }
}
