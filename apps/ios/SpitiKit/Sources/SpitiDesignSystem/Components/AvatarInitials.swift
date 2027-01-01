import Foundation
import SwiftUI
import UIKit
import SpitiCore

public enum AvatarInitials {
    private static let avatarCache: NSCache<NSData, UIImage> = {
        let cache = NSCache<NSData, UIImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    public static func avatarImage(for data: Data?) -> UIImage? {
        guard let data, !data.isEmpty else { return nil }
        let key = data as NSData
        if let existing = avatarCache.object(forKey: key) {
            return existing
        }
        guard let image = UIImage(data: data) else { return nil }
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        avatarCache.setObject(image, forKey: key, cost: max(1, cost))
        return image
    }

    public static func from(_ name: String) -> String {
        let tokens = name
            .split(whereSeparator: \.isWhitespace)
            .map { token in
                String(token.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
            }
            .filter { !$0.isEmpty }
        guard let first = tokens.first?.first else { return "?" }
        if tokens.count >= 2, let last = tokens.last?.first {
            return String([first, last]).uppercased()
        }
        return String(first).uppercased()
    }
}

public struct MemberAvatarView: View {
    public let name: String
    public var avatarData: Data? = nil
    public let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private var initials: String {
        AvatarInitials.from(name)
    }

    private func renderedAvatar() -> UIImage {
        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let traits = UITraitCollection(userInterfaceStyle: style)
        let color = CollaboratorColor.forName(name)
        let labelColor = UIColor.label.resolvedColor(with: traits)
        let bounds = CGRect(origin: .zero, size: CGSize(width: size, height: size))
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        return renderer.image { _ in
            let circle = UIBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
            color.withAlphaComponent(0.20).setFill()
            circle.fill()
            color.withAlphaComponent(0.45).setStroke()
            circle.lineWidth = 1.25
            circle.stroke()

            let baseDescriptor = UIFont.systemFont(ofSize: size * 0.40, weight: .semibold).fontDescriptor
            let descriptor = baseDescriptor.withDesign(.rounded) ?? baseDescriptor
            let font = UIFont(descriptor: descriptor, size: size * 0.40)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: labelColor,
            ]
            let text = initials as NSString
            let textSize = text.size(withAttributes: attrs)
            let origin = CGPoint(
                x: bounds.midX - textSize.width / 2,
                y: bounds.midY - textSize.height / 2
            )
            text.draw(at: origin, withAttributes: attrs)
        }
    }

    public var body: some View {
        if let photo = AvatarInitials.avatarImage(for: avatarData) {
            Image(uiImage: photo)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.75)
                )
                .accessibilityHidden(true)
        } else {
            Image(uiImage: renderedAvatar())
                .resizable()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }

    public init(
        name: String,
        avatarData: Data? = nil,
        size: CGFloat
    ) {
        self.name = name
        self.avatarData = avatarData
        self.size = size
    }
}
