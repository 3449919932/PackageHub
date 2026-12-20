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
           let dict = try? JSONDecoder().decode([String: PendingDownload].self, from: data) {
            pendingByTask = dict
            for p in dict.values {
                states[p.key] = DownloadState(phase: .downloading)
            }
        }

        let config = URLSessionConfiguration.background(withIdentifier: "com.packagehub.app.downloads")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.allowsCellularAccess = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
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
        let safeName = CacheStore.sanitizeFilename(asset.name)
        let relativePath = "Downloads/\(safeRepo)/\(safeTag)/\(safeName)"

        let pending = PendingDownload(
            key: key,
            relativePath: relativePath,
            fileName: asset.name,
            kind: DownloadKind(type),
            trollStoreURL: trollURL,
            expectedSHA256: asset.expectedSHA256,
            expectedSize: asset.size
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
        let dest = CacheStore.shared.documents.appendingPathComponent(pending.relativePath)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: location, to: dest)

            if let expected = pending.expectedSize, expected > 0 {
                let attrs = try? fm.attributesOfItem(atPath: dest.path)
                let actual = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                if actual != expected {
                    LogStore.shared.error("文件大小不一致 \(pending.fileName)：期望 \(expected)，实际 \(actual)")
                }
            }

            setPending(nil, for: downloadTask.taskIdentifier)

            DispatchQueue.main.async {
                self.index[pending.key] = pending.relativePath
                self.saveIndex()
                self.states[pending.key] = DownloadState(
                    phase: .completed,
                    progress: 1,
                    receivedBytes: pending.expectedSize ?? 0,
                    totalBytes: pending.expectedSize ?? 0
                )
                self.completion = DownloadCompletion(
                    key: pending.key,
                    localURL: dest,
                    kind: pending.kind,
                    trollStoreURL: pending.trollStoreURL.flatMap { URL(string: $0) },
                    expectedSHA256: pending.expectedSHA256
                )
            }
            LogStore.shared.info("下载完成: \(pending.fileName)")
        } catch {
            setPending(nil, for: downloadTask.taskIdentifier)
            DispatchQueue.main.async {
                self.states[pending.key] = DownloadState(phase: .failed("保存文件失败: \(error.localizedDescription)"))
            }
            LogStore.shared.error("保存下载文件失败: \(error.localizedDescription)")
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
