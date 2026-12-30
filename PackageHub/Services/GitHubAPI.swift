import Foundation

enum APIError: LocalizedError {
    case unauthorized
    case rateLimited(reset: Date?)
    case http(status: Int, message: String)
    case invalidResponse
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "GitHub 登录已失效（401），请重新登录"
        case .rateLimited(let reset):
            if let reset = reset {
                return "已触发 GitHub 限流，重置于 \(Fmt.dateTime(reset))"
            }
            return "已触发 GitHub 限流，请稍后再试"
        case .http(let status, let message):
            return "HTTP \(status): \(message)"
        case .invalidResponse:
            return "无效的服务器响应"
        case .decoding(let m):
            return "解析失败: \(m)"
        }
    }
}

struct Page<T> {
    let items: [T]
    let nextPage: Int?
}

enum ConditionalResult<T> {
    case ok(T, etag: String?)
    case notModified
}

struct GitHubAPI {
    let token: String

    private func makeRequest(_ path: String, query: [URLQueryItem] = [], method: String = "GET", etag: String? = nil) -> URLRequest? {
        let url = AppConfig.apiBase.appendingPathComponent(path)
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if !query.isEmpty { comps.queryItems = query }
        guard let finalURL = comps.url else { return nil }
        return makeRequest(url: finalURL, method: method, etag: etag)
    }

    private func makeRequest(url: URL, method: String = "GET", etag: String? = nil) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        // 始终向 GitHub 取最新内容，避免 URLSession 用旧缓存导致索引/Release 延迟刷新
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue(AppConfig.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("PackageHub", forHTTPHeaderField: "User-Agent")
        if let etag = etag, !etag.isEmpty {
            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        return req
    }

    /// 仓库文件路径可能包含空格或中文，逐段编码后再拼成 Contents API 地址。
    private func contentRequest(owner: String, repo: String, path: String) -> URLRequest? {
        guard var comps = URLComponents(url: AppConfig.apiBase, resolvingAgainstBaseURL: false) else { return nil }
        let cleanPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let pathSegments = cleanPath.split(separator: "/").map { String($0) }
        let segments = ["repos", owner, repo, "contents"] + pathSegments
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        comps.percentEncodedPath = "/" + segments.map { segment in
            segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
        }.joined(separator: "/")
        guard let url = comps.url else { return nil }
        return makeRequest(url: url)
    }
    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        return try await validate(data, response: response)
    }

    /// 统一的响应状态校验，供普通 JSON 请求和流式 PUT 上传复用。
    private func validate(_ data: Data, response: URLResponse) async throws -> (Data, HTTPURLResponse) {
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        await RateLimitCenter.shared.update(from: http)

        switch http.statusCode {
        case 200...299, 304:
            return (data, http)
        case 401:
            throw APIError.unauthorized
        case 403, 429:
            if http.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" {
                let ts = TimeInterval(http.value(forHTTPHeaderField: "x-ratelimit-reset") ?? "")
                throw APIError.rateLimited(reset: ts.map { Date(timeIntervalSince1970: $0) })
            }
            throw APIError.http(status: http.statusCode, message: Self.message(from: data, fallback: "请求失败（可能被次级限流或没有权限）"))
        default:
            throw APIError.http(status: http.statusCode, message: Self.message(from: data, fallback: "HTTP \(http.statusCode)"))
        }
    }

    private static func message(from data: Data, fallback: String) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let msg = obj["message"] as? String, !msg.isEmpty {
            return msg
        }
        return fallback
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw APIError.decoding(String(describing: error))
        }
    }

    func currentUser() async throws -> GitHubUser {
        guard let req = makeRequest("user") else { throw APIError.invalidResponse }
        let (data, _) = try await perform(req)
        return try decode(GitHubUser.self, from: data)
    }

    func repos(page: Int, perPage: Int = 100) async throws -> Page<Repo> {
        let query = [
            URLQueryItem(name: "affiliation", value: "owner"),
            URLQueryItem(name: "visibility", value: "all"),
            URLQueryItem(name: "sort", value: "updated"),
            URLQueryItem(name: "per_page", value: "\(perPage)"),
            URLQueryItem(name: "page", value: "\(page)")
        ]
        guard let req = makeRequest("user/repos", query: query) else { throw APIError.invalidResponse }
        let (data, http) = try await perform(req)
        let items = try decode([Repo].self, from: data)
        return Page(items: items, nextPage: Self.nextPage(from: http.value(forHTTPHeaderField: "Link")))
    }

    func releases(owner: String, repo: String, etag: String?) async throws -> ConditionalResult<[Release]> {
        let perPage = 100
        let firstQuery = [
            URLQueryItem(name: "per_page", value: "\(perPage)"),
            URLQueryItem(name: "page", value: "1")
        ]
        guard let req = makeRequest("repos/\(owner)/\(repo)/releases", query: firstQuery, etag: etag) else {
            throw APIError.invalidResponse
        }
        let (data, http) = try await perform(req)
        if http.statusCode == 304 { return .notModified }
        var list = try decode([Release].self, from: data)
        var next = Self.nextPage(from: http.value(forHTTPHeaderField: "Link"))
        var pagesFetched = 1
        // 最多跟 20 页（2000 个 Release），防止异常 Link 导致无限请求。
        while let page = next, pagesFetched < 20 {
            let query = [
                URLQueryItem(name: "per_page", value: "\(perPage)"),
                URLQueryItem(name: "page", value: "\(page)")
            ]
            guard let pageReq = makeRequest("repos/\(owner)/\(repo)/releases", query: query) else {
                throw APIError.invalidResponse
            }
            let (pageData, pageHTTP) = try await perform(pageReq)
            if pageHTTP.statusCode == 304 { break }
            list.append(contentsOf: try decode([Release].self, from: pageData))
            next = Self.nextPage(from: pageHTTP.value(forHTTPHeaderField: "Link"))
            pagesFetched += 1
        }
        return .ok(list, etag: http.value(forHTTPHeaderField: "ETag"))
    }

    func deleteAsset(owner: String, repo: String, assetId: Int64) async throws {
        guard let req = makeRequest("repos/\(owner)/\(repo)/releases/assets/\(assetId)", method: "DELETE") else {
            throw APIError.invalidResponse
        }
        _ = try await perform(req)
    }

    // MARK: - Source repo file management

    struct FileInfo: Decodable {
        let sha: String
        let size: Int64?
    }

    /// 读取仓库某文件的信息；不存在（404）返回 nil。
    func fileInfo(owner: String, repo: String, path: String) async throws -> FileInfo? {
        guard let req = makeRequest("repos/\(owner)/\(repo)/contents/\(path)") else {
            throw APIError.invalidResponse
        }
        do {
            let (data, _) = try await perform(req)
            return try decode(FileInfo.self, from: data)
        } catch APIError.http(let status, _) where status == 404 {
            return nil
        }
    }

    /// 通过 Contents API 新建/覆盖文件（base64）。branch 不传时提交到默认分支。
    func putFile(owner: String, repo: String, path: String, data: Data, message: String, sha: String?) async throws {
        guard var req = makeRequest("repos/\(owner)/\(repo)/contents/\(path)", method: "PUT") else {
            throw APIError.invalidResponse
        }
        req.timeoutInterval = 300
        // base64 与 JSON 序列化放到后台任务，避免在主线程同步编码大块数据造成卡顿。
        let payload: Data = try await Task.detached(priority: .userInitiated) {
            var body: [String: Any] = [
                "message": message,
                "content": data.base64EncodedString()
            ]
            if let sha = sha, !sha.isEmpty { body["sha"] = sha }
            return try JSONSerialization.data(withJSONObject: body)
        }.value
        req.httpBody = payload
        _ = try await perform(req)
    }

    /// 从文件流式构造 base64 JSON 请求体并通过 upload(for:fromFile:) 发送，避免把大文件整体读入内存。
    func putFileFromURL(owner: String, repo: String, path: String, fileURL: URL, message: String, sha: String?) async throws {
        guard var req = makeRequest("repos/\(owner)/\(repo)/contents/\(path)", method: "PUT") else {
            throw APIError.invalidResponse
        }
        req.timeoutInterval = 600
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let bodyURL = try await Task.detached(priority: .userInitiated) {
            try Self.buildBase64JSONBody(fileURL: fileURL, message: message, sha: sha)
        }.value
        defer { try? FileManager.default.removeItem(at: bodyURL) }
        let bodySize = (try? FileManager.default.attributesOfItem(atPath: bodyURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        req.setValue("\(bodySize)", forHTTPHeaderField: "Content-Length")
        let (data, response) = try await URLSession.shared.upload(for: req, fromFile: bodyURL)
        _ = try await validate(data, response: response)
    }

    /// 用临时文件分块拼出 `{"message":"...","content":"<base64>","sha":"..."}`，内存占用为常数级。
    private static func buildBase64JSONBody(fileURL: URL, message: String, sha: String?) throws -> URL {
        let fm = FileManager.default
        let outURL = fm.temporaryDirectory.appendingPathComponent("PackageHub-put-\(UUID().uuidString).json")
        guard fm.createFile(atPath: outURL.path, contents: nil) else { throw APIError.invalidResponse }
        do {
            let out = try FileHandle(forWritingTo: outURL)
            defer { try? out.close() }
            let metaData = try JSONSerialization.data(withJSONObject: ["message": message], options: [])
            guard metaData.last == UInt8(ascii: "}") else { throw APIError.invalidResponse }
            var prefix = Data(metaData.dropLast())
            prefix.append(Data(",\"content\":\"".utf8))
            try out.write(contentsOf: prefix)

            let input = try FileHandle(forReadingFrom: fileURL)
            defer { try? input.close() }
            // 3 的倍数保证每个分块独立 base64 编码后拼接仍然是合法 base64。
            let chunkSize = 3 * 256 * 1024
            while true {
                let chunk = try input.read(upToCount: chunkSize) ?? Data()
                if chunk.isEmpty { break }
                let encoded = chunk.base64EncodedString()
                try out.write(contentsOf: Data(encoded.utf8))
            }

            var suffix = Data("\"".utf8)
            if let sha = sha, !sha.isEmpty {
                let shaData = try JSONSerialization.data(withJSONObject: ["sha": sha], options: [])
                guard shaData.first == UInt8(ascii: "{"), shaData.last == UInt8(ascii: "}") else {
                    throw APIError.invalidResponse
                }
                suffix.append(Data(",".utf8))
                suffix.append(Data(shaData.dropFirst().dropLast()))
            }
            suffix.append(Data("}".utf8))
            try out.write(contentsOf: suffix)
            return outURL
        } catch {
            try? fm.removeItem(at: outURL)
            throw error
        }
    }

    /// 通过 Contents API 删除文件，需要该文件当前的 blob sha。
    func deleteFile(owner: String, repo: String, path: String, message: String, sha: String) async throws {
        guard var req = makeRequest("repos/\(owner)/\(repo)/contents/\(path)", method: "DELETE") else {
            throw APIError.invalidResponse
        }
        req.timeoutInterval = 120
        let body: [String: Any] = ["message": message, "sha": sha]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        _ = try await perform(req)
    }

    /// 通过 Git Data API 在同一个 commit 里删除多个文件，只触发一次 Actions 索引重建。
    /// 返回新提交的 SHA；paths 为空返回 nil。
    func deleteFiles(owner: String, repo: String, paths: [String], message: String) async throws -> String? {
        let cleanPaths = paths.filter { !$0.isEmpty }
        guard !cleanPaths.isEmpty else { return nil }

        func jsonObject(_ data: Data) -> [String: Any]? {
            (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }

        // 1. 取默认分支
        guard let repoReq = makeRequest("repos/\(owner)/\(repo)") else { throw APIError.invalidResponse }
        let (repoData, _) = try await perform(repoReq)
        let branch = ((jsonObject(repoData)?["default_branch"] as? String)?.isEmpty == false)
            ? (jsonObject(repoData)?["default_branch"] as? String ?? "main")
            : "main"

        // 2. 取分支当前 commit
        guard let refReq = makeRequest("repos/\(owner)/\(repo)/git/ref/heads/\(branch)") else {
            throw APIError.invalidResponse
        }
        let (refData, _) = try await perform(refReq)
        guard let refObj = jsonObject(refData),
              let commitSha = (refObj["object"] as? [String: Any])?["sha"] as? String else {
            throw APIError.invalidResponse
        }

        // 3. 取该 commit 的 tree
        guard let commitReq = makeRequest("repos/\(owner)/\(repo)/git/commits/\(commitSha)") else {
            throw APIError.invalidResponse
        }
        let (commitData, _) = try await perform(commitReq)
        guard let commitObj = jsonObject(commitData),
              let treeSha = (commitObj["tree"] as? [String: Any])?["sha"] as? String else {
            throw APIError.invalidResponse
        }

        // 4. 用 base_tree 创建一棵把目标 path 置空的新 tree（GitHub 以 sha:null 表示删除）
        let entries: [[String: Any]] = cleanPaths.map {
            ["path": $0, "mode": "100644", "type": "blob", "sha": NSNull()]
        }
        let treePayload: [String: Any] = ["base_tree": treeSha, "tree": entries]
        guard var treeReq = makeRequest("repos/\(owner)/\(repo)/git/trees", method: "POST") else {
            throw APIError.invalidResponse
        }
        treeReq.httpBody = try JSONSerialization.data(withJSONObject: treePayload)
        let (treeData, _) = try await perform(treeReq)
        guard let newTreeSha = jsonObject(treeData)?["sha"] as? String else {
            throw APIError.invalidResponse
        }

        // 5. 创建新 commit
        let commitPayload: [String: Any] = [
            "message": message,
            "tree": newTreeSha,
            "parents": [commitSha]
        ]
        guard var createCommitReq = makeRequest("repos/\(owner)/\(repo)/git/commits", method: "POST") else {
            throw APIError.invalidResponse
        }
        createCommitReq.httpBody = try JSONSerialization.data(withJSONObject: commitPayload)
        let (newCommitData, _) = try await perform(createCommitReq)
        guard let newCommitSha = jsonObject(newCommitData)?["sha"] as? String else {
            throw APIError.invalidResponse
        }

        // 6. 快进更新分支引用；若期间有别的提交会返回非快进错误，让用户重试，避免覆盖别人改动
        let refPayload: [String: Any] = ["sha": newCommitSha, "force": false]
        guard var patchReq = makeRequest("repos/\(owner)/\(repo)/git/refs/heads/\(branch)", method: "PATCH") else {
            throw APIError.invalidResponse
        }
        patchReq.httpBody = try JSONSerialization.data(withJSONObject: refPayload)
        _ = try await perform(patchReq)
        return newCommitSha
    }

    // MARK: - Netdisk (Release assets as file storage)

    func releaseByTag(owner: String, repo: String, tag: String) async throws -> Release? {
        guard let req = makeRequest("repos/\(owner)/\(repo)/releases/tags/\(tag)") else {
            throw APIError.invalidResponse
        }
        do {
            let (data, _) = try await perform(req)
            return try decode(Release.self, from: data)
        } catch APIError.http(let status, _) where status == 404 {
            return nil
        }
    }

    func createRelease(owner: String, repo: String, tag: String, name: String, body: String, prerelease: Bool = false) async throws -> Release {
        guard var req = makeRequest("repos/\(owner)/\(repo)/releases", method: "POST") else {
            throw APIError.invalidResponse
        }
        let obj: [String: Any] = [
            "tag_name": tag,
            "name": name,
            "body": body,
            "draft": false,
            "prerelease": prerelease
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: obj)
        let (data, _) = try await perform(req)
        return try decode(Release.self, from: data)
    }

    func createRepo(name: String, isPrivate: Bool, description: String?) async throws -> Repo {
        guard var req = makeRequest("user/repos", method: "POST") else {
            throw APIError.invalidResponse
        }
        var obj: [String: Any] = ["name": name, "private": isPrivate, "auto_init": true]
        if let d = description, !d.isEmpty { obj["description"] = d }
        req.httpBody = try JSONSerialization.data(withJSONObject: obj)
        let (data, _) = try await perform(req)
        return try decode(Repo.self, from: data)
    }

    /// 修改仓库描述（About）。
    func updateRepo(owner: String, repo: String, description: String?) async throws -> Repo {
        guard var req = makeRequest("repos/\(owner)/\(repo)", method: "PATCH") else {
            throw APIError.invalidResponse
        }
        let obj: [String: Any] = ["description": description ?? ""]
        req.httpBody = try JSONSerialization.data(withJSONObject: obj)
        let (data, _) = try await perform(req)
        return try decode(Repo.self, from: data)
    }

    /// 修改仓库名称（保留描述等其他字段不变）。
    func renameRepo(owner: String, repo: String, newName: String) async throws -> Repo {
        guard var req = makeRequest("repos/\(owner)/\(repo)", method: "PATCH") else {
            throw APIError.invalidResponse
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["name": newName])
        let (data, _) = try await perform(req)
        return try decode(Repo.self, from: data)
    }

    /// 修改仓库公开 / 私有状态。
    func setRepoVisibility(owner: String, repo: String, isPrivate: Bool) async throws -> Repo {
        guard var req = makeRequest("repos/\(owner)/\(repo)", method: "PATCH") else {
            throw APIError.invalidResponse
        }
        let obj: [String: Any] = ["private": isPrivate]
        req.httpBody = try JSONSerialization.data(withJSONObject: obj)
        let (data, _) = try await perform(req)
        return try decode(Repo.self, from: data)
    }

    /// 读取仓库；不存在（404）返回 nil。
    func repoOrNil(owner: String, repo: String) async throws -> Repo? {
        do {
            return try await getRepo(owner: owner, repo: repo)
        } catch APIError.http(let status, _) where status == 404 {
            return nil
        }
    }

    /// 新建或覆盖文件（自动读取已有 blob sha）。
    func upsertFile(owner: String, repo: String, path: String, data: Data, message: String) async throws {
        let sha = try await fileInfo(owner: owner, repo: repo, path: path)?.sha
        try await putFile(owner: owner, repo: repo, path: path, data: data, message: message, sha: sha)
    }

    struct PagesInfo: Decodable {
        let htmlUrl: String?
        let status: String?
    }

    /// 查询 GitHub Pages 状态；未开启（404）返回 nil。
    func pagesInfo(owner: String, repo: String) async throws -> PagesInfo? {
        guard let req = makeRequest("repos/\(owner)/\(repo)/pages") else { throw APIError.invalidResponse }
        do {
            let (data, _) = try await perform(req)
            return try? decode(PagesInfo.self, from: data)
        } catch APIError.http(let status, _) where status == 404 {
            return nil
        }
    }

    private func sendPagesRequest(owner: String, repo: String, method: String, payload: [String: Any]) async throws -> PagesInfo? {
        guard var req = makeRequest("repos/\(owner)/\(repo)/pages", method: method) else {
            throw APIError.invalidResponse
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, _) = try await perform(req)
        return try? decode(PagesInfo.self, from: data)
    }

    /// 开启或更新 GitHub Pages（main 分支根目录）。
    func configurePages(owner: String, repo: String, branch: String) async throws -> PagesInfo? {
        let payload: [String: Any] = ["source": ["branch": branch, "path": "/"]]
        let existing = try? await pagesInfo(owner: owner, repo: repo)
        do {
            return try await sendPagesRequest(owner: owner, repo: repo, method: existing == nil ? "POST" : "PUT", payload: payload)
        } catch APIError.http(let status, _) where (status == 409 || status == 422) && existing == nil {
            return try await sendPagesRequest(owner: owner, repo: repo, method: "PUT", payload: payload)
        }
    }

    /// 删除整个仓库（需要 delete_repo 权限）。
    func deleteRepo(owner: String, repo: String) async throws {
        guard let req = makeRequest("repos/\(owner)/\(repo)", method: "DELETE") else {
            throw APIError.invalidResponse
        }
        _ = try await perform(req)
    }

    /// 读取仓库文本文件内容（base64 解码）；不存在返回 nil。
    func getFileText(owner: String, repo: String, path: String) async throws -> (sha: String, text: String)? {
        guard let req = contentRequest(owner: owner, repo: repo, path: path) else {
            throw APIError.invalidResponse
        }
        do {
            let (data, _) = try await perform(req)
            struct FileContent: Decodable {
                let sha: String
                let content: String?
                let encoding: String?
            }
            let fc = try decode(FileContent.self, from: data)
            guard let content = fc.content else { return (fc.sha, "") }
            let clean = content.replacingOccurrences(of: "\n", with: "")
            let decoded = Data(base64Encoded: clean).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return (fc.sha, decoded)
        } catch APIError.http(let status, _) where status == 404 {
            return nil
        }
    }

    /// 读取仓库二进制文件内容（base64 解码）；不存在返回 nil。
    func getFileData(owner: String, repo: String, path: String) async throws -> (sha: String, data: Data)? {
        guard let req = contentRequest(owner: owner, repo: repo, path: path) else {
            throw APIError.invalidResponse
        }
        do {
            let (data, _) = try await perform(req)
            struct FileContent: Decodable {
                let sha: String
                let content: String?
                let encoding: String?
            }
            let fc = try decode(FileContent.self, from: data)
            guard let content = fc.content else { return (fc.sha, Data()) }
            let clean = content.replacingOccurrences(of: "\n", with: "")
            guard let decoded = Data(base64Encoded: clean) else {
                throw APIError.decoding("文件内容不是有效的 base64")
            }
            return (fc.sha, decoded)
        } catch APIError.http(let status, _) where status == 404 {
            return nil
        }
    }

    /// 读取 Release 的全部资产（分页，最多 50 页 / 5000 个），避免只拿第一页导致资产缺失或误判。
    func releaseAssets(owner: String, repo: String, releaseId: Int64) async throws -> [ReleaseAsset] {
        var all: [ReleaseAsset] = []
        var page = 1
        while page <= 50 {
            guard let req = makeRequest(
                "repos/\(owner)/\(repo)/releases/\(releaseId)/assets",
                query: [
                    URLQueryItem(name: "per_page", value: "100"),
                    URLQueryItem(name: "page", value: "\(page)")
                ]
            ) else { throw APIError.invalidResponse }
            let (data, http) = try await perform(req)
            let items = try decode([ReleaseAsset].self, from: data)
            all.append(contentsOf: items)
            guard let next = Self.nextPage(from: http.value(forHTTPHeaderField: "Link")), next > page else { break }
            page = next
        }
        return all
    }

    /// 按本次请求的文件名精确回查资产；找不到就返回 nil，绝不拿“最新一个资产”冒充上传结果。
    private func uploadedAsset(owner: String, repo: String, releaseId: Int64, requestedName: String) async throws -> ReleaseAsset? {
        let list = try await releaseAssets(owner: owner, repo: repo, releaseId: releaseId)
        let wanted = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        return list.first(where: { $0.name == wanted || $0.label == wanted || $0.displayName == wanted })
    }

    private func uploadedAssetIfPresent(owner: String, repo: String, releaseId: Int64, requestedName: String) async -> ReleaseAsset? {
        return (try? await uploadedAsset(owner: owner, repo: repo, releaseId: releaseId, requestedName: requestedName)) ?? nil
    }

    /// Release 资产 label 最多 120 字符；超长时保留扩展名截断，保证外部工具读取 label 仍能识别 ipa/deb/zip 等类型。
    static func releaseAssetLabel(for fileName: String, maxLength: Int = 120) -> String {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLength else { return trimmed }
        let ext = (trimmed as NSString).pathExtension
        if ext.isEmpty { return String(trimmed.prefix(maxLength)) }
        let suffix = "." + ext
        guard suffix.count < maxLength else { return String(trimmed.suffix(maxLength)) }
        let keep = maxLength - suffix.count
        return String(trimmed.prefix(keep)) + suffix
    }

    /// 更新已有 Release 资产的名称/标签（用于网盘覆盖上传在删旧后把临时资产改成正式名）。
    func updateReleaseAsset(owner: String, repo: String, assetId: Int64, name: String, label: String) async throws -> ReleaseAsset {
        guard var req = makeRequest("repos/\(owner)/\(repo)/releases/assets/\(assetId)", method: "PATCH") else {
            throw APIError.invalidResponse
        }
        let body: [String: Any] = ["name": name, "label": label]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await perform(req)
        return try decode(ReleaseAsset.self, from: data)
    }

    func uploadReleaseAsset(owner: String, repo: String, releaseId: Int64, fileName: String, fileURL: URL, fileSize: Int64) async throws -> ReleaseAsset {
        guard var comps = URLComponents(string: "https://uploads.github.com/repos/\(owner)/\(repo)/releases/\(releaseId)/assets") else {
            throw APIError.invalidResponse
        }
        comps.queryItems = [
            URLQueryItem(name: "name", value: fileName),
            URLQueryItem(name: "label", value: Self.releaseAssetLabel(for: fileName))
        ]
        guard let url = comps.url else { throw APIError.invalidResponse }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 60 * 60 * 4
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue(AppConfig.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("PackageHub", forHTTPHeaderField: "User-Agent")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue("\(fileSize)", forHTTPHeaderField: "Content-Length")

        var lastError: Error?
        for attempt in 0..<3 {
            // 重试前先按文件名回查：上次可能已上传成功但响应丢失，避免重复上传或误报失败。
            if attempt > 0,
               let existing = await uploadedAssetIfPresent(owner: owner, repo: repo, releaseId: releaseId, requestedName: fileName) {
                return existing
            }
            do {
                let (data, http) = try await BackgroundReleaseUploader.shared.upload(
                    req,
                    fromFile: fileURL,
                    owner: owner,
                    repo: repo,
                    releaseId: releaseId,
                    fileName: fileName
                )
                await RateLimitCenter.shared.update(from: http)
                if (200...299).contains(http.statusCode) {
                    if !data.isEmpty, let asset = try? decode(ReleaseAsset.self, from: data) {
                        return asset
                    }
                    // 后台上传任务可能拿不到响应体；上传已经成功，按本次文件名回查结果。
                    if let fetched = await uploadedAssetIfPresent(owner: owner, repo: repo, releaseId: releaseId, requestedName: fileName) {
                        return fetched
                    }
                    if data.isEmpty {
                        throw APIError.http(status: http.statusCode, message: "上传已提交，但读取返回结果失败，请刷新网盘列表确认")
                    }
                    return try decode(ReleaseAsset.self, from: data)
                }
                if http.statusCode == 401 { throw APIError.unauthorized }
                let err = APIError.http(status: http.statusCode, message: Self.message(from: data, fallback: "上传失败（HTTP \(http.statusCode)）"))
                // 422 也可能是“重试时同名文件已存在”，先按文件名确认是否上次已成功。
                if http.statusCode == 422 || (500...599).contains(http.statusCode) {
                    if let existing = await uploadedAssetIfPresent(owner: owner, repo: repo, releaseId: releaseId, requestedName: fileName) {
                        return existing
                    }
                }
                if (500...599).contains(http.statusCode) && attempt < 2 {
                    lastError = err
                    try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 2_000_000_000)
                    continue
                }
                throw err
            } catch let error as URLError where attempt < 2 {
                if let existing = await uploadedAssetIfPresent(owner: owner, repo: repo, releaseId: releaseId, requestedName: fileName) {
                    return existing
                }
                lastError = error
                try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 2_000_000_000)
            }
        }
        throw lastError ?? APIError.invalidResponse
    }

    // MARK: - Actions / 构建状态

    struct WorkflowRun: Decodable, Equatable {
        let id: Int64
        let status: String
        let conclusion: String?
        let htmlUrl: String?
        let createdAt: String?
        let updatedAt: String?
    }

    struct WorkflowRunsResponse: Decodable {
        let workflowRuns: [WorkflowRun]
    }

    /// 读取某个仓库指定 workflow 的最近一次运行状态；workflow 或权限不存在时返回 nil。
    func latestWorkflowRun(owner: String, repo: String, workflowFile: String) async throws -> WorkflowRun? {
        let query = [URLQueryItem(name: "per_page", value: "1")]
        guard let req = makeRequest("repos/\(owner)/\(repo)/actions/workflows/\(workflowFile)/runs", query: query) else {
            throw APIError.invalidResponse
        }
        do {
            let (data, _) = try await perform(req)
            return try decode(WorkflowRunsResponse.self, from: data).workflowRuns.first
        } catch APIError.http(let status, _) where status == 404 {
            return nil
        }
    }

    // MARK: - Public repos (explore / search / source browsing)

    /// 获取任意仓库详情（公开仓库任何登录账号都可读取）。
    func getRepo(owner: String, repo: String) async throws -> Repo {
        guard let req = makeRequest("repos/\(owner)/\(repo)") else { throw APIError.invalidResponse }
        let (data, _) = try await perform(req)
        return try decode(Repo.self, from: data)
    }

    struct RepoSearchResponse: Decodable {
        let totalCount: Int
        let items: [Repo]
    }

    struct RepoSearchPage {
        let items: [Repo]
        let nextPage: Int?
        let totalCount: Int
    }

    /// 按关键词搜索 GitHub 仓库。
    func searchRepositories(query: String, page: Int, perPage: Int = 30) async throws -> RepoSearchPage {
        let q = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "per_page", value: "\(perPage)")
        ]
        guard let req = makeRequest("search/repositories", query: q) else { throw APIError.invalidResponse }
        let (data, http) = try await perform(req)
        let res = try decode(RepoSearchResponse.self, from: data)
        return RepoSearchPage(
            items: res.items,
            nextPage: Self.nextPage(from: http.value(forHTTPHeaderField: "Link")),
            totalCount: res.totalCount
        )
    }

    /// 当前账号在 GitHub 上标星的项目（分页）。
    func starredRepos(page: Int, perPage: Int = 100) async throws -> Page<Repo> {
        let query = [
            URLQueryItem(name: "per_page", value: "\(perPage)"),
            URLQueryItem(name: "page", value: "\(page)")
        ]
        guard let req = makeRequest("user/starred", query: query) else { throw APIError.invalidResponse }
        let (data, http) = try await perform(req)
        let items = try decode([Repo].self, from: data)
        return Page(items: items, nextPage: Self.nextPage(from: http.value(forHTTPHeaderField: "Link")))
    }

    /// 查询当前账号是否已 Star 某个仓库；未 Star 时 GitHub 返回 404。
    func isRepoStarred(owner: String, repo: String) async throws -> Bool {
        guard let req = makeRequest("user/starred/\(owner)/\(repo)") else { throw APIError.invalidResponse }
        do {
            _ = try await perform(req)
            return true
        } catch APIError.http(let status, _) where status == 404 {
            return false
        }
    }

    /// Star 或取消 Star，会直接修改当前 GitHub 账号的 Star 列表。
    func setRepoStarred(owner: String, repo: String, starred: Bool) async throws {
        guard var req = makeRequest("user/starred/\(owner)/\(repo)", method: starred ? "PUT" : "DELETE") else {
            throw APIError.invalidResponse
        }
        if starred { req.httpBody = Data() }
        _ = try await perform(req)
    }

    struct RepoTreeEntry: Decodable, Equatable {
        let path: String
        let type: String
        let size: Int64?
    }

    struct RepoTreeResponse: Decodable {
        let tree: [RepoTreeEntry]
        let truncated: Bool?
    }

    /// 递归读取仓库某个分支的完整文件树。
    func repoTree(owner: String, repo: String, ref: String) async throws -> (entries: [RepoTreeEntry], truncated: Bool) {
        let query = [URLQueryItem(name: "recursive", value: "1")]
        guard let req = makeRequest("repos/\(owner)/\(repo)/git/trees/\(ref)", query: query) else {
            throw APIError.invalidResponse
        }
        let (data, _) = try await perform(req)
        let res = try decode(RepoTreeResponse.self, from: data)
        return (res.tree, res.truncated ?? false)
    }

    static func nextPage(from linkHeader: String?) -> Int? {
        guard let link = linkHeader else { return nil }
        for part in link.split(separator: ",") {
            let s = String(part).trimmingCharacters(in: .whitespaces)
            guard s.contains("rel=\"next\""),
                  let start = s.firstIndex(of: "<"),
                  let end = s.firstIndex(of: ">") else { continue }
            let urlStr = String(s[s.index(after: start)..<end])
            if let comps = URLComponents(string: urlStr),
               let pageStr = comps.queryItems?.first(where: { $0.name == "page" })?.value,
               let p = Int(pageStr) {
                return p
            }
            return nil
        }
        return nil
    }
}

// MARK: - 网盘大文件后台上传

struct BackgroundUploadNotice: Codable {
    let message: String
    let isError: Bool
}

extension Notification.Name {
    static let backgroundReleaseUploadDidComplete = Notification.Name("PackageHub.backgroundReleaseUploadDidComplete")
}

/// 后台上传任务与 Release 资产名的持久化映射。进程被杀后重新拉起时，
/// URLSession 仍可能继续投递完成回调；靠这份映射回填通知，避免结果静默丢失。
private struct BackgroundUploadTaskRecord: Codable {
    let taskIdentifier: Int
    let owner: String
    let repo: String
    let releaseId: Int64
    let fileName: String
    let createdAt: Date
}

/// 用后台 URLSession 从文件流式上传 Release 资产：退到后台后上传任务继续执行，
/// 网络抖动由 GitHubAPI.uploadReleaseAsset 自动重试；任务与资产映射持久化到磁盘，
/// 即使 App 被系统终止后重新启动也能把完成结果写入待确认通知，而不是只依赖内存 continuation。
final class BackgroundReleaseUploader: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate {
    static let shared = BackgroundReleaseUploader()

    private var session: URLSession!
    private let lock = NSLock()
    private var continuations: [Int: CheckedContinuation<(Data, HTTPURLResponse), Error>] = [:]
    private var buffers: [Int: Data] = [:]
    private var taskRecords: [Int: BackgroundUploadTaskRecord] = [:]
    private var backgroundCompletionHandlers: [() -> Void] = []
    static let sessionIdentifier = "com.dafeiyu.packagehub.release-upload"
    private static let noticeKey = "background_upload_pending_notices"

    private var recordsURL: URL {
        CacheStore.shared.appSupport.appendingPathComponent("background_upload_tasks.json")
    }

    private override init() {
        super.init()
        loadTaskRecords()
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.timeoutIntervalForRequest = 60 * 60 * 4
        config.timeoutIntervalForResource = 60 * 60 * 4
        config.waitsForConnectivity = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    private func loadTaskRecords() {
        guard let data = try? Data(contentsOf: recordsURL),
              let list = try? JSONDecoder().decode([BackgroundUploadTaskRecord].self, from: data) else { return }
        // 后台任务最长 4 小时；超过 24 小时的旧映射视为过期，避免残留记录无限增长。
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for record in list where record.createdAt >= cutoff {
            taskRecords[record.taskIdentifier] = record
        }
        persistTaskRecordsLocked()
    }

    /// 调用方必须已持有 lock。
    private func persistTaskRecordsLocked() {
        guard let data = try? JSONEncoder().encode(Array(taskRecords.values)) else { return }
        try? data.write(to: recordsURL, options: .atomic)
    }

    /// AppDelegate 收到后台 URLSession 事件时调用；记录系统 completionHandler，等所有后台事件处理完后在主线程回调。
    func handleBackgroundEvents(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Self.sessionIdentifier else {
            completionHandler()
            return
        }
        lock.lock()
        backgroundCompletionHandlers.append(completionHandler)
        lock.unlock()
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.lock()
        let handlers = backgroundCompletionHandlers
        backgroundCompletionHandlers.removeAll()
        lock.unlock()
        guard !handlers.isEmpty else { return }
        DispatchQueue.main.async {
            handlers.forEach { $0() }
        }
    }

    func upload(
        _ request: URLRequest,
        fromFile fileURL: URL,
        owner: String,
        repo: String,
        releaseId: Int64,
        fileName: String
    ) async throws -> (Data, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) in
            let task = session.uploadTask(with: request, fromFile: fileURL)
            let record = BackgroundUploadTaskRecord(
                taskIdentifier: task.taskIdentifier,
                owner: owner,
                repo: repo,
                releaseId: releaseId,
                fileName: fileName,
                createdAt: Date()
            )
            lock.lock()
            continuations[task.taskIdentifier] = continuation
            taskRecords[task.taskIdentifier] = record
            persistTaskRecordsLocked()
            lock.unlock()
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        buffers[dataTask.taskIdentifier, default: Data()].append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        lock.lock()
        let continuation = continuations.removeValue(forKey: id)
        let data = buffers.removeValue(forKey: id) ?? Data()
        let record = taskRecords.removeValue(forKey: id)
        if record != nil {
            persistTaskRecordsLocked()
        }
        lock.unlock()

        if let continuation = continuation {
            if let error = error {
                continuation.resume(throwing: error)
            } else if let http = task.response as? HTTPURLResponse {
                continuation.resume(returning: (data, http))
            } else {
                continuation.resume(throwing: APIError.invalidResponse)
            }
            return
        }

        // 进程重启后 continuation 已不存在，但持久化映射仍在：写入待确认通知，下一次进入网盘页时提示并刷新列表。
        guard let record = record else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? -1
        let ok: Bool
        let message: String
        if let error = error {
            ok = false
            message = "后台上传失败：\(record.fileName)：\(error.localizedDescription)"
        } else if (200...299).contains(status) {
            ok = true
            message = "后台上传已完成：\(record.fileName)（\(record.owner)/\(record.repo)），请刷新网盘列表确认资产。"
        } else {
            ok = false
            message = "后台上传失败：\(record.fileName)（HTTP \(status)）"
        }
        if ok {
            LogStore.shared.info(message)
        } else {
            LogStore.shared.error(message)
        }
        publishNotice(BackgroundUploadNotice(message: message, isError: !ok))
    }

    private func loadNoticesLocked() -> [BackgroundUploadNotice] {
        guard let data = UserDefaults.standard.data(forKey: Self.noticeKey),
              let list = try? JSONDecoder().decode([BackgroundUploadNotice].self, from: data) else {
            return []
        }
        return list
    }

    private func saveNoticesLocked(_ list: [BackgroundUploadNotice]) {
        if list.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.noticeKey)
        } else if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: Self.noticeKey)
        }
    }

    private func publishNotice(_ notice: BackgroundUploadNotice) {
        lock.lock()
        var list = loadNoticesLocked()
        list.append(notice)
        if list.count > 10 { list = Array(list.suffix(10)) }
        saveNoticesLocked(list)
        lock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .backgroundReleaseUploadDidComplete, object: nil)
        }
    }

    /// 网盘页消费一条后台完成通知（先到先显示），返回后从持久化队列移除。
    func consumePendingNotice() -> BackgroundUploadNotice? {
        lock.lock()
        defer { lock.unlock() }
        var list = loadNoticesLocked()
        guard !list.isEmpty else { return nil }
        let first = list.removeFirst()
        saveNoticesLocked(list)
        return first
    }
}
