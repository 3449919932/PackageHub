import Foundation

struct ImportedDebFile: Sendable {
    let name: String
    let data: Data
}

struct PreparedDebImport: Sendable {
    let files: [ImportedDebFile]
    let skipped: [String]
    let error: String?
}

struct FileCopyResult: Sendable {
    let urls: [URL]
    let failedNames: [String]
}

/// 文件导入后的纯数据处理：校验、读取、复制到临时目录都在后台线程完成，
/// 不再让 SwiftUI 视图在文件选择回调里同步读大文件或直接依赖 UIKit 选择器生命周期。
enum FileImportService {
    static let maxDebBytes = 50 * 1024 * 1024

    static func isCancellation(_ error: Error) -> Bool {
        (error as NSError).code == NSUserCancelledError
    }

    static func prepareDebFiles(
        from urls: [URL],
        maxBytes: Int = maxDebBytes
    ) async -> PreparedDebImport {
        guard !urls.isEmpty else {
            return PreparedDebImport(files: [], skipped: [], error: nil)
        }

        let debURLs = urls.filter { $0.lastPathComponent.lowercased().hasSuffix(".deb") }
        guard !debURLs.isEmpty else {
            return PreparedDebImport(files: [], skipped: [], error: "只能上传 .deb 文件")
        }

        let initialSkipped: [String]
        let invalidCount = urls.count - debURLs.count
        if invalidCount > 0 {
            initialSkipped = ["\(invalidCount) 个非 .deb 文件"]
        } else {
            initialSkipped = []
        }

        return await Task.detached(priority: .userInitiated) {
            var files: [ImportedDebFile] = []
            var skipped = initialSkipped
            for url in debURLs {
                let name = url.lastPathComponent
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    if data.isEmpty {
                        skipped.append("\(name)（空文件）")
                    } else if data.count > maxBytes {
                        skipped.append("\(name)（超过 50 MB）")
                    } else {
                        files.append(ImportedDebFile(name: name, data: data))
                    }
                } catch {
                    skipped.append("\(name)（读取失败）")
                }
            }
            let error: String?
            if files.isEmpty {
                error = "没有可上传的 .deb 文件" + (skipped.isEmpty ? "" : "（已跳过：\(skipped.joined(separator: "、"))）")
            } else {
                error = nil
            }
            return PreparedDebImport(files: files, skipped: skipped, error: error)
        }.value
    }

    /// 把外部安全作用域 URL 复制到 App 临时目录，后续上传可稳定读取。
    static func copyToTemporary(
        from urls: [URL],
        folderPrefix: String = "PackageHubImport"
    ) async -> FileCopyResult {
        guard !urls.isEmpty else { return FileCopyResult(urls: [], failedNames: []) }

        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent(folderPrefix, isDirectory: true)
            let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)

            var copies: [URL] = []
            var failed: [String] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let dest = folder.appendingPathComponent(url.lastPathComponent)
                do {
                    if fm.fileExists(atPath: dest.path) {
                        try fm.removeItem(at: dest)
                    }
                    try fm.copyItem(at: url, to: dest)
                    copies.append(dest)
                } catch {
                    failed.append(url.lastPathComponent)
                }
            }
            if copies.isEmpty {
                try? fm.removeItem(at: folder)
            }
            return FileCopyResult(urls: copies, failedNames: failed)
        }.value
    }

    static func removeTemporaryFiles(_ urls: [URL], folderPrefix: String = "PackageHubImport") {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.standardizedFileURL.path
        for url in urls {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(tmp) else { continue }
            try? fm.removeItem(at: url)
            let parent = url.deletingLastPathComponent()
            let parentPath = parent.standardizedFileURL.path
            guard parentPath.hasPrefix(tmp), parentPath.contains(folderPrefix) else { continue }
            if let contents = try? fm.contentsOfDirectory(atPath: parentPath), contents.isEmpty {
                try? fm.removeItem(at: parent)
            }
        }
    }
}