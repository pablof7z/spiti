import SwiftUI

struct PendingCommandPane: View {
    let title: String

    var body: some View {
        ProgressView(title.isEmpty ? "Waiting for command…" : title)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("pending-uri-pane-view")
    }
}
