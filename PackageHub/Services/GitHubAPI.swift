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

        var req = URLRequest(url: finalURL)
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

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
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
        let query = [URLQueryItem(name: "per_page", value: "100")]
        guard let req = makeRequest("repos/\(owner)/\(repo)/releases", query: query, etag: etag) else {
            throw APIError.invalidResponse
        }
        let (data, http) = try await perform(req)
        if http.statusCode == 304 { return .notModified }
        let list = try decode([Release].self, from: data)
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
        var body: [String: Any] = [
            "message": message,
            "content": data.base64EncodedString()
        ]
        if let sha = sha, !sha.isEmpty { body["sha"] = sha }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        _ = try await perform(req)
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
        guard let req = makeRequest("repos/\(owner)/\(repo)/contents/\(path)") else {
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
        guard let req = makeRequest("repos/\(owner)/\(repo)/contents/\(path)") else {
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

    /// 上传 Release 资产（任意类型，最大 2GB），走 uploads.github.com，从文件流式上传不占内存。
    func releaseAssets(owner: String, repo: String, releaseId: Int64) async throws -> [ReleaseAsset] {
        guard let req = makeRequest(
            "repos/\(owner)/\(repo)/releases/\(releaseId)/assets",
            query: [URLQueryItem(name: "per_page", value: "100")]
        ) else { throw APIError.invalidResponse }
        let (data, _) = try await perform(req)
        return try decode([ReleaseAsset].self, from: data)
    }

    /// 上传成功后响应体为空时，重新查询该 Release 最新资产，避免把已成功的上传误报成失败。
    private func uploadedAsset(owner: String, repo: String, releaseId: Int64, requestedName: String) async throws -> ReleaseAsset? {
        let list = try await releaseAssets(owner: owner, repo: repo, releaseId: releaseId)
        if let matched = list.first(where: { $0.label == requestedName || $0.displayName == requestedName || $0.name == requestedName }) {
            return matched
        }
        return list.max(by: { $0.id < $1.id })
    }

    func uploadReleaseAsset(owner: String, repo: String, releaseId: Int64, fileName: String, fileURL: URL, fileSize: Int64) async throws -> ReleaseAsset {
        guard var comps = URLComponents(string: "https://uploads.github.com/repos/\(owner)/\(repo)/releases/\(releaseId)/assets") else {
            throw APIError.invalidResponse
        }
        comps.queryItems = [
            URLQueryItem(name: "name", value: fileName),
            URLQueryItem(name: "label", value: String(fileName.prefix(120)))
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
            do {
                let (data, http) = try await BackgroundReleaseUploader.shared.upload(req, fromFile: fileURL)
                await RateLimitCenter.shared.update(from: http)
                if (200...299).contains(http.statusCode) {
                    if !data.isEmpty, let asset = try? decode(ReleaseAsset.self, from: data) {
                        return asset
                    }
                    // 后台上传任务可能拿不到响应体；上传已经成功，用 API 回查最新资产结果。
                    if let fetched = try? await uploadedAsset(
                        owner: owner,
                        repo: repo,
                        releaseId: releaseId,
                        requestedName: fileName
                    ) {
                        return fetched
                    }
                    if data.isEmpty {
                        throw APIError.http(status: http.statusCode, message: "上传已提交，但读取返回结果失败，请刷新网盘列表确认")
                    }
                    return try decode(ReleaseAsset.self, from: data)
                }
                if http.statusCode == 401 { throw APIError.unauthorized }
                let err = APIError.http(status: http.statusCode, message: Self.message(from: data, fallback: "上传失败（HTTP \(http.statusCode)）"))
                if (500...599).contains(http.statusCode) && attempt < 2 {
                    lastError = err
                    try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 2_000_000_000)
                    continue
                }
                throw err
            } catch let error as URLError where attempt < 2 {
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

/// 用后台 URLSession 从文件流式上传 Release 资产：退到后台后上传任务继续执行，
/// 网络抖动由 GitHubAPI.uploadReleaseAsset 自动重试；完成后回调回到前台状态。
final class BackgroundReleaseUploader: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate {
    static let shared = BackgroundReleaseUploader()

    private var session: URLSession!
    private let lock = NSLock()
    private var continuations: [Int: CheckedContinuation<(Data, HTTPURLResponse), Error>] = [:]
    private var buffers: [Int: Data] = [:]

    private override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: "com.dafeiyu.packagehub.release-upload")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.timeoutIntervalForRequest = 60 * 60 * 4
        config.timeoutIntervalForResource = 60 * 60 * 4
        config.waitsForConnectivity = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func upload(_ request: URLRequest, fromFile fileURL: URL) async throws -> (Data, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) in
            let task = session.uploadTask(with: request, fromFile: fileURL)
            lock.lock()
            continuations[task.taskIdentifier] = continuation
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
        lock.unlock()
        guard let continuation = continuation else { return }
        if let error = error {
            continuation.resume(throwing: error)
        } else if let http = task.response as? HTTPURLResponse {
            continuation.resume(returning: (data, http))
        } else {
            continuation.resume(throwing: APIError.invalidResponse)
        }
    }
}
