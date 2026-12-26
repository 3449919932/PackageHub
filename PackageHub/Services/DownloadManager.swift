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
    case completed
    case failed(String)
}

struct DownloadState: Equatable {
    var phase: DownloadPhase = .queued
    var progress: Double = 0
    var receivedBytes: Int64 = 0
    var totalBytes: Int64 = 0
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

final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published var states: [String: DownloadState] = [:]
    @Published var verifyStates: [String: VerifyState] = [:]
    @Published var index: [String: String] = [:]
    @Published var completion: DownloadCompletion?

    private var session: URLSession!
    private var pendingByTask: [String: PendingDownload] = [:]
    private var rangeJobs: [String: RangeDownloadJob] = [:]
    private var fallbackRequests: [String: URLRequest] = [:]
    private var lastProgressPublish: [String: TimeInterval] = [:]
    private let lock = NSLock()
    private let indexFile: URL
    private let pendingFile: URL

    private override init() {
        let dir = CacheStore.shared.appSupport
        indexFile = dir.appendingPathComponent("download_index.json")
        pendingFile = dir.appendingPathComponent("download_pending.json")
        super.init()

        if let data = try? Data(contentsOf: indexFile),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            index = dict
        }
        if let data = try? Data(contentsOf: pendingFile),
           let dict = try? JSONDecoder().decode([String: PendingDownload].self, from: data),
           !dict.isEmpty {
            // 前台会话在上次进程退出后不会续传，标记为中断
            for p in dict.values {
                states[p.key] = DownloadState(phase: .failed("上次下载已中断，请重试"))
            }
            pendingByTask = [:]
            if let empty = try? JSONEncoder().encode(pendingByTask) {
                try? empty.write(to: pendingFile, options: .atomic)
            }
        }

        // 用前台会话而不是 background(withIdentifier:)：
        // 后台会话把临时文件放在 /var/mobile/Library/Caches/com.apple.nsurlsessiond/...
        // 在本机沙盒下 App 读不到该文件（EPERM），改用 default 会话后临时文件位于 App 自己的 tmp，可正常保存。
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = true
        config.timeoutIntervalForRequest = 60 * 30
        config.timeoutIntervalForResource = 60 * 60 * 12
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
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

        // 最后兜底：读入内存直接写 Documents 根目录
        do {
            let data = try Data(contentsOf: location)
            let dest = docs.appendingPathComponent(safeName)
            try data.write(to: dest, options: .atomic)
            LogStore.shared.error("已用内存兜底写入: \(safeName)")
            return SavedFile(relativePath: safeName, url: dest)
        } catch {
            LogStore.shared.error("内存兜底写入失败: \(DownloadManager.describe(error))")
            throw lastError ?? error
        }
    }

    // MARK: - Query

    func localURL(for key: String) -> URL? {
        guard let rel = index[key] else { return nil }
        let url = CacheStore.shared.documents.appendingPathComponent(rel)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - Persistence

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(index) {
            try? data.write(to: indexFile, options: .atomic)
        }
    }

    private func pending(for taskIdentifier: Int) -> PendingDownload? {
        lock.lock(); defer { lock.unlock() }
        return pendingByTask["\(taskIdentifier)"]
    }

    private func setPending(_ value: PendingDownload?, for taskIdentifier: Int) {
        lock.lock()
        pendingByTask["\(taskIdentifier)"] = value
        if let data = try? JSONEncoder().encode(pendingByTask) {
            try? data.write(to: pendingFile, options: .atomic)
        }
        lock.unlock()
    }

    // MARK: - Start downloads

    private func setFallbackRequest(_ request: URLRequest?, for key: String) {
        lock.lock()
        fallbackRequests[key] = request
        lock.unlock()
    }

    private func takeFallbackRequest(for key: String) -> URLRequest? {
        lock.lock()
        let request = fallbackRequests.removeValue(forKey: key)
        lock.unlock()
        return request
    }

    private func clearFallbackRequest(for key: String) {
        setFallbackRequest(nil, for: key)
    }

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

    @discardableResult
    func startReleaseAsset(asset: ReleaseAsset, repo: Repo, release: Release, token: String) -> String? {
        let key = "asset-\(asset.id)"
        if let st = states[key], st.phase == .downloading { return key }
        guard let url = URL(string: "https://api.github.com/repos/\(repo.fullName)/releases/assets/\(asset.id)") else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 60 * 60 * 12
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        req.setValue(AppConfig.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("PackageHub", forHTTPHeaderField: "User-Agent")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        // 公开仓库附件优先走 gh-proxy 类前缀，第三方代理不携带 Token；失败自动回退官方 API 直连。
        setFallbackRequest(nil, for: key)
        var usingProxy = false
        if !repo.isPrivate,
           let browserURL = asset.browserDownloadUrl, !browserURL.isEmpty,
           let proxyReq = makeProxyRequest(originalURLString: browserURL) {
            setFallbackRequest(req, for: key)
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
        // 大文件优先走 4 连接 Range 分段下载；国内直连 GitHub CDN 单连接常被限速。
        if let job = RangeDownloadJob(
            key: key,
            request: req,
            total: asset.size,
            onProgress: { [weak self] received, total in
                guard let self = self else { return }
                let progress = total > 0 ? min(max(Double(received) / Double(total), 0), 1) : 0
                DispatchQueue.main.async {
                    self.states[key] = DownloadState(
                        phase: .downloading,
                        progress: progress,
                        receivedBytes: received,
                        totalBytes: total
                    )
                }
            },
            onComplete: { [weak self] tempURL in
                self?.finishRangeDownload(pending: pending, location: tempURL)
            },
            onFallback: { [weak self] reason in
                guard let self = self else { return }
                LogStore.shared.info("分段下载回退单连接: \(reason)")
                DispatchQueue.main.async {
                    self.removeRangeJob(for: key)
                    self.enqueue(req, pending: pending)
                }
            },
            onError: { [weak self] message in
                guard let self = self else { return }
                DispatchQueue.main.async {
                    self.handleDownloadFailure(key: key, message: message, pending: pending)
                }
            }
        ) {
            states[key] = DownloadState(phase: .downloading)
            verifyStates[key] = nil
            lock.lock()
            rangeJobs[key] = job
            lock.unlock()
            job.start()
            LogStore.shared.info("开始分段下载 \(pending.fileName) [\(key)]\(usingProxy ? " · 走加速前缀" : "")")
            return key
        }
        if usingProxy { LogStore.shared.info("使用加速前缀下载 \(pending.fileName) [\(key)]") }
        enqueue(req, pending: pending)
        return key
    }

    @discardableResult
    func startRepoArchive(repo: Repo, token: String) -> String? {
        let key = "repo-source-\(repo.id)"
        if let st = states[key], st.phase == .downloading { return key }
        let branch = (repo.defaultBranch?.isEmpty == false ? repo.defaultBranch! : "main")
        let encoded = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? branch
        guard let url = URL(string: "https://api.github.com/repos/\(repo.fullName)/zipball/\(encoded)") else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 60 * 60 * 12
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue(AppConfig.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("PackageHub", forHTTPHeaderField: "User-Agent")

        setFallbackRequest(nil, for: key)
        var usingProxy = false
        if !repo.isPrivate {
            let archiveURL = "https://github.com/\(repo.fullName)/archive/refs/heads/\(encoded).zip"
            if let proxyReq = makeProxyRequest(originalURLString: archiveURL) {
                setFallbackRequest(req, for: key)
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
        if usingProxy { LogStore.shared.info("源码 ZIP 使用加速前缀: \(key)") }
        enqueue(req, pending: pending)
        return key
    }

    @discardableResult
    func startSourcePackage(_ pkg: SourcePackage, source: RepoSource) -> String? {
        let base = SourceService.normalizedBase(source.baseUrl)
        let encoded = pkg.filename.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? pkg.filename
        guard let url = URL(string: base + "/" + encoded) else { return nil }
        let key = "source-\(source.id.uuidString)-\(pkg.filename)"
        if let st = states[key], st.phase == .downloading { return key }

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
        enqueue(req, pending: pending)
        return key
    }

    private func removeRangeJob(for key: String) {
        lock.lock()
        rangeJobs[key] = nil
        lock.unlock()
    }

    private func finishRangeDownload(pending: PendingDownload, location: URL) {
        removeRangeJob(for: pending.key)
        completeDownload(pending: pending, location: location, taskIdentifier: nil)
        try? FileManager.default.removeItem(at: location)
    }

    /// 必须主线程调用：优先用保存的官方直连请求重试一次，否则显示失败。
    private func handleDownloadFailure(key: String, message: String, pending: PendingDownload) {
        removeRangeJob(for: key)
        if let fallback = takeFallbackRequest(for: key) {
            LogStore.shared.info("加速下载失败，自动回退直连 \(pending.fileName): \(message)")
            enqueue(fallback, pending: pending)
            return
        }
        lastProgressPublish[key] = nil
        states[key] = DownloadState(phase: .failed(message))
        LogStore.shared.error("下载失败 \(pending.fileName): \(message)")
    }

    private func completeDownload(pending: PendingDownload, location: URL, taskIdentifier: Int?) {
        let fm = FileManager.default
        if let expected = pending.expectedSize, expected > 0,
           let attrs = try? fm.attributesOfItem(atPath: location.path),
           let actual = (attrs[.size] as? NSNumber)?.int64Value,
           actual != expected {
            if let tid = taskIdentifier { setPending(nil, for: tid) }
            LogStore.shared.error("文件大小不一致 \(pending.fileName)：期望 \(expected)，实际 \(actual)")
            DispatchQueue.main.async {
                self.handleDownloadFailure(
                    key: pending.key,
                    message: "下载文件大小不一致（\(actual)/\(expected)）",
                    pending: pending
                )
            }
            return
        }
        clearFallbackRequest(for: pending.key)
        do {
            let saved = try saveDownloadedFile(from: location, intendedRelativePath: pending.relativePath, fileName: pending.fileName)

            if let tid = taskIdentifier { setPending(nil, for: tid) }
            lastProgressPublish[pending.key] = nil

            DispatchQueue.main.async {
                self.index[pending.key] = saved.relativePath
                self.saveIndex()
                self.states[pending.key] = DownloadState(
                    phase: .completed,
                    progress: 1,
                    receivedBytes: pending.expectedSize ?? 0,
                    totalBytes: pending.expectedSize ?? 0
                )
                self.completion = DownloadCompletion(
                    key: pending.key,
                    localURL: saved.url,
                    kind: pending.kind,
                    trollStoreURL: pending.trollStoreURL.flatMap { URL(string: $0) },
                    expectedSHA256: pending.expectedSHA256
                )
            }
            LogStore.shared.info("下载完成: \(pending.fileName) -> \(saved.relativePath)")
        } catch {
            if let tid = taskIdentifier { setPending(nil, for: tid) }
            lastProgressPublish[pending.key] = nil
            DispatchQueue.main.async {
                self.states[pending.key] = DownloadState(phase: .failed("保存文件失败: \(error.localizedDescription)"))
            }
            LogStore.shared.error("保存下载文件失败: \(DownloadManager.describe(error))")
            LogStore.shared.error("Documents=(\(CacheStore.shared.documents.path)) 诊断: \(DownloadManager.diagnostics())")
        }
    }

    private func enqueue(_ request: URLRequest, pending: PendingDownload) {
        states[pending.key] = DownloadState(phase: .downloading)
        verifyStates[pending.key] = nil
        let task = session.downloadTask(with: request)
        setPending(pending, for: task.taskIdentifier)
        task.resume()
        LogStore.shared.info("开始下载 \(pending.fileName) [\(pending.key)]")
    }

    func deleteLocal(key: String) {
        clearFallbackRequest(for: key)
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
        index = [:]
        states = [:]
        verifyStates = [:]
        lock.lock()
        fallbackRequests.removeAll()
        lock.unlock()
        saveIndex()
    }

    // MARK: - Verify

    func verify(key: String, expected: String?) {
        guard let url = localURL(for: key) else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let actual = try HashChecker.sha256Hex(of: url)
                let result: VerifyState
                if let exp = expected?.lowercased(), !exp.isEmpty {
                    result = (exp == actual) ? .verified(actual) : .mismatch(expected: exp, actual: actual)
                } else {
                    result = .hashed(actual)
                }
                DispatchQueue.main.async { self?.verifyStates[key] = result }
                LogStore.shared.info("SHA256 校验完成: \(key)")
            } catch {
                DispatchQueue.main.async { self?.verifyStates[key] = .failed(error.localizedDescription) }
            }
        }
    }
}

// MARK: - URLSessionDownloadDelegate

extension DownloadManager: URLSessionDownloadDelegate {

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let pending = pending(for: downloadTask.taskIdentifier) else { return }
        let now = Date().timeIntervalSinceReferenceDate
        let isFinalChunk = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
        if !isFinalChunk, now - (lastProgressPublish[pending.key] ?? 0) < 0.15 { return }
        lastProgressPublish[pending.key] = now
        let progress: Double = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        let st = DownloadState(
            phase: .downloading,
            progress: min(max(progress, 0), 1),
            receivedBytes: totalBytesWritten,
            totalBytes: totalBytesExpectedToWrite
        )
        DispatchQueue.main.async { self.states[pending.key] = st }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let pending = pending(for: downloadTask.taskIdentifier) else {
            LogStore.shared.error("下载完成但找不到 pending 记录: task \(downloadTask.taskIdentifier)")
            return
        }
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            setPending(nil, for: downloadTask.taskIdentifier)
            let message = "下载失败：HTTP \(http.statusCode)"
            LogStore.shared.error("\(pending.fileName) \(message)")
            DispatchQueue.main.async {
                self.handleDownloadFailure(key: pending.key, message: message, pending: pending)
            }
            return
        }
        completeDownload(pending: pending, location: location, taskIdentifier: downloadTask.taskIdentifier)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error else { return }
        guard let pending = pending(for: task.taskIdentifier) else { return }
        setPending(nil, for: task.taskIdentifier)
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            DispatchQueue.main.async { self.states[pending.key] = nil }
            return
        }
        let message = error.localizedDescription
        DispatchQueue.main.async {
            self.handleDownloadFailure(key: pending.key, message: message, pending: pending)
        }
    }

    /// 私有仓资产下载会 302 到 objects.githubusercontent.com 的预签名地址；
    /// 跨域重定向时必须去掉 Authorization，否则预签名 URL 会因双认证返回 400，也会泄漏令牌。
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var req = request
        if let host = req.url?.host, host != "api.github.com" {
            req.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(req)
    }
}
// MARK: - 多连接 Range 下载（缓解直连 GitHub CDN 单连接限速）

private final class RangeChunkDownloader: NSObject, URLSessionDownloadDelegate {
    enum ChunkError: LocalizedError {
        case unsupportedRange
        case badStatus(Int)
        case wrongLength(expected: Int64, actual: Int64)

        var errorDescription: String? {
            switch self {
            case .unsupportedRange: return "服务器不支持分段下载"
            case .badStatus(let code): return "分段下载返回 HTTP \(code)"
            case .wrongLength(let expected, let actual): return "分段大小不一致（\(actual)/\(expected)）"
            }
        }
    }

    let index: Int
    let start: Int64
    let end: Int64
    var expectedLength: Int64 { end - start + 1 }

    private var request: URLRequest
    private let destination: URL
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private let onProgress: (Int64, Int64) -> Void
    private let completion: (Result<URL, Error>) -> Void
    private var finished = false

    init(index: Int,
         start: Int64,
         end: Int64,
         request: URLRequest,
         destination: URL,
         onProgress: @escaping (Int64, Int64) -> Void,
         completion: @escaping (Result<URL, Error>) -> Void) {
        self.index = index
        self.start = start
        self.end = end
        self.request = request
        self.destination = destination
        self.onProgress = onProgress
        self.completion = completion
    }

    func launch() {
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
        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let t = s.downloadTask(with: req)
        task = t
        t.resume()
    }

    func cancel() {
        finished = true
        task?.cancel()
        session?.invalidateAndCancel()
        session = nil
    }

    private func fail(_ error: Error) {
        guard !finished else { return }
        finished = true
        task?.cancel()
        session?.invalidateAndCancel()
        session = nil
        completion(.failure(error))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var req = request
        if let host = req.url?.host, host != "api.github.com" {
            req.setValue(nil, forHTTPHeaderField: "Authorization")
            req.setValue(nil, forHTTPHeaderField: "Accept")
        }
        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        completionHandler(req)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard !finished else { return }
        if let http = downloadTask.response as? HTTPURLResponse {
            if http.statusCode == 200 {
                fail(ChunkError.unsupportedRange)
                return
            }
            if http.statusCode != 206 {
                fail(ChunkError.badStatus(http.statusCode))
                return
            }
        }
        onProgress(min(totalBytesWritten, expectedLength), expectedLength)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard !finished else { return }
        guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 206 else {
            let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? -1
            fail(code == 200 ? ChunkError.unsupportedRange : ChunkError.badStatus(code))
            return
        }
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: location, to: destination)
            let attrs = try fm.attributesOfItem(atPath: destination.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            guard size == expectedLength else {
                fail(ChunkError.wrongLength(expected: expectedLength, actual: size))
                return
            }
            finished = true
            session.finishTasksAndInvalidate()
            completion(.success(destination))
        } catch {
            fail(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished else { return }
        if let error = error {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            fail(error)
        } else {
            let code = (task.response as? HTTPURLResponse)?.statusCode ?? -1
            fail(ChunkError.badStatus(code))
        }
    }
}

private final class RangeDownloadJob {
    let key: String
    private let request: URLRequest
    private let total: Int64
    private let chunkCount: Int
    private let chunkSize: Int64
    private let directory: URL
    private let onProgress: (Int64, Int64) -> Void
    private let onComplete: (URL) -> Void
    private let onFallback: (String) -> Void
    private let onError: (String) -> Void

    private let lock = NSLock()
    private var chunks: [Int: RangeChunkDownloader] = [:]
    private var received: [Int: Int64] = [:]
    private var retries: [Int: Int] = [:]
    private var ranges: [(start: Int64, end: Int64)] = []
    private var completed = 0
    private var finished = false
    private var lastPublish: TimeInterval = 0

    init?(key: String,
          request: URLRequest,
          total: Int64,
          onProgress: @escaping (Int64, Int64) -> Void,
          onComplete: @escaping (URL) -> Void,
          onFallback: @escaping (String) -> Void,
          onError: @escaping (String) -> Void) {
        guard total > 0, total >= 1_500_000 else { return nil }
        self.key = key
        self.request = request
        self.total = total
        self.onProgress = onProgress
        self.onComplete = onComplete
        self.onFallback = onFallback
        self.onError = onError
        let count = 4
        self.chunkCount = count
        self.chunkSize = (total + Int64(count) - 1) / Int64(count)
        self.directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PackageHub-range-\(UUID().uuidString)", isDirectory: true)
    }

    func start() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            onError("无法创建分段下载目录：\(error.localizedDescription)")
            return
        }
        for i in 0..<chunkCount {
            let start = Int64(i) * chunkSize
            if start >= total { break }
            let end = min(total - 1, start + chunkSize - 1)
            ranges.append((start, end))
            launchChunk(index: i, start: start, end: end)
        }
        if ranges.isEmpty {
            onError("分段下载初始化失败")
        }
    }

    private func launchChunk(index: Int, start: Int64, end: Int64) {
        lock.lock()
        if finished { lock.unlock(); return }
        lock.unlock()
        let url = directory.appendingPathComponent("chunk-\(index).part")
        let downloader = RangeChunkDownloader(
            index: index,
            start: start,
            end: end,
            request: request,
            destination: url,
            onProgress: { [weak self] written, _ in
                self?.updateProgress(index: index, written: written)
            },
            completion: { [weak self] result in
                self?.chunkFinished(index: index, result: result)
            }
        )
        lock.lock()
        chunks[index] = downloader
        lock.unlock()
        downloader.launch()
    }

    private func updateProgress(index: Int, written: Int64) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        received[index] = written
        let sum = received.values.reduce(0, +)
        let now = Date().timeIntervalSinceReferenceDate
        let shouldPublish = now - lastPublish >= 0.15 || sum >= total
        if shouldPublish { lastPublish = now }
        lock.unlock()
        if shouldPublish {
            onProgress(min(sum, total), total)
        }
    }

    private func chunkFinished(index: Int, result: Result<URL, Error>) {
        switch result {
        case .success:
            lock.lock()
            guard !finished else { lock.unlock(); return }
            completed += 1
            let allDone = completed >= ranges.count
            if allDone { finished = true }
            lock.unlock()
            if allDone { mergeChunks() }

        case .failure(let error):
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            var permanent = false
            if let ce = error as? RangeChunkDownloader.ChunkError {
                switch ce {
                case .unsupportedRange, .badStatus:
                    permanent = true
                case .wrongLength:
                    permanent = false
                }
            }
            lock.lock()
            guard !finished else { lock.unlock(); return }
            let tries = retries[index, default: 0]
            if !permanent && tries < 1, let range = ranges[safe: index] {
                retries[index] = tries + 1
                received[index] = 0
                lock.unlock()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.launchChunk(index: index, start: range.start, end: range.end)
                }
                return
            }
            finished = true
            let active = Array(chunks.values)
            chunks.removeAll()
            lock.unlock()
            active.forEach { $0.cancel() }
            cleanup()
            onFallback("\(error.localizedDescription)，已回退单连接下载")
        }
    }

    private func mergeChunks() {
        let fm = FileManager.default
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
            let attrs = try fm.attributesOfItem(atPath: merged.path)
            let actual = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            guard actual == total else {
                try? fm.removeItem(at: merged)
                onError("分段合并后大小不一致（\(actual)/\(total)）")
                return
            }
            cleanup()
            onProgress(total, total)
            onComplete(merged)
        } catch {
            try? fm.removeItem(at: merged)
            onError("分段合并失败：\(error.localizedDescription)")
        }
    }

    private func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
