import SwiftUI

struct MacHookFailureBanner: View {
    let errors: [DaemonHookError]
    let onDismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    private var heading: String {
        if errors.count == 1, let only = errors.first {
            return "Hook “\(only.hook)” failed"
        }
        return "\(errors.count) hooks failed"
    }

    var body: some View {
        let message = VStack(alignment: .leading, spacing: 4) {
            Label(heading, systemImage: "exclamationmark.triangle.fill")
                .font(typeSize.isAccessibilitySize ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(errors) { entry in
                Text(errors.count == 1 ? entry.detailLine : "\(entry.hook) — \(entry.detailLine)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        let dismissButton = Button("Dismiss", action: onDismiss)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("hook-failure-banner-dismiss")

        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    message
                    dismissButton
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    message
                    Spacer(minLength: 8)
                    dismissButton
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hook-failure-banner")
    }
}
