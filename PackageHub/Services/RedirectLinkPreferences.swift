import Foundation

/// 「定向链接」总开关的共享配置：
/// 主 App 写入 UserDefaults 与共享 plist / CFPreferences（TrollStore/越狱环境下可写），
/// PackageHubRedirect 插件每次映射 GitHub 链接前读取该配置。
enum RedirectLinkPreferences {
    static let domain = "com.packagehub.redirect"
    static let enabledKey = "enabled"
    static let sharedPlistPath = "/var/mobile/Library/Preferences/com.packagehub.redirect.plist"

    static var enabled: Bool {
        if let raw = CFPreferencesCopyValue(
            enabledKey as CFString,
            domain as CFString,
            kCFPreferencesAnyUser,
            kCFPreferencesAnyHost
        ), let number = raw as? NSNumber {
            return number.boolValue
        }
        if let dict = NSDictionary(contentsOfFile: sharedPlistPath),
           let number = dict[enabledKey] as? NSNumber {
            return number.boolValue
        }
        return true
    }

    static func setEnabled(_ enabled: Bool) {
        CFPreferencesSetValue(
            enabledKey as CFString,
            NSNumber(value: enabled),
            domain as CFString,
            kCFPreferencesAnyUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesSynchronize(domain as CFString, kCFPreferencesAnyUser, kCFPreferencesAnyHost)

        let dict: [String: Any] = [enabledKey: enabled]
        if let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) {
            try? data.write(to: URL(fileURLWithPath: sharedPlistPath), options: .atomic)
        }

        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.packagehub.redirect.settingsChanged" as CFString),
            nil,
            nil,
            true
        )
    }
}

/// 内置插件安装包信息（deb 文件作为 App 资源打包，不联网下载）。
enum RedirectPluginPackageKind: String, CaseIterable, Identifiable {
    case rootHide
    case rootless

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rootHide: return "RootHide 版（arm64e）"
        case .rootless: return "Rootless 版（arm64）"
        }
    }

    var subtitle: String {
        switch self {
        case .rootHide: return "Dopamine RootHide / iPhone arm64e 设备"
        case .rootless: return "无根越狱 / arm64 设备"
        }
    }

    var resourceBaseName: String {
        switch self {
        case .rootHide: return "PackageHubRedirect_0.2.2_iphoneos-arm64e"
        case .rootless: return "PackageHubRedirect_0.2.2_iphoneos-arm64"
        }
    }

    /// 把内置 deb 复制到 App 文稿目录后返回可分享的本地 URL。
    func preparedURL() -> URL? {
        guard let source = Bundle.main.url(forResource: resourceBaseName, withExtension: "deb") else {
            return nil
        }
        let fm = FileManager.default
        let dir = CacheStore.shared.documents.appendingPathComponent("PluginPackages", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(source.lastPathComponent)
        if fm.fileExists(atPath: dest.path) {
            try? fm.removeItem(at: dest)
        }
        do {
            try fm.copyItem(at: source, to: dest)
            return dest
        } catch {
            return source
        }
    }
}