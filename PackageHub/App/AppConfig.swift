import Foundation
import SwiftUI

enum AppConfig {
    /// 在 https://github.com/settings/developers 创建一个 OAuth App（记得勾选 Enable Device Flow），
    /// 把 Client ID 填到这里；也可以直接在 App 的登录页 / 设置页里填写（保存在本机 UserDefaults）。
    static let defaultClientID = "Ov23li8DzZv6D6rMU7QP"

    static let apiBase = URL(string: "https://api.github.com")!
    static let apiVersion = "2022-11-28"

    /// GitHub OAuth Device Flow 申请的权限范围。范围较宽（可管理仓库、workflow 和删除仓库），
    /// 登录前必须在登录页向用户明示，高风险操作前还会做一次本地设备鉴权。
    static let oauthScopes = "repo workflow delete_repo"
    static let oauthScopesDisplay = "repo / workflow / delete_repo"

    static var gitHubClientID: String {
        let v = (UserDefaults.standard.string(forKey: "oauth_client_id") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? defaultClientID : v
    }

    static var isClientIDConfigured: Bool {
        let id = gitHubClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        return !id.isEmpty && !id.contains("REPLACE")
    }
}

enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case dark
    case light
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return "深色"
        case .light: return "浅色"
        case .system: return "跟随系统"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    private let ud = UserDefaults.standard

    /// 外观模式：默认保持深色玻璃，可在设置里切换浅色或跟随系统。
    var appearanceMode: AppAppearanceMode {
        get {
            let raw = ud.string(forKey: "appearanceMode") ?? ""
            return AppAppearanceMode(rawValue: raw) ?? .dark
        }
        set {
            objectWillChange.send()
            ud.set(newValue.rawValue, forKey: "appearanceMode")
        }
    }

    var showRateLimit: Bool {
        get { (ud.object(forKey: "showRateLimit") as? Bool) ?? true }
        set { objectWillChange.send(); ud.set(newValue, forKey: "showRateLimit") }
    }

    var cacheTTLMinutes: Int {
        get { (ud.object(forKey: "cacheTTLMinutes") as? Int) ?? 30 }
        set { objectWillChange.send(); ud.set(max(1, newValue), forKey: "cacheTTLMinutes") }
    }

    var autoVerify: Bool {
        get { (ud.object(forKey: "autoVerify") as? Bool) ?? true }
        set { objectWillChange.send(); ud.set(newValue, forKey: "autoVerify") }
    }

    var autoOpenIPA: Bool {
        get { (ud.object(forKey: "autoOpenIPA") as? Bool) ?? true }
        set { objectWillChange.send(); ud.set(newValue, forKey: "autoOpenIPA") }
    }

    var autoShareDeb: Bool {
        get { (ud.object(forKey: "autoShareDeb") as? Bool) ?? true }
        set { objectWillChange.send(); ud.set(newValue, forKey: "autoShareDeb") }
    }

    var cacheTTL: TimeInterval { TimeInterval(max(1, cacheTTLMinutes) * 60) }

    var loggingEnabled: Bool {
        get { (ud.object(forKey: "logging_enabled") as? Bool) ?? true }
        set { objectWillChange.send(); ud.set(newValue, forKey: "logging_enabled") }
    }

    /// 应用锁：开启后每次冷启动或从后台回来都需要 Face ID / 触控 ID / 锁屏密码。
    var appLockEnabled: Bool {
        get { (ud.object(forKey: "appLockEnabled") as? Bool) ?? false }
        set { objectWillChange.send(); ud.set(newValue, forKey: "appLockEnabled") }
    }

    /// 危险操作二次验证：删除仓库 / Release 资产、切换仓库可见性前再次验证身份。默认开启。
    var dangerousActionAuthEnabled: Bool {
        get { (ud.object(forKey: "dangerousActionAuthEnabled") as? Bool) ?? true }
        set { objectWillChange.send(); ud.set(newValue, forKey: "dangerousActionAuthEnabled") }
    }

    /// 定向链接总开关：关闭后 PackageHubRedirect 插件不再把 GitHub 仓库链接映射到 PackageHub。
    /// 默认开启；同时写入共享配置供越狱插件读取。
    var redirectLinkEnabled: Bool {
        get {
            if let stored = ud.object(forKey: "redirectLinkEnabled") as? Bool {
                return stored
            }
            return RedirectLinkPreferences.enabled
        }
        set {
            objectWillChange.send()
            ud.set(newValue, forKey: "redirectLinkEnabled")
            RedirectLinkPreferences.setEnabled(newValue)
        }
    }

    /// 公开仓库下载是否优先走 GitHub 加速前缀（失败会自动回退直连）。默认关闭，由用户主动开启。
    var githubProxyEnabled: Bool {
        get { (ud.object(forKey: GitHubDownloadProxyConfig.enabledKey) as? Bool) ?? false }
        set { objectWillChange.send(); ud.set(newValue, forKey: GitHubDownloadProxyConfig.enabledKey) }
    }

    /// 用户可改写的加速前缀；实际使用时由 GitHubDownloadProxyConfig.normalizedPrefix 规范化。
    var githubProxyPrefix: String {
        get { ud.string(forKey: GitHubDownloadProxyConfig.prefixKey) ?? GitHubDownloadProxyConfig.defaultPrefix }
        set {
            objectWillChange.send()
            ud.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: GitHubDownloadProxyConfig.prefixKey)
        }
    }
}

/// GitHub 下载加速前缀配置。只做 URL 前缀拼接，不解析第三方页面，也不把 GitHub Token 发给第三方。
enum GitHubDownloadProxyConfig {
    static let enabledKey = "githubProxyEnabled"
    static let prefixKey = "githubProxyPrefix"
    static let defaultPrefix = "https://gh-proxy.com/"
    static let presetPrefixes = [
        "https://gh-proxy.com/",
        "https://gh-proxy.org/"
    ]

    static func normalizedPrefix(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: { $0.isWhitespace }) else { return nil }
        let lower = value.lowercased()
        // 只允许 HTTPS：明文 HTTP 会暴露下载内容并允许中间人篡改，不能作为加速前缀。
        if lower.hasPrefix("http://") { return nil }
        if !lower.hasPrefix("https://") {
            // 任何显式写出的其他协议（ftp://、file:// 等）都直接拒绝，避免拼成 https://ftp://... 钻过校验。
            if lower.contains("://") { return nil }
            value = "https://" + value
        }
        guard !value.contains("?"), !value.contains("#"),
              let comps = URLComponents(string: value),
              let scheme = comps.scheme?.lowercased(), scheme == "https",
              let host = comps.host, !host.isEmpty,
              comps.user == nil, comps.password == nil,
              comps.query == nil, comps.fragment == nil else { return nil }
        if !value.hasSuffix("/") { value += "/" }
        return value
    }

    static func proxiedURLString(original: String, prefix: String) -> String? {
        guard original.hasPrefix("https://github.com/") || original.hasPrefix("https://raw.githubusercontent.com/") else {
            return nil
        }
        guard let normalized = normalizedPrefix(prefix) else { return nil }
        return normalized + original
    }

    static var isEnabled: Bool {
        (UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? false
    }

    static var currentPrefix: String {
        let raw = UserDefaults.standard.string(forKey: prefixKey) ?? defaultPrefix
        return normalizedPrefix(raw) ?? defaultPrefix
    }
}

// MARK: - 配置备份

struct PackageHubBackupSettings: Codable {
    var appearanceMode: String
    var showRateLimit: Bool
    var cacheTTLMinutes: Int
    var autoVerify: Bool
    var autoOpenIPA: Bool
    var autoShareDeb: Bool
    var loggingEnabled: Bool
    var netdiskRepo: String?
    // 以下为 schemaVersion 2 新增；可选类型保证旧版 v1 备份仍能解码（缺失字段为 nil）。
    var githubProxyEnabled: Bool?
    var githubProxyPrefix: String?
    var appLockEnabled: Bool?
    // schemaVersion 2 后续补充的可选字段；旧备份缺失时为 nil，保持默认值。
    var dangerousActionAuthEnabled: Bool? = nil
}

struct PackageHubConfigBackup: Codable {
    var schemaVersion: Int
    var exportedAt: Date
    var sources: [RepoSource]
    var aliases: [String: String]
    var settings: PackageHubBackupSettings
}

/// 配置备份的集中校验器：导出走 schemaVersion 2，导入同时接受 v1/v2，
/// 对数量、长度、URL（仅 HTTPS）和代理前缀做严格校验，越界值拒绝而不是静默接受。
enum PackageHubBackupValidator {
    static let currentSchemaVersion = 2
    static let maxBackupBytes = 5 * 1024 * 1024
    static let maxSources = 100
    static let maxAliases = 5_000
    static let maxIconBytes = 512 * 1024
    static let maxNameLength = 120
    static let maxAliasKeyLength = 300
    static let maxAliasValueLength = 200
    static let maxCacheTTLMinutes = 7 * 24 * 60

    enum ValidationError: LocalizedError {
        case fileTooLarge
        case unsupportedSchema(Int)
        case tooManySources(Int)
        case tooManyAliases(Int)
        case invalidSource(String)
        case invalidAlias(String)
        case invalidSettings(String)

        var errorDescription: String? {
            switch self {
            case .fileTooLarge:
                return "备份文件过大（超过 5 MB）"
            case .unsupportedSchema(let v):
                return "不支持的备份版本：\(v)（当前支持 1–\(currentSchemaVersion)）"
            case .tooManySources(let n):
                return "备份包含过多软件源（\(n) 个，最多 \(maxSources) 个）"
            case .tooManyAliases(let n):
                return "备份包含过多别名（\(n) 条，最多 \(maxAliases) 条）"
            case .invalidSource(let reason):
                return "备份中的软件源无效：" + reason
            case .invalidAlias(let reason):
                return "备份中的别名数据无效：" + reason
            case .invalidSettings(let reason):
                return "备份中的设置项无效：" + reason
            }
        }
    }

    private static func hasControlCharacters(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
    }

    private static func isValidNetdiskRepo(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return parts.allSatisfy { !$0.isEmpty && $0.count <= 100 && $0.unicodeScalars.allSatisfy { allowed.contains($0) } }
    }

    /// 校验并返回可安全写入本机的规范化备份；任何不合法项都抛错，调用方不得部分导入。
    static func validate(_ backup: PackageHubConfigBackup) throws -> PackageHubConfigBackup {
        guard backup.schemaVersion >= 1 && backup.schemaVersion <= currentSchemaVersion else {
            throw ValidationError.unsupportedSchema(backup.schemaVersion)
        }
        guard backup.sources.count <= maxSources else {
            throw ValidationError.tooManySources(backup.sources.count)
        }
        guard backup.aliases.count <= maxAliases else {
            throw ValidationError.tooManyAliases(backup.aliases.count)
        }

        var seenPaths: Set<String> = []
        var seenSourceIDs: Set<UUID> = []
        var normalizedSources: [RepoSource] = []
        for (idx, var source) in backup.sources.enumerated() {
            guard seenSourceIDs.insert(source.id).inserted else {
                throw ValidationError.invalidSource("第 \(idx + 1) 个软件源的 ID 重复")
            }
            let name = source.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= maxNameLength, !hasControlCharacters(name) else {
                throw ValidationError.invalidSource("第 \(idx + 1) 个软件源名称无效")
            }
            let base = source.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let secure = SourceService.validatedSecureBase(base) else {
                throw ValidationError.invalidSource("第 \(idx + 1) 个软件源地址不是有效的 HTTPS 地址")
            }
            guard seenPaths.insert(secure.lowercased()).inserted else {
                throw ValidationError.invalidSource("包含重复的软件源地址：\(secure)")
            }
            if let icon = source.iconData, icon.count > maxIconBytes {
                throw ValidationError.invalidSource("第 \(idx + 1) 个软件源的图标数据过大")
            }
            source.label = name
            source.baseUrl = secure
            normalizedSources.append(source)
        }

        for (key, value) in backup.aliases {
            guard !key.isEmpty, key.count <= maxAliasKeyLength, !hasControlCharacters(key),
                  !value.isEmpty, value.count <= maxAliasValueLength, !hasControlCharacters(value) else {
                throw ValidationError.invalidAlias("包含超长或含控制字符的别名键值")
            }
        }

        let raw = backup.settings
        guard ["dark", "light", "system"].contains(raw.appearanceMode) else {
            throw ValidationError.invalidSettings("外观模式不受支持")
        }
        guard raw.cacheTTLMinutes >= 1, raw.cacheTTLMinutes <= maxCacheTTLMinutes else {
            throw ValidationError.invalidSettings("缓存时间超出 1–\(maxCacheTTLMinutes) 分钟范围")
        }
        if let repo = raw.netdiskRepo, !repo.isEmpty, !isValidNetdiskRepo(repo) {
            throw ValidationError.invalidSettings("默认网盘仓库名格式无效")
        }
        var settings = raw
        if let prefix = raw.githubProxyPrefix, !prefix.isEmpty {
            guard let normalized = GitHubDownloadProxyConfig.normalizedPrefix(prefix) else {
                throw ValidationError.invalidSettings("下载加速前缀无效（仅支持 HTTPS，且不能包含查询参数或账号信息）")
            }
            settings.githubProxyPrefix = normalized
        } else if raw.githubProxyEnabled == true {
            throw ValidationError.invalidSettings("开启了下载加速但未提供有效的 HTTPS 前缀")
        }
        if let mode = raw.netdiskRepo, mode.isEmpty { settings.netdiskRepo = nil }

        return PackageHubConfigBackup(
            schemaVersion: currentSchemaVersion,
            exportedAt: backup.exportedAt,
            sources: normalizedSources,
            aliases: backup.aliases,
            settings: settings
        )
    }
}

struct RateLimitInfo: Equatable {
    var limit: Int
    var remaining: Int
    var used: Int
    var reset: Date
    var resource: String?
}

@MainActor
final class RateLimitCenter: ObservableObject {
    static let shared = RateLimitCenter()

    @Published var info: RateLimitInfo?
    @Published var isLow = false

    private init() {}

    func update(from response: HTTPURLResponse) {
        guard let remainingStr = response.value(forHTTPHeaderField: "x-ratelimit-remaining"),
              let remaining = Int(remainingStr) else { return }
        let limit = Int(response.value(forHTTPHeaderField: "x-ratelimit-limit") ?? "") ?? info?.limit ?? 5000
        let used = Int(response.value(forHTTPHeaderField: "x-ratelimit-used") ?? "") ?? max(0, limit - remaining)
        let resetTs = TimeInterval(response.value(forHTTPHeaderField: "x-ratelimit-reset") ?? "") ?? Date().timeIntervalSince1970
        let resource = response.value(forHTTPHeaderField: "x-ratelimit-resource")
        info = RateLimitInfo(limit: limit, remaining: remaining, used: used, reset: Date(timeIntervalSince1970: resetTs), resource: resource)
        isLow = remaining < 100
    }
}