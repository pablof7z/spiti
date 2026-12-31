import SwiftUI

public struct SettingsIconBadge: View {
    public let systemImage: String
    public let color: Color
    public var size: CGFloat = 29
    @ScaledMetric(relativeTo: .body) private var scaledDelta: CGFloat = 0

    private var clampedSize: CGFloat {
        let floor = min(size, 24)
        return min(max(size + scaledDelta, floor), 40)
    }

    public var body: some View {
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

    public init(
        systemImage: String,
        color: Color,
        size: CGFloat = 29
    ) {
        self.systemImage = systemImage
        self.color = color
        self.size = size
    }
}

public enum SettingsSidebarMetrics {
    public static var iconBadgeSize: CGFloat {
        DevicePlatform.isMac ? 20 : 24
    }

    public static var rowSpacing: CGFloat {
        DevicePlatform.isMac ? 8 : 10
    }

    public static var minRowHeight: CGFloat? {
        DevicePlatform.isMac ? 32 : nil
    }

    public static var rowInsets: EdgeInsets? {
        DevicePlatform.isMac ? EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8) : nil
    }
}

public extension View {
    @ViewBuilder
    func settingsSidebarRowInsets() -> some View {
        if let insets = SettingsSidebarMetrics.rowInsets {
            listRowInsets(insets)
        } else {
            self
        }
    }

    @ViewBuilder
    func settingsSidebarRowHeight() -> some View {
        if let minHeight = SettingsSidebarMetrics.minRowHeight {
            environment(\.defaultMinListRowHeight, minHeight)
        } else {
            self
        }
    }
}
