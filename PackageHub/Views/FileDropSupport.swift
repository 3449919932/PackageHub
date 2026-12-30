import SwiftUI
import UniformTypeIdentifiers

/// 支持从 macOS / iPadOS 文件 App 或 Finder 把文件直接拖进上传区域。
/// 拖入的 URL 与文件选择器回调保持同一套后续处理（安全作用域复制、校验、上传）。
private struct FileDropModifier: ViewModifier {
    let onDrop: ([URL]) -> Void

    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isTargeted) { providers in
                guard !providers.isEmpty else { return false }
                let group = DispatchGroup()
                let lock = NSLock()
                var collected: [URL?] = Array(repeating: nil, count: providers.count)

                for (index, provider) in providers.enumerated() {
                    guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { continue }
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        defer { group.leave() }
                        var url: URL?
                        if let value = item as? URL {
                            url = value
                        } else if let value = item as? NSURL {
                            url = value as URL
                        } else if let data = item as? Data,
                                  let value = URL(dataRepresentation: data, relativeTo: nil) {
                            url = value
                        } else if let string = item as? String {
                            url = URL(string: string)
                        }
                        if let url = url {
                            lock.lock()
                            collected[index] = url
                            lock.unlock()
                        }
                    }
                }

                group.notify(queue: .main) {
                    let urls = collected.compactMap { $0 }
                    if !urls.isEmpty {
                        onDrop(urls)
                    }
                }
                return true
            }
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(isTargeted ? GlassTheme.accent : Color.clear, lineWidth: 2)
                    .allowsHitTesting(false)
            )
    }
}

extension View {
    /// 把当前视图变成文件拖入目标；拖入后回调本地文件 URL 列表。
    func fileDrop(onDrop: @escaping ([URL]) -> Void) -> some View {
        modifier(FileDropModifier(onDrop: onDrop))
    }
}