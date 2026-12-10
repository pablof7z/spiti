import SwiftUI

struct WorkspaceScopeTitleButton: View {
    let title: String
    let isFilenameFallback: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(isFilenameFallback ? .subheadline.weight(.semibold).monospaced() : .headline)
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), open pages")
        .accessibilityHint("Shows workspace tree and settings")
        .accessibilityIdentifier("scope-title-button")
    }
}
