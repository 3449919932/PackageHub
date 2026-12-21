import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 玻璃主题（深色/浅色自适应 + 荧光绿点缀）

enum GlassTheme {
    private static func adaptive(dark: UIColor, light: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    static let accent = adaptive(
        dark: UIColor(red: 0.20, green: 0.88, blue: 0.58, alpha: 1),
        light: UIColor(red: 0.03, green: 0.58, blue: 0.36, alpha: 1)
    )
    static let accentDeep = adaptive(
        dark: UIColor(red: 0.05, green: 0.48, blue: 0.32, alpha: 1),
        light: UIColor(red: 0.02, green: 0.43, blue: 0.27, alpha: 1)
    )
    static let accentUIColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.20, green: 0.88, blue: 0.58, alpha: 1)
            : UIColor(red: 0.03, green: 0.58, blue: 0.36, alpha: 1)
    }

    /// 卡片玻璃渐变：深色为白+黑半透明，浅色为高透白玻璃 + 淡绿灰
    static let cardFill = LinearGradient(
        colors: [
            adaptive(dark: UIColor.white.withAlphaComponent(0.13), light: UIColor.white.withAlphaComponent(0.86)),
            adaptive(dark: UIColor.white.withAlphaComponent(0.055), light: UIColor.white.withAlphaComponent(0.64)),
            adaptive(dark: UIColor.black.withAlphaComponent(0.12), light: UIColor(red: 0.86, green: 0.93, blue: 0.90, alpha: 0.62))
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// 卡片高光描边
    static let cardStroke = LinearGradient(
        colors: [
            adaptive(dark: UIColor.white.withAlphaComponent(0.32), light: UIColor.white.withAlphaComponent(0.98)),
            adaptive(dark: UIColor.white.withAlphaComponent(0.07), light: UIColor.white.withAlphaComponent(0.46)),
            adaptive(dark: UIColor.white.withAlphaComponent(0.14), light: UIColor(red: 0.48, green: 0.60, blue: 0.54, alpha: 0.42))
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// 主视觉玻璃：深色为深绿黑玻璃，浅色为浅薄荷绿玻璃，文字随模式自适应
    static let heroFill = LinearGradient(
        colors: [
            adaptive(
                dark: UIColor(red: 0.08, green: 0.24, blue: 0.17, alpha: 1),
                light: UIColor(red: 0.90, green: 0.98, blue: 0.94, alpha: 0.96)
            ),
            adaptive(
                dark: UIColor(red: 0.035, green: 0.11, blue: 0.09, alpha: 1),
                light: UIColor(red: 0.77, green: 0.94, blue: 0.86, alpha: 0.96)
            ),
            adaptive(
                dark: UIColor(red: 0.018, green: 0.025, blue: 0.03, alpha: 1),
                light: UIColor(red: 0.66, green: 0.89, blue: 0.80, alpha: 0.96)
            )
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let heroText = adaptive(
        dark: UIColor.white,
        light: UIColor(red: 0.03, green: 0.24, blue: 0.17, alpha: 1)
    )

    static let heroSubtext = adaptive(
        dark: UIColor.white.withAlphaComponent(0.78),
        light: UIColor(red: 0.03, green: 0.24, blue: 0.17, alpha: 0.68)
    )

    static let heroIconFill = adaptive(
        dark: UIColor.white.withAlphaComponent(0.18),
        light: UIColor(red: 0.03, green: 0.24, blue: 0.17, alpha: 0.10)
    )

    static let heroButtonFill = adaptive(
        dark: UIColor.white.withAlphaComponent(0.17),
        light: UIColor(red: 0.03, green: 0.24, blue: 0.17, alpha: 0.08)
    )

    static let heroInnerFill = adaptive(
        dark: UIColor.white.withAlphaComponent(0.12),
        light: UIColor(red: 0.03, green: 0.24, blue: 0.17, alpha: 0.06)
    )

    static let heroButtonStroke = adaptive(
        dark: UIColor.white.withAlphaComponent(0.18),
        light: UIColor(red: 0.03, green: 0.24, blue: 0.17, alpha: 0.14)
    )

    /// 荧光绿玻璃按钮 / 入口卡片
    static let greenGlass = LinearGradient(
        colors: [
            adaptive(dark: UIColor(red: 0.30, green: 0.92, blue: 0.58, alpha: 0.92), light: UIColor(red: 0.10, green: 0.68, blue: 0.44, alpha: 0.96)),
            adaptive(dark: UIColor(red: 0.08, green: 0.62, blue: 0.38, alpha: 0.78), light: UIColor(red: 0.04, green: 0.52, blue: 0.33, alpha: 0.94)),
            adaptive(dark: UIColor(red: 0.04, green: 0.34, blue: 0.23, alpha: 0.72), light: UIColor(red: 0.03, green: 0.35, blue: 0.23, alpha: 0.90))
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// 玻璃卡片下的衬底（浅色时用白色，深色时用黑色）
    static let cardUnderlay = adaptive(
        dark: UIColor.black.withAlphaComponent(0.22),
        light: UIColor.white.withAlphaComponent(0.28)
    )

    /// 输入框 / 代码块底色
    static let fieldFill = adaptive(
        dark: UIColor.black.withAlphaComponent(0.24),
        light: UIColor.black.withAlphaComponent(0.05)
    )

    /// 次要按钮 / 选中态底色
    static let subtleFill = adaptive(
        dark: UIColor.white.withAlphaComponent(0.10),
        light: UIColor.black.withAlphaComponent(0.055)
    )

    /// 细分隔线 / 描边
    static let hairline = adaptive(
        dark: UIColor.white.withAlphaComponent(0.10),
        light: UIColor(red: 0.38, green: 0.50, blue: 0.44, alpha: 0.24)
    )

    static let glassHighlightColor = adaptive(
        dark: UIColor.white.withAlphaComponent(0.30),
        light: UIColor.white.withAlphaComponent(0.98)
    )

    static let glassSoftColor = adaptive(
        dark: UIColor.white.withAlphaComponent(0.06),
        light: UIColor.white.withAlphaComponent(0.46)
    )

    static func tintedCardFill(_ tint: Color) -> LinearGradient {
        LinearGradient(
            colors: [
                tint.opacity(0.22),
                adaptive(dark: UIColor.white.withAlphaComponent(0.065), light: UIColor.white.withAlphaComponent(0.82)),
                adaptive(dark: UIColor.black.withAlphaComponent(0.10), light: UIColor(red: 0.85, green: 0.92, blue: 0.89, alpha: 0.60))
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static func tintedCardStroke(_ tint: Color) -> LinearGradient {
        LinearGradient(
            colors: [
                adaptive(dark: UIColor.white.withAlphaComponent(0.34), light: UIColor.white.withAlphaComponent(0.98)),
                tint.opacity(0.26),
                adaptive(dark: UIColor.white.withAlphaComponent(0.06), light: UIColor(red: 0.48, green: 0.60, blue: 0.54, alpha: 0.34))
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

struct GlassBackdrop: View {
    var tint: Color = GlassTheme.accent
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let isDark = colorScheme == .dark
            ZStack {
                LinearGradient(
                    colors: isDark
                        ? [
                            Color(red: 0.025, green: 0.042, blue: 0.036),
                            Color(red: 0.014, green: 0.022, blue: 0.024),
                            Color.black
                        ]
                        : [
                            Color(red: 0.93, green: 0.97, blue: 0.95),
                            Color(red: 0.86, green: 0.94, blue: 0.92),
                            Color(red: 0.96, green: 0.98, blue: 0.97)
                        ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                // 右上角绿色光晕
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                tint.opacity(isDark ? 0.34 : 0.22),
                                tint.opacity(isDark ? 0.10 : 0.05),
                                .clear
                            ],
                            center: .center,
                            startRadius: 2,
                            endRadius: w * 0.72
                        )
                    )
                    .frame(width: w * 1.5, height: w * 1.5)
                    .offset(x: w * 0.42, y: -h * 0.24)
                // 左下角冷色光晕
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(red: 0.24, green: 0.42, blue: 1.0).opacity(isDark ? 0.22 : 0.12),
                                .clear
                            ],
                            center: .center,
                            startRadius: 2,
                            endRadius: w * 0.62
                        )
                    )
                    .frame(width: w * 1.3, height: w * 1.3)
                    .offset(x: -w * 0.52, y: h * 0.26)
                // 玻璃斜向反光
                LinearGradient(
                    colors: [
                        .clear,
                        Color.white.opacity(isDark ? 0.055 : 0.42),
                        Color.white.opacity(isDark ? 0.02 : 0.16),
                        .clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(width: w * 0.36, height: h * 1.35)
                .rotationEffect(.degrees(24))
                .offset(x: w * 0.12, y: -h * 0.06)
            }
            .frame(width: w, height: h)
            .clipped()
            .ignoresSafeArea()
        }
        .ignoresSafeArea()
    }
}

struct GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 22
    var tint: Color = .white

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(GlassTheme.cardFill)
                    .background(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(GlassTheme.cardUnderlay)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [
                                GlassTheme.glassHighlightColor,
                                GlassTheme.glassSoftColor,
                                tint.opacity(0.18)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = 22, tint: Color = .white) -> some View {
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
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(GlassTheme.cardFill)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(GlassTheme.hairline, lineWidth: 0.8)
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

/// 通用文件选择器（UIKit 实现，避免 SwiftUI fileImporter 用 .item 时文件全部变灰的问题）。
/// 使用 asCopy: true，选中的文件会被复制到 App 的 tmp 目录，拿到的 URL 无需安全作用域即可直接读。
struct AnyFilePicker: UIViewControllerRepresentable {
    let allowedTypes: [UTType]
    var allowsMultiple: Bool = false
    var onPick: ([URL]) -> Void
    var onCancel: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: allowedTypes, asCopy: true)
        vc.allowsMultipleSelection = allowsMultiple
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: AnyFilePicker
        init(_ parent: AnyFilePicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            DispatchQueue.main.async {
                self.parent.onCancel?()
            }
        }
    }
}
