import SwiftUI

extension ToolbarItemPlacement {
    static var commandCenterSidebar: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .navigation
        #endif
    }
}

extension View {
    @ViewBuilder
    func commandCenterInlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    @ViewBuilder
    func commandCenterURLInput() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never)
            .keyboardType(.URL)
        #else
        self
        #endif
    }

    @ViewBuilder
    func commandCenterNoAutocapitalization() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never)
        #else
        self
        #endif
    }

    @ViewBuilder
    func commandCenterPasswordContentType() -> some View {
        #if os(iOS)
        textContentType(.password)
        #else
        self
        #endif
    }

    @ViewBuilder
    func commandCenterWorkspaceListStyle() -> some View {
        #if os(iOS)
        listStyle(.insetGrouped)
        #else
        listStyle(.inset)
        #endif
    }

    @ViewBuilder
    func commandCenterNavigationBarHidden(_ hidden: Bool) -> some View {
        #if os(iOS)
        if hidden {
            toolbar(.hidden, for: .navigationBar)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
