import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum SourceService {
    static func normalizedBase(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// 读取源索引。
    /// - 对 GitHub 仓库源：优先用 Contents API 读取仓库里的最新 Packages，绕开 GitHub Pages 最长 10 分钟的 CDN 缓存。
    /// - 其他源 / API 不可用时：用无缓存 URLSession + no-cache 请求头直连，避免拿到本地旧缓存。
    static func fetchPackages(
        baseUrl: String,
        token: String? = nil,
        repoRef: (owner: String, repo: String)? = nil
    ) async throws -> [SourcePackage] {
        let base = normalizedBase(baseUrl)
        guard let plainURL = URL(string: base + "/Packages") else { throw SourceError.badURL }

        if let token = token, !token.isEmpty, let ref = repoRef {
            if let fresh = try? await GitHubAPI(token: token).getFileText(owner: ref.owner, repo: ref.repo, path: "Packages") {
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
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: plainURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = "GET"
        req.setValue("no-cache, no-store, max-age=0", forHTTPHeaderField: "Cache-Control")
        req.setValue("no-cache", forHTTPHeaderField: "Pragma")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw SourceError.parseFailed }

        if http.statusCode == 200, let text = String(data: data, encoding: .utf8) {
            return SourceParser.parse(text)
        }

        if http.statusCode == 404 {
            guard let gzURL = URL(string: base + "/Packages.gz") else { throw SourceError.badURL }
            var gzReq = URLRequest(url: gzURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            gzReq.httpMethod = "GET"
            gzReq.setValue("no-cache, no-store, max-age=0", forHTTPHeaderField: "Cache-Control")
            gzReq.setValue("no-cache", forHTTPHeaderField: "Pragma")
            let (gzData, gzResponse) = try await session.data(for: gzReq)
            guard let gzHttp = gzResponse as? HTTPURLResponse else { throw SourceError.parseFailed }
            guard gzHttp.statusCode == 200 else { throw SourceError.notFound }
            guard let unzipped = gunzip(gzData) else { throw SourceError.parseFailed }
            guard let text = String(data: unzipped, encoding: .utf8) else { throw SourceError.parseFailed }
            return SourceParser.parse(text)
        }

        throw SourceError.http(http.statusCode)
    }
}