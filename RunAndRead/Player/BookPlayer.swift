//
//  BookPlayer.swift
//  RunAndRead
//
//  Created by Serge Nes on 12/12/25.
//

import Foundation

protocol BookPlayer {
    // Core transport controls
    func playPause()
    func pause()
    /// Called whenever playback starts or stops, whatever caused it.
    var onPlayingChanged: ((Bool) -> Void)? { get set }
    func rewind()
    func fastForward()
    func isPlaying() -> Bool
    func stop()

    // Progress/position
    func definePosition(value: Int, updateLabel: ((String) -> Void)?)
    func updateProgress()

    // Speed, 1.0 is normal. Takes effect right away and keeps the play/pause state.
    func setSpeed(_ newSpeed: Float)
    /// Length of the whole book at the current speed.
    var totalTimeString: String { get }

    // Bookmarks and metadata helpers
    func generateBookmarks(for book: any RunAndReadBook)
}

extension BookPlayer {
    // Provide safe defaults for optional features on specific implementations
    func definePosition(value: Int) {
        definePosition(value: value, updateLabel: nil)
    }
    func generateBookmarks(for book: any RunAndReadBook) { /* no-op by default */ }
}
