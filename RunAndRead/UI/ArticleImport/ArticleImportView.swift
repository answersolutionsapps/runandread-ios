//
//  ArticleImportView.swift
//  RunAndRead
//

import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// "From Link": the user pastes a link, sees the page and adds its article as a book.
struct ArticleImportView: View {
    let onSelect: (Article) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = ArticleImportViewModel()
    @FocusState private var isLinkFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                linkBar
                Divider()
                if viewModel.phase == .idle {
                    hint
                } else {
                    WebPageView(webView: viewModel.webView)
                    Divider()
                    statusBar
                }
            }
            .navigationTitle("From Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .accentColor(Color("AccentColor"))
        // Scrolling the page down must not close the screen.
        .interactiveDismissDisabled(viewModel.phase != .idle)
        .onDisappear { viewModel.stop() }
    }

    private var linkBar: some View {
        HStack(spacing: UIConfig.smallSpace) {
            TextField("Link to an article", text: $viewModel.linkText)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($isLinkFocused)
                .onSubmit { viewModel.open() }
                .padding(12)
                .background(Color(.systemGray6))
            // The system paste button: no "Allow Paste" question.
            PasteButton(supportedContentTypes: [.url, .plainText]) { providers in
                paste(from: providers)
            }
            .labelStyle(.iconOnly)
        }
        .padding(.horizontal)
        .padding(.vertical, UIConfig.smallSpace)
    }

    private var hint: some View {
        VStack(spacing: UIConfig.normalSpace) {
            Image(systemName: "link")
                .font(.largeTitle)
                .accessibilityHidden(true)
            Text("Copy a link to an article, then tap the paste button.")
                .font(.title3)
                .multilineTextAlignment(.center)
        }
        .foregroundColor(.secondary)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var statusBar: some View {
        HStack(spacing: UIConfig.normalSpace) {
            switch viewModel.phase {
            case .idle:
                EmptyView()
            case .loading:
                ProgressView()
                Text("Looking for the article...")
                Spacer(minLength: 0)
            case .ready(let article, let wordCount):
                VStack(alignment: .leading, spacing: 2) {
                    Text(article.title)
                        .font(.headline)
                        .lineLimit(2)
                    Text("\(wordCount) words, about \(article.listeningMinutes) min")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    if article.approximate {
                        Text("The text may include menus or comments.")
                            .font(.subheadline)
                    }
                }
                Spacer(minLength: 0)
                Button("Add") {
                    isLinkFocused = false
                    onSelect(article)
                }
                .font(.headline)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            case .noText:
                Text("No article found on this page. If it asks you to sign in or accept cookies, do it here.")
                    .font(.subheadline)
                Spacer(minLength: 0)
            case .failed(let message):
                Text(message)
                    .font(.subheadline)
                Spacer(minLength: 0)
                Button("Try Again") { viewModel.open() }
            }
        }
        .padding()
        .frame(minHeight: 76)
    }

    private func paste(from providers: [NSItemProvider]) {
        guard let provider = providers.first else { return }
        isLinkFocused = false
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                paste(url?.absoluteString)
            }
        } else {
            _ = provider.loadObject(ofClass: String.self) { text, _ in
                paste(text)
            }
        }
    }

    private func paste(_ text: String?) {
        guard let text else { return }
        Task { @MainActor in
            viewModel.paste(text)
        }
    }
}

private struct WebPageView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

#Preview {
    ArticleImportView(onSelect: { _ in })
}
