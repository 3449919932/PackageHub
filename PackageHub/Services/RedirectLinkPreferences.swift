import Foundation

/// 「定向链接」总开关与插件安装检测的共享配置：
/// 主 App 写入 UserDefaults 与共享 plist / CFPreferences（TrollStore/越狱环境下可写），
/// PackageHubRedirect 插件每次映射 GitHub 链接前读取该配置。
enum RedirectLinkPreferences {
    static let domain = "com.packagehub.redirect"
    static let enabledKey = "enabled"
    static let installedVersionKey = "installedVersion"
    static let sharedPlistPath = "/var/mobile/Library/Preferences/com.packagehub.redirect.plist"
    static let markerClassName = "PackageHubRedirectInstalledMarker"

    static var enabled: Bool {
        if let raw = CFPreferencesCopyValue(
            enabledKey as CFString,
            domain as CFString,
            kCFPreferencesAnyUser,
            kCFPreferencesAnyHost
        ), let number = raw as? NSNumber {
            return number.boolValue
        }
        if let raw = CFPreferencesCopyValue(
            enabledKey as CFString,
            domain as CFString,
            kCFPreferencesCurrentUser,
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

        // 合并写回，保留插件写入的 installedVersion 等字段，避免开关覆盖安装检测结果。
        var dict = (NSDictionary(contentsOfFile: sharedPlistPath) as? [String: Any]) ?? [:]
        dict[enabledKey] = enabled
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

    // MARK: - 插件安装检测

    /// 常见越狱注入目录（Rootless / RootHide / 传统越狱），文件存在也能证明已安装旧版插件。
    private static let installedDylibPaths = [
        "/var/jb/Library/MobileSubstrate/DynamicLibraries/PackageHubRedirect.dylib",
        "/var/jb/usr/lib/TweakInject/PackageHubRedirect.dylib",
        "/var/jb/usr/lib/DynamicLibraries/PackageHubRedirect.dylib",
        "/Library/MobileSubstrate/DynamicLibraries/PackageHubRedirect.dylib"
    ]

    /// 返回已安装插件的版本号；返回 nil 表示未检测到安装，返回空字符串表示检测到安装但版本未知（例如 0.2.2 或通过文件路径识别）。
    static var installedVersion: String? {
        if let version = sharedString(installedVersionKey), !version.isEmpty {
            return version
        }
        // 插件 0.2.3 起包含该标记类；如果它已注入 PackageHub 进程，直接判定已安装。
        if NSClassFromString(markerClassName) != nil {
            return "0.2.3"
        }
        for path in installedDylibPaths where FileManager.default.fileExists(atPath: path) {
            return ""
        }
        return nil
    }

    static var isInstalled: Bool {
        installedVersion != nil
    }

    private static func sharedString(_ key: String) -> String? {
        if let value = stringValue(CFPreferencesCopyValue(
            key as CFString,
            domain as CFString,
            kCFPreferencesAnyUser,
            kCFPreferencesAnyHost
        )) {
            return value
        }
        if let value = stringValue(CFPreferencesCopyValue(
            key as CFString,
            domain as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )) {
            return value
        }
        if let dict = NSDictionary(contentsOfFile: sharedPlistPath),
           let value = dict[key] as? String,
           !value.isEmpty {
            return value
        }
        return nil
    }

    private static func stringValue(_ raw: CFPropertyList?) -> String? {
        guard let raw = raw else { return nil }
        if let string = raw as? NSString {
            let value = string as String
            return value.isEmpty ? nil : value
        }
        return nil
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
        case .rootHide: return "PackageHubRedirect_0.2.3_iphoneos-arm64e"
        case .rootless: return "PackageHubRedirect_0.2.3_iphoneos-arm64"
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
