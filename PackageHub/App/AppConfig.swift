import Foundation
import SwiftUI

enum AppConfig {
    /// 在 https://github.com/settings/developers 创建一个 OAuth App（记得勾选 Enable Device Flow），
    /// 把 Client ID 填到这里；也可以直接在 App 的登录页 / 设置页里填写（保存在本机 UserDefaults）。
    static let defaultClientID = "Ov23li8DzZv6D6rMU7QP"

    static let apiBase = URL(string: "https://api.github.com")!
    static let apiVersion = "2022-11-28"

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

    /// 公开仓库下载是否优先走 GitHub 加速前缀（失败会自动回退直连）。
    var githubProxyEnabled: Bool {
        get { (ud.object(forKey: GitHubDownloadProxyConfig.enabledKey) as? Bool) ?? true }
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
        if !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") {
            value = "https://" + value
        }
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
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
        (UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? true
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
}

struct PackageHubConfigBackup: Codable {
    var schemaVersion: Int
    var exportedAt: Date
    var sources: [RepoSource]
    var aliases: [String: String]
    var settings: PackageHubBackupSettings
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