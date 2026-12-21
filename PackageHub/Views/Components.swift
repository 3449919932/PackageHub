import SwiftUI
import UIKit
import UniformTypeIdentifiers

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
