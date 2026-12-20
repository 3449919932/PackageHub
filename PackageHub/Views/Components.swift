import SwiftUI
import UIKit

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
