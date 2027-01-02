import Foundation
import Combine

enum DownloadKind: String, Codable {
    case ipa
    case deb
    case other

    init(_ type: PackageType) {
        switch type {
        case .ipa: self = .ipa
        case .deb: self = .deb
        case .other: self = .other
        }
    }
}

enum DownloadPhase: Equatable {
    case queued
    case downloading
    case paused
    case completed
    case failed(String)
}

struct DownloadState: Equatable {
    var phase: DownloadPhase = .queued
    var progress: Double = 0
    var receivedBytes: Int64 = 0
    var totalBytes: Int64 = 0
}

struct ActiveDownloadInfo: Identifiable {
    let id: String
    let name: String
    let state: DownloadState
}

enum VerifyState: Equatable {
    case verified(String)
    case mismatch(expected: String, actual: String)
    case hashed(String)
    case failed(String)
}

struct PendingDownload: Codable {
    let key: String
    let relativePath: String
    let fileName: String
    let kind: DownloadKind
    let trollStoreURL: String?
    let expectedSHA256: String?
    let expectedSize: Int64?
}

struct DownloadCompletion: Identifiable {
    let id = UUID()
    let key: String
    let localURL: URL
    let kind: DownloadKind
    let trollStoreURL: URL?
    let expectedSHA256: String?
}

/// 并发下载完成事件的有界 FIFO 队列：避免多个文件同时完成时单个 completion 槽位被覆盖。
struct DownloadCompletionQueue {
    private(set) var items: [DownloadCompletion] = []
    let limit: Int

    init(limit: Int = 32) {
        self.limit = max(1, limit)
    }

    var count: Int { items.count }
    var isEmpty: Bool { items.isEmpty }
    var first: DownloadCompletion? { items.first }

    mutating func enqueue(_ event: DownloadCompletion) {
        items.append(event)
        if items.count > limit {
            items.removeFirst(items.count - limit)
        }
    }

    mutating func remove(id: UUID) {
        items.removeAll { $0.id == id }
    }
}

/// 可持久化的请求描述：不写入 Authorization，恢复时从钥匙串读取当前令牌重新拼装，
/// 既支持 App 重启后继续下载私有仓库资产，也避免把令牌明文落盘。
struct PersistedURLRequest: Codable {
    let url: String
    let headers: [String: String]
    let needsAuth: Bool

    init(_ request: URLRequest) {
        url = request.url?.absoluteString ?? ""
        var h = request.allHTTPHeaderFields ?? [:]
        let authKey = h.keys.first { $0.lowercased() == "authorization" }
        needsAuth = authKey != nil
        if let authKey = authKey {
            h.removeValue(forKey: authKey)
        }
        headers = h
    }

    func buildRequest() -> URLRequest? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u)
        req.timeoutInterval = 60 * 60 * 12
        for (key, value) in headers {
            req.setValue(value, forHTTPHeaderField: key)
        }
        if needsAuth {
            guard let token = KeychainStore.readToken(), !token.isEmpty else { return nil }
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }
}

struct DownloadResumeManifest: Codable {
    let key: String
    let pending: PendingDownload
    let primaryRequest: PersistedURLRequest
    let fallbackRequest: PersistedURLRequest?
    let total: Int64
    let chunkCount: Int
    var expectedValidator: String?
    let directoryName: String
}

/// 失败任务保留请求清单与失败原因，供「下载任务」展示并支持重试；不写入令牌明文。
struct FailedDownloadTask: Codable {
    let manifest: DownloadResumeManifest
    let message: String
}

/// 任务失败信息：可重试错误（断网、408/429/5xx 等）保留分片断点，永久错误才清理。
struct DownloadFailureInfo {
    let message: String
    let retryable: Bool
    let retryAfter: TimeInterval?
}

final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published var states: [String: DownloadState] = [:]
    @Published var verifyStates: [String: VerifyState] = [:]
    @Published var index: [String: String] = [:]
    @Published var completionQueue = DownloadCompletionQueue()

    /// 全局同时下载上限：再多只会抢带宽、费电，还容易触发 GitHub 次级限流。
    static let maxConcurrentDownloads = 2

    private var jobs: [String: ResumableDownloadJob] = [:]
    private var manifests: [String: DownloadResumeManifest] = [:]
    private var queuedManifests: [String: DownloadResumeManifest] = [:]
    private var queuedOrder: [String] = []
    /// 因进后台被自动暂停的任务，回前台自动恢复；用户手动暂停的不在此列。
    private var backgroundPausedKeys: Set<String> = []
    private var isInBackground = false
    private var slowHintLoggedKeys: Set<String> = []
    private var progressSamples: [String: (time: TimeInterval, bytes: Int64)] = [:]
    private var failedTasks: [String: FailedDownloadTask] = [:]
    private var lastProgressPublish: [String: TimeInterval] = [:]
    private let indexFile: URL
    private let manifestsFile: URL
    private let failedTasksFile: URL
    private let resumeRoot: URL
    private let legacyPendingFile: URL

    private override init() {
        let dir = CacheStore.shared.appSupport
        indexFile = dir.appendingPathComponent("download_index.json")
        manifestsFile = dir.appendingPathComponent("download_resume_manifests.json")
        failedTasksFile = dir.appendingPathComponent("download_failed_tasks.json")
        resumeRoot = dir.appendingPathComponent("ResumeDownloads", isDirectory: true)
        legacyPendingFile = dir.appendingPathComponent("download_pending.json")
        super.init()

        if let data = try? Data(contentsOf: indexFile),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            index = dict
        }
        // 旧版本的前台 pending 只能标记中断，不再使用；新版本走可持久化断点清单。
        try? FileManager.default.removeItem(at: legacyPendingFile)

        if let data = try? Data(contentsOf: manifestsFile),
           let dict = try? JSONDecoder().decode([String: DownloadResumeManifest].self, from: data) {
            // 持久化的 manifest 都是未完成任务（排队/暂停/可重试失败），
            // 即使还没下到字节也保留，重启后以暂停态出现，用户可继续或停止。
            for (key, manifest) in dict {
                let directory = resumeRoot.appendingPathComponent(manifest.directoryName, isDirectory: true)
                let existing = DownloadManager.resumeProgress(directory: directory, manifest: manifest)
                let total = existing.total > 0 ? existing.total : max(0, manifest.total)
                let progress: Double = total > 0 ? min(max(Double(existing.received) / Double(total), 0), 1) : 0
                states[key] = DownloadState(
                    phase: .paused,
                    progress: progress,
                    receivedBytes: existing.received,
                    totalBytes: total
                )
                manifests[key] = manifest
            }
        }
        if let data = try? Data(contentsOf: failedTasksFile),
           let dict = try? JSONDecoder().decode([String: FailedDownloadTask].self, from: data) {
            failedTasks = dict
            for (key, record) in dict where states[key] == nil {
                states[key] = DownloadState(
                    phase: .failed(record.message),
                    progress: 0,
                    receivedBytes: 0,
                    totalBytes: max(0, record.manifest.total)
                )
            }
        }
    }

    // MARK: - Save helpers

    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        var parts = ["\(ns.domain)#\(ns.code) \(ns.localizedDescription)"]
        if let und = ns.userInfo["NSUnderlyingError"] as? NSError {
            parts.append("underlying=\(und.domain)#\(und.code) \(und.localizedDescription)")
        }
        if let p = ns.userInfo["NSFilePath"] as? String { parts.append("src=\(p)") }
        if let d = ns.userInfo["NSDestinationFilePath"] as? String { parts.append("dst=\(d)") }
        return parts.joined(separator: " | ")
    }

    static func diagnostics() -> String {
        let fm = FileManager.default
        let docs = CacheStore.shared.documents
        var out: [String] = []
        for url in [docs, docs.appendingPathComponent("Downloads"), docs.appendingPathComponent("Sources")] {
            if let attrs = try? fm.attributesOfItem(atPath: url.path) {
                let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
                let owner = attrs[.ownerAccountName] as? String ?? "?"
                out.append("\(url.lastPathComponent)[mode=\(String(perms, radix: 8)),owner=\(owner),w=\(fm.isWritableFile(atPath: url.path))]")
            } else {
                out.append("\(url.lastPathComponent)[缺失,w=\(fm.isWritableFile(atPath: url.path))]")
            }
        }
        return out.joined(separator: " ")
    }

    private struct SavedFile {
        let relativePath: String
        let url: URL
    }

    /// 保存到 Documents：先按原路径 move；失败则依次尝试 copy、扁平目录（Downloads/文件名）、Documents 根目录。
    private func saveDownloadedFile(from location: URL, intendedRelativePath: String, fileName: String) throws -> SavedFile {
        let fm = FileManager.default
        let docs = CacheStore.shared.documents
        let safeName = CacheStore.sanitizeFilename(URL(fileURLWithPath: fileName).lastPathComponent)

        var candidates: [String] = [intendedRelativePath]
        let flatDownloads = "Downloads/\(safeName)"
        if !candidates.contains(flatDownloads) { candidates.append(flatDownloads) }
        if !candidates.contains(safeName) { candidates.append(safeName) }

        var lastError: Error?
        for (idx, rel) in candidates.enumerated() {
            let dest = docs.appendingPathComponent(rel)
            let dir = dest.deletingLastPathComponent()
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                if idx == 0 {
                    do {
                        try fm.moveItem(at: location, to: dest)
                    } catch {
                        LogStore.shared.error("move 失败，尝试 copy: \(DownloadManager.describe(error))")
                        try fm.copyItem(at: location, to: dest)
                    }
                } else {
                    try fm.copyItem(at: location, to: dest)
                }
                return SavedFile(relativePath: rel, url: dest)
            } catch {
                lastError = error
                LogStore.shared.error("候选路径 \(rel) 保存失败: \(DownloadManager.describe(error))")
            }
        }

        // 禁止用 Data(contentsOf:) 整文件读入内存兜底：大文件会造成内存峰值甚至被系统终止。
        // 所有候选路径都失败时直接抛出最后一个错误，由上层显示保存失败并保留诊断信息。
        LogStore.shared.error("所有候选路径均保存失败（不再使用内存兜底）: \(lastError.map { DownloadManager.describe($0) } ?? "unknown")")
        throw lastError ?? NSError(domain: "PackageHub", code: -2, userInfo: [NSLocalizedDescriptionKey: "保存下载文件失败"])
    }

    // MARK: - Query

    func localURL(for key: String) -> URL? {
        guard let rel = index[key] else { return nil }
        let url = CacheStore.shared.documents.appendingPathComponent(rel)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func activeDownloadInfos() -> [ActiveDownloadInfo] {
        states.compactMap { key, state in
            let active = state.phase == .downloading || state.phase == .paused || state.phase == .queued
            let failed = failedTasks[key] != nil
            guard active || failed else { return nil }
            let name = manifests[key]?.pending.fileName
                ?? failedTasks[key]?.manifest.pending.fileName
                ?? key
            return ActiveDownloadInfo(id: key, name: name, state: state)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Persistence

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(index) {
            try? data.write(to: indexFile, options: .atomic)
        }
    }

    private func saveManifests() {
        if let data = try? JSONEncoder().encode(manifests) {
            try? data.write(to: manifestsFile, options: .atomic)
        }
    }

    private func saveFailedTasks() {
        if failedTasks.isEmpty {
            try? FileManager.default.removeItem(at: failedTasksFile)
            return
        }
        if let data = try? JSONEncoder().encode(failedTasks) {
            try? data.write(to: failedTasksFile, options: .atomic)
        }
    }

    private func clearFailedTask(key: String) {
        if failedTasks.removeValue(forKey: key) != nil {
            saveFailedTasks()
        }
    }

    private func jobDirectory(for manifest: DownloadResumeManifest) -> URL {
        resumeRoot.appendingPathComponent(manifest.directoryName, isDirectory: true)
    }

    private func cleanupDirectory(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    fileprivate static func fileSize(_ url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else { return 0 }
        return max(0, size)
    }

    /// 每个分片本地文件从 0 写入：只有分片尚无已落盘字节时才新建；
    /// 不能拿整个文件的 Range 起点判断，否则第 2-4 段首次下载会误找断点文件。
    static func shouldCreateChunkFile(existingBytes: Int64) -> Bool {
        existingBytes <= 0
    }

    private static func resumeProgress(directory: URL, manifest: DownloadResumeManifest) -> (received: Int64, total: Int64) {
        let total = max(0, manifest.total)
        if manifest.chunkCount > 1, total > 0 {
            let size = (total + Int64(manifest.chunkCount) - 1) / Int64(manifest.chunkCount)
            var received: Int64 = 0
            for i in 0..<manifest.chunkCount {
                let start = Int64(i) * size
                guard start < total else { break }
                let end = min(total - 1, start + size - 1)
                let expected = end - start + 1
                let part = directory.appendingPathComponent("chunk-\(i).part")
                received += min(DownloadManager.fileSize(part), expected)
            }
            return (min(received, total), total)
        }
        let part = directory.appendingPathComponent("chunk-0.part")
        return (DownloadManager.fileSize(part), total)
    }

    // MARK: - Start downloads

    /// 仅为公开仓库生成代理请求；绝不携带 GitHub Token。
    private func makeProxyRequest(originalURLString: String) -> URLRequest? {
        guard GitHubDownloadProxyConfig.isEnabled else { return nil }
        let rawPrefix = UserDefaults.standard.string(forKey: GitHubDownloadProxyConfig.prefixKey)
            ?? GitHubDownloadProxyConfig.defaultPrefix
        guard let proxied = GitHubDownloadProxyConfig.proxiedURLString(original: originalURLString, prefix: rawPrefix),
              let url = URL(string: proxied) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 60 * 60 * 12
        req.setValue("PackageHub", forHTTPHeaderField: "User-Agent")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return req
    }

    // MARK: - Disk space precheck

    static func requiredDiskBytes(for expectedBytes: Int64, factor: Int64 = 2) -> Int64? {
        guard expectedBytes > 0 else { return nil }
        let (product, overflow) = expectedBytes.multipliedReportingOverflow(by: max(1, factor))
        guard !overflow else { return nil }
        let margin: Int64 = 16 * 1024 * 1024
        let (needed, addOverflow) = product.addingReportingOverflow(margin)
        return addOverflow ? nil : needed
    }

    static func availableDiskBytes() -> Int64? {
        let url = CacheStore.shared.appSupport
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let capacity = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return capacity
    }

    /// 下载前预检可用磁盘空间。分段下载在合并阶段会同时存在分片和合并文件（峰值约 2 倍），
    /// 空间不足时直接失败并给出所需空间，避免下载到最后才因磁盘不足失败。
    static func hasEnoughDiskSpace(for expectedBytes: Int64, factor: Int64 = 2) -> Bool {
        guard let needed = requiredDiskBytes(for: expectedBytes, factor: factor) else { return true }
        guard let available = availableDiskBytes() else { return true }
        return available >= needed
    }

    /// 分片数按文件大小分档：小文件单连接足够，旧版 1.5MB 就开 4 分片纯属开销；
    /// 大文件多分片能绕开单连接限速。配合全局并发上限 2，最多 8 条连接。
    static func chunkCount(forSize size: Int64) -> Int {
        switch size {
        case ..<(8 * 1024 * 1024): return 1
        case ..<(32 * 1024 * 1024): return 2
        default: return 4
        }
    }

    @discardableResult
    func startReleaseAsset(asset: ReleaseAsset, repo: Repo, release: Release, token: String) -> String? {
        let key = "asset-\(asset.id)"
        if let st = states[key], st.phase == .downloading || st.phase == .paused || st.phase == .queued { return key }
        guard let url = URL(string: "https://api.github.com/repos/\(repo.fullName)/releases/assets/\(asset.id)") else { return nil }

        cancelJobArtifacts(key: key)

        var req = URLRequest(url: url)
        req.timeoutInterval = 60 * 60 * 12
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        req.setValue(AppConfig.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("PackageHub", forHTTPHeaderField: "User-Agent")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        // 公开仓库附件优先走 gh-proxy 类前缀，第三方代理不携带 Token；失败自动回退官方 API 直连。
        var fallbackReq: URLRequest?
        var usingProxy = false
        if !repo.isPrivate,
           let browserURL = asset.browserDownloadUrl, !browserURL.isEmpty,
           let proxyReq = makeProxyRequest(originalURLString: browserURL) {
            fallbackReq = req
            req = proxyReq
            usingProxy = true
        }

        let type = asset.packageType
        var trollURL: String?
        if type == .ipa, !repo.isPrivate {
            trollURL = asset.browserDownloadUrl
        }

        let safeRepo = CacheStore.sanitizeFilename(repo.name)
        let safeTag = CacheStore.sanitizeFilename(release.tagName.isEmpty ? "release" : release.tagName)
        let safeName = CacheStore.sanitizeFilename(asset.displayName)
        let relativePath = "Downloads/\(safeRepo)/\(safeTag)/\(safeName)"

        let pending = PendingDownload(
            key: key,
            relativePath: relativePath,
            fileName: asset.displayName,
            kind: DownloadKind(type),
            trollStoreURL: trollURL,
            expectedSHA256: asset.expectedSHA256,
            expectedSize: asset.size
        )
        let manifest = DownloadResumeManifest(
            key: key,
            pending: pending,
            primaryRequest: PersistedURLRequest(req),
            fallbackRequest: fallbackReq.map { PersistedURLRequest($0) },
            total: asset.size,
            chunkCount: Self.chunkCount(forSize: asset.size),
            expectedValidator: nil,
            directoryName: UUID().uuidString
        )
        if asset.size > 0, !Self.hasEnoughDiskSpace(for: asset.size, factor: 2) {
            let needed = Self.requiredDiskBytes(for: asset.size, factor: 2) ?? 0
            let message = "可用磁盘空间不足（至少需要 \(Fmt.bytes(needed))）"
            failedTasks[key] = FailedDownloadTask(manifest: manifest, message: message)
            saveFailedTasks()
            states[key] = DownloadState(phase: .failed(message))
            LogStore.shared.error("下载前磁盘空间预检失败 \(asset.displayName): \(message)")
            return key
        }
        beginDownload(manifest: manifest)
        LogStore.shared.info("开始下载 \(pending.fileName) [\(key)]\(usingProxy ? " · 走加速前缀" : "")")
        return key
    }

    @discardableResult
    func startRepoArchive(repo: Repo, token: String) -> String? {
        let key = "repo-source-\(repo.id)"
        if let st = states[key], st.phase == .downloading || st.phase == .paused || st.phase == .queued { return key }
        let branch = (repo.defaultBranch?.isEmpty == false ? repo.defaultBranch! : "main")
        let encoded = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? branch
        guard let url = URL(string: "https://api.github.com/repos/\(repo.fullName)/zipball/\(encoded)") else { return nil }

        cancelJobArtifacts(key: key)

        var req = URLRequest(url: url)
        req.timeoutInterval = 60 * 60 * 12
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue(AppConfig.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("PackageHub", forHTTPHeaderField: "User-Agent")

        var fallbackReq: URLRequest?
        var usingProxy = false
        if !repo.isPrivate {
            let archiveURL = "https://github.com/\(repo.fullName)/archive/refs/heads/\(encoded).zip"
            if let proxyReq = makeProxyRequest(originalURLString: archiveURL) {
                fallbackReq = req
                req = proxyReq
                usingProxy = true
            }
        }

        let safeRepo = CacheStore.sanitizeFilename(repo.name)
        let safeBranch = CacheStore.sanitizeFilename(branch)
        let fileName = "\(safeRepo)-\(safeBranch).zip"
        let relativePath = "Downloads/\(safeRepo)/\(fileName)"
        let pending = PendingDownload(
            key: key,
            relativePath: relativePath,
            fileName: fileName,
            kind: .other,
            trollStoreURL: nil,
            expectedSHA256: nil,
            expectedSize: nil
        )
        let manifest = DownloadResumeManifest(
            key: key,
            pending: pending,
            primaryRequest: PersistedURLRequest(req),
            fallbackRequest: fallbackReq.map { PersistedURLRequest($0) },
            total: 0,
            chunkCount: 1,
            expectedValidator: nil,
            directoryName: UUID().uuidString
        )
        beginDownload(manifest: manifest)
        if usingProxy { LogStore.shared.info("源码 ZIP 使用加速前缀: \(key)") }
        return key
    }

    @discardableResult
    func startSourcePackage(_ pkg: SourcePackage, source: RepoSource) -> String? {
        let key = "source-\(source.id.uuidString)-\(pkg.filename)"
        if let st = states[key], st.phase == .downloading || st.phase == .paused || st.phase == .queued { return key }
        guard let base = SourceService.validatedSecureBase(source.baseUrl) else {
            states[key] = DownloadState(phase: .failed(SourceError.insecure.localizedDescription))
            LogStore.shared.error("拒绝从不安全软件源下载: \(source.baseUrl)")
            return key
        }
        let rawFilename = pkg.filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let pathParts = rawFilename.split(separator: "/", omittingEmptySubsequences: true)
        guard !rawFilename.isEmpty, !rawFilename.hasPrefix("/"), !rawFilename.contains("\\"),
              !pathParts.contains(where: { $0 == ".." || $0 == "." }) else {
            states[key] = DownloadState(phase: .failed("包文件路径无效"))
            return key
        }
        let encoded = rawFilename.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? rawFilename
        guard let url = URL(string: base + "/" + encoded) else { return nil }

        cancelJobArtifacts(key: key)

        var req = URLRequest(url: url)
        req.timeoutInterval = 60 * 60 * 12
        req.setValue("PackageHub", forHTTPHeaderField: "User-Agent")

        let safeLabel = CacheStore.sanitizeFilename(source.label)
        let safeName = CacheStore.sanitizeFilename(URL(fileURLWithPath: pkg.filename).lastPathComponent)
        let relativePath = "Sources/\(safeLabel)/\(safeName)"
        let pending = PendingDownload(
            key: key,
            relativePath: relativePath,
            fileName: pkg.filename,
            kind: .deb,
            trollStoreURL: nil,
            expectedSHA256: pkg.sha256?.lowercased(),
            expectedSize: nil
        )
        let manifest = DownloadResumeManifest(
            key: key,
            pending: pending,
            primaryRequest: PersistedURLRequest(req),
            fallbackRequest: nil,
            total: 0,
            chunkCount: 1,
            expectedValidator: nil,
            directoryName: UUID().uuidString
        )
        beginDownload(manifest: manifest)
        return key
    }

    private var activeDownloadCount: Int {
        states.values.filter { $0.phase == .downloading }.count
    }

    /// 入口统一排队：同时最多下 2 个，其余排队等空位；进后台期间不启动新任务。
    /// 直连慢不擅自切第三方加速前缀（文件经第三方手，需用户在设置里主动开启），只打日志提示。
    private func beginDownload(manifest: DownloadResumeManifest) {
        let key = manifest.key
        if states[key]?.phase == .downloading { return }
        if isInBackground || activeDownloadCount >= Self.maxConcurrentDownloads {
            queuedManifests[key] = manifest
            if !queuedOrder.contains(key) { queuedOrder.append(key) }
            manifests[key] = manifest
            saveManifests()
            let existing = Self.resumeProgress(directory: jobDirectory(for: manifest), manifest: manifest)
            let total = existing.total > 0 ? existing.total : manifest.total
            states[key] = DownloadState(
                phase: .queued,
                progress: total > 0 ? min(max(Double(existing.received) / Double(total), 0), 1) : 0,
                receivedBytes: existing.received,
                totalBytes: total
            )
            LogStore.shared.info("下载排队等待空位 \(manifest.pending.fileName)（同时最多 \(Self.maxConcurrentDownloads) 个）")
            return
        }
        launchDownload(manifest: manifest)
    }

    private func scheduleQueuedDownloads() {
        guard !isInBackground else { return }
        while activeDownloadCount < Self.maxConcurrentDownloads, let key = queuedOrder.first {
            queuedOrder.removeFirst()
            guard let manifest = queuedManifests.removeValue(forKey: key) else { continue }
            if let job = jobs[key] {
                // 暂停的任务排队恢复：复用原 job，不能新建（新建会清掉断点目录）。
                var next = states[key] ?? DownloadState()
                next.phase = .downloading
                states[key] = next
                job.resume()
                LogStore.shared.info("排队任务开始下载 \(manifest.pending.fileName)")
            } else {
                launchDownload(manifest: manifest)
            }
        }
    }

    private func removeFromQueue(key: String) {
        queuedManifests[key] = nil
        queuedOrder.removeAll { $0 == key }
    }

    private func launchDownload(manifest: DownloadResumeManifest) {
        let key = manifest.key
        removeFromQueue(key: key)
        guard let request = manifest.primaryRequest.buildRequest() else {
            // 登录失效不删断点，重新登录后重试可从已下分片继续。
            jobs[key]?.cancelKeepingArtifacts()
            jobs[key] = nil
            manifests[key] = manifest
            saveManifests()
            let message = "登录状态已失效，请重新登录后重试下载"
            failedTasks[key] = FailedDownloadTask(manifest: manifest, message: message)
            saveFailedTasks()
            states[key] = DownloadState(phase: .failed(message))
            return
        }
        jobs[key]?.cancelKeepingArtifacts()
        jobs[key] = nil

        let directory = jobDirectory(for: manifest)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var root = resumeRoot
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? root.setResourceValues(values)
        } catch {
            let message = "无法创建断点目录：\(error.localizedDescription)"
            failedTasks[key] = FailedDownloadTask(manifest: manifest, message: message)
            saveFailedTasks()
            states[key] = DownloadState(phase: .failed(message))
            return
        }
        clearFailedTask(key: key)

        let existing = Self.resumeProgress(directory: directory, manifest: manifest)
        let job = ResumableDownloadJob(
            manifest: manifest,
            directory: directory,
            request: request,
            onProgress: { [weak self] received, total in
                DispatchQueue.main.async {
                    self?.updateProgress(key: key, received: received, total: total)
                }
            },
            onValidator: { [weak self] validator in
                DispatchQueue.main.async {
                    self?.recordValidator(key: key, validator: validator)
                }
            },
            onComplete: { [weak self] location in
                DispatchQueue.main.async {
                    self?.handleJobComplete(key: key, location: location)
                }
            },
            onFailure: { [weak self] failure in
                DispatchQueue.main.async {
                    self?.handleJobFailure(key: key, failure: failure)
                }
            }
        )
        jobs[key] = job
        manifests[key] = manifest
        saveManifests()
        let total = existing.total > 0 ? existing.total : manifest.total
        let progress: Double = total > 0 ? min(max(Double(existing.received) / Double(total), 0), 1) : 0
        states[key] = DownloadState(
            phase: .downloading,
            progress: progress,
            receivedBytes: existing.received,
            totalBytes: total
        )
        verifyStates[key] = nil
        job.start()
    }

    // MARK: - Pause / Resume / Stop

    func pauseDownload(key: String) {
        guard let state = states[key], state.phase == .downloading, let job = jobs[key] else { return }
        job.pause()
        var next = state
        next.phase = .paused
        states[key] = next
        let name = manifests[key]?.pending.fileName ?? key
        LogStore.shared.info("已暂停下载 \(name)")
        scheduleQueuedDownloads()
    }

    func resumeDownload(key: String) {
        guard let state = states[key], state.phase == .paused, let manifest = manifests[key] else { return }
        backgroundPausedKeys.remove(key)
        if isInBackground || activeDownloadCount >= Self.maxConcurrentDownloads {
            // 并发已满先排队，空出位置由 scheduleQueuedDownloads 恢复。
            queuedManifests[key] = manifest
            if !queuedOrder.contains(key) { queuedOrder.append(key) }
            var next = state
            next.phase = .queued
            states[key] = next
            LogStore.shared.info("下载排队等待空位 \(manifest.pending.fileName)")
            return
        }
        if let job = jobs[key] {
            var next = state
            next.phase = .downloading
            states[key] = next
            job.resume()
            LogStore.shared.info("继续下载 \(manifest.pending.fileName)")
        } else {
            beginDownload(manifest: manifest)
            LogStore.shared.info("从断点恢复下载 \(manifest.pending.fileName)（已下载 \(Fmt.bytes(state.receivedBytes))）")
        }
    }

    func stopDownload(key: String) {
        guard let state = states[key] else { return }
        if case .failed(_) = state.phase {
            let name = failedTasks[key]?.manifest.pending.fileName ?? key
            // 可重试失败保留了分片，用户主动移除任务时一并清理。
            if let manifest = failedTasks[key]?.manifest {
                cleanupDirectory(jobDirectory(for: manifest))
            }
            cancelJobArtifacts(key: key)
            clearFailedTask(key: key)
            removeFromQueue(key: key)
            backgroundPausedKeys.remove(key)
            states[key] = nil
            verifyStates[key] = nil
            LogStore.shared.info("已移除下载任务 \(name)")
            return
        }
        guard state.phase == .downloading || state.phase == .paused || state.phase == .queued else { return }
        let name = manifests[key]?.pending.fileName ?? failedTasks[key]?.manifest.pending.fileName ?? key
        cancelJobArtifacts(key: key)
        clearFailedTask(key: key)
        removeFromQueue(key: key)
        backgroundPausedKeys.remove(key)
        states[key] = nil
        verifyStates[key] = nil
        LogStore.shared.info("已停止下载 \(name)")
        scheduleQueuedDownloads()
    }

    /// 重试保留 ETag / Last-Modified：已下分片还在时必须校验远端没换版本，
    /// 否则新旧分片拼在一起。版本真变了会报 validatorChanged，用户停止任务后重新下载即可。
    static func retryManifest(from manifest: DownloadResumeManifest) -> DownloadResumeManifest {
        manifest
    }

    func retryDownload(key: String) {
        guard let record = failedTasks[key] else { return }
        failedTasks[key] = nil
        saveFailedTasks()
        let existing = Self.resumeProgress(directory: jobDirectory(for: record.manifest), manifest: record.manifest)
        let total = existing.total > 0 ? existing.total : max(0, record.manifest.total)
        states[key] = DownloadState(
            phase: .queued,
            progress: total > 0 ? min(max(Double(existing.received) / Double(total), 0), 1) : 0,
            receivedBytes: existing.received,
            totalBytes: total
        )
        verifyStates[key] = nil
        // beginDownload 以 phase == .downloading 判重，queued 状态可正常进入排队/启动。
        beginDownload(manifest: Self.retryManifest(from: record.manifest))
        LogStore.shared.info("重试下载 \(record.manifest.pending.fileName)（断点 \(Fmt.bytes(existing.received))）")
    }

    /// App 进入后台时调用：暂停全部下载并落盘分片。取舍：不迁移后台 URLSession
    /// （分片 Range 逻辑与后台 session 不兼容，改动风险大），改为回前台自动恢复。
    func pauseAllActiveDownloadsForBackground() {
        isInBackground = true
        let activeKeys = states.compactMap { key, state -> String? in
            state.phase == .downloading ? key : nil
        }
        guard !activeKeys.isEmpty else { return }
        for key in activeKeys {
            backgroundPausedKeys.insert(key)
            pauseDownload(key: key)
        }
        LogStore.shared.info("App 进入后台，已自动暂停 \(activeKeys.count) 个下载任务并保存断点，回前台自动继续")
    }

    /// 回到前台：只自动恢复因进后台被暂停的任务，用户手动暂停的不动。
    func resumeDownloadsAfterForeground() {
        isInBackground = false
        let keys = backgroundPausedKeys.filter { states[$0]?.phase == .paused }
        backgroundPausedKeys.removeAll()
        for key in keys {
            resumeDownload(key: key)
        }
        if !keys.isEmpty {
            LogStore.shared.info("App 回到前台，已自动恢复 \(keys.count) 个下载任务")
        }
        scheduleQueuedDownloads()
    }

    private func cancelJobArtifacts(key: String) {
        jobs[key]?.cancelAndCleanup()
        jobs[key] = nil
        if let manifest = manifests[key] {
            cleanupDirectory(jobDirectory(for: manifest))
            manifests[key] = nil
            saveManifests()
        }
        lastProgressPublish[key] = nil
        progressSamples[key] = nil
        slowHintLoggedKeys.remove(key)
    }

    private func updateProgress(key: String, received: Int64, total: Int64) {
        guard let state = states[key], state.phase == .downloading else { return }
        let totalBytes = total > 0 ? total : state.totalBytes
        let progress: Double = totalBytes > 0 ? min(max(Double(received) / Double(totalBytes), 0), 1) : 0
        states[key] = DownloadState(
            phase: .downloading,
            progress: progress,
            receivedBytes: max(received, 0),
            totalBytes: totalBytes
        )
        checkSlowDirectDownload(key: key, received: max(received, 0))
    }

    /// 直连持续低速时提示一次：不擅自切第三方加速前缀（需用户在设置主动开启），
    /// 只在日志里说明可开启。已走加速前缀的任务不提示。
    private func checkSlowDirectDownload(key: String, received: Int64) {
        guard !slowHintLoggedKeys.contains(key),
              !GitHubDownloadProxyConfig.isEnabled,
              let manifest = manifests[key],
              manifest.primaryRequest.url.hasPrefix("https://api.github.com/") else { return }
        let now = Date().timeIntervalSinceReferenceDate
        guard let sample = progressSamples[key] else {
            progressSamples[key] = (now, received)
            return
        }
        let elapsed = now - sample.time
        guard elapsed >= 20 else { return }
        let speed = Double(max(0, received - sample.bytes)) / elapsed
        progressSamples[key] = (now, received)
        if speed < 100 * 1024 {
            slowHintLoggedKeys.insert(key)
            LogStore.shared.info("下载较慢（约 \(Fmt.bytes(Int64(speed)))/s）\(manifest.pending.fileName)：公开仓库可在设置开启「GitHub 加速前缀」再重试，私有仓库只能直连")
        }
    }

    private func recordValidator(key: String, validator: String) {
        guard var manifest = manifests[key] else { return }
        if manifest.expectedValidator == validator { return }
        if let old = manifest.expectedValidator, old != validator { return }
        manifest.expectedValidator = validator
        manifests[key] = manifest
        saveManifests()
    }

    private func handleJobComplete(key: String, location: URL) {
        jobs[key] = nil
        guard let manifest = manifests[key] else {
            try? FileManager.default.removeItem(at: location)
            return
        }
        let pending = manifest.pending
        let directory = jobDirectory(for: manifest)
        let fm = FileManager.default

        if let expected = pending.expectedSize, expected > 0 {
            let actual = DownloadManager.fileSize(location)
            if actual != expected {
                try? fm.removeItem(at: location)
                handleJobFailure(key: key, failure: DownloadFailureInfo(message: "下载文件大小不一致（\(actual)/\(expected)）", retryable: false, retryAfter: nil))
                return
            }
        }

        do {
            let saved = try saveDownloadedFile(from: location, intendedRelativePath: pending.relativePath, fileName: pending.fileName)
            cleanupDirectory(directory)
            manifests[key] = nil
            saveManifests()
            lastProgressPublish[key] = nil
            try? fm.removeItem(at: location) // 合并临时文件或 copy 兜底残留；move 后不存在则为无操作

            let savedSize = DownloadManager.fileSize(saved.url)
            index[key] = saved.relativePath
            saveIndex()
            states[key] = DownloadState(
                phase: .completed,
                progress: 1,
                receivedBytes: savedSize,
                totalBytes: savedSize
            )
            completionQueue.enqueue(DownloadCompletion(
                key: key,
                localURL: saved.url,
                kind: pending.kind,
                trollStoreURL: pending.trollStoreURL.flatMap { URL(string: $0) },
                expectedSHA256: pending.expectedSHA256
            ))
            LogStore.shared.info("下载完成: \(pending.fileName) -> \(saved.relativePath)")
            scheduleQueuedDownloads()
        } catch {
            try? fm.removeItem(at: location)
            LogStore.shared.error("保存下载文件失败: \(DownloadManager.describe(error))")
            LogStore.shared.error("Documents=(\(CacheStore.shared.documents.path)) 诊断: \(DownloadManager.diagnostics())")
            handleJobFailure(key: key, failure: DownloadFailureInfo(message: "保存文件失败: \(error.localizedDescription)", retryable: false, retryAfter: nil))
        }
    }

    private func handleJobFailure(key: String, failure: DownloadFailureInfo) {
        // 先只停任务不删目录：可重试错误要保留 .part 分片和 manifest，手动重试从断点续。
        jobs[key]?.cancelKeepingArtifacts()
        jobs[key] = nil
        let message = failure.message
        guard let manifest = manifests[key] else {
            states[key] = DownloadState(phase: .failed(message))
            scheduleQueuedDownloads()
            return
        }
        if let fallback = manifest.fallbackRequest,
           fallback.url != manifest.primaryRequest.url,
           fallback.buildRequest() != nil {
            // 换路线（加速 -> 直连）分片来源不同、validator 对不上，清理后从头下，避免拼错文件。
            cleanupDirectory(jobDirectory(for: manifest))
            LogStore.shared.info("加速下载失败，自动回退直连 \(manifest.pending.fileName): \(message)")
            let retryManifest = DownloadResumeManifest(
                key: key,
                pending: manifest.pending,
                primaryRequest: fallback,
                fallbackRequest: nil,
                total: manifest.total,
                chunkCount: manifest.chunkCount,
                expectedValidator: nil,
                directoryName: UUID().uuidString
            )
            manifests[key] = retryManifest
            // 状态先脱离 downloading，beginDownload 的判重才不会把回退任务挡掉。
            states[key] = DownloadState(phase: .queued, totalBytes: max(0, manifest.total))
            beginDownload(manifest: retryManifest)
            return
        }
        if failure.retryable {
            // 保留分片与 manifest（含 validator），失败列表重试即断点续传。
            manifests[key] = manifest
            saveManifests()
            let existing = Self.resumeProgress(directory: jobDirectory(for: manifest), manifest: manifest)
            let total = existing.total > 0 ? existing.total : max(0, manifest.total)
            failedTasks[key] = FailedDownloadTask(manifest: manifest, message: message)
            saveFailedTasks()
            states[key] = DownloadState(
                phase: .failed(message),
                progress: total > 0 ? min(max(Double(existing.received) / Double(total), 0), 1) : 0,
                receivedBytes: existing.received,
                totalBytes: total
            )
            LogStore.shared.error("下载失败（已保留断点 \(Fmt.bytes(existing.received))，重试可续传）\(manifest.pending.fileName): \(message)")
        } else {
            cleanupDirectory(jobDirectory(for: manifest))
            manifests[key] = nil
            saveManifests()
            failedTasks[key] = FailedDownloadTask(manifest: manifest, message: message)
            saveFailedTasks()
            states[key] = DownloadState(phase: .failed(message), progress: 0, receivedBytes: 0, totalBytes: max(0, manifest.total))
            LogStore.shared.error("下载失败 \(manifest.pending.fileName): \(message)")
        }
        lastProgressPublish[key] = nil
        progressSamples[key] = nil
        scheduleQueuedDownloads()
    }

    func deleteLocal(key: String) {
        cancelJobArtifacts(key: key)
        clearFailedTask(key: key)
        removeFromQueue(key: key)
        backgroundPausedKeys.remove(key)
        if let rel = index[key] {
            let url = CacheStore.shared.documents.appendingPathComponent(rel)
            try? FileManager.default.removeItem(at: url)
            index[key] = nil
            saveIndex()
        }
        states[key] = nil
        verifyStates[key] = nil
    }

    func resetAfterClearingDownloads() {
        for (_, job) in jobs {
            job.cancelAndCleanup()
        }
        let fm = FileManager.default
        let docsRoot = CacheStore.shared.documents.standardizedFileURL
        let docsPrefix = docsRoot.path.hasSuffix("/") ? docsRoot.path : docsRoot.path + "/"
        for (_, rel) in index {
            let url = docsRoot.appendingPathComponent(rel).standardizedFileURL
            if url.path.hasPrefix(docsPrefix) {
                try? fm.removeItem(at: url)
            }
        }
        jobs.removeAll()
        manifests.removeAll()
        queuedManifests.removeAll()
        queuedOrder.removeAll()
        backgroundPausedKeys.removeAll()
        progressSamples.removeAll()
        slowHintLoggedKeys.removeAll()
        saveManifests()
        failedTasks.removeAll()
        saveFailedTasks()
        try? fm.removeItem(at: resumeRoot)
        index = [:]
        states = [:]
        verifyStates = [:]
        lastProgressPublish.removeAll()
        saveIndex()
    }

    // MARK: - Verify

    /// 可等待的 SHA256 校验：哈希在线程池分块计算，返回前把结果写回 verifyStates。
    @MainActor
    func verifyResult(key: String, expected: String?) async -> VerifyState {
        guard let url = localURL(for: key) else {
            let result = VerifyState.failed("本地文件不存在")
            verifyStates[key] = result
            return result
        }
        let normalizedExpected = expected?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let result: VerifyState
        do {
            let actual = try await Task.detached(priority: .userInitiated) {
                try HashChecker.sha256Hex(of: url)
            }.value
            if let exp = normalizedExpected, !exp.isEmpty {
                result = (exp == actual) ? .verified(actual) : .mismatch(expected: exp, actual: actual)
            } else {
                result = .hashed(actual)
            }
        } catch {
            result = .failed(error.localizedDescription)
        }
        verifyStates[key] = result
        LogStore.shared.info("SHA256 校验完成: \(key)")
        return result
    }

    /// 触发后台校验（不等待结果），供「校验」按钮等纯展示入口使用。
    @MainActor
    func verify(key: String, expected: String?) {
        Task { [weak self] in
            _ = await self?.verifyResult(key: key, expected: expected)
        }
    }

    @MainActor
    func consumeCompletion(id: UUID) {
        completionQueue.remove(id: id)
    }
}

// MARK: - 可断点续传下载（数据任务直接写入 .part 文件，暂停/重启都能从偏移继续）

private struct RangeChunkResult {
    let url: URL
    let validator: String?
}

private final class RangeChunkDownloader: NSObject, URLSessionDataDelegate {
    enum ChunkError: LocalizedError {
        case unsupportedRange
        case badStatus(Int, retryAfter: TimeInterval?)
        case badContentRange(expected: String, actual: String)
        case missingValidator
        case validatorChanged
        case wrongLength(expected: Int64, actual: Int64)
        case emptyFile

        var errorDescription: String? {
            switch self {
            case .unsupportedRange: return "服务器不支持断点续传"
            case .badStatus(let code, _): return "下载返回 HTTP \(code)"
            case .badContentRange(let expected, let actual):
                return "断点 Content-Range 不一致（期望 \(expected)，实际 \(actual)）"
            case .missingValidator:
                return "响应缺少 ETag / Last-Modified，无法确认续传文件为同一版本"
            case .validatorChanged:
                return "远端文件已更新（ETag / Last-Modified 变化），请重新下载"
            case .wrongLength(let expected, let actual):
                return "下载大小不一致（\(actual)/\(expected)）"
            case .emptyFile:
                return "下载到的文件为空"
            }
        }
    }

    let index: Int
    private let chunkStart: Int64
    private let chunkEnd: Int64   // -1 表示未知总大小、开放 Range
    private let knownTotal: Int64
    private let requestStart: Int64
    private let destination: URL
    private let request: URLRequest
    private let expectedValidator: String?
    private let requiresValidator: Bool
    private let onProgress: (Int64, Int64) -> Void
    private let onResponseValidator: ((String) -> Void)?
    private let completion: (Result<RangeChunkResult, Error>) -> Void

    private let lock = NSLock()
    private var handle: FileHandle?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var finished = false
    private var written: Int64
    private var responseTotal: Int64
    private var validatorValue: String?

    init(index: Int,
         chunkStart: Int64,
         chunkEnd: Int64,
         knownTotal: Int64,
         requestStart: Int64,
         destination: URL,
         request: URLRequest,
         existingBytes: Int64,
         expectedValidator: String?,
         requiresValidator: Bool,
         onProgress: @escaping (Int64, Int64) -> Void,
         onResponseValidator: ((String) -> Void)? = nil,
         completion: @escaping (Result<RangeChunkResult, Error>) -> Void) {
        self.index = index
        self.chunkStart = chunkStart
        self.chunkEnd = chunkEnd
        self.knownTotal = knownTotal
        self.requestStart = requestStart
        self.destination = destination
        self.request = request
        self.expectedValidator = expectedValidator
        self.requiresValidator = requiresValidator
        self.onProgress = onProgress
        self.onResponseValidator = onResponseValidator
        self.completion = completion
        self.written = existingBytes
        self.responseTotal = knownTotal
    }

    func launch() {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            // 分片任务的每个 chunk 都有自己的本地文件：只有已落盘字节为 0 才算全新分片。
            // 不能用 requestStart == 0 判断，否则第 2-4 段（range.start > 0）首次下载会误找断点文件。
            if DownloadManager.shouldCreateChunkFile(existingBytes: requestStart - chunkStart) {
                try Data().write(to: destination, options: .atomic)
                handle = try FileHandle(forWritingTo: destination)
                written = 0
            } else {
                if !fm.fileExists(atPath: destination.path) {
                    throw NSError(domain: "PackageHub", code: -10, userInfo: [NSLocalizedDescriptionKey: "断点文件不存在"])
                }
                handle = try FileHandle(forUpdating: destination)
                _ = try handle?.seekToEnd()
                written = DownloadManager.fileSize(destination)
            }
        } catch {
            fail(error)
            return
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60 * 30
        config.timeoutIntervalForResource = 60 * 60 * 12
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 1
        config.allowsCellularAccess = true
        let s = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = s

        var req = request
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let range = rangeHeaderValue() {
            req.setValue(range, forHTTPHeaderField: "Range")
        }
        let t = s.dataTask(with: req)
        task = t
        t.resume()
    }

    private func rangeHeaderValue() -> String? {
        if chunkEnd >= 0 {
            return "bytes=\(requestStart)-\(chunkEnd)"
        }
        if requestStart > 0 {
            return "bytes=\(requestStart)-"
        }
        return nil
    }

    func cancel() {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let h = handle
        handle = nil
        let t = task
        task = nil
        let s = session
        session = nil
        lock.unlock()
        try? h?.close()
        t?.cancel()
        s?.invalidateAndCancel()
    }

    private func fail(_ error: Error) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let h = handle
        handle = nil
        let t = task
        task = nil
        let s = session
        session = nil
        lock.unlock()
        try? h?.close()
        t?.cancel()
        s?.invalidateAndCancel()
        completion(.failure(error))
    }

    private func headerValidator(_ http: HTTPURLResponse) -> String? {
        if let etag = http.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespacesAndNewlines), !etag.isEmpty {
            return "etag:" + etag
        }
        if let lm = http.value(forHTTPHeaderField: "Last-Modified")?.trimmingCharacters(in: .whitespacesAndNewlines), !lm.isEmpty {
            return "lm:" + lm
        }
        return nil
    }

    /// 解析 Retry-After：秒数或 HTTP 日期，限流（429/503）时按服务器要求等。
    private func retryAfter(_ http: HTTPURLResponse) -> TimeInterval? {
        guard let raw = http.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let seconds = TimeInterval(raw) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) {
            return max(0, date.timeIntervalSinceNow)
        }
        return nil
    }

    private func contentLength(_ http: HTTPURLResponse) -> Int64? {
        if let raw = http.value(forHTTPHeaderField: "Content-Length"), let value = Int64(raw) {
            return value
        }
        return nil
    }

    private func parseTotalFromContentRange(_ value: String) -> Int64? {
        guard let slash = value.lastIndex(of: "/") else { return nil }
        let tail = value[value.index(after: slash)...].trimmingCharacters(in: .whitespacesAndNewlines)
        if tail == "*" { return nil }
        return Int64(tail)
    }

    private func resetFileToZero() {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        try? handle?.close()
        try? FileManager.default.removeItem(at: destination)
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        handle = try? FileHandle(forWritingTo: destination)
        written = 0
        lock.unlock()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            fail(APIError.invalidResponse)
            completionHandler(.cancel)
            return
        }
        do {
            var resetToZero = false
            let status = http.statusCode
            let newValidator = headerValidator(http)

            if chunkEnd >= 0 {
                // 已知总大小：优先要求精确 206；仅在从头下载且服务器不支持 Range 时允许 200 全量。
                if status == 206 {
                    let expected = "bytes \(requestStart)-\(chunkEnd)/\(knownTotal)"
                    let actual = (http.value(forHTTPHeaderField: "Content-Range") ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if actual.lowercased() != expected.lowercased() {
                        throw ChunkError.badContentRange(expected: expected, actual: actual.isEmpty ? "缺失" : actual)
                    }
                    if let len = contentLength(http), len != chunkEnd - requestStart + 1 {
                        throw ChunkError.wrongLength(expected: chunkEnd - requestStart + 1, actual: len)
                    }
                } else if status == 200, chunkStart == 0 {
                    let len = contentLength(http) ?? knownTotal
                    if len != knownTotal {
                        throw ChunkError.wrongLength(expected: knownTotal, actual: len)
                    }
                    responseTotal = len
                    if requestStart > 0 {
                        resetToZero = true
                    }
                } else {
                    throw ChunkError.badStatus(status, retryAfter: retryAfter(http))
                }
            } else {
                // 未知总大小：首次可接受 200；续传时若服务器忽略 Range 返回 200，则清空后从头写。
                if status == 206 {
                    let actual = (http.value(forHTTPHeaderField: "Content-Range") ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let prefix = "bytes \(requestStart)-"
                    if !actual.lowercased().hasPrefix(prefix.lowercased()) {
                        throw ChunkError.badContentRange(expected: "\(prefix)…", actual: actual.isEmpty ? "缺失" : actual)
                    }
                    if let parsedTotal = parseTotalFromContentRange(actual), parsedTotal > 0 {
                        responseTotal = parsedTotal
                    }
                } else if status == 200 {
                    if requestStart > 0 {
                        resetToZero = true
                    }
                    if let len = contentLength(http) {
                        responseTotal = len
                    }
                } else {
                    throw ChunkError.badStatus(status, retryAfter: retryAfter(http))
                }
            }

            if let expected = expectedValidator {
                guard let newValidator = newValidator else {
                    throw ChunkError.missingValidator
                }
                if newValidator != expected {
                    throw ChunkError.validatorChanged
                }
            } else if requiresValidator, newValidator == nil {
                throw ChunkError.missingValidator
            }
            if let newValidator = newValidator {
                validatorValue = newValidator
                onResponseValidator?(newValidator)
            }
            if resetToZero {
                resetFileToZero()
            }
            completionHandler(.allow)
        } catch {
            fail(error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var writeError: Error?
        var currentWritten: Int64 = 0
        var displayTotal: Int64 = 0
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        do {
            try handle?.write(contentsOf: data)
            written += Int64(data.count)
            currentWritten = written
            if chunkEnd >= 0 {
                displayTotal = chunkEnd - chunkStart + 1
            } else if responseTotal > 0 {
                displayTotal = responseTotal
            } else if knownTotal > 0 {
                displayTotal = knownTotal
            }
        } catch {
            writeError = error
        }
        lock.unlock()
        if let writeError = writeError {
            fail(writeError)
            return
        }
        onProgress(currentWritten, displayTotal)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        let h = handle
        handle = nil
        let s = session
        if let error = error {
            finished = true
            lock.unlock()
            try? h?.close()
            task.cancel()
            s.invalidateAndCancel()
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
                return
            }
            completion(.failure(error))
            return
        }
        let finalSize = written
        let valid = validatorValue
        finished = true
        lock.unlock()
        try? h?.close()
        s.finishTasksAndInvalidate()

        let expected: Int64
        if chunkEnd >= 0 {
            expected = chunkEnd - chunkStart + 1
        } else if knownTotal > 0 {
            expected = knownTotal
        } else if responseTotal > 0 {
            expected = responseTotal
        } else {
            expected = finalSize
        }
        guard finalSize == expected else {
            completion(.failure(ChunkError.wrongLength(expected: expected, actual: finalSize)))
            return
        }
        guard finalSize > 0 else {
            completion(.failure(ChunkError.emptyFile))
            return
        }
        completion(.success(RangeChunkResult(url: destination, validator: valid)))
    }

    /// 跨域重定向必须去掉 Authorization，避免预签名 URL 双认证失败或泄漏令牌；同时重挂 Range 头。
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var req = request
        if let host = req.url?.host, host != "api.github.com" {
            req.setValue(nil, forHTTPHeaderField: "Authorization")
            req.setValue(nil, forHTTPHeaderField: "Accept")
        }
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let range = rangeHeaderValue() {
            req.setValue(range, forHTTPHeaderField: "Range")
        }
        completionHandler(req)
    }
}

private final class ResumableDownloadJob {
    private struct ChunkRange {
        let start: Int64
        let end: Int64 // -1 表示未知总大小
    }

    let key: String
    private let ranges: [ChunkRange]
    private let total: Int64
    private let directory: URL
    private let request: URLRequest
    private let onProgress: (Int64, Int64) -> Void
    private let onValidator: (String) -> Void
    private let onComplete: (URL) -> Void
    private let onFailure: (DownloadFailureInfo) -> Void

    private let lock = NSLock()
    private var chunks: [Int: RangeChunkDownloader] = [:]
    private var received: [Int: Int64] = [:]
    private var retries: [Int: Int] = [:]
    private var completedChunks = Set<Int>()
    private var expectedValidator: String?
    private var finished = false
    private var paused = false
    private var started = false
    private var lastPublish: TimeInterval = 0
    private var runtimeTotal: Int64

    init(manifest: DownloadResumeManifest,
         directory: URL,
         request: URLRequest,
         onProgress: @escaping (Int64, Int64) -> Void,
         onValidator: @escaping (String) -> Void,
         onComplete: @escaping (URL) -> Void,
         onFailure: @escaping (DownloadFailureInfo) -> Void) {
        self.key = manifest.key
        self.directory = directory
        self.request = request
        self.onProgress = onProgress
        self.onValidator = onValidator
        self.onComplete = onComplete
        self.onFailure = onFailure
        self.expectedValidator = manifest.expectedValidator
        self.total = max(0, manifest.total)
        self.runtimeTotal = max(0, manifest.total)

        let requestedCount = max(1, manifest.chunkCount)
        if manifest.total > 0, requestedCount > 1 {
            let count = requestedCount
            let size = (manifest.total + Int64(count) - 1) / Int64(count)
            var rs: [ChunkRange] = []
            for i in 0..<count {
                let start = Int64(i) * size
                if start >= manifest.total { break }
                let end = min(manifest.total - 1, start + size - 1)
                rs.append(ChunkRange(start: start, end: end))
            }
            self.ranges = rs.isEmpty ? [ChunkRange(start: 0, end: manifest.total - 1)] : rs
        } else if manifest.total > 0 {
            self.ranges = [ChunkRange(start: 0, end: manifest.total - 1)]
        } else {
            self.ranges = [ChunkRange(start: 0, end: -1)]
        }
    }

    func start() {
        lock.lock()
        if started || finished {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            failJob("无法创建断点目录：\(error.localizedDescription)")
            return
        }
        launchRemainingChunks()
    }

    func pause() {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        paused = true
        let active = Array(chunks.values)
        chunks.removeAll()
        lock.unlock()
        active.forEach { $0.cancel() }
    }

    func resume() {
        lock.lock()
        if finished || !paused {
            lock.unlock()
            return
        }
        paused = false
        lock.unlock()
        launchRemainingChunks()
    }

    func cancelAndCleanup() {
        lock.lock()
        finished = true
        let active = Array(chunks.values)
        chunks.removeAll()
        lock.unlock()
        active.forEach { $0.cancel() }
        try? FileManager.default.removeItem(at: directory)
    }

    /// 只停任务、保留 .part 分片目录，供可重试失败后断点续传。
    func cancelKeepingArtifacts() {
        lock.lock()
        finished = true
        let active = Array(chunks.values)
        chunks.removeAll()
        lock.unlock()
        active.forEach { $0.cancel() }
    }

    private func launchRemainingChunks() {
        lock.lock()
        if finished || paused {
            lock.unlock()
            return
        }
        let rangesSnapshot = ranges
        lock.unlock()

        var sum: Int64 = 0
        var allDone = true
        for (idx, range) in rangesSnapshot.enumerated() {
            let part = directory.appendingPathComponent("chunk-\(idx).part")
            let existing = DownloadManager.fileSize(part)
            let expected = range.end >= 0 ? (range.end - range.start + 1) : -1
            if expected >= 0, existing >= expected {
                lock.lock()
                completedChunks.insert(idx)
                received[idx] = expected
                lock.unlock()
                sum += expected
                continue
            }
            allDone = false
            sum += existing
            launchChunk(index: idx, range: range, existingBytes: existing)
        }

        if allDone {
            lock.lock()
            if finished {
                lock.unlock()
                return
            }
            finished = true
            lock.unlock()
            mergeChunks()
            return
        }
        publishProgress(sum: sum, totalOverride: runtimeTotal)
    }

    private func launchChunk(index: Int, range: ChunkRange, existingBytes: Int64) {
        lock.lock()
        if finished || paused {
            lock.unlock()
            return
        }
        let validator = expectedValidator
        let requireValidator = ranges.count > 1
        lock.unlock()

        let part = directory.appendingPathComponent("chunk-\(index).part")
        let requestStart = range.start + existingBytes
        if range.end >= 0, requestStart > range.end {
            chunkFinished(index: index, result: .success(RangeChunkResult(url: part, validator: validator)))
            return
        }

        let downloader = RangeChunkDownloader(
            index: index,
            chunkStart: range.start,
            chunkEnd: range.end,
            knownTotal: total,
            requestStart: requestStart,
            destination: part,
            request: request,
            existingBytes: existingBytes,
            expectedValidator: validator,
            requiresValidator: requireValidator,
            onProgress: { [weak self] written, reportedTotal in
                self?.updateProgress(index: index, written: written, reportedTotal: reportedTotal)
            },
            onResponseValidator: { [weak self] validator in
                self?.handleResponseValidator(validator)
            },
            completion: { [weak self] result in
                self?.chunkFinished(index: index, result: result)
            }
        )
        lock.lock()
        if finished || paused {
            lock.unlock()
            downloader.cancel()
            return
        }
        chunks[index] = downloader
        lock.unlock()
        downloader.launch()
    }

    private func handleResponseValidator(_ validator: String) {
        var report: String?
        var mismatch = false
        lock.lock()
        if !finished, !paused {
            if let expected = expectedValidator {
                if expected != validator { mismatch = true }
            } else {
                expectedValidator = validator
                report = validator
            }
        }
        lock.unlock()
        if mismatch {
            failJob("下载期间文件版本发生变化（ETag / Last-Modified 不一致），请重新下载")
            return
        }
        if let report = report {
            onValidator(report)
        }
    }

    private func updateProgress(index: Int, written: Int64, reportedTotal: Int64) {
        var sum: Int64 = 0
        var displayTotal: Int64 = 0
        var shouldPublish = false
        lock.lock()
        guard !finished, !paused else {
            lock.unlock()
            return
        }
        received[index] = written
        if runtimeTotal == 0, reportedTotal > 0 {
            runtimeTotal = reportedTotal
        }
        sum = received.values.reduce(0, +)
        displayTotal = runtimeTotal > 0 ? runtimeTotal : reportedTotal
        let now = Date().timeIntervalSinceReferenceDate
        shouldPublish = now - lastPublish >= 0.15 || (displayTotal > 0 && sum >= displayTotal)
        if shouldPublish { lastPublish = now }
        lock.unlock()
        if shouldPublish {
            publishProgress(sum: sum, totalOverride: displayTotal)
        }
    }

    private func publishProgress(sum: Int64, totalOverride: Int64) {
        let totalForDisplay = totalOverride > 0 ? totalOverride : (total > 0 ? total : sum)
        let clamped = totalForDisplay > 0 ? min(max(sum, 0), totalForDisplay) : max(sum, 0)
        onProgress(clamped, totalForDisplay)
    }

    private func chunkFinished(index: Int, result: Result<RangeChunkResult, Error>) {
        switch result {
        case .success(let chunk):
            var validatorToReport: String?
            var allDone = false
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            if let exp = expectedValidator {
                guard let newValue = chunk.validator else {
                    lock.unlock()
                    failJob("下载完成时缺少 ETag / Last-Modified，无法确认文件版本")
                    return
                }
                if exp != newValue {
                    lock.unlock()
                    failJob("下载期间文件版本发生变化（ETag / Last-Modified 不一致），请重新下载")
                    return
                }
            } else if let newValue = chunk.validator {
                expectedValidator = newValue
                validatorToReport = newValue
            }
            chunks[index] = nil
            completedChunks.insert(index)
            if let range = ranges[safe: index], range.end >= 0 {
                received[index] = range.end - range.start + 1
            }
            allDone = completedChunks.count >= ranges.count
            if allDone { finished = true }
            lock.unlock()
            if let validatorToReport = validatorToReport {
                onValidator(validatorToReport)
            }
            if allDone {
                mergeChunks()
            }

        case .failure(let error):
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            var permanent = false
            var retryAfter: TimeInterval?
            if let ce = error as? RangeChunkDownloader.ChunkError {
                switch ce {
                case .badStatus(let code, let after):
                    permanent = !(code == 408 || code == 429 || code >= 500)
                    retryAfter = after
                case .unsupportedRange, .badContentRange, .missingValidator, .validatorChanged:
                    permanent = true
                case .wrongLength, .emptyFile:
                    permanent = false
                }
            } else if ns.domain == NSURLErrorDomain {
                // 断网/超时/连接中断可重试；坏 URL、不支持协议等永久错误不重试。
                let retryableCodes: Set<Int> = [
                    NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
                    NSURLErrorNetworkConnectionLost, NSURLErrorDNSLookupFailed,
                    NSURLErrorNotConnectedToInternet, NSURLErrorInternationalRoamingOff,
                    NSURLErrorCallIsActive, NSURLErrorDataNotAllowed,
                    NSURLErrorResourceUnavailable, NSURLErrorCannotLoadFromNetwork
                ]
                permanent = !retryableCodes.contains(ns.code)
            } else {
                permanent = true
            }
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            let tries = retries[index, default: 0]
            if !permanent, tries < 3 {
                retries[index] = tries + 1
                lock.unlock()
                // 退避 2/5/15 秒，服务器给了 Retry-After 就按它等（上限 120 秒防挂死）。
                let backoff: TimeInterval = [2, 5, 15][tries]
                let delay = min(max(backoff, retryAfter ?? 0), 120)
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.retryChunk(index: index)
                }
                return
            }
            lock.unlock()
            failJob(error.localizedDescription, retryable: !permanent, retryAfter: retryAfter)
        }
    }

    private func retryChunk(index: Int) {
        lock.lock()
        if finished || paused {
            lock.unlock()
            return
        }
        guard let range = ranges[safe: index] else {
            lock.unlock()
            return
        }
        lock.unlock()
        let part = directory.appendingPathComponent("chunk-\(index).part")
        let existing = DownloadManager.fileSize(part)
        launchChunk(index: index, range: range, existingBytes: existing)
    }

    private func failJob(_ message: String, retryable: Bool = false, retryAfter: TimeInterval? = nil) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let active = Array(chunks.values)
        chunks.removeAll()
        lock.unlock()
        active.forEach { $0.cancel() }
        onFailure(DownloadFailureInfo(message: message, retryable: retryable, retryAfter: retryAfter))
    }

    private func mergeChunks() {
        let fm = FileManager.default
        if ranges.count == 1 {
            let part = directory.appendingPathComponent("chunk-0.part")
            let size = DownloadManager.fileSize(part)
            let expected = total > 0 ? total : (runtimeTotal > 0 ? runtimeTotal : size)
            guard size > 0 else {
                onFailure(DownloadFailureInfo(message: "下载到的文件为空", retryable: false, retryAfter: nil))
                return
            }
            if expected > 0, size != expected {
                onFailure(DownloadFailureInfo(message: "下载大小不一致（\(size)/\(expected)）", retryable: false, retryAfter: nil))
                return
            }
            publishProgress(sum: size, totalOverride: max(expected, size))
            onComplete(part)
            return
        }

        let merged = fm.temporaryDirectory.appendingPathComponent("PackageHub-merged-\(UUID().uuidString).tmp")
        do {
            if fm.fileExists(atPath: merged.path) { try fm.removeItem(at: merged) }
            guard fm.createFile(atPath: merged.path, contents: nil) else {
                throw NSError(domain: "PackageHub", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法创建合并文件"])
            }
            let out = try FileHandle(forWritingTo: merged)
            defer { try? out.close() }
            for i in 0..<ranges.count {
                let part = directory.appendingPathComponent("chunk-\(i).part")
                let input = try FileHandle(forReadingFrom: part)
                defer { try? input.close() }
                while true {
                    guard let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty else { break }
                    try out.write(contentsOf: data)
                }
            }
            try out.synchronize()
            let actual = DownloadManager.fileSize(merged)
            guard actual == total else {
                try? fm.removeItem(at: merged)
                onFailure(DownloadFailureInfo(message: "分段合并后大小不一致（\(actual)/\(total)）", retryable: false, retryAfter: nil))
                return
            }
            try? fm.removeItem(at: directory)
            publishProgress(sum: total, totalOverride: total)
            onComplete(merged)
        } catch {
            try? fm.removeItem(at: merged)
            onFailure(DownloadFailureInfo(message: "分段合并失败：\(error.localizedDescription)", retryable: false, retryAfter: nil))
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
