import QuickLook
import SwiftUI

public struct QuickLookPreviewItem: Identifiable {
    public let id = UUID()
    public let url: URL

    public init(
        url: URL
    ) {
        self.url = url
    }
}

/// Native OS document preview backed by `QLPreviewController` on iOS 26 and Mac Catalyst.
public struct QuickLookPreview: UIViewControllerRepresentable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    public func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    public func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {
        if context.coordinator.url != url {
            context.coordinator.url = url
            uiViewController.reloadData()
        }
    }

    public final class Coordinator: NSObject, QLPreviewControllerDataSource {
        public var url: URL

        public init(url: URL) {
            self.url = url
        }

        public func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        public func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}
