import Foundation
import Combine

/// 软件源列表状态。独立放在 Service/Store 层，视图只观察它，不直接读写持久化文件。
final class SourcesStore: ObservableObject {
    static let shared = SourcesStore()

    @Published var sources: [RepoSource] = []
    private let fileName = "sources.json"

    private init() {
        if let list = CacheStore.shared.load([RepoSource].self, from: fileName) {
            sources = list
        }
    }

    @discardableResult
    func add(label: String, baseUrl: String) -> RepoSource? {
        guard let url = SourceService.validatedSecureBase(baseUrl) else {
            LogStore.shared.error("拒绝添加不安全的软件源地址（仅支持 HTTPS）")
            return nil
        }
        // 避免同一源重复加入：否则备份导出时会被导入校验器判定为重复源而无法恢复。
        let normalized = SourceService.normalizedBase(url).lowercased()
        if sources.contains(where: { SourceService.normalizedBase($0.baseUrl).lowercased() == normalized }) {
            return nil
        }
        let cleaned = label.components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = URL(string: url)?.host ?? url
        let clipped = String((cleaned.isEmpty ? fallback : cleaned).prefix(120))
        let source = RepoSource(label: clipped.isEmpty ? fallback : clipped, baseUrl: url)
        sources.append(source)
        persist()
        LogStore.shared.info("添加软件源: \(source.label) → \(source.baseUrl)")
        return source
    }

    func remove(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) {
            guard sources.indices.contains(index) else { continue }
            let source = sources[index]
            CacheStore.shared.remove("source_\(source.id.uuidString).json")
            SourceDeletionStore.shared.clearPending(for: source.id)
            SourceDeletionStore.shared.clearHistory(for: source.id)
            sources.remove(at: index)
        }
        persist()
    }

    func updateLabel(id: UUID, label: String) {
        let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[idx].label = clean
        persist()
    }

    func setIconData(id: UUID, data: Data?) {
        guard let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[idx].iconData = data
        persist()
    }

    func setIconData(baseUrl: String, data: Data?) {
        let normalized = SourceService.normalizedBase(baseUrl)
        guard let idx = sources.firstIndex(where: { SourceService.normalizedBase($0.baseUrl) == normalized }) else { return }
        sources[idx].iconData = data
        persist()
    }

    func setIconDataIfNeeded(id: UUID, data: Data) {
        guard data.count <= 512 * 1024, let idx = sources.firstIndex(where: { $0.id == id }), sources[idx].iconData == nil else { return }
        sources[idx].iconData = data
        persist()
    }

    func replaceAll(_ list: [RepoSource]) {
        // 防御性校验：即使调用方绕过备份校验器，也不允许把明文 HTTP 源写入本机。
        sources = list.filter { SourceService.validatedSecureBase($0.baseUrl) != nil }
        persist()
    }

    private func persist() {
        CacheStore.shared.save(sources, to: fileName)
    }
}

/// 包显示名称（别名）本地存储：key = sourceID|真实包名，只存本机，不改源仓库。
final class PackageAliasStore: ObservableObject {
    static let shared = PackageAliasStore()

    @Published private(set) var aliases: [String: String] = [:]
    private let fileName = "package_aliases.json"

    private init() {
        if let dict = CacheStore.shared.load([String: String].self, from: fileName) {
            aliases = dict
        }
    }

    private func key(_ source: RepoSource, _ packageName: String) -> String {
        "\(source.id.uuidString)|\(packageName)"
    }

    func alias(for source: RepoSource, packageName: String) -> String? {
        aliases[key(source, packageName)]
    }

    func setAlias(_ alias: String?, for source: RepoSource, packageName: String) {
        let k = key(source, packageName)
        let clean = (alias ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            aliases[k] = nil
        } else {
            aliases[k] = clean
        }
        CacheStore.shared.save(aliases, to: fileName)
    }

    func replaceAll(_ dict: [String: String]) {
        aliases = dict
        CacheStore.shared.save(aliases, to: fileName)
    }
}

/// 删除记录：记录已成功提交到 GitHub 的删除操作，供用户核对仓库文件是否真的删掉。
struct SourceDeletionRecord: Codable, Identifiable, Equatable {
    let id: UUID
    let sourceID: UUID
    let sourceLabel: String
    let repoFullName: String
    let packageName: String
    let displayName: String
    let version: String
    let filename: String
    let deletedAt: Date
    let commitSHA: String?
    let alreadyMissing: Bool
    /// 用户在索引重建完成前取消等待时记录；同时 history 行不再伪装成已确认的删除。
    var cancelledAt: Date?
}

/// 源删除状态：
/// 1. pending：删除成功后、远端 Packages 索引尚未重建期间，过滤掉本地列表里的旧条目，避免同步轮询把它又加回来；
/// 2. history：持久化删除记录，支持用户查看提交 SHA 并手动清空。
final class SourceDeletionStore: ObservableObject {
    static let shared = SourceDeletionStore()

    @Published private(set) var history: [SourceDeletionRecord] = []
    @Published private var pendingBySource: [String: [String]] = [:]

    private let historyFile = "source_deletion_history.json"
    private let pendingFile = "source_pending_deletions.json"

    private init() {
        if let list = CacheStore.shared.load([SourceDeletionRecord].self, from: historyFile) {
            history = list.sorted { $0.deletedAt > $1.deletedAt }
        }
        if let pending = CacheStore.shared.load([String: [String]].self, from: pendingFile) {
            pendingBySource = pending
        }
    }

    /// 只允许仓库内 `debs/<单个文件名>` 的删除目标。
    /// 拒绝目录穿越（..）、反斜杠、百分号编码、控制字符、隐藏文件（.github 等）和多级子目录，
    /// 校验失败返回空字符串，调用方必须跳过而不是继续请求远端删除。
    static func normalizedPath(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("./") { s.removeFirst(2) }
        while s.hasPrefix("/") { s.removeFirst() }
        guard !s.isEmpty, s.count <= 240 else { return "" }
        if s.contains("\\") || s.contains("%") { return "" }
        if s.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return "" }
        let comps = s.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard comps.count == 2, comps[0] == "debs" else { return "" }
        let name = comps[1]
        guard !name.isEmpty, name != ".", name != "..", !name.hasPrefix("."), !name.hasPrefix("-") else { return "" }
        return s
    }

    func records(for sourceID: UUID) -> [SourceDeletionRecord] {
        history.filter { $0.sourceID == sourceID }
    }

    func pendingPaths(for sourceID: UUID) -> Set<String> {
        Set(pendingBySource[sourceID.uuidString] ?? [])
    }

    func hasPending(sourceID: UUID, paths: [String]) -> Bool {
        let pending = pendingPaths(for: sourceID)
        return paths.contains { pending.contains(Self.normalizedPath($0)) }
    }

    /// 只过滤本地缓存，不清理 pending（缓存可能是删除后写的，不能拿它判断远端索引已更新）。
    func filterPending(_ list: [SourcePackage], sourceID: UUID) -> [SourcePackage] {
        let pending = pendingPaths(for: sourceID)
        guard !pending.isEmpty else { return list }
        return list.filter { !pending.contains(Self.normalizedPath($0.filename)) }
    }

    /// 传入刚拉取的远端最新 Packages：远端索引不再包含某个待删文件时才算索引已追上，随后过滤掉仍待重建的条目。
    func reconcileRemotePackages(_ list: [SourcePackage], sourceID: UUID) -> [SourcePackage] {
        let key = sourceID.uuidString
        guard let pending = pendingBySource[key], !pending.isEmpty else { return list }
        let remotePaths = Set(list.map { Self.normalizedPath($0.filename) })
        let remaining = pending.filter { remotePaths.contains($0) }
        if remaining.count != pending.count {
            if remaining.isEmpty {
                pendingBySource[key] = nil
            } else {
                pendingBySource[key] = remaining
            }
            persistPending()
        }
        let stillPending = Set(remaining)
        return list.filter { !stillPending.contains(Self.normalizedPath($0.filename)) }
    }

    func addPending(sourceID: UUID, filename: String) {
        let key = sourceID.uuidString
        let path = Self.normalizedPath(filename)
        guard !path.isEmpty else { return }
        var list = pendingBySource[key] ?? []
        if !list.contains(path) {
            list.append(path)
            pendingBySource[key] = list
            persistPending()
        }
    }

    func cancelPending(sourceID: UUID, filename: String) {
        let key = sourceID.uuidString
        let path = Self.normalizedPath(filename)
        guard !path.isEmpty, var list = pendingBySource[key], list.contains(path) else { return }
        list.removeAll { $0 == path }
        if list.isEmpty { pendingBySource[key] = nil } else { pendingBySource[key] = list }
        persistPending()
        markCancelled(sourceID: sourceID, path: path)
    }

    /// 取消等待后同步在历史记录里标记，避免“已经取消”仍显示成一条正常删除记录。
    private func markCancelled(sourceID: UUID, path: String) {
        if let idx = history.firstIndex(where: {
            $0.sourceID == sourceID && Self.normalizedPath($0.filename) == path && $0.cancelledAt == nil
        }) {
            history[idx].cancelledAt = Date()
            CacheStore.shared.save(history, to: historyFile)
        }
    }

    func clearPending(for sourceID: UUID) {
        let key = sourceID.uuidString
        guard pendingBySource[key] != nil else { return }
        pendingBySource[key] = nil
        persistPending()
    }

    func recordDeletion(
        sourceID: UUID,
        sourceLabel: String,
        repoFullName: String,
        packageName: String,
        displayName: String,
        version: String,
        filename: String,
        commitSHA: String?,
        alreadyMissing: Bool
    ) {
        let safePath = Self.normalizedPath(filename)
        let record = SourceDeletionRecord(
            id: UUID(),
            sourceID: sourceID,
            sourceLabel: sourceLabel,
            repoFullName: repoFullName,
            packageName: packageName,
            displayName: displayName,
            version: version,
            filename: safePath.isEmpty ? filename : safePath,
            deletedAt: Date(),
            commitSHA: commitSHA,
            alreadyMissing: alreadyMissing,
            cancelledAt: nil
        )
        history.insert(record, at: 0)
        if history.count > 500 { history = Array(history.prefix(500)) }
        CacheStore.shared.save(history, to: historyFile)
    }

    func clearHistory() {
        history = []
        CacheStore.shared.save(history, to: historyFile)
    }

    func clearHistory(for sourceID: UUID) {
        let before = history.count
        history.removeAll { $0.sourceID == sourceID }
        if history.count != before {
            CacheStore.shared.save(history, to: historyFile)
        }
    }

    private func persistPending() {
        CacheStore.shared.save(pendingBySource, to: pendingFile)
    }
}

/// 推荐/搜索用的开源项目收藏记录。只保存 GitHub 仓库摘要，点开时再按需刷新详情。
struct FavoriteRepoRecord: Codable, Identifiable, Equatable {
    let repo: Repo
    let savedAt: Date
    var id: Int64 { repo.id }
}

/// 发现开源页的本地搜索历史（最近 10 条）与项目收藏。
final class OpenSourceStore: ObservableObject {
    static let shared = OpenSourceStore()

    @Published private(set) var searchHistory: [String] = []
    @Published private(set) var favorites: [FavoriteRepoRecord] = []

    private let historyFile = "opensource_search_history.json"
    private let favoritesFile = "opensource_favorites.json"
    private let maxHistoryCount = 10

    private init() {
        if let list = CacheStore.shared.load([String].self, from: historyFile) {
            searchHistory = Array(list.prefix(maxHistoryCount))
        }
        if let list = CacheStore.shared.load([FavoriteRepoRecord].self, from: favoritesFile) {
            favorites = list
        }
    }

    // MARK: - 搜索历史

    func recordSearch(_ raw: String) {
        let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        searchHistory.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
        searchHistory.insert(word, at: 0)
        if searchHistory.count > maxHistoryCount {
            searchHistory = Array(searchHistory.prefix(maxHistoryCount))
        }
        CacheStore.shared.save(searchHistory, to: historyFile)
    }

    func removeSearch(_ word: String) {
        searchHistory.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
        CacheStore.shared.save(searchHistory, to: historyFile)
    }

    func clearSearchHistory() {
        searchHistory = []
        CacheStore.shared.save(searchHistory, to: historyFile)
    }

    // MARK: - 收藏

    func isFavorite(_ repo: Repo) -> Bool {
        favorites.contains {
            $0.repo.id == repo.id || $0.repo.fullName.caseInsensitiveCompare(repo.fullName) == .orderedSame
        }
    }

    func isFavorite(owner: String, name: String) -> Bool {
        let full = "\(owner)/\(name)"
        return favorites.contains { $0.repo.fullName.caseInsensitiveCompare(full) == .orderedSame }
    }

    @discardableResult
    func toggleFavorite(_ repo: Repo) -> Bool {
        if let idx = favorites.firstIndex(where: {
            $0.repo.id == repo.id || $0.repo.fullName.caseInsensitiveCompare(repo.fullName) == .orderedSame
        }) {
            favorites.remove(at: idx)
            CacheStore.shared.save(favorites, to: favoritesFile)
            return false
        }
        favorites.insert(FavoriteRepoRecord(repo: repo, savedAt: Date()), at: 0)
        CacheStore.shared.save(favorites, to: favoritesFile)
        return true
    }

    func removeFavorite(id: Int64) {
        favorites.removeAll { $0.repo.id == id }
        CacheStore.shared.save(favorites, to: favoritesFile)
    }

    func removeFavorites(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where favorites.indices.contains(index) {
            favorites.remove(at: index)
        }
        CacheStore.shared.save(favorites, to: favoritesFile)
    }
}

/// 把 GitHub Pages / GitHub 仓库地址解析成 owner/repo。
enum SourceRepoResolver {
    static func parse(_ baseUrl: String) -> (owner: String, repo: String)? {
        guard let url = URL(string: baseUrl), let host = url.host?.lowercased() else { return nil }
        if host.hasSuffix(".github.io") {
            let owner = String(host.dropLast(".github.io".count))
            guard !owner.isEmpty, !owner.contains(".") else { return nil }
            let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            let repo = parts.first ?? "\(owner).github.io"
            return (owner, repo)
        }
        if host == "github.com" {
            let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            if parts.count >= 2 {
                return (parts[0], parts[1].replacingOccurrences(of: ".git", with: ""))
            }
        }
        return nil
    }
}