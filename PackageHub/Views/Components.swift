import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 玻璃主题（深色 + 半透明玻璃卡片 + 荧光绿点缀）

enum GlassTheme {
    static let accent = Color(red: 0.20, green: 0.88, blue: 0.58)
    static let accentDeep = Color(red: 0.05, green: 0.48, blue: 0.32)
    static let accentUIColor = UIColor(red: 0.20, green: 0.88, blue: 0.58, alpha: 1)

    /// 卡片玻璃渐变：左上更亮，右下更透
    static let cardFill = LinearGradient(
        colors: [
            Color.white.opacity(0.13),
            Color.white.opacity(0.055),
            Color.black.opacity(0.12)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// 白色高光描边
    static let cardStroke = LinearGradient(
        colors: [
            Color.white.opacity(0.32),
            Color.white.opacity(0.07),
            Color.white.opacity(0.14)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// 主视觉深色玻璃
    static let heroFill = LinearGradient(
        colors: [
            Color(red: 0.08, green: 0.24, blue: 0.17),
            Color(red: 0.035, green: 0.11, blue: 0.09),
            Color(red: 0.018, green: 0.025, blue: 0.03)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let greenGlass = LinearGradient(
        colors: [
            Color(red: 0.30, green: 0.92, blue: 0.58).opacity(0.92),
            Color(red: 0.08, green: 0.62, blue: 0.38).opacity(0.78),
            Color(red: 0.04, green: 0.34, blue: 0.23).opacity(0.72)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

struct GlassBackdrop: View {
    var tint: Color = GlassTheme.accent

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.025, green: 0.042, blue: 0.036),
                        Color(red: 0.014, green: 0.022, blue: 0.024),
                        Color.black
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                // 右上角绿色光晕
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [tint.opacity(0.34), tint.opacity(0.10), .clear],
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
                            colors: [Color(red: 0.24, green: 0.42, blue: 1.0).opacity(0.22), .clear],
                            center: .center,
                            startRadius: 2,
                            endRadius: w * 0.62
                        )
                    )
                    .frame(width: w * 1.3, height: w * 1.3)
                    .offset(x: -w * 0.52, y: h * 0.26)
                // 玻璃斜向反光
                LinearGradient(
                    colors: [.clear, Color.white.opacity(0.055), Color.white.opacity(0.02), .clear],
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
                            .fill(Color.black.opacity(0.22))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.30),
                                Color.white.opacity(0.06),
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
                    .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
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
