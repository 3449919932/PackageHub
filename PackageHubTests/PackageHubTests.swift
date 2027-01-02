import XCTest
import SwiftUI
@testable import PackageHub

final class SourceParserTests: XCTestCase {
    func testParsesMultipleBlocksAndContinuationLines() {
        let text = """
        Package: com.example.a
        Version: 1.0
        Architecture: iphoneos-arm64
        Filename: debs/a.deb
        SHA256: aa
        Description: first line
         second line

        Package: com.example.b
        Version: 2.0
        Filename: debs/b.deb
        """
        let packages = SourceParser.parse(text)
        XCTAssertEqual(packages.count, 2)
        XCTAssertEqual(packages[0].name, "com.example.a")
        XCTAssertEqual(packages[0].version, "1.0")
        XCTAssertEqual(packages[0].architecture, "iphoneos-arm64")
        XCTAssertEqual(packages[0].filename, "debs/a.deb")
        XCTAssertEqual(packages[0].sha256 ?? "", "aa")
        XCTAssertEqual(packages[0].description ?? "", "first line\nsecond line")
        XCTAssertEqual(packages[1].name, "com.example.b")
        XCTAssertEqual(packages[1].architecture, "iphoneos-arm64")
    }

    func testHonorsMaxPackagesLimit() {
        let text = """
        Package: com.example.a
        Version: 1.0

        Package: com.example.b
        Version: 2.0

        Package: com.example.c
        Version: 3.0
        """
        XCTAssertEqual(SourceParser.parse(text, maxPackages: 1).count, 1)
        XCTAssertEqual(SourceParser.parse(text, maxPackages: 2).map(\.name), ["com.example.a", "com.example.b"])
    }
}

final class GunzipTests: XCTestCase {
    func testGzipRoundTrip() {
        let original = Data(String(repeating: "Package: com.example.a\nVersion: 1.0\n\n", count: 200).utf8)
        let compressed = SourceRepoContent.gzip(original)
        XCTAssertNotNil(compressed)
        XCTAssertEqual(gunzip(compressed!), original)
    }

    func testRejectsOutputBeyondLimit() {
        let original = Data(String(repeating: "A", count: 4096).utf8)
        let compressed = SourceRepoContent.gzip(original)
        XCTAssertNotNil(compressed)
        XCTAssertNil(gunzip(compressed!, maxOutputBytes: 1024))
    }

    func testRejectsInvalidInput() {
        XCTAssertNil(gunzip(Data()))
        XCTAssertNil(gunzip(Data([0x01, 0x02, 0x03, 0x04])))
        XCTAssertNil(gunzip(Data(repeating: 0x41, count: 128)))
    }
}

final class SourceDeletionPathTests: XCTestCase {
    func testAllowsSingleFileUnderDebs() {
        XCTAssertEqual(SourceDeletionStore.normalizedPath("debs/foo.deb"), "debs/foo.deb")
        XCTAssertEqual(SourceDeletionStore.normalizedPath("./debs/bar.ipa"), "debs/bar.ipa")
        XCTAssertEqual(SourceDeletionStore.normalizedPath("  debs/com.example_1.0_iphoneos-arm64.deb  "), "debs/com.example_1.0_iphoneos-arm64.deb")
    }

    func testRejectsTraversalHiddenAndNestedPaths() {
        let rejected = [
            "",
            "foo.deb",
            "debs/",
            "debs/../secret",
            "../debs/foo.deb",
            "debs/sub/foo.deb",
            ".github/workflows/x.yml",
            "debs/.hidden",
            "debs/-flag.deb",
            "debs\\foo.deb",
            "debs/%2e%2e/foo.deb",
            "debs/foo\nbar.deb"
        ]
        for raw in rejected {
            XCTAssertEqual(SourceDeletionStore.normalizedPath(raw), "", "应拒绝非法路径：\(raw)")
        }
    }
}

final class BackupValidationTests: XCTestCase {
    private func settings(
        appearance: String = "dark",
        proxyEnabled: Bool? = true,
        proxyPrefix: String? = "https://gh-proxy.com",
        appLock: Bool? = true
    ) -> PackageHubBackupSettings {
        PackageHubBackupSettings(
            appearanceMode: appearance,
            showRateLimit: true,
            cacheTTLMinutes: 30,
            autoVerify: true,
            autoOpenIPA: true,
            autoShareDeb: true,
            loggingEnabled: true,
            netdiskRepo: "3449919932/Files",
            githubProxyEnabled: proxyEnabled,
            githubProxyPrefix: proxyPrefix,
            appLockEnabled: appLock
        )
    }

    func testValidBackupV2RoundTrip() throws {
        let backup = PackageHubConfigBackup(
            schemaVersion: 2,
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            sources: [],
            aliases: ["k": "v"],
            settings: settings()
        )
        let validated = try PackageHubBackupValidator.validate(backup)
        XCTAssertEqual(validated.schemaVersion, 2)
        XCTAssertEqual(validated.settings.githubProxyPrefix, "https://gh-proxy.com/")
        XCTAssertEqual(validated.settings.githubProxyEnabled, true)
        XCTAssertEqual(validated.settings.appLockEnabled, true)
        XCTAssertEqual(validated.aliases["k"], "v")
        XCTAssertEqual(validated.settings.netdiskRepo, "3449919932/Files")
    }

    func testV1BackupDecodesWithoutNewFieldsAndUpgrades() throws {
        let json = """
        {"schemaVersion":1,"exportedAt":"2024-01-01T00:00:00Z","sources":[],"aliases":{},"settings":{"appearanceMode":"dark","showRateLimit":true,"cacheTTLMinutes":30,"autoVerify":true,"autoOpenIPA":true,"autoShareDeb":true,"loggingEnabled":true,"netdiskRepo":null}}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(PackageHubConfigBackup.self, from: Data(json.utf8))
        XCTAssertNil(backup.settings.githubProxyEnabled)
        XCTAssertNil(backup.settings.githubProxyPrefix)
        XCTAssertNil(backup.settings.appLockEnabled)
        let validated = try PackageHubBackupValidator.validate(backup)
        XCTAssertEqual(validated.schemaVersion, 2)
        XCTAssertEqual(validated.sources.count, 0)
    }

    func testDangerousActionAuthSettingDecodesAndRoundTrips() throws {
        let json = """
        {"schemaVersion":2,"exportedAt":"2026-12-28T00:00:00Z","sources":[],"aliases":{},"settings":{"appearanceMode":"dark","showRateLimit":true,"cacheTTLMinutes":30,"autoVerify":true,"autoOpenIPA":true,"autoShareDeb":true,"loggingEnabled":true,"netdiskRepo":null,"githubProxyEnabled":false,"githubProxyPrefix":null,"appLockEnabled":false,"dangerousActionAuthEnabled":false}}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(PackageHubConfigBackup.self, from: Data(json.utf8))
        XCTAssertEqual(backup.settings.dangerousActionAuthEnabled, false)
        let validated = try PackageHubBackupValidator.validate(backup)
        XCTAssertEqual(validated.settings.dangerousActionAuthEnabled, false)
        let old = try decoder.decode(PackageHubConfigBackup.self, from: Data("""
        {"schemaVersion":2,"exportedAt":"2026-12-28T00:00:00Z","sources":[],"aliases":{},"settings":{"appearanceMode":"dark","showRateLimit":true,"cacheTTLMinutes":30,"autoVerify":true,"autoOpenIPA":true,"autoShareDeb":true,"loggingEnabled":true,"netdiskRepo":null}}
        """.utf8))
        XCTAssertNil(old.settings.dangerousActionAuthEnabled)
    }

    func testRejectsInsecureSourceURL() {
        let source = RepoSource(label: "bad", baseUrl: "http://example.com/repo")
        let backup = PackageHubConfigBackup(
            schemaVersion: 2,
            exportedAt: Date(),
            sources: [source],
            aliases: [:],
            settings: settings(proxyEnabled: false, proxyPrefix: nil, appLock: false)
        )
        XCTAssertThrowsError(try PackageHubBackupValidator.validate(backup))
    }

    func testRejectsInvalidProxyPrefixAndSchema() {
        let badProxy = PackageHubConfigBackup(
            schemaVersion: 2,
            exportedAt: Date(),
            sources: [],
            aliases: [:],
            settings: settings(proxyEnabled: true, proxyPrefix: "http://gh-proxy.com")
        )
        XCTAssertThrowsError(try PackageHubBackupValidator.validate(badProxy))

        let badSchema = PackageHubConfigBackup(
            schemaVersion: 99,
            exportedAt: Date(),
            sources: [],
            aliases: [:],
            settings: settings(proxyEnabled: false, proxyPrefix: nil)
        )
        XCTAssertThrowsError(try PackageHubBackupValidator.validate(badSchema))
    }

    func testRejectsTooManyAliasesAndInvalidAppearance() {
        var aliases: [String: String] = [:]
        for i in 0..<(PackageHubBackupValidator.maxAliases + 1) {
            aliases["key\(i)"] = "value\(i)"
        }
        let tooMany = PackageHubConfigBackup(
            schemaVersion: 2,
            exportedAt: Date(),
            sources: [],
            aliases: aliases,
            settings: settings(proxyEnabled: false, proxyPrefix: nil)
        )
        XCTAssertThrowsError(try PackageHubBackupValidator.validate(tooMany))

        let badAppearance = PackageHubConfigBackup(
            schemaVersion: 2,
            exportedAt: Date(),
            sources: [],
            aliases: [:],
            settings: settings(appearance: "neon", proxyEnabled: false, proxyPrefix: nil)
        )
        XCTAssertThrowsError(try PackageHubBackupValidator.validate(badAppearance))
    }
}

final class DownloadQueueTests: XCTestCase {
    private func event(_ key: String) -> DownloadCompletion {
        DownloadCompletion(
            key: key,
            localURL: URL(fileURLWithPath: "/tmp/\(key)"),
            kind: .deb,
            trollStoreURL: nil,
            expectedSHA256: nil
        )
    }

    func testQueueIsFIFOAndDropsOverflow() {
        var queue = DownloadCompletionQueue(limit: 5)
        for i in 0..<7 {
            queue.enqueue(event("k\(i)"))
        }
        XCTAssertEqual(queue.count, 5)
        XCTAssertEqual(queue.items.map(\.key), ["k2", "k3", "k4", "k5", "k6"])
        let firstID = queue.first!.id
        queue.remove(id: firstID)
        XCTAssertEqual(queue.items.map(\.key), ["k3", "k4", "k5", "k6"])
    }

    func testQueueRemovesConsumedEvent() {
        var queue = DownloadCompletionQueue()
        let a = event("a")
        let b = event("b")
        queue.enqueue(a)
        queue.enqueue(b)
        queue.remove(id: a.id)
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(queue.first?.key, "b")
    }

    func testDiskEstimateAndOverflowGuard() {
        let margin: Int64 = 16 * 1024 * 1024
        XCTAssertEqual(DownloadManager.requiredDiskBytes(for: 100, factor: 2) ?? -1, 100 * 2 + margin)
        XCTAssertNil(DownloadManager.requiredDiskBytes(for: 0))
        XCTAssertNil(DownloadManager.requiredDiskBytes(for: -1))
        XCTAssertNil(DownloadManager.requiredDiskBytes(for: Int64.max, factor: 2))
    }
}

final class ReleaseAssetDisplayNameTests: XCTestCase {
    private func asset(name: String, label: String?, digest: String? = nil) -> ReleaseAsset {
        ReleaseAsset(
            id: 1,
            name: name,
            label: label,
            size: 1024,
            contentType: nil,
            digest: digest,
            downloadCount: nil,
            browserDownloadUrl: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    func testKeepsOriginalLabelWhenExtensionMatchesOrIsRecognized() {
        XCTAssertEqual(asset(name: "14.EFI.zip", label: "14 系统博通EFI.zip").displayName, "14 系统博通EFI.zip")
        XCTAssertEqual(asset(name: "app.bin", label: "工具.ipa").displayName, "工具.ipa")
        XCTAssertEqual(asset(name: "app.ipa", label: "relabel.deb").displayName, "relabel.deb")
    }

    func testFallsBackToNameWhenLabelLosesExtensionOrIsGarbage() {
        XCTAssertEqual(asset(name: "app.ipa", label: "v1.0").displayName, "app.ipa")
        XCTAssertEqual(asset(name: "app.ipa", label: "   ").displayName, "app.ipa")
        XCTAssertEqual(asset(name: "app.ipa", label: nil).displayName, "app.ipa")
        XCTAssertEqual(asset(name: "", label: "v1.0").displayName, "v1.0")
    }

    func testExpectedSHA256Parsing() {
        XCTAssertEqual(asset(name: "a.ipa", label: nil, digest: "sha256:ABCDEF").expectedSHA256, "abcdef")
        XCTAssertNil(asset(name: "a.ipa", label: nil, digest: "md5:123").expectedSHA256)
        XCTAssertNil(asset(name: "a.ipa", label: nil, digest: nil).expectedSHA256)
    }

    func testReleaseAssetLabelTruncationPreservesExtension() {
        let longName = String(repeating: "a", count: 200) + ".ipa"
        let label = GitHubAPI.releaseAssetLabel(for: longName)
        XCTAssertTrue(label.hasSuffix(".ipa"))
        XCTAssertLessThanOrEqual(label.count, 120)
        XCTAssertEqual(GitHubAPI.releaseAssetLabel(for: "short.deb"), "short.deb")
    }
}

final class ProxyAndSourceValidationTests: XCTestCase {
    func testProxyPrefixNormalizationAndHTTPSOnly() {
        XCTAssertEqual(GitHubDownloadProxyConfig.normalizedPrefix("https://gh-proxy.com"), "https://gh-proxy.com/")
        XCTAssertEqual(GitHubDownloadProxyConfig.normalizedPrefix("  gh-proxy.org  "), "https://gh-proxy.org/")
        XCTAssertNil(GitHubDownloadProxyConfig.normalizedPrefix("http://gh-proxy.com/"))
        XCTAssertNil(GitHubDownloadProxyConfig.normalizedPrefix("ftp://gh-proxy.com/"))
        XCTAssertNil(GitHubDownloadProxyConfig.normalizedPrefix("https://user:pass@gh-proxy.com/"))
        XCTAssertNil(GitHubDownloadProxyConfig.normalizedPrefix("https://gh-proxy.com/?url=x"))
        XCTAssertNil(GitHubDownloadProxyConfig.normalizedPrefix("https://gh-proxy.com/#frag"))
        XCTAssertNil(GitHubDownloadProxyConfig.normalizedPrefix("   "))
        XCTAssertNil(GitHubDownloadProxyConfig.normalizedPrefix("https://gh-proxy.com/bad path"))
    }

    func testProxyOnlyWrapsGitHubHosts() {
        XCTAssertEqual(
            GitHubDownloadProxyConfig.proxiedURLString(original: "https://github.com/a/b/releases/download/v1/a.ipa", prefix: "https://gh-proxy.com"),
            "https://gh-proxy.com/https://github.com/a/b/releases/download/v1/a.ipa"
        )
        XCTAssertEqual(
            GitHubDownloadProxyConfig.proxiedURLString(original: "https://raw.githubusercontent.com/a/b/main/x.zip", prefix: "https://gh-proxy.com/"),
            "https://gh-proxy.com/https://raw.githubusercontent.com/a/b/main/x.zip"
        )
        XCTAssertNil(GitHubDownloadProxyConfig.proxiedURLString(original: "http://github.com/a/b", prefix: "https://gh-proxy.com/"))
        XCTAssertNil(GitHubDownloadProxyConfig.proxiedURLString(original: "https://api.github.com/a/b", prefix: "https://gh-proxy.com/"))
        XCTAssertNil(GitHubDownloadProxyConfig.proxiedURLString(original: "https://github.com/a/b", prefix: "http://gh-proxy.com/"))
    }

    func testSourceBaseURLRequiresHTTPS() {
        XCTAssertEqual(SourceService.validatedSecureBase("https://example.com/repo/"), "https://example.com/repo")
        XCTAssertNil(SourceService.validatedSecureBase("http://example.com/repo"))
        XCTAssertNil(SourceService.validatedSecureBase("https://user:pass@example.com/repo"))
        XCTAssertNil(SourceService.validatedSecureBase("https://example.com/repo?x=1"))
        XCTAssertNil(SourceService.validatedSecureBase("https://example.com/repo#top"))
        XCTAssertNil(SourceService.validatedSecureBase("file:///etc/passwd"))
        XCTAssertNil(SourceService.validatedSecureBase(""))
    }

    func testOAuthScopeDeclared() {
        XCTAssertTrue(AppConfig.oauthScopes.contains("repo"))
        XCTAssertTrue(AppConfig.oauthScopes.contains("workflow"))
        XCTAssertTrue(AppConfig.oauthScopes.contains("delete_repo"))
    }
}

final class DownloadResumePersistenceTests: XCTestCase {
    func testPersistedRequestStripsAuthorizationBeforeSerialization() throws {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/owner/repo/releases/assets/123")!)
        req.setValue("Bearer super-secret-token", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        let persisted = PersistedURLRequest(req)
        XCTAssertTrue(persisted.needsAuth)
        XCTAssertNil(persisted.headers["Authorization"])
        XCTAssertEqual(persisted.headers["Accept"], "application/octet-stream")

        let data = try JSONEncoder().encode(persisted)
        let raw = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(raw.contains("super-secret-token"))
        let decoded = try JSONDecoder().decode(PersistedURLRequest.self, from: data)
        XCTAssertEqual(decoded.url, req.url?.absoluteString)
        XCTAssertTrue(decoded.needsAuth)
        XCTAssertEqual(decoded.headers["Accept"], "application/octet-stream")
    }

    func testPersistedPublicRequestRebuildsWithoutAuthorization() throws {
        var req = URLRequest(url: URL(string: "https://gh-proxy.com/https://github.com/owner/repo/releases/download/v1/app.ipa")!)
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let persisted = PersistedURLRequest(req)
        XCTAssertFalse(persisted.needsAuth)
        let rebuilt = try XCTUnwrap(persisted.buildRequest())
        XCTAssertEqual(rebuilt.url?.absoluteString, req.url?.absoluteString)
        XCTAssertEqual(rebuilt.value(forHTTPHeaderField: "Accept-Encoding"), "identity")
        XCTAssertNil(rebuilt.value(forHTTPHeaderField: "Authorization"))
    }

    func testResumeManifestRoundTripPreservesChunkAndValidatorData() throws {
        let request = PersistedURLRequest(URLRequest(url: URL(string: "https://example.com/app.ipa")!))
        let fallback = PersistedURLRequest(URLRequest(url: URL(string: "https://example.org/app.ipa")!))
        let pending = PendingDownload(
            key: "asset-1",
            relativePath: "Downloads/repo/v1/app.ipa",
            fileName: "app.ipa",
            kind: .ipa,
            trollStoreURL: nil,
            expectedSHA256: "abc",
            expectedSize: 4_194_304
        )
        let manifest = DownloadResumeManifest(
            key: pending.key,
            pending: pending,
            primaryRequest: request,
            fallbackRequest: fallback,
            total: 4_194_304,
            chunkCount: 4,
            expectedValidator: "etag:\"v1\"",
            directoryName: "resume-dir"
        )
        let data = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(DownloadResumeManifest.self, from: data)
        XCTAssertEqual(decoded.key, "asset-1")
        XCTAssertEqual(decoded.total, 4_194_304)
        XCTAssertEqual(decoded.chunkCount, 4)
        XCTAssertEqual(decoded.expectedValidator, "etag:\"v1\"")
        XCTAssertEqual(decoded.fallbackRequest?.url, "https://example.org/app.ipa")
        XCTAssertEqual(decoded.pending.fileName, "app.ipa")
    }

    func testDownloadPhasePausedIsDistinctFromFailed() {
        let paused = DownloadState(phase: .paused, progress: 0.5, receivedBytes: 5, totalBytes: 10)
        XCTAssertTrue(paused.phase == .paused)
        XCTAssertFalse(paused.phase == .downloading)
        XCTAssertNotEqual(paused.phase, .failed("x"))
    }

    func testFreshNonZeroChunkStartsAtZeroLocalBytes() {
        XCTAssertTrue(DownloadManager.shouldCreateChunkFile(existingBytes: 0))
        XCTAssertFalse(DownloadManager.shouldCreateChunkFile(existingBytes: 128))
    }

    func testFailedDownloadTaskPreservesRetryManifestAndMessage() throws {
        let pending = PendingDownload(
            key: "asset-9",
            relativePath: "Downloads/repo/v1/app.ipa",
            fileName: "app.ipa",
            kind: .ipa,
            trollStoreURL: nil,
            expectedSHA256: nil,
            expectedSize: 2_000_000
        )
        let manifest = DownloadResumeManifest(
            key: pending.key,
            pending: pending,
            primaryRequest: PersistedURLRequest(URLRequest(url: URL(string: "https://example.com/app.ipa")!)),
            fallbackRequest: nil,
            total: 2_000_000,
            chunkCount: 4,
            expectedValidator: nil,
            directoryName: "failed-dir"
        )
        let record = FailedDownloadTask(manifest: manifest, message: "network timeout")
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(FailedDownloadTask.self, from: data)
        XCTAssertEqual(decoded.manifest.pending.fileName, "app.ipa")
        XCTAssertEqual(decoded.manifest.chunkCount, 4)
        XCTAssertEqual(decoded.message, "network timeout")
    }

    func testRetryManifestKeepsValidatorForResume() {
        let pending = PendingDownload(
            key: "asset-10",
            relativePath: "Downloads/repo/v1/app.ipa",
            fileName: "app.ipa",
            kind: .ipa,
            trollStoreURL: nil,
            expectedSHA256: nil,
            expectedSize: 100
        )
        let manifest = DownloadResumeManifest(
            key: pending.key,
            pending: pending,
            primaryRequest: PersistedURLRequest(URLRequest(url: URL(string: "https://example.com/app.ipa")!)),
            fallbackRequest: nil,
            total: 100,
            chunkCount: 1,
            expectedValidator: "etag:\"old\"",
            directoryName: "dir"
        )
        let retry = DownloadManager.retryManifest(from: manifest)
        XCTAssertEqual(retry.expectedValidator, manifest.expectedValidator)
        XCTAssertEqual(retry.directoryName, manifest.directoryName)
        XCTAssertEqual(retry.pending.fileName, manifest.pending.fileName)
    }
}

final class RepoNameRulesTests: XCTestCase {
    func testAcceptsValidRepositoryNames() {
        XCTAssertEqual(RepoNameRules.normalized("  PackageHub  "), "PackageHub")
        XCTAssertEqual(RepoNameRules.normalized("my-repo_1.0"), "my-repo_1.0")
        XCTAssertEqual(RepoNameRules.normalized(".github"), ".github")
    }

    func testRejectsInvalidRepositoryNames() {
        XCTAssertNil(RepoNameRules.normalized(""))
        XCTAssertNil(RepoNameRules.normalized("   "))
        XCTAssertNil(RepoNameRules.normalized("."))
        XCTAssertNil(RepoNameRules.normalized(".."))
        XCTAssertNil(RepoNameRules.normalized("bad name"))
        XCTAssertNil(RepoNameRules.normalized("a/b"))
        XCTAssertNil(RepoNameRules.normalized("中文仓库"))
        XCTAssertNil(RepoNameRules.normalized(String(repeating: "a", count: 101)))
    }

    @MainActor
    func testUpdateRepositoryTarget() {
        XCTAssertEqual(AppUpdateChecker.repository.fullName, "3449919932/PackageHub")
        XCTAssertFalse(AppUpdateChecker.repository.isPrivate)
    }
}

final class SettingsRenderTests: XCTestCase {
    @MainActor
    func testSettingsMenuMountsWithoutBuildingAllDestinations() {
        let root = SettingsView()
            .environmentObject(AuthManager())
            .environmentObject(AppSettings())
            .environmentObject(RateLimitCenter.shared)
            .environmentObject(AppUpdateChecker())
        let host = UIHostingController(rootView: root)
        host.loadViewIfNeeded()
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()
        XCTAssertNotNil(host.view)
    }
}
final class ReadmeMarkdownParserTests: XCTestCase {
    func testParsesTwoColumnMarkdownTableAsSingleBlock() {
        let text = """
        ## 命令引用

        | 旗帜 | 描述 |
        | --- | --- |
        | `-d`, `--device <id>` | 当多个设备连接时，目标锁定 Android 串口或 WDA 地址。 |
        | `--json` | 在 stdout 上对每个命令和错误都输出严格的 JSON。 |

        普通段落。
        """
        let blocks = ReadmeMarkdownParser.parse(text)
        guard blocks.count == 3 else {
            return XCTFail("应解析为标题、表格、段落三个块，实际：\(blocks.count)")
        }
        if case .heading(let title, let level) = blocks[0] {
            XCTAssertEqual(title, "命令引用")
            XCTAssertEqual(level, 2)
        } else {
            XCTFail("第一个块应是标题")
        }
        guard case .table(let header, let rows, let alignments) = blocks[1] else {
            return XCTFail("第二个块应是表格")
        }
        XCTAssertEqual(header, ["旗帜", "描述"])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0][0], "`-d`, `--device <id>`")
        XCTAssertEqual(rows[0][1], "当多个设备连接时，目标锁定 Android 串口或 WDA 地址。")
        XCTAssertEqual(alignments, [.leading, .leading])
        if case .paragraph(let content) = blocks[2] {
            XCTAssertEqual(content, "普通段落。")
        } else {
            XCTFail("第三个块应是段落")
        }
    }

    func testParsesAlignmentAndEscapedPipesInFourColumnTable() {
        let text = """
        | Metric | TypeScript | Rust | Blood |
        | :--- | ---: | :---: | --- |
        | 启动耗时 | 13.24 ms | 1.76 ms | 1.17 ms |
        | 备注 `a \\| b` | x | y | z |
        """
        let blocks = ReadmeMarkdownParser.parse(text)
        guard blocks.count == 1, case .table(let header, let rows, let alignments) = blocks[0] else {
            return XCTFail("应解析为一个四列表格")
        }
        XCTAssertEqual(header, ["Metric", "TypeScript", "Rust", "Blood"])
        XCTAssertEqual(alignments, [.leading, .trailing, .center, .leading])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0][3], "1.17 ms")
        XCTAssertEqual(rows[1][0], "备注 `a | b`")
    }

    @MainActor
    func testTableRenderingDoesNotCrash() {
        let text = """
        | 旗帜 | 描述 |
        | --- | --- |
        | `-d` | 锁定设备 |
        """
        let view = MarkdownReadmeView(text: text, owner: "lusor-ai", repoName: "blood-phone")
            .environmentObject(AuthManager())
        let host = UIHostingController(rootView: view)
        host.loadViewIfNeeded()
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()
        XCTAssertNotNil(host.view)
    }

    func testPreviewStripsTablePipes() {
        let preview = ReadmePreviewFormatter.plainText(from: "| Flag | Desc |\n| --- | --- |\n| `-d` | 设备 |")
        XCTAssertFalse(preview.contains("---"))
        XCTAssertTrue(preview.contains("Flag · Desc"))
    }
}

final class ReadmeTranslationProtectionTests: XCTestCase {
    func testRestoresNestedLinkedBadgesAndHTMLImagesInReverseOrder() {
        let original = """
        <img src="https://example.com/banner.png" alt="Banner">

        [![Support Refract on Ko-fi](https://img.shields.io/badge/Ko--fi-Support-FF5E5B?logo=ko-fi)](https://ko-fi.com/mixid_mbb)

        <img src="img/local.png" alt="Local">
        """
        let (protected, replacements) = ReadmeTranslationService.protectStructure(in: original)
        XCTAssertFalse(protected.contains("shields.io"))
        XCTAssertFalse(protected.contains("example.com"))
        XCTAssertFalse(protected.contains("<img"))
        let restored = ReadmeTranslationService.restoreStructure(protected, replacements: replacements)
        XCTAssertEqual(restored, original)
    }

    func testRestoresWhenTranslationKeepsTokens() {
        let original = "[![Badge](https://img.shields.io/badge/a-b?logo=x)](https://example.com/link)"
        let (protected, replacements) = ReadmeTranslationService.protectStructure(in: original)
        let translated = "翻译占位：" + protected
        let restored = ReadmeTranslationService.restoreStructure(translated, replacements: replacements)
        XCTAssertEqual(restored, "翻译占位：" + original)
    }
}
