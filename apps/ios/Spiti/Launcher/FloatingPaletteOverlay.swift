import SwiftUI
import SpitiDesignSystem

/// Instant, zero-animation floating palette container for keyboard-driven modals
/// (Launcher) on Mac Catalyst and regular-width iPad.
struct FloatingPaletteOverlay<Content: View>: View {
    let idealWidth: CGFloat
    let idealHeight: CGFloat
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var keymap = KeymapStore.shared

    var body: some View {
        GeometryReader { proxy in
            let horizontalMargin: CGFloat = 24
            let topInset = min(84, max(20, proxy.size.height * 0.11))
            let bottomMargin: CGFloat = 24
            let cardWidth = min(idealWidth, max(320, proxy.size.width - horizontalMargin * 2))
            let cardHeight = min(idealHeight, max(240, proxy.size.height - topInset - bottomMargin))

            ZStack(alignment: .top) {
                Color.black
                    .opacity(colorScheme == .dark ? 0.34 : 0.16)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onDismiss)
                    .accessibilityLabel("Dismiss")
                    .accessibilityAddTraits(.isButton)

                if !keymap.isRecording {
                    Button("Dismiss", role: .cancel, action: onDismiss)
                        .keyboardShortcut(.cancelAction)
                        .labelsHidden()
                        .frame(width: 0, height: 0)
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                content()
                    .frame(width: cardWidth, height: cardHeight)
                    .background(Color(uiColor: .systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                Color(uiColor: .separator).opacity(colorScheme == .dark ? 0.85 : 0.65),
                                lineWidth: 1
                            )
                    )
                    .shadow(
                        color: .black.opacity(colorScheme == .dark ? 0.45 : 0.18),
                        radius: 28,
                        y: 12
                    )
                    .shadow(
                        color: .black.opacity(colorScheme == .dark ? 0.25 : 0.08),
                        radius: 6,
                        y: 2
                    )
                    .padding(.top, topInset)
                    .accessibilityAddTraits(.isModal)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
        .onKeyPress(.escape) {
            guard !keymap.isRecording else { return .ignored }
            onDismiss()
            return .handled
        }
        .transaction { $0.animation = nil }
    }
}
