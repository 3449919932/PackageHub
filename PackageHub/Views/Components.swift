import SwiftUI
import UIKit

// MARK: - Apple 支持风格主题（系统分组背景 + 白色卡片 + 系统蓝点缀，深浅色自适应）

enum GlassTheme {
    private static func adaptive(dark: UIColor, light: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    static let accent = adaptive(
        dark: UIColor(red: 0.04, green: 0.52, blue: 1.00, alpha: 1),
        light: UIColor(red: 0.00, green: 0.48, blue: 1.00, alpha: 1)
    )
    static let accentDeep = adaptive(
        dark: UIColor(red: 0.00, green: 0.42, blue: 0.88, alpha: 1),
        light: UIColor(red: 0.00, green: 0.36, blue: 0.82, alpha: 1)
    )
    static let accentUIColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.04, green: 0.52, blue: 1.00, alpha: 1)
            : UIColor(red: 0.00, green: 0.48, blue: 1.00, alpha: 1)
    }

    static let surfaceColor = adaptive(
        dark: UIColor(red: 0.110, green: 0.110, blue: 0.118, alpha: 1),
        light: UIColor.white
    )
    static let groupedBackgroundColor = adaptive(
        dark: UIColor.black,
        light: UIColor(red: 0.949, green: 0.949, blue: 0.969, alpha: 1)
    )
    static let separatorColor = adaptive(
        dark: UIColor.white.withAlphaComponent(0.14),
        light: UIColor.black.withAlphaComponent(0.09)
    )
    static let labelColor = adaptive(
        dark: UIColor.white,
        light: UIColor.black
    )
    static let secondaryLabelColor = adaptive(
        dark: UIColor.white.withAlphaComponent(0.62),
        light: UIColor.black.withAlphaComponent(0.50)
    )

    /// 卡片：纯白 / 深色系统卡片，不再使用玻璃渐变
    static let cardFill = LinearGradient(
        colors: [surfaceColor, surfaceColor],
        startPoint: .top,
        endPoint: .bottom
    )
    static let cardStroke = LinearGradient(
        colors: [Color.clear, Color.clear],
        startPoint: .top,
        endPoint: .bottom
    )

    /// 顶栏主卡片：和普通卡片一致，保持 Apple 支持 App 的干净分组样式
    static let heroFill = LinearGradient(
        colors: [surfaceColor, surfaceColor],
        startPoint: .top,
        endPoint: .bottom
    )
    static let heroText = labelColor
    static let heroSubtext = secondaryLabelColor
    static let heroIconFill = accent.opacity(0.12)
    static let heroButtonFill = adaptive(
        dark: UIColor.white.withAlphaComponent(0.10),
        light: UIColor.black.withAlphaComponent(0.045)
    )
    static let heroInnerFill = adaptive(
        dark: UIColor.white.withAlphaComponent(0.06),
        light: UIColor.black.withAlphaComponent(0.035)
    )
    static let heroButtonStroke = separatorColor

    /// 主按钮 / 入口：系统蓝
    static let greenGlass = LinearGradient(
        colors: [accent, accent],
        startPoint: .top,
        endPoint: .bottom
    )

    static let cardUnderlay = Color.clear
    static let fieldFill = adaptive(
        dark: UIColor.white.withAlphaComponent(0.075),
        light: UIColor.black.withAlphaComponent(0.035)
    )
    static let subtleFill = adaptive(
        dark: UIColor.white.withAlphaComponent(0.10),
        light: UIColor.black.withAlphaComponent(0.055)
    )
    static let hairline = separatorColor
    static let glassHighlightColor = Color.clear
    static let glassSoftColor = Color.clear

    static func tintedCardFill(_ tint: Color) -> LinearGradient {
        LinearGradient(colors: [surfaceColor, surfaceColor], startPoint: .top, endPoint: .bottom)
    }

    static func tintedCardStroke(_ tint: Color) -> LinearGradient {
        LinearGradient(colors: [separatorColor, separatorColor], startPoint: .top, endPoint: .bottom)
    }
}

struct GlassBackdrop: View {
    var tint: Color = GlassTheme.accent

    var body: some View {
        GlassTheme.groupedBackgroundColor
            .ignoresSafeArea()
    }
}

struct GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 18
    var tint: Color = .white

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(GlassTheme.surfaceColor)
            )
            // Apple 支持风格的分组卡片保持扁平；去掉离屏阴影，避免设置页等长列表滚动掉帧。
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = 18, tint: Color = .white) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius, tint: tint))
    }

    @ViewBuilder
    func glassScrollBackground() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(.hidden)
        } else {
            self
        }
    }
}

struct GlassRowBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(GlassTheme.surfaceColor)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(GlassTheme.separatorColor, lineWidth: 0.5)
            )
    }
}

struct ShareSheetItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundColor(color)
            .clipShape(Capsule())
    }
}

struct DownloadControlBar: View {
    @ObservedObject var dm: DownloadManager
    let key: String

    private var isFailed: Bool {
        guard let phase = dm.states[key]?.phase else { return false }
        if case .failed(_) = phase { return true }
        return false
    }

    var body: some View {
        if dm.states[key]?.phase == .downloading {
            controls(isPaused: false)
        } else if dm.states[key]?.phase == .paused {
            controls(isPaused: true)
        } else if dm.states[key]?.phase == .queued {
            HStack(spacing: 8) {
                Label("排队中", systemImage: "hourglass")
                Button(role: .destructive) {
                    dm.stopDownload(key: key)
                } label: {
                    Label("停止", systemImage: "stop.fill")
                }
            }
            .font(.caption)
            .buttonStyle(.bordered)
            .controlSize(.small)
        } else if isFailed {
            failedControls
        }
    }

    @ViewBuilder
    private var failedControls: some View {
        HStack(spacing: 8) {
            Button {
                dm.retryDownload(key: key)
            } label: {
                Label("重试", systemImage: "arrow.clockwise")
            }
            Button(role: .destructive) {
                dm.stopDownload(key: key)
            } label: {
                Label("移除", systemImage: "trash")
            }
        }
        .font(.caption)
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private func controls(isPaused: Bool) -> some View {
        HStack(spacing: 8) {
            if isPaused {
                Button {
                    dm.resumeDownload(key: key)
                } label: {
                    Label("继续", systemImage: "play.fill")
                }
            } else {
                Button {
                    dm.pauseDownload(key: key)
                } label: {
                    Label("暂停", systemImage: "pause.fill")
                }
            }
            Button(role: .destructive) {
                dm.stopDownload(key: key)
            } label: {
                Label("停止", systemImage: "stop.fill")
            }
        }
        .font(.caption)
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

struct VerifyBadge: View {
    let state: VerifyState

    var body: some View {
        switch state {
        case .verified(let sha):
            Label("SHA256 校验通过 · \(Fmt.shortHash(sha))", systemImage: "checkmark.seal.fill")
                .font(.caption)
                .foregroundColor(.green)
        case .mismatch(_, let actual):
            Label("SHA256 不匹配（实际 \(Fmt.shortHash(actual))）", systemImage: "xmark.seal.fill")
                .font(.caption)
                .foregroundColor(.red)
        case .hashed(let sha):
            Label("SHA256: \(Fmt.shortHash(sha))", systemImage: "number")
                .font(.caption)
                .foregroundColor(.secondary)
        case .failed(let message):
            Label("校验失败: \(message)", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundColor(.orange)
        }
    }
}


