import SwiftUI

enum CollaboratorColor {
    static func forName(_ name: String) -> UIColor {
        let colorKey = name.precomposedStringWithCanonicalMapping.lowercased()
        let hash = colorKey.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        let colors: [UIColor] = [.systemIndigo, .systemBlue, .systemRed, .systemTeal,
                                 .systemGreen, .systemPurple, .systemOrange, .systemPink]
        return colors[Int(hash % UInt32(colors.count))]
    }

    static func swatchImage(for name: String, avatar: UIImage? = nil, colorScheme: ColorScheme) -> UIImage {
        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let color = forName(name).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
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

    static func avatarStripImage(names: [String], overflow: Int, colorScheme: ColorScheme) -> UIImage {
        avatarStripImage(
            participants: names.map { ($0, nil) },
            overflow: overflow,
            colorScheme: colorScheme
        )
    }

    static func avatarStripImage(
        participants: [(name: String, avatar: UIImage?)],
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
                let color = forName(participant.name).resolvedColor(with: traits)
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
