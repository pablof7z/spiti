import SwiftUI
import UIKit

public struct NativeUnavailableMessage: UIViewRepresentable {
    public let title: String
    public let message: String
    public let systemImage: String

    public func makeUIView(context: Context) -> UIContentUnavailableView {
        UIContentUnavailableView(configuration: configuration)
    }

    public func updateUIView(_ view: UIContentUnavailableView, context: Context) {
        view.configuration = configuration
    }

    private var configuration: UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: systemImage)
        configuration.text = title
        configuration.secondaryText = message
        return configuration
    }

    public init(
        title: String,
        message: String,
        systemImage: String
    ) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
    }
}
