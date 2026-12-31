import SwiftUI
import UIKit
import SpitiCore

public struct PendingCommandPane: View {
    public let title: String

    public var body: some View {
        VStack(spacing: 8) {
            CommandActivityIndicator()
            Text(title.isEmpty ? "Waiting for command…" : title)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pending-uri-pane-view")
    }

    private struct CommandActivityIndicator: UIViewRepresentable {
        func makeUIView(context: Context) -> UIActivityIndicatorView {
            let indicator = UIActivityIndicatorView(style: .medium)
            indicator.accessibilityIdentifier = "pending-command-activity-indicator"
            indicator.startAnimating()
            return indicator
        }

        func updateUIView(_ indicator: UIActivityIndicatorView, context: Context) {}

        static func dismantleUIView(_ indicator: UIActivityIndicatorView, coordinator: ()) {
            indicator.stopAnimating()
        }
    }

    public init(
        title: String
    ) {
        self.title = title
    }
}
