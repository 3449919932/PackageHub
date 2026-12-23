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

    func add(label: String, baseUrl: String) {
        let url = SourceService.normalizedBase(baseUrl)
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = URL(string: url)?.host ?? url
        let source = RepoSource(label: cleanLabel.isEmpty ? fallback : cleanLabel, baseUrl: url)
        sources.append(source)
        persist()
        LogStore.shared.info("添加软件源: \(source.label) → \(source.baseUrl)")
    }

    func remove(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) {
            guard sources.indices.contains(index) else { continue }
            let source = sources[index]
            CacheStore.shared.remove("source_\(source.id.uuidString).json")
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
        sources = list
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