//
//  PlaybackLogicTests.swift
//  RunAndReadTests
//
//  Pure logic behind playback position, import and speed settings.
//

import Testing
import Foundation
@testable import RunAndRead

struct SpokenFrameTests {

    @Test func mapsCharacterPositionToWord() {
        // "one two three": one at 0, two at 4, three at 8.
        let frame = SpokenFrame(startIndex: 100, words: ["one", "two", "three"])
        #expect(frame.text == "one two three")
        #expect(frame.wordIndex(atUTF16: 0) == 0)
        #expect(frame.wordIndex(atUTF16: 2) == 0)
        #expect(frame.wordIndex(atUTF16: 4) == 1)
        #expect(frame.wordIndex(atUTF16: 7) == 1)
        #expect(frame.wordIndex(atUTF16: 8) == 2)
        #expect(frame.wordIndex(atUTF16: 500) == 2)
        #expect(frame.endIndex == 103)
    }

    @Test func aWordTheSynthesizerSplitsStaysOneWord() {
        // The synthesizer reports "well" and "known" separately for "well-known".
        // Both positions belong to the same word of the frame, so nothing drifts.
        let frame = SpokenFrame(startIndex: 0, words: ["a", "well-known", "fact"])
        #expect(frame.wordIndex(atUTF16: 2) == 1)
        #expect(frame.wordIndex(atUTF16: 7) == 1)
        #expect(frame.wordIndex(atUTF16: 13) == 2)
    }

    @Test func countsUTF16UnitsLikeTheSynthesizerDoes() {
        // The emoji is two UTF-16 units, so "b" starts at 3, not 2.
        let frame = SpokenFrame(startIndex: 0, words: ["😀", "b"])
        #expect(frame.wordIndex(atUTF16: 2) == 0)
        #expect(frame.wordIndex(atUTF16: 3) == 1)
    }

    @Test func emptyFrameIsSafe() {
        let frame = SpokenFrame(startIndex: 5, words: [])
        #expect(frame.wordIndex(atUTF16: 10) == 0)
        #expect(frame.endIndex == 5)
    }
}

struct TextImportTests {

    @Test func splitsTextIntoPagesOfWholeParagraphs() {
        let paragraph = String(repeating: "word ", count: 100)   // 500 characters
        let text = Array(repeating: paragraph, count: 10).joined(separator: "\n\n")
        let pages = FileTextExtractor.pages(from: text, pageLength: 2000)
        #expect(pages.count > 1)
        #expect(pages.allSatisfy { $0.count <= 2000 })
        // Nothing lost: every word is still there.
        let words = pages.joined(separator: " ").split(whereSeparator: \.isWhitespace).count
        #expect(words == 1000)
    }

    @Test func aParagraphLongerThanAPageIsKeptWhole() {
        let long = String(repeating: "x", count: 5000)
        #expect(FileTextExtractor.pages(from: long, pageLength: 2000) == [long])
    }

    @Test func blankTextGivesNoPages() {
        #expect(FileTextExtractor.pages(from: " \n\n  \n").isEmpty)
    }

    @Test func readsUTF8AndWindows1251() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let russian = "Все счастливые семьи похожи друг на друга, каждая несчастливая семья несчастлива по-своему."
        let utf8 = directory.appendingPathComponent("utf8.txt")
        try russian.data(using: .utf8)!.write(to: utf8)
        #expect(try FileTextExtractor.readText(at: utf8) == russian)

        let cp1251 = directory.appendingPathComponent("cp1251.txt")
        try russian.data(using: .windowsCP1251)!.write(to: cp1251)
        #expect(try FileTextExtractor.readText(at: cp1251) == russian)
    }

    @Test func unsupportedFileTypeIsRejectedWithAReadableMessage() async {
        let url = URL(fileURLWithPath: "/tmp/book.docx")
        await #expect(throws: ExtractionError.self) {
            try await FileTextExtractor.extractText(from: url)
        }
        #expect(ExtractionError.unsupportedFormat.localizedDescription.contains("TXT"))
    }

    @Test func emptyTextFileIsRejectedInsteadOfBecomingABook() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("   \n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: ExtractionError.self) {
            try await FileTextExtractor.extractText(from: url)
        }
    }
}

struct SpeedTests {

    @Test func everySpeedOnTheSelectorSurvivesARoundTrip() {
        // The selector offered 0.9 and 1.1, and both were silently saved as 1.0.
        for speed in SpeechSpeedSelector.speeds {
            #expect(speed.speedToPlaybackRate().playbackRateToSpeed() == speed)
        }
    }

    @Test func labelsDropUselessZeros() {
        let labels = SpeechSpeedSelector.speeds.map { SpeedControlView.label(for: $0, locale: Locale(identifier: "en_US")) }
        #expect(labels == ["0.25×", "0.5×", "0.75×", "0.9×", "1×", "1.1×", "1.25×", "1.5×", "2×"])
    }

    @Test func tappingGoesThroughEverySpeedAndStartsOver() {
        var speed: Float = 1.0
        var visited: [Float] = []
        for _ in SpeechSpeedSelector.speeds {
            speed = SpeedControlView.speed(after: speed)
            visited.append(speed)
        }
        #expect(visited == [1.1, 1.25, 1.5, 2.0, 0.25, 0.5, 0.75, 0.9, 1.0])
        // A speed that is not on the list, from an imported audiobook.
        #expect(SpeedControlView.speed(after: 1.3) == 1.5)
    }

    @Test func thePlayerSpeedDoesNotReplaceTheOneInSettings() throws {
        let book = Book(title: "T", author: "A", language: Locale(identifier: "en-US"), voiceIdentifier: nil,
                        voiceRate: 1.25, text: ["word"], lastPosition: 0, bookmarks: [])
        book.voiceRate = 2.0
        book.applySettingsRate(1.25)
        #expect(book.voiceRate == 2.0)
        let saved = try JSONDecoder().decode(Book.self, from: JSONEncoder().encode(book))
        #expect(saved.settingsRate == 1.25)

        book.applySettingsRate(1.5)
        #expect(book.settingsRate == 1.5)
        #expect(book.voiceRate == 1.5)
    }

    @MainActor @Test func changingTheSpeedOfTheVoiceKeepsThePlaceAndUpdatesTheTimes() {
        let text = Array(repeating: "word", count: 1000).joined(separator: " ")
        let book = Book(title: "T", author: "A", language: Locale(identifier: "en-US"), voiceIdentifier: nil,
                        voiceRate: 1.0, text: [text], lastPosition: 500, bookmarks: [])
        let player = TextToSpeechPlayer()
        var reported: (time: String, word: Int)?
        player.setup(currentBook: book, onSetUp: { _, _, _, _, _ in },
                     progressCallback: { time, word, _, _ in reported = (time, word) },
                     onAddBookmarkCallback: nil)
        #expect(player.totalTime == 4999 * Book.SECONDS_PER_CHARACTER)

        player.setSpeed(2.0)

        #expect(player.totalTime == 4999 * Book.SECONDS_PER_CHARACTER / 2)
        #expect(reported?.word == 500)
        #expect(reported?.time == (2499 * Book.SECONDS_PER_CHARACTER / 2).formatSecondsToHMS())
        #expect(!player.isPlaying())
        player.stop()
    }

    @Test func cleaningKeepsLettersDigitsAndBasicPunctuation() {
        #expect("Hello, «world» — 42!".cleanedForTTS() == "Hello, world  42!")
        #expect("Привет, мир".cleanedForTTS() == "Привет, мир")
    }
}
