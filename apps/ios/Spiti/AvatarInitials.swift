import Foundation
import SwiftUI

enum AvatarInitials {
    static func from(_ name: String) -> String {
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

struct SettingsIconBadge: View {
    let systemImage: String
    let color: Color
    var size: CGFloat = 29
    @ScaledMetric(relativeTo: .body) private var scaledDelta: CGFloat = 0

    private var clampedSize: CGFloat {
        let floor = min(size, 24)
        return min(max(size + scaledDelta, floor), 40)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: clampedSize * 0.24, style: .continuous)
                .fill(color)
            Image(systemName: systemImage)
                .resizable()
                .scaledToFit()
                .frame(width: clampedSize * 0.56, height: clampedSize * 0.56)
                .foregroundStyle(.white)
        }
        .frame(width: clampedSize, height: clampedSize)
        .accessibilityHidden(true)
    }
}
