import Foundation

final class CacheStore {
    static let shared = CacheStore()

    let fm = FileManager.default
    let appSupport: URL
    let documents: URL
    let downloadsRoot: URL
    let sourcesRoot: URL

    /// 清空元数据缓存时保留的文件（日志、下载索引、软件源配置）
    private let keepFiles: Set<String> = ["app.log", "app.log.1", "download_index.json", "download_pending.json", "download_resume_manifests.json", "download_failed_tasks.json", "ResumeDownloads", "sources.json", "source_deletion_history.json", "source_pending_deletions.json", "package_aliases.json", "opensource_search_history.json", "opensource_favorites.json"]

    private init() {
        documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PackageHub", isDirectory: true)
        downloadsRoot = documents.appendingPathComponent("Downloads", isDirectory: true)
        sourcesRoot = documents.appendingPathComponent("Sources", isDirectory: true)

        try? fm.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try? fm.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)
        try? fm.createDirectory(at: sourcesRoot, withIntermediateDirectories: true)
        excludeFromBackup(downloadsRoot)
        excludeFromBackup(sourcesRoot)
    }

    private func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }

    // MARK: - JSON metadata cache

    func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        let url = appSupport.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func save<T: Encodable>(_ value: T, to name: String) {
        let url = appSupport.appendingPathComponent(name)
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func remove(_ name: String) {
        try? fm.removeItem(at: appSupport.appendingPathComponent(name))
    }

    func clearMetadataCache() {
        guard let items = try? fm.contentsOfDirectory(at: appSupport, includingPropertiesForKeys: nil) else { return }
        for item in items where !keepFiles.contains(item.lastPathComponent) {
            try? fm.removeItem(at: item)
        }
    }

    // MARK: - Downloads

    private func directorySize(_ dir: URL) -> Int64 {
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: []) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    var downloadsSize: Int64 {
        directorySize(downloadsRoot) + directorySize(sourcesRoot)
    }

    func clearDownloads() {
        try? fm.removeItem(at: downloadsRoot)
        try? fm.removeItem(at: sourcesRoot)
        try? fm.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)
        try? fm.createDirectory(at: sourcesRoot, withIntermediateDirectories: true)
        excludeFromBackup(downloadsRoot)
        excludeFromBackup(sourcesRoot)
    }

    static func sanitizeFilename(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._@+"))
        let parts = name.components(separatedBy: allowed.inverted).filter { !$0.isEmpty }
        let joined = parts.joined(separator: "_")
        let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "file" }
        // "." 和 ".." 在拼接路径时会指向目录本身/父目录，必须替换成安全文件名。
        if trimmed == "." || trimmed == ".." { return "file" }
        let clipped = String(trimmed.prefix(120))
        return (clipped == "." || clipped == ".." || clipped.isEmpty) ? "file" : clipped
    }
}