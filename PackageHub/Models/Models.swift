import Foundation

struct GitHubUser: Codable, Equatable {
    let id: Int64
    let login: String
    var name: String?
    var avatarUrl: String?
    var htmlUrl: String?
    var bio: String?
    var publicRepos: Int?
    var followers: Int?
    var following: Int?
}

struct Repo: Codable, Identifiable, Equatable, Hashable {
    let id: Int64
    let name: String
    let fullName: String
    let htmlUrl: String?
    let description: String?
    let isPrivate: Bool
    let updatedAt: Date
    let defaultBranch: String?
    let stargazersCount: Int?
    let forksCount: Int?
    let language: String?

    enum CodingKeys: String, CodingKey {
        case id, name, fullName, htmlUrl, description
        case isPrivate = "private"
        case updatedAt, defaultBranch
        case stargazersCount, forksCount, language
    }

    var ownerName: String {
        let parts = fullName.split(separator: "/")
        return parts.first.map(String.init) ?? ""
    }
}

enum RepoNameRules {
    /// GitHub 仓库名只允许字母、数字和 - . _，且不能为空或为路径占位符。
    static func normalized(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 100, value != ".", value != ".." else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return value
    }
}

enum PackageType: String, Codable {
    case deb
    case ipa
    case other

    init(filename: String) {
        let lower = filename.lowercased()
        if lower.hasSuffix(".deb") {
            self = .deb
        } else if lower.hasSuffix(".ipa") {
            self = .ipa
        } else {
            self = .other
        }
    }

    var label: String {
        switch self {
        case .deb: return "deb"
        case .ipa: return "ipa"
        case .other: return "其他"
        }
    }
}

struct ReleaseAsset: Codable, Identifiable, Equatable, Hashable {
    let id: Int64
    let name: String
    let label: String?
    let size: Int64
    let contentType: String?
    let digest: String?
    let downloadCount: Int?
    let browserDownloadUrl: String?
    let createdAt: Date
    let updatedAt: Date

    /// 常见文件扩展名：用于判断 label 是否保留有效扩展名，避免外部工具写入的任意 label 覆盖真实文件名。
    private static let recognizedExtensions: Set<String> = [
        "ipa", "deb", "zip", "apk", "app", "dmg", "pkg",
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "svg",
        "pdf", "txt", "md", "rtf", "csv", "json", "xml", "plist",
        "mp4", "mov", "m4v", "avi", "mkv", "mp3", "m4a", "wav", "flac",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx",
        "rar", "7z", "tar", "gz", "bz2", "xz", "lz4", "sh", "py", "js", "swift"
    ]

    /// GitHub 会改写资产 name（中文/空格会被规范化），label 用来保存并展示原始文件名。
    /// 但 label 是自由文本：外部工具可能写成 "v1.0" 或超长截断后丢掉扩展名。
    /// 因此只有在 label 与 name 扩展名一致、或 label 自身带可识别的文件扩展名时，才使用 label；
    /// 否则回退到 name，保证 packageType 能正确识别 ipa/deb 等类型，不会因错误识别而走错安装/打开流程。
    var displayName: String {
        let value = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty else { return name }
        let labelExt = (value as NSString).pathExtension.lowercased()
        let nameExt = (name as NSString).pathExtension.lowercased()
        if nameExt.isEmpty { return value }
        if labelExt == nameExt { return value }
        if !labelExt.isEmpty && Self.recognizedExtensions.contains(labelExt) { return value }
        return name
    }

    var packageType: PackageType { PackageType(filename: displayName) }

    var expectedSHA256: String? {
        guard let d = digest, d.lowercased().hasPrefix("sha256:") else { return nil }
        return String(d.dropFirst("sha256:".count)).lowercased()
    }
}

struct Release: Codable, Identifiable, Equatable, Hashable {
    let id: Int64
    let tagName: String
    let name: String?
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let createdAt: Date
    let publishedAt: Date?
    let assets: [ReleaseAsset]
}

struct CachedRepoList: Codable {
    var repos: [Repo]
    var fetchedAt: Date
    var nextPage: Int?
    var login: String?
}

struct CachedReleases: Codable {
    var releases: [Release]
    var fetchedAt: Date
    var etag: String?
}

struct RepoSource: Codable, Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var label: String
    var baseUrl: String
    var addedAt: Date = Date()
    /// 软件源真实图标（CydiaIcon.png）的本地缓存，列表直接显示，离线也能看。
    var iconData: Data? = nil
}

struct SourcePackage: Codable, Identifiable, Equatable, Hashable {
    let name: String
    let version: String
    let architecture: String
    let filename: String
    let sha256: String?
    let description: String?
    let section: String?
    let fields: [String: String]

    var id: String { "\(name)|\(version)|\(architecture)|\(filename)" }
}

struct CachedSourcePackages: Codable {
    var packages: [SourcePackage]
    var fetchedAt: Date
}

struct DeviceCodeInfo: Codable, Equatable {
    let deviceCode: String
    let userCode: String
    let verificationUri: String
    let expiresIn: Int
    let interval: Int
}