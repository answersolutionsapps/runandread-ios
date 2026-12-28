//
//  RunAndReadApp.swift
//  RunAndRead
//
//  Created by Serge Nes on 1/21/25.
//

import SwiftUI
import StoreKit
import UIKit

func askForAppRating() {
    if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
        SKStoreReviewController.requestReview(in: windowScene)
    }
}

@main
struct RunAndReadApp: App {
    private let bookManager = BookManager()
    private let simplePlayer = SimpleTTSPlayer()

    var body: some Scene {
        WindowGroup {
            SplashScreenView()
                .accentColor(Color("AccentColor"))
                .environmentObject(bookManager)
                .environmentObject(simplePlayer)
                .onOpenURL(perform: handleOpenFile(_:))
        }
    }

    private func handleOpenFile(_ url: URL) {
        // The library screen picks this up and imports it once.
        bookManager.openedFilePath = url
    }
}
