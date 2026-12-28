//
//  HorizontalPageListView.swift
//  RunAndRead
//
//  Created by Serge Nes on 2/4/25.
//

import SwiftUI

struct HorizontalPageListView: View {
    @Binding var selectedPage: Int
    let totalPages: Int
    let onPageChanged: (Int) -> Void
    
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(0..<totalPages, id: \.self) { pageIndex in
                        Button(action: {
                            selectedPage = pageIndex
                            onPageChanged(pageIndex)
                        }) {
                            Text("\(pageIndex + 1)")
                                .font(.headline)
                                .frame(minWidth: 44, minHeight: 44)
                                .background(selectedPage == pageIndex ? .primary : Color.gray)
                                .foregroundColor(.surface)
                        }
                        .padding(.vertical, 10)
                        .id(pageIndex)
                        .accessibilityLabel("Page \(pageIndex + 1)")
                        .accessibilityAddTraits(selectedPage == pageIndex ? .isSelected : [])
                    }
                }
                .padding(.horizontal)
            }
            .onAppear {
                // Keep the chosen page in view. The selection itself only changes on a tap:
                // it used to be recomputed from the view's position on screen, which reset
                // the start page whenever the layout moved (rotation, iPad or Duo resize).
                proxy.scrollTo(selectedPage, anchor: .center)
            }
        }
        .frame(height: 64)
    }
}

#Preview {
    HorizontalPageListView(
        selectedPage: State(initialValue: 3).projectedValue,
        totalPages: 15,
        onPageChanged: {_ in})
}
