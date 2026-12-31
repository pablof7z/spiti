import SwiftUI
import SpitiCore

public enum CollaboratorColor {
    private static let hues = [6, 20, 34, 48, 62, 100, 130, 172, 196, 214, 232, 250, 268, 286, 304, 322, 340, 354]

    public static func forName(_ name: String) -> UIColor {
        let hue = Double(hashAndHue(for: name).hue)
        let saturation = 0.55
        let lightness = 0.32
        let amplitude = saturation * min(lightness, 1 - lightness)

        // CSS HSL conversion to sRGB.
        func channel(_ offset: Double) -> Double {
            let position = (offset + hue / 30).truncatingRemainder(dividingBy: 12)
            return lightness - amplitude * max(-1, min(position - 3, 9 - position, 1))
        }

        return UIColor(red: channel(0), green: channel(8), blue: channel(4), alpha: 1)
    }

    public static func hashAndHue(for name: String) -> (hash: UInt64, slot: Int, hue: Int) {
        let offsetBasis: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        let trimmed = name.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
        guard !trimmed.isEmpty else { return (offsetBasis, 0, hues[0]) }
        let asciiLowercased = trimmed.utf8.map { (0x41...0x5a).contains($0) ? $0 + 0x20 : $0 }
        let normalized = String(decoding: asciiLowercased, as: UTF8.self)
            .precomposedStringWithCanonicalMapping
        let hash = normalized.utf8.reduce(offsetBasis) { ($0 ^ UInt64($1)) &* prime }
        let slot = Int(hash % UInt64(hues.count))
        return (hash, slot, hues[slot])
    }

    public static func swatchImage(for name: String, avatar: UIImage? = nil) -> UIImage {
        let color = forName(name)
        if let avatar {
            let diameter: CGFloat = 18
            let bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            let format = UIGraphicsImageRendererFormat()
            format.opaque = false
            let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
            return renderer.image { ctx in
                let cg = ctx.cgContext
                let circle = UIBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
                cg.saveGState()
                circle.addClip()
                drawAspectFill(avatar, in: bounds)
                cg.restoreGState()
                color.setStroke()
                circle.lineWidth = 1.5
                circle.stroke()
            }.withRenderingMode(.alwaysOriginal)
        }
        let config = UIImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        if let symbol = UIImage(systemName: "circle.fill", withConfiguration: config) {
            return symbol.withTintColor(color, renderingMode: .alwaysOriginal)
        }
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12))
        return renderer.image { _ in
            color.setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 12, height: 12)).fill()
        }.withRenderingMode(.alwaysOriginal)
    }

    public static func avatarStripImage(names: [String], overflow: Int, colorScheme: ColorScheme) -> UIImage {
        avatarStripImage(
            participants: names.map { ($0, $0, nil) },
            overflow: overflow,
            colorScheme: colorScheme
        )
    }

    public static func avatarStripImage(
        participants: [(name: String, colorKey: String, avatar: UIImage?)],
        overflow: Int,
        colorScheme: ColorScheme
    ) -> UIImage {
        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let traits = UITraitCollection(userInterfaceStyle: style)
        let diameter: CGFloat = 28
        let spacing: CGFloat = 4
        let overflowText = overflow > 0 ? "+\(overflow)" : nil
        let font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        let labelColor = UIColor.label.resolvedColor(with: traits)
        let overflowWidth: CGFloat
        if let overflowText {
            let textWidth = (overflowText as NSString).size(withAttributes: [.font: font]).width
            overflowWidth = max(diameter, ceil(textWidth) + 12)
        } else {
            overflowWidth = 0
        }
        let itemCount = participants.count + (overflowText != nil ? 1 : 0)
        let totalWidth = CGFloat(participants.count) * diameter
            + overflowWidth
            + CGFloat(max(0, itemCount - 1)) * spacing
        let size = CGSize(width: max(diameter, totalWidth), height: diameter)

        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            var x: CGFloat = 0
            for participant in participants {
                let rect = CGRect(x: x, y: 0, width: diameter, height: diameter)
                let color = forName(participant.colorKey)
                if let avatar = participant.avatar {
                    let circle = UIBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
                    cg.saveGState()
                    circle.addClip()
                    drawAspectFill(avatar, in: rect)
                    cg.restoreGState()
                    color.setStroke()
                    circle.lineWidth = 1.5
                    circle.stroke()
                } else {
                    let circle = UIBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
                    color.withAlphaComponent(0.24).setFill()
                    circle.fill()
                    color.withAlphaComponent(0.55).setStroke()
                    circle.lineWidth = 1
                    circle.stroke()

                    let initial = String(participant.name.uppercased().prefix(1)) as NSString
                    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: labelColor]
                    let textSize = initial.size(withAttributes: attrs)
                    let textOrigin = CGPoint(
                        x: rect.midX - textSize.width / 2,
                        y: rect.midY - textSize.height / 2
                    )
                    initial.draw(at: textOrigin, withAttributes: attrs)
                }
                x += diameter + spacing
            }

            if let overflowText {
                let rect = CGRect(x: x, y: 0, width: overflowWidth, height: diameter)
                let pill = UIBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: diameter / 2)
                UIColor.secondarySystemFill.resolvedColor(with: traits).setFill()
                pill.fill()
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: labelColor]
                let textSize = (overflowText as NSString).size(withAttributes: attrs)
                let textOrigin = CGPoint(
                    x: rect.midX - textSize.width / 2,
                    y: rect.midY - textSize.height / 2
                )
                (overflowText as NSString).draw(at: textOrigin, withAttributes: attrs)
            }
        }.withRenderingMode(.alwaysOriginal)
    }

    private static func drawAspectFill(_ image: UIImage, in rect: CGRect) {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = max(rect.width / size.width, rect.height / size.height)
        let scaled = CGSize(width: size.width * scale, height: size.height * scale)
        let drawRect = CGRect(
            x: rect.midX - scaled.width / 2,
            y: rect.midY - scaled.height / 2,
            width: scaled.width,
            height: scaled.height
        )
        image.draw(in: drawRect)
    }
}
