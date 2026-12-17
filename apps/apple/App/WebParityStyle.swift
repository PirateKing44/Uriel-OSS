import SwiftUI

// Stage 2 retires this file: only the team board and the conversation
// workspace panel still use the web palette and the edge drawer.
enum UrielStyle {
    static let canvas = Color(red: 249 / 255, green: 250 / 255, blue: 251 / 255)
    static let sidebar = Color(red: 242 / 255, green: 243 / 255, blue: 245 / 255)
    static let softFill = Color(red: 239 / 255, green: 240 / 255, blue: 247 / 255)
    static let accent = Color(red: 117 / 255, green: 131 / 255, blue: 178 / 255)
    static let secondaryText = Color(red: 101 / 255, green: 111 / 255, blue: 128 / 255)
    static let divider = Color.black.opacity(0.08)
}

private struct UrielEdgeDrawerModifier<Drawer: View>: ViewModifier {
    @Binding var isPresented: Bool
    let edge: Edge
    let widthFraction: CGFloat
    let drawer: () -> Drawer

    func body(content: Content) -> some View {
        content
            .overlay {
                if isPresented {
                    GeometryReader { proxy in
                        ZStack(alignment: edge == .leading ? .leading : .trailing) {
                            Color.black.opacity(0.30)
                                .ignoresSafeArea()
                                .contentShape(Rectangle())
                                .onTapGesture { isPresented = false }
                                .accessibilityLabel("Close drawer")

                            drawer()
                                .padding(.top, max(proxy.safeAreaInsets.top, 20))
                                .padding(.bottom, proxy.safeAreaInsets.bottom)
                                .frame(width: min(390, proxy.size.width * widthFraction))
                                .frame(maxHeight: .infinity)
                                .background(UrielStyle.sidebar)
                                .shadow(color: .black.opacity(0.12), radius: 18, x: edge == .leading ? 8 : -8)
                                .transition(.move(edge: edge))
                        }
                        .ignoresSafeArea()
                    }
                    .zIndex(100)
                }
            }
            .animation(.easeOut(duration: 0.20), value: isPresented)
    }
}

extension View {
    func urielEdgeDrawer<Drawer: View>(
        isPresented: Binding<Bool>,
        edge: Edge,
        widthFraction: CGFloat = 0.86,
        @ViewBuilder content: @escaping () -> Drawer
    ) -> some View {
        modifier(
            UrielEdgeDrawerModifier(
                isPresented: isPresented,
                edge: edge,
                widthFraction: widthFraction,
                drawer: content
            )
        )
    }
}
