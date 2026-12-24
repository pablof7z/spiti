import SwiftUI
import UIKit

struct NativeUnavailableMessage: UIViewRepresentable {
    let title: String
    let message: String
    let systemImage: String

    func makeUIView(context: Context) -> UIContentUnavailableView {
        UIContentUnavailableView(configuration: configuration)
    }

    func updateUIView(_ view: UIContentUnavailableView, context: Context) {
        view.configuration = configuration
    }

    private var configuration: UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: systemImage)
        configuration.text = title
        configuration.secondaryText = message
        return configuration
    }
}
