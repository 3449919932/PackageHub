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

    private func enqueue(_ request: URLRequest, pending: PendingDownload) {
        states[pending.key] = DownloadState(phase: .downloading)
        verifyStates[pending.key] = nil
        let task = session.downloadTask(with: request)
        setPending(pending, for: task.taskIdentifier)
        task.resume()
        LogStore.shared.info("开始下载 \(pending.fileName) [\(pending.key)]")
    }

    func deleteLocal(key: String) {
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
        let fm = FileManager.default
        do {
            let saved = try saveDownloadedFile(from: location, intendedRelativePath: pending.relativePath, fileName: pending.fileName)

            if let expected = pending.expectedSize, expected > 0 {
                let attrs = try? fm.attributesOfItem(atPath: saved.url.path)
                let actual = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                if actual != expected {
                    LogStore.shared.error("文件大小不一致 \(pending.fileName)：期望 \(expected)，实际 \(actual)")
                }
            }

            setPending(nil, for: downloadTask.taskIdentifier)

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
            setPending(nil, for: downloadTask.taskIdentifier)
            DispatchQueue.main.async {
                self.states[pending.key] = DownloadState(phase: .failed("保存文件失败: \(error.localizedDescription)"))
            }
            LogStore.shared.error("保存下载文件失败: \(DownloadManager.describe(error))")
            LogStore.shared.error("Documents=(\(CacheStore.shared.documents.path)) 诊断: \(DownloadManager.diagnostics())")
        }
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
        LogStore.shared.error("下载失败 \(pending.fileName): \(error.localizedDescription)")
        DispatchQueue.main.async {
            self.states[pending.key] = DownloadState(phase: .failed(error.localizedDescription))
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