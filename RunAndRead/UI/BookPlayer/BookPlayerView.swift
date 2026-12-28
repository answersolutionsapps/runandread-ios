import SwiftUI
import AVFoundation

struct BookPlayerView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @StateObject var viewModel: BookPlayerViewModel

    var body: some View {
        Group {
            if let book = viewModel.currentBook() {
                playerLayout(book: book)
            } else if viewModel.isInitializing() {
                Text("Loading...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("Error: No book found")
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
                .onAppear {
                    if !isPreview {
                        viewModel.setupBook()
                    } else {
                        viewModel.setupForPreview()
                    }
                }
                .onChange(of: scenePhase) { newPhase in
                    switch newPhase {
                    case .active:
                        nprint("App is active (foreground)")
                        viewModel.onBackToForegraund()
                    case .inactive:
                        nprint("App is inactive")
                    case .background:
                        viewModel.onMovedToBackground()
                    @unknown default:
                        nprint("Unknown scene phase")
                    }
                }
                .onDisappear {
                    viewModel.stopPlayer()
                }
                .onReceive(viewModel.openedFile) { _ in
                    viewModel.onBackToForegraund()
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    // Title plus symbol on every item, so the bar can stand on the side
                    // of the screen on iPhone Duo. A text-only item never goes vertical.
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: {
                            viewModel.onGoToLibrary()
                        }, label: {
                            Label("Library", systemImage: "books.vertical")
                        })
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: {
                            viewModel.onEditAction()
                        }, label: {
                            Label("Settings", systemImage: "gearshape")
                        })
                    }
                }
                .navigationBarBackButtonHidden(true)
    }

    /// Bookmarks and player controls.
    /// Narrow screen: stacked, the bookmark list takes whatever height the controls leave.
    /// Wide screen (iPad, iPhone Duo open): side by side in two equal halves, so the
    /// divider sits on the Duo fold and neither half is split by it.
    @ViewBuilder
    private func playerLayout(book: any RunAndReadBook) -> some View {
        if horizontalSizeClass == .regular {
            HStack(spacing: 0) {
                BookmarkListView(book: book)
                    .frame(maxWidth: .infinity)
                Divider()
                controlsPane(book: book)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            VStack(spacing: 0) {
                BookmarkListView(book: book)
                Divider()
                controlsPane(book: book)
            }
        }
    }

    private func controlsPane(book: any RunAndReadBook) -> some View {
        VStack {
            BookCoverDetailsView(book: book)
            PositionSliderView(book: book)
            Divider()
            HorizontalyScrolledTextView(
                highlite: (book is Book),
                words: viewModel.currentFrame,
                index: viewModel.currentWordIndexInFrame,
                locale: book.language)
            .frame(maxWidth: .infinity, maxHeight: 60)
            Divider()
            PlaybackControllsView(book: book)
        }
        .padding()
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    private func BookCoverDetailsView(book: any RunAndReadBook) -> some View {
        return VStack(spacing: 16) {
            Text(book.title)
                    .font(.title)
                    .lineLimit(3)
                    .fontWeight(.bold)

            Text(book.author)
                    .font(.title2)
                    .foregroundColor(.secondary)
        }
    }

    private func PlaybackControllsView(book: any RunAndReadBook) -> some View {
        return VStack {
            HStack(spacing: 40) {
                Button(action: { viewModel.onRewind() }) {
                    Image(systemName: "gobackward.30")
                            .font(.largeTitle)
                }
                        .accessibilityLabel("Rewind 30 seconds")
                Button(action: {
                    viewModel.onPlayPause()
                }) {
                    Image(systemName: viewModel.playButtonIconName())
                            .font(.system(size: 64))
                }
                        .accessibilityLabel("Play and Pause")
                Button(action: { viewModel.onFastForward() }) {
                    Image(systemName: "goforward.30")
                            .font(.largeTitle)
                }
                        .accessibilityLabel("Fastforward 30 seconds")
            }
                    .padding(.horizontal, 20)
                    .padding(.top, 20)

            HStack(spacing: 16) {
                Button(action: {
                    viewModel.addBookmark()
                    viewModel.generateBookmarks(book: book)
                }) {
                    Image(systemName: "bookmark.circle")
                            .font(.largeTitle)
                }
                        .disabled(!viewModel.isPlaying())
                        .accessibilityLabel("Add a bookmark")
                SpeedControlView(speed: viewModel.speed, settingsSpeed: viewModel.settingsSpeed) { speed in
                    viewModel.onSpeedSelected(speed)
                }
            }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 20)
        }
    }

    private func PositionSliderView(book: any RunAndReadBook) -> some View {
        return VStack {
            Slider(value: $viewModel.currentTime,
                    in: 0...viewModel.currentDuration,
                    onEditingChanged: { editing in
                        if !editing {
                            viewModel.updatePosition(book: book)
                        }
                    }
            )
            HStack {
                Text("\(viewModel.currentTimeString)").padding(.leading, 4)
                Spacer()
                Text("\(viewModel.currentDurationString)").padding(.trailing, 4)
            }
        }
                .padding(.horizontal)
    }

    private func BookmarkListView(book: any RunAndReadBook) -> some View {
        return List {
            ForEach(book.bookmarks, id: \.position) { item in
                Text(item.text)
                    .font(.title3)
                        .lineLimit(2)
                        .foregroundColor(.secondary)
                        .padding(10)
                        .onTapGesture {
                            viewModel.onBookmarkSelect(bookmark: item)
                        }
            }
                    .onDelete { indices in
                        for index in indices {
                            let bookmarkToDelete = book.bookmarks[index]
                            // Remove the bookmark from the data source (array)
                            // Assuming book.bookmarks is a mutable array
                            if let index = book.bookmarks.firstIndex(where: { $0.position == bookmarkToDelete.position }) {
                                book.bookmarks.remove(at: index)
                            }
                        }
                    }
        }
        .listStyle(.plain)
        .onAppear {
            viewModel.generateBookmarks(book: book)
        }
    }
}


#Preview {
    NavigationView {
        let path = State(initialValue: NavigationPath())
       
        BookPlayerView(viewModel: BookPlayerViewModel(
                path: path.projectedValue,
                bookManager: returnBookManagerForPreview()))
    }
            .environmentObject(returnBookManagerForPreview())

}

