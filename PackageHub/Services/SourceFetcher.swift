import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum SourceService {
    /// 单个源索引（Packages / Packages.gz）的下载大小上限：4 MB 原始数据，16 MB 解压后文本。
    static let maxIndexBytes = 4 * 1024 * 1024
    static let maxIndexTextBytes = 16 * 1024 * 1024

    static func normalizedBase(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// 只接受 HTTPS、无账号信息、无 query/fragment 的源地址；用于添加源、同步源、备份导入的统一校验。
    static func validatedSecureBase(_ url: String) -> String? {
        let base = normalizedBase(url)
        guard !base.isEmpty, base.count <= 300,
              !base.contains("?"), !base.contains("#"),
              let parsed = URL(string: base),
              let comps = URLComponents(url: parsed, resolvingAgainstBaseURL: false),
              let scheme = comps.scheme?.lowercased(), scheme == "https",
              let host = comps.host, !host.isEmpty,
              comps.user == nil, comps.password == nil,
              comps.query == nil, comps.fragment == nil else { return nil }
        return base
    }

    /// 读取源索引。
    /// - 仅允许 HTTPS 源；明文 HTTP 直接拒绝。
    /// - 对 GitHub 仓库源：优先用 Contents API 读取仓库里的最新 Packages，绕开 GitHub Pages 最长 10 分钟的 CDN 缓存。
    /// - 其他源 / API 不可用时：用无缓存 URLSession + no-cache 请求头直连，并限制响应/解压大小。
    static func fetchPackages(
        baseUrl: String,
        token: String? = nil,
        repoRef: (owner: String, repo: String)? = nil
    ) async throws -> [SourcePackage] {
        let base = normalizedBase(baseUrl)
        guard let secureBase = validatedSecureBase(base) else { throw SourceError.insecure }
        guard let plainURL = URL(string: secureBase + "/Packages") else { throw SourceError.badURL }

        if let token = token, !token.isEmpty, let ref = repoRef {
            if let fresh = try? await GitHubAPI(token: token).getFileText(owner: ref.owner, repo: ref.repo, path: "Packages") {
                guard fresh.text.utf8.count <= maxIndexTextBytes else { throw SourceError.tooLarge }
                return SourceParser.parse(fresh.text)
            }
        }

        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        config.httpAdditionalHeaders = [
            "Cache-Control": "no-cache, no-store, max-age=0",
            "Pragma": "no-cache"
        ]

        func makeRequest(_ url: URL) -> URLRequest {
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.httpMethod = "GET"
            req.setValue("no-cache, no-store, max-age=0", forHTTPHeaderField: "Cache-Control")
            req.setValue("no-cache", forHTTPHeaderField: "Pragma")
            return req
        }

        let (data, http) = try await BoundedHTTPLoader.fetch(
            request: makeRequest(plainURL),
            configuration: config,
            maxBytes: maxIndexBytes
        )

        if http.statusCode == 200, let text = String(data: data, encoding: .utf8) {
            return SourceParser.parse(text)
        }

        if http.statusCode == 404 {
            guard let gzURL = URL(string: secureBase + "/Packages.gz") else { throw SourceError.badURL }
            let (gzData, gzHttp) = try await BoundedHTTPLoader.fetch(
                request: makeRequest(gzURL),
                configuration: config,
                maxBytes: maxIndexBytes
            )
            guard gzHttp.statusCode == 200 else { throw SourceError.notFound }
            guard let unzipped = gunzip(gzData, maxOutputBytes: maxIndexTextBytes) else { throw SourceError.parseFailed }
            guard let text = String(data: unzipped, encoding: .utf8) else { throw SourceError.parseFailed }
            return SourceParser.parse(text)
        }

        throw SourceError.http(http.statusCode)
    }
}

/// 带字节上限的流式 HTTP 加载器：一边接收 Data 一边计数，超过上限立即取消任务，
/// 不依赖服务器是否提供 Content-Length，也不会把整个超大响应加载进内存。
private final class BoundedHTTPLoader: NSObject, URLSessionDataDelegate {
    private let maxBytes: Int
    private var data = Data()
    private var response: HTTPURLResponse?
    private var error: Error?
    private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    private var session: URLSession?

    static func fetch(
        request: URLRequest,
        configuration: URLSessionConfiguration,
        maxBytes: Int
    ) async throws -> (Data, HTTPURLResponse) {
        let loader = BoundedHTTPLoader(maxBytes: maxBytes)
        return try await loader.start(request: request, configuration: configuration)
    }

    private init(maxBytes: Int) {
        self.maxBytes = max(1, maxBytes)
        super.init()
    }

    private func start(
        request: URLRequest,
        configuration: URLSessionConfiguration
    ) async throws -> (Data, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Data, HTTPURLResponse), Error>) in
            self.continuation = cont
            let s = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            self.session = s
            let task = s.dataTask(with: request)
            task.resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            self.response = http
            if http.expectedContentLength > Int64(maxBytes) {
                self.error = SourceError.tooLarge
                dataTask.cancel()
                finish()
                completionHandler(.cancel)
                return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard error == nil else { return }
        if data.count > maxBytes - self.data.count {
            self.error = SourceError.tooLarge
            dataTask.cancel()
            finish()
            return
        }
        self.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error, self.error == nil {
            self.error = error
        }
        finish()
    }

    private func finish() {
        guard let cont = continuation else { return }
        continuation = nil
        session?.finishTasksAndInvalidate()
        session = nil
        if let error = error {
            cont.resume(throwing: error)
            return
        }
        guard let http = response else {
            cont.resume(throwing: SourceError.parseFailed)
            return
        }
        cont.resume(returning: (data, http))
    }
}
