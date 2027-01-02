import SwiftUI
import Foundation
import UniformTypeIdentifiers

@MainActor
final class AppUpdateChecker: ObservableObject {
    static let releasePageURL = URL(string: "https://github.com/3449919932/PackageHub/releases/tag/ci-latest")!
    static let repository = Repo(
        id: 0,
        name: "PackageHub",
        fullName: "3449919932/PackageHub",
        htmlUrl: "https://github.com/3449919932/PackageHub",
        description: nil,
        isPrivate: false,
        updatedAt: Date(timeIntervalSince1970: 0),
        defaultBranch: "main",
        stargazersCount: nil,
        forksCount: nil,
        language: nil
    )

    @Published private(set) var isChecking = false
    @Published private(set) var latestRelease: Release?
    @Published private(set) var latestAsset: ReleaseAsset?
    @Published private(set) var errorMessage: String?
    @Published private(set) var hasChecked = false
    @Published private(set) var hasUpdate = false

    private var didAutoCheck = false

    var latestDate: Date? {
        latestAsset?.updatedAt ?? latestRelease?.publishedAt ?? latestRelease?.createdAt
    }

    var currentBuildDate: Date? { Bundle.main.buildTime }

    func check(token: String?, force: Bool = false) async {
        if !force && didAutoCheck { return }
        guard !isChecking else { return }
        guard let token = token, !token.isEmpty else {
            errorMessage = "登录 GitHub 后可检查更新"
            hasChecked = true
            return
        }
        didAutoCheck = true
        isChecking = true
        errorMessage = nil
        defer {
            isChecking = false
            hasChecked = true
        }
        do {
            let release = try await GitHubAPI(token: token)
                .releaseByTag(owner: "3449919932", repo: "PackageHub", tag: "ci-latest")
            guard let release = release else {
                latestRelease = nil
                latestAsset = nil
                hasUpdate = false
                errorMessage = "暂时没有可用的 Release"
                return
            }
            let ipa = release.assets.first { $0.name.lowercased().hasSuffix(".ipa") }
            latestRelease = release
            latestAsset = ipa
            let latest = ipa?.updatedAt ?? release.publishedAt ?? release.createdAt
            if let current = currentBuildDate {
                hasUpdate = latest.timeIntervalSince(current) > 120
            } else {
                hasUpdate = true
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var auth: AuthManager
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var update: AppUpdateChecker

    @State private var didRefreshProfile = false

    var body: some View {
        NavigationView {
            ZStack {
                GlassBackdrop()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        SettingsAccountSecuritySection()
                        appearanceCard
                        settingsMenu
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 36)
                }
            }
            .navigationTitle("设置")
            .task {
                if !didRefreshProfile {
                    didRefreshProfile = true
                    await auth.refreshProfile()
                }
                await update.check(token: auth.token)
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var appearanceCard: some View {
        settingsCard(
            "外观",
            footer: "深色为默认玻璃风格；浅色使用浅色背景；跟随系统会随设备外观自动切换。"
        ) {
            Picker("外观模式", selection: $settings.appearanceMode) {
                ForEach(AppAppearanceMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
        }
    }

    private var settingsMenu: some View {
        settingsCard("常用") {
            SettingsMenuLink(
                icon: "arrow.down.circle.fill",
                title: "下载、缓存与备份",
                subtitle: "加速前缀 · 缓存 · 本地存储 · 备份恢复",
                destination: AnyView(SettingsDownloadCachePage())
            )
            rowDivider()
            SettingsMenuLink(
                icon: "arrow.triangle.2.circlepath",
                title: "软件更新与关于",
                subtitle: updateSubtitle,
                destination: AnyView(SettingsUpdatePage())
            )
            rowDivider()
            SettingsMenuLink(
                icon: "arrow.up.right.square.fill",
                title: "定向链接",
                subtitle: redirectSubtitle,
                destination: AnyView(SettingsRedirectLinkPage())
            )
            rowDivider()
            SettingsMenuLink(
                icon: "hammer.fill",
                title: "开发者与日志",
                subtitle: "OAuth Client ID · 运行日志",
                destination: AnyView(SettingsDeveloperLogPage())
            )
        }
    }

    private var updateSubtitle: String {
        if update.isChecking { return "正在检查更新…" }
        if update.hasUpdate { return "发现新版本" }
        if update.hasChecked, update.errorMessage != nil { return "检查更新失败，点开重试" }
        return "当前版本 \(Bundle.main.shortVersion) (\(Bundle.main.buildNumber))"
    }

    private var redirectSubtitle: String {
        settings.redirectLinkEnabled ? "已开启 · GitHub 链接跳转 PackageHub" : "已关闭"
    }
}

// MARK: - 二级设置页面

private struct SettingsPageScaffold<Content: View>: View {
    let title: String
    let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        ZStack {
            GlassBackdrop()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    content
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 36)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SettingsAccountSecuritySection: View {
    @EnvironmentObject var auth: AuthManager
    @EnvironmentObject var settings: AppSettings

    @State private var showLogoutConfirm = false
    @State private var lockWorking = false
    @State private var lockStatus: String?
    @State private var lockError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            accountCard
            securityCard
        }
        .confirmationDialog("确定退出登录？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { auth.logout() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会删除 Keychain 里的令牌并清空元数据缓存")
        }
    }

    private var accountCard: some View {
        settingsCard(
            "GitHub 账号",
            footer: "登录申请的 OAuth 范围为 repo / workflow / delete_repo：源码 zip 自动解压需要 workflow，删除项目需要 delete_repo。旧登录如果提示权限不足，退出登录后重新登录即可授予新权限。"
        ) {
            profileRow
            rowDivider()
            actionRow(icon: "rectangle.portrait.and.arrow.right", title: "退出登录", tint: .red, iconTint: .red) {
                showLogoutConfirm = true
            }
        }
    }

    private var securityCard: some View {
        settingsCard(
            "安全",
            footer: "应用锁：每次重新进入 App 或从后台回来都需要通过 Face ID / 触控 ID 或锁屏密码解锁，关闭应用锁同样需要先验证。危险操作验证：删除仓库、删除 Release 资产、切换仓库公开/私有前再次验证身份，默认开启；关闭后这些操作只保留确认弹窗。"
        ) {
            HStack(spacing: 11) {
                iconTitle("faceid", "应用锁")
                Spacer()
                if lockWorking {
                    ProgressView().scaleEffect(0.75)
                }
                Toggle("", isOn: appLockBinding)
                    .labelsHidden()
                    .tint(GlassTheme.accent)
                    .disabled(lockWorking)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            rowDivider()
            toggleRow(icon: "lock.shield", title: "危险操作需要再次验证身份", isOn: $settings.dangerousActionAuthEnabled)

            if let msg = lockStatus {
                rowDivider()
                statusRow(icon: "checkmark.circle.fill", text: msg, color: .green)
            }
            if let err = lockError {
                rowDivider()
                statusRow(icon: "exclamationmark.triangle.fill", text: err, color: .orange)
            }
        }
    }

    private var appLockBinding: Binding<Bool> {
        Binding(
            get: { settings.appLockEnabled },
            set: { newValue in
                requestAppLockChange(enable: newValue)
            }
        )
    }

    private func requestAppLockChange(enable: Bool) {
        guard !lockWorking else { return }
        lockStatus = nil
        lockError = nil
        guard AppLockAuth.canAuthenticate() else {
            lockError = "请先在系统设置里设置锁屏密码和面容 / 触控 ID"
            return
        }
        lockWorking = true
        AppLockAuth.authenticate(reason: enable ? "开启 PackageHub 应用锁" : "关闭 PackageHub 应用锁") { success, errorMessage in
            lockWorking = false
            if success {
                settings.appLockEnabled = enable
                lockStatus = enable ? "应用锁已开启，下次启动或从后台回来时需要解锁" : "应用锁已关闭"
            } else if let errorMessage = errorMessage {
                lockError = errorMessage
            }
        }
    }

    private var profileRow: some View {
        let user = auth.user
        let login = user?.login ?? "已登录"
        let trimmedName = (user?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? login : trimmedName
        let bio = (user?.bio ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        return HStack(alignment: .top, spacing: 12) {
            avatarView
            VStack(alignment: .leading, spacing: 3) {
                Text(displayName)
                    .font(.headline)
                    .lineLimit(1)
                if displayName != login {
                    Text("@\(login)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if !bio.isEmpty {
                    Text(bio)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(3)
                }
                if let u = user, u.publicRepos != nil || u.followers != nil || u.following != nil {
                    HStack(spacing: 10) {
                        if let repos = u.publicRepos {
                            Text("仓库 \(repos)")
                        }
                        if let followers = u.followers {
                            Text("关注者 \(followers)")
                        }
                        if let following = u.following {
                            Text("正在关注 \(following)")
                        }
                    }
                    .font(.caption2)
                    .foregroundColor(.secondary)
                }
                if let urlStr = user?.htmlUrl, let url = URL(string: urlStr) {
                    Button {
                        SchemeHandler.openInSafari(url)
                    } label: {
                        Label("打开 GitHub 主页", systemImage: "safari")
                            .font(.caption)
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
    }

    @ViewBuilder
    private var avatarView: some View {
        if let urlStr = auth.user?.avatarUrl, let url = URL(string: urlStr) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                case .failure(_):
                    avatarFallback
                case .empty:
                    ZStack {
                        Color(.secondarySystemBackground)
                        ProgressView()
                    }
                @unknown default:
                    avatarFallback
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.accentColor.opacity(0.25), lineWidth: 1))
        } else {
            avatarFallback
        }
    }

    private var avatarFallback: some View {
        ZStack {
            Circle()
                .fill(Color.accentColor.opacity(0.15))
                .frame(width: 56, height: 56)
            Image(systemName: "person.fill")
                .font(.title2)
                .foregroundColor(.accentColor)
        }
    }
}

private struct SettingsDownloadCachePage: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var rateLimit: RateLimitCenter

    @State private var proxyPrefix: String = ""

    var body: some View {
        SettingsPageScaffold(title: "下载、缓存与备份") {
            VStack(alignment: .leading, spacing: 22) {
                downloadCard
                apiCard
                SettingsStorageSection()
                SettingsBackupSection()
            }
        }
        .task {
            if proxyPrefix.isEmpty {
                proxyPrefix = settings.githubProxyPrefix
            }
        }
        .onChange(of: proxyPrefix) { newValue in
            settings.githubProxyPrefix = newValue
        }
    }

    private var downloadCard: some View {
        settingsCard(
            "下载行为",
            footer: "ipa 下载后弹出系统分享面板，选择 TrollStore 安装，不再依赖 apple-magnifier://。自动安装/自动分享前强制校验 SHA256（即使关闭下方预校验开关也不会绕过）；校验不匹配、缺少期望摘要或失败时只提示并阻断自动流程。加速前缀默认关闭：本地网络直连 GitHub 有时很慢，公开仓库下载慢时建议开启。开启后仅公开仓库的 Release 附件和源码 ZIP 优先走 HTTPS 加速前缀（只拼接原始链接，不会把 GitHub Token 发给第三方，文件经第三方转发）；失败会自动回退官方直连，私有仓库始终直连官方 API。"
        ) {
            toggleRow(icon: "checkmark.seal", title: "下载后自动校验 SHA256", isOn: $settings.autoVerify)
            rowDivider()
            toggleRow(icon: "shippingbox", title: "ipa 下载后弹出 TrollStore 安装面板", isOn: $settings.autoOpenIPA)
            rowDivider()
            toggleRow(icon: "square.and.arrow.up", title: "deb 下载后分享 Sileo", isOn: $settings.autoShareDeb)
            rowDivider()
            toggleRow(icon: "bolt.horizontal.circle", title: "公开仓库下载走 GitHub 加速前缀", isOn: $settings.githubProxyEnabled)
            if settings.githubProxyEnabled {
                rowDivider()
                proxyPrefixEditor
            }
        }
    }

    private var proxyPrefixEditor: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("加速前缀")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
            TextField("https://gh-proxy.com/", text: $proxyPrefix)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .keyboardType(.URL)
                .font(.subheadline)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(.tertiarySystemFill))
                )
            HStack(spacing: 8) {
                ForEach(GitHubDownloadProxyConfig.presetPrefixes, id: \.self) { prefix in
                    let host = URL(string: prefix)?.host ?? prefix
                    Button {
                        proxyPrefix = prefix
                        settings.githubProxyPrefix = prefix
                    } label: {
                        Text(host)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(GlassTheme.accent.opacity(0.12)))
                            .foregroundColor(GlassTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
                Button("恢复默认") {
                    proxyPrefix = GitHubDownloadProxyConfig.defaultPrefix
                    settings.githubProxyPrefix = GitHubDownloadProxyConfig.defaultPrefix
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
            }
            if let normalized = GitHubDownloadProxyConfig.normalizedPrefix(proxyPrefix) {
                Label("当前生效：\(normalized)", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundColor(.green)
                    .lineLimit(1)
            } else {
                Label("前缀格式无效（仅支持 HTTPS，不能含账号信息或查询参数）；公开仓库将直接走官方直连", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundColor(.orange)
            }
            Text("把 HTTPS 前缀拼在 https://github.com/... 原链接前面；仅允许 https://，且不允许带账号信息、query 或 fragment。")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var apiCard: some View {
        settingsCard("API 与缓存") {
            toggleRow(icon: "gauge", title: "显示 API 剩余配额", isOn: $settings.showRateLimit)
            if settings.showRateLimit, let info = rateLimit.info {
                rowDivider()
                HStack(spacing: 8) {
                    Text("剩余 \(info.remaining) / \(info.limit)")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Text("重置于 \(Fmt.dateTime(info.reset))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            rowDivider()
            HStack(spacing: 11) {
                iconTitle("clock.arrow.circlepath", "元数据缓存过期")
                Spacer()
                Picker("元数据缓存过期时间", selection: $settings.cacheTTLMinutes) {
                    ForEach([10, 30, 60, 120, 360], id: \.self) { minutes in
                        Text(ttlLabel(minutes)).tag(minutes)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }
}

private struct SettingsUpdatePage: View {
    @EnvironmentObject var auth: AuthManager
    @EnvironmentObject var update: AppUpdateChecker

    var body: some View {
        SettingsPageScaffold(title: "软件更新与关于") {
            VStack(alignment: .leading, spacing: 22) {
                updateCard
                SettingsAboutSection()
            }
        }
        .task {
            if !update.hasChecked, !update.isChecking {
                await update.check(token: auth.token, force: true)
            }
        }
    }

    private var updateCard: some View {
        settingsCard(
            "软件更新",
            footer: "更新来源为 GitHub 仓库 3449919932/PackageHub 的 ci-latest Release。下载完成后会自动校验 SHA256 并弹出系统分享面板，选择 TrollStore 即可安装。"
        ) {
            Button {
                Task { await update.check(token: auth.token, force: true) }
            } label: {
                HStack(spacing: 11) {
                    iconTitle("arrow.triangle.2.circlepath", "检查更新")
                    Spacer()
                    if update.isChecking {
                        ProgressView().scaleEffect(0.75)
                    } else if update.hasUpdate {
                        Text("发现新版本")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.orange)
                    } else if update.hasChecked && update.errorMessage == nil {
                        Text("已是最新")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(update.isChecking)

            if let msg = update.errorMessage {
                rowDivider()
                statusRow(icon: "exclamationmark.triangle.fill", text: msg, color: .red)
            } else if update.hasUpdate, let asset = update.latestAsset, let release = update.latestRelease {
                rowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("发现新的全量包")
                        .font(.subheadline.weight(.semibold))
                    if let date = update.latestDate {
                        Text("构建于 \(Fmt.dateTime(date)) · \(asset.displayName) · \(Fmt.bytes(asset.size))")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    AppUpdateDownloadControl(asset: asset, release: release)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }
}

private struct SettingsStoragePage: View {
    var body: some View {
        SettingsPageScaffold(title: "本地存储") {
            SettingsStorageSection()
        }
    }
}

private struct SettingsBackupSection: View {
    @EnvironmentObject var settings: AppSettings

    @State private var backupShareItem: ShareSheetItem?
    @State private var showImporter = false
    @State private var pendingImport: PackageHubConfigBackup?
    @State private var backupStatus: String?
    @State private var backupError: String?

    var body: some View {
        backupCard
        .sheet(item: $backupShareItem) { item in
            ShareSheet(items: [item.url])
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .confirmationDialog(
            "导入配置备份？",
            isPresented: Binding(
                get: { pendingImport != nil },
                set: { if !$0 { pendingImport = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("覆盖当前配置", role: .destructive) { confirmImportBackup() }
            Button("取消", role: .cancel) { pendingImport = nil }
        } message: {
            Text(importSummary(pendingImport))
        }
    }

    private var backupCard: some View {
        settingsCard(
            "备份与恢复",
            footer: "备份文件是 JSON（schemaVersion 2），包含软件源列表（仅 HTTPS、最多 100 个）、包别名（最多 5000 条）以及外观/缓存/下载/日志/加速前缀/应用锁/危险操作验证设置，不包含 GitHub 登录令牌。导入同时兼容 v1/v2：先校验文件大小（≤5 MB）和全部字段，再弹出确认覆盖；修改应用锁设置前还会要求本地身份验证。"
        ) {
            actionRow(icon: "square.and.arrow.up", title: "导出配置备份", trailingText: "JSON") {
                exportConfig()
            }
            rowDivider()
            actionRow(icon: "square.and.arrow.down", title: "导入配置备份", trailingText: "覆盖恢复") {
                backupError = nil
                backupStatus = nil
                showImporter = true
            }
            if let status = backupStatus {
                rowDivider()
                statusRow(icon: "checkmark.circle.fill", text: status, color: .green)
            }
            if let err = backupError {
                rowDivider()
                statusRow(icon: "exclamationmark.triangle.fill", text: err, color: .red)
            }
            rowDivider()
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.orange)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text("源码备份提醒")
                        .font(.footnote.weight(.semibold))
                    Text("iOS 源码已保存在 GitHub 公开仓库；Android 目前只有 APK，还没有工程源码。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    private func importSummary(_ backup: PackageHubConfigBackup?) -> String {
        guard let b = backup else {
            return "将用备份替换当前软件源列表、包别名和本地设置，不会退出 GitHub 登录。"
        }
        let proxyDesc: String
        if b.settings.githubProxyEnabled == true {
            proxyDesc = "开启（\(b.settings.githubProxyPrefix ?? "默认")）"
        } else {
            proxyDesc = "关闭"
        }
        let lockDesc = b.settings.appLockEnabled == true ? "开启" : "关闭"
        let dangerDesc = (b.settings.dangerousActionAuthEnabled ?? true) ? "开启" : "关闭"
        return "备份包含 \(b.sources.count) 个软件源、\(b.aliases.count) 条包别名；加速前缀：\(proxyDesc)，应用锁：\(lockDesc)，危险操作验证：\(dangerDesc)。将覆盖当前软件源列表、包别名和本地设置（schema v\(b.schemaVersion)），不会退出 GitHub 登录。"
    }

    private func exportConfig() {
        backupError = nil
        backupStatus = nil
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmm"
        let fileName = "PackageHub-配置备份-\(fmt.string(from: Date())).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        let rawPrefix = settings.githubProxyPrefix
        let normalizedPrefix = GitHubDownloadProxyConfig.normalizedPrefix(rawPrefix) ?? GitHubDownloadProxyConfig.defaultPrefix
        let exportProxyEnabled = settings.githubProxyEnabled && GitHubDownloadProxyConfig.normalizedPrefix(rawPrefix) != nil
        let rawPayload = PackageHubConfigBackup(
            schemaVersion: PackageHubBackupValidator.currentSchemaVersion,
            exportedAt: Date(),
            sources: SourcesStore.shared.sources,
            aliases: PackageAliasStore.shared.aliases,
            settings: PackageHubBackupSettings(
                appearanceMode: settings.appearanceMode.rawValue,
                showRateLimit: settings.showRateLimit,
                cacheTTLMinutes: settings.cacheTTLMinutes,
                autoVerify: settings.autoVerify,
                autoOpenIPA: settings.autoOpenIPA,
                autoShareDeb: settings.autoShareDeb,
                loggingEnabled: settings.loggingEnabled,
                netdiskRepo: UserDefaults.standard.string(forKey: "netdisk_repo"),
                githubProxyEnabled: exportProxyEnabled,
                githubProxyPrefix: normalizedPrefix,
                appLockEnabled: settings.appLockEnabled,
                dangerousActionAuthEnabled: settings.dangerousActionAuthEnabled
            )
        )
        do {
            let payload = try PackageHubBackupValidator.validate(rawPayload)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(payload)
            try data.write(to: url, options: .atomic)
            backupShareItem = ShareSheetItem(url: url)
            backupStatus = "已生成备份：\(payload.sources.count) 个软件源、\(payload.aliases.count) 条包别名（schema v\(payload.schemaVersion)）"
            LogStore.shared.info("已导出配置备份: \(fileName)")
        } catch {
            backupError = "生成备份失败：\(error.localizedDescription)"
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        backupError = nil
        backupStatus = nil
        do {
            let urls = try result.get()
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            guard fileSize > 0 else {
                backupError = "导入失败：备份文件为空"
                return
            }
            guard fileSize <= Int64(PackageHubBackupValidator.maxBackupBytes) else {
                backupError = "导入失败：" + (PackageHubBackupValidator.ValidationError.fileTooLarge.errorDescription ?? "备份文件过大")
                return
            }
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(PackageHubConfigBackup.self, from: data)
            let backup = try PackageHubBackupValidator.validate(decoded)
            pendingImport = backup
        } catch let validation as PackageHubBackupValidator.ValidationError {
            backupError = "导入失败：" + (validation.errorDescription ?? "备份校验失败")
        } catch {
            backupError = "导入失败：\(error.localizedDescription)"
        }
    }

    private func confirmImportBackup() {
        guard let backup = pendingImport else { return }
        let importedLock = backup.settings.appLockEnabled ?? settings.appLockEnabled
        let lockChanges = importedLock != settings.appLockEnabled
        if lockChanges {
            guard AppLockAuth.canAuthenticate() else {
                if settings.appLockEnabled {
                    backupError = "导入会关闭应用锁，但当前设备无法完成身份验证，已取消导入"
                } else {
                    applyImportBackup(allowEnableAppLock: false)
                }
                return
            }
            Task { @MainActor in
                let (success, message) = await AppLockAuth.authenticateAsync(reason: "验证身份以导入备份并修改应用锁设置")
                if success {
                    applyImportBackup(allowEnableAppLock: true)
                } else if let message = message {
                    backupError = message
                }
            }
        } else {
            applyImportBackup(allowEnableAppLock: true)
        }
    }

    private func applyImportBackup(allowEnableAppLock: Bool) {
        guard let backup = pendingImport else { return }
        var notes: [String] = []
        SourcesStore.shared.replaceAll(backup.sources)
        PackageAliasStore.shared.replaceAll(backup.aliases)
        settings.appearanceMode = AppAppearanceMode(rawValue: backup.settings.appearanceMode) ?? .dark
        settings.showRateLimit = backup.settings.showRateLimit
        settings.cacheTTLMinutes = backup.settings.cacheTTLMinutes
        settings.autoVerify = backup.settings.autoVerify
        settings.autoOpenIPA = backup.settings.autoOpenIPA
        settings.autoShareDeb = backup.settings.autoShareDeb
        settings.loggingEnabled = backup.settings.loggingEnabled
        if let proxyEnabled = backup.settings.githubProxyEnabled {
            settings.githubProxyEnabled = proxyEnabled
        }
        if let prefix = backup.settings.githubProxyPrefix, !prefix.isEmpty {
            settings.githubProxyPrefix = prefix
        }
        if let dangerous = backup.settings.dangerousActionAuthEnabled {
            settings.dangerousActionAuthEnabled = dangerous
        }
        if let lock = backup.settings.appLockEnabled {
            if !lock {
                settings.appLockEnabled = false
            } else if allowEnableAppLock && AppLockAuth.canAuthenticate() {
                settings.appLockEnabled = true
            } else if !settings.appLockEnabled {
                notes.append("设备未设置锁屏密码，未开启应用锁")
            }
        }
        if let repo = backup.settings.netdiskRepo, !repo.isEmpty {
            UserDefaults.standard.set(repo, forKey: "netdisk_repo")
        } else {
            UserDefaults.standard.removeObject(forKey: "netdisk_repo")
        }
        pendingImport = nil
        backupStatus = "已恢复 \(backup.sources.count) 个软件源、\(backup.aliases.count) 条包别名及本地设置" + (notes.isEmpty ? "" : "（\(notes.joined(separator: "；"))）")
        LogStore.shared.info("已导入配置备份: \(backup.sources.count) 个软件源，schema v\(backup.schemaVersion)")
    }
}

private struct SettingsDeveloperLogPage: View {
    @EnvironmentObject var settings: AppSettings
    @State private var clientID: String = UserDefaults.standard.string(forKey: "oauth_client_id") ?? ""

    var body: some View {
        SettingsPageScaffold(title: "开发者与日志") {
            VStack(alignment: .leading, spacing: 22) {
                developerCard
                logCard
            }
        }
        .onChange(of: clientID) { newValue in
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "oauth_client_id")
        }
    }

    private var developerCard: some View {
        settingsCard("开发者") {
            VStack(alignment: .leading, spacing: 8) {
                Text("OAuth Client ID")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                TextField("OAuth App Client ID", text: $clientID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(.tertiarySystemFill))
                    )
                Text("当前生效：\(AppConfig.isClientIDConfigured ? "已配置" : "未配置")（留空使用内置默认）")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                if !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("恢复默认 Client ID") {
                        clientID = ""
                        UserDefaults.standard.removeObject(forKey: "oauth_client_id")
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            .padding(14)
        }
    }

    private var logCard: some View {
        settingsCard(
            "日志",
            footer: "关闭后不再写入新日志（已有日志仍可查看 / 导出）。日志文件超过约 1.5 MB 会自动轮转为 app.log.1（仅保留一份旧日志），日志页右上角可导出或清空。"
        ) {
            toggleRow(icon: "doc.text", title: "记录运行日志", isOn: $settings.loggingEnabled)
            rowDivider()
            NavigationLink(destination: LogView()) {
                HStack(spacing: 11) {
                    iconTitle("doc.text.magnifyingglass", "日志查看 / 导出")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary.opacity(0.6))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

private struct SettingsRedirectLinkPage: View {
    @EnvironmentObject var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @State private var shareItem: ShareSheetItem?
    @State private var message: String?
    @State private var installedVersion: String? = RedirectLinkPreferences.installedVersion

    private var installedText: String {
        if let version = installedVersion, !version.isEmpty {
            return "已检测到安装 · v\(version)"
        }
        return installedVersion != nil ? "已检测到安装" : "未检测到安装"
    }

    var body: some View {
        SettingsPageScaffold(title: "定向链接") {
            settingsCard(
                "GitHub 链接跳转",
                footer: "开启后，安装并生效的 PackageHubRedirect 插件会把任意 App 里点击的 github.com/<owner>/<repo> 链接转到 PackageHub 对应项目页。QQ、微信可直接点；备忘录等系统页面单击不跳时可长按链接再选择打开。修改开关会同步写入共享配置，需插件 0.2.3 及以上版本。"
            ) {
                toggleRow(
                    icon: "link",
                    title: "开启 GitHub 链接跳转",
                    isOn: Binding(
                        get: { settings.redirectLinkEnabled },
                        set: { newValue in
                            settings.redirectLinkEnabled = newValue
                            message = newValue ? "已开启定向链接" : "已关闭定向链接（插件将不再拦截）"
                        }
                    )
                )
                rowDivider()
                HStack(spacing: 11) {
                    iconTitle("info.circle", "当前状态")
                    Spacer()
                    Text(settings.redirectLinkEnabled ? "已开启" : "已关闭")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(settings.redirectLinkEnabled ? .green : .secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                rowDivider()
                HStack(spacing: 11) {
                    iconTitle("puzzlepiece.extension", "插件安装检测")
                    Spacer()
                    Text(installedText)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(installedVersion != nil ? .green : .orange)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                rowDivider()
                statusRow(
                    icon: installedVersion != nil ? "checkmark.seal.fill" : "exclamationmark.triangle",
                    text: installedVersion != nil
                        ? "已检测到安装 PackageHubRedirect 插件。"
                        : "未检测到安装 PackageHubRedirect 插件（需 0.2.3 及以上版本）。请安装下方插件包，装好后回到本页会自动刷新检测结果。",
                    color: installedVersion != nil ? .green : .orange
                )
            }

            settingsCard(
                "插件安装包",
                footer: "点对应版本后会弹出系统分享面板，选择 Sileo 或 Filza 安装。安装完成后回到本页会自动显示「已检测到安装」；相关 App 可能需要重新启动才生效。Dopamine RootHide 选 arm64e 版；无根越狱选 arm64 版。"
            ) {
                ForEach(Array(RedirectPluginPackageKind.allCases.enumerated()), id: \.element.id) { index, kind in
                    if index > 0 { rowDivider() }
                    actionRow(
                        icon: "shippingbox.fill",
                        title: kind.title,
                        trailingText: "分享 / 安装"
                    ) {
                        guard let url = kind.preparedURL() else {
                            message = "找不到内置的 \(kind.title) 安装包，请重新构建 App"
                            return
                        }
                        message = "已准备 \(kind.title)，请在分享面板选择 Sileo / Filza"
                        shareItem = ShareSheetItem(url: url)
                    }
                    statusRow(icon: "info.circle", text: kind.subtitle, color: .secondary)
                }
            }

            if let message = message {
                settingsCard("状态") {
                    statusRow(icon: "checkmark.circle", text: message, color: .green)
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .onAppear {
            installedVersion = RedirectLinkPreferences.installedVersion
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                installedVersion = RedirectLinkPreferences.installedVersion
            }
        }
    }
}

private struct SettingsAboutSection: View {
    var body: some View {
        settingsCard(
            "关于",
            footer: "PackageHub 由大飞鱼开发，仅供个人学习与交流使用，不做静默安装；GitHub 及相关商标归其权利人所有。"
        ) {
            infoRow(icon: "person.fill", title: "作者", value: "大飞鱼")
            rowDivider()
            infoRow(icon: "c.circle", title: "版权", value: "© 2026 大飞鱼 保留所有权利", caption: true)
            rowDivider()
            infoRow(icon: "info.circle", title: "版本", value: "\(Bundle.main.shortVersion) (\(Bundle.main.buildNumber))")
            rowDivider()
            infoRow(icon: "shippingbox.fill", title: "定位", value: "个人 GitHub 包管理工具", caption: true)
        }
    }
}

// MARK: - 通用布局

private func settingsCard<Content: View>(
    _ title: String,
    footer: String? = nil,
    @ViewBuilder content: () -> Content
) -> some View {
    VStack(alignment: .leading, spacing: 9) {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 4)
        VStack(spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 20, tint: GlassTheme.accent)
        if let footer = footer {
            Text(footer)
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }
}

private func rowDivider() -> some View {
    Rectangle()
        .fill(GlassTheme.hairline)
        .frame(height: 0.6)
        .padding(.horizontal, 14)
}

private func iconTitle(
    _ icon: String,
    _ title: String,
    iconColor: Color = GlassTheme.accent,
    titleColor: Color = .primary
) -> some View {
    HStack(spacing: 11) {
        Image(systemName: icon)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(iconColor)
            .frame(width: 22)
        Text(title)
            .font(.subheadline)
            .foregroundColor(titleColor)
    }
}

private func toggleRow(icon: String, title: String, isOn: Binding<Bool>) -> some View {
    HStack(spacing: 11) {
        iconTitle(icon, title)
        Spacer()
        Toggle("", isOn: isOn)
            .labelsHidden()
            .tint(GlassTheme.accent)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 11)
}

private func actionRow(
    icon: String,
    title: String,
    trailingText: String? = nil,
    tint: Color = .primary,
    iconTint: Color = GlassTheme.accent,
    disabled: Bool = false,
    action: @escaping () -> Void
) -> some View {
    Button(action: action) {
        HStack(spacing: 11) {
            iconTitle(icon, title, iconColor: iconTint, titleColor: tint)
            Spacer()
            if let trailingText = trailingText {
                Text(trailingText)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .opacity(disabled ? 0.45 : 1)
}

private func statusRow(icon: String, text: String, color: Color) -> some View {
    HStack(alignment: .top, spacing: 8) {
        Image(systemName: icon)
            .font(.caption.weight(.semibold))
            .foregroundColor(color)
            .frame(width: 18)
        Text(text)
            .font(.caption)
            .foregroundColor(color)
            .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
}

private func infoRow(icon: String, title: String, value: String, caption: Bool = false) -> some View {
    HStack(spacing: 11) {
        iconTitle(icon, title)
        Spacer()
        Text(value)
            .font(caption ? .caption : .subheadline)
            .foregroundColor(.secondary)
            .multilineTextAlignment(.trailing)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 13)
}

private func ttlLabel(_ minutes: Int) -> String {
    minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时"
}

private struct SettingsMenuLink: View {
    let icon: String
    let title: String
    let subtitle: String?
    let destination: AnyView

    var body: some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(GlassTheme.accent)
                        .frame(width: 30, height: 30)
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline)
                        .foregroundColor(.primary)
                    if let subtitle = subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary.opacity(0.6))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct AppUpdateDownloadControl: View {
    let asset: ReleaseAsset
    let release: Release

    @EnvironmentObject var auth: AuthManager
    @ObservedObject var dm = DownloadManager.shared
    @State private var shareItem: ShareSheetItem?

    private var key: String { "asset-\(asset.id)" }
    private var state: DownloadState? { dm.states[key] }
    private var localURL: URL? { dm.localURL(for: key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let st = state, st.phase == .downloading || st.phase == .queued || st.phase == .paused {
                if st.phase == .queued {
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.75)
                        Text("等待下载更新…")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } else {
                    ProgressView(value: st.progress)
                    Text("\(st.phase == .paused ? "已暂停" : "正在下载更新") \(Int(st.progress * 100))% · \(Fmt.bytes(st.receivedBytes)) / \(st.totalBytes > 0 ? Fmt.bytes(st.totalBytes) : "?")")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                DownloadControlBar(dm: dm, key: key)
            } else if let st = state, case .failed(let message) = st.phase {
                Label("下载失败：\(message)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundColor(.red)
                DownloadControlBar(dm: dm, key: key)
            } else if let url = localURL {
                Label("更新包已下载，可直接安装", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundColor(.green)
                Button {
                    shareItem = ShareSheetItem(url: url)
                } label: {
                    Label("分享到 TrollStore 安装", systemImage: "square.and.arrow.up")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Button {
                    guard let token = auth.token else { return }
                    _ = dm.startReleaseAsset(asset: asset, repo: AppUpdateChecker.repository, release: release, token: token)
                } label: {
                    Label("下载并安装更新", systemImage: "arrow.down.circle.fill")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(auth.token == nil)
            }

            Button {
                SchemeHandler.openInSafari(AppUpdateChecker.releasePageURL)
            } label: {
                Label("在浏览器打开 Release", systemImage: "safari")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
    }
}

private struct SettingsStorageSection: View {
    @ObservedObject var dm = DownloadManager.shared
    @State private var cacheBytes: Int64 = 0
    @State private var showClearConfirm = false

    var body: some View {
        let storageEmpty = cacheBytes == 0 && dm.index.isEmpty
        VStack(alignment: .leading, spacing: 9) {
            Text("存储空间")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 4)
            VStack(spacing: 0) {
                NavigationLink(destination: DownloadedFilesView()) {
                    HStack(spacing: 11) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(GlassTheme.accent)
                            .frame(width: 22)
                        Text("已下载文件")
                            .font(.subheadline)
                            .foregroundColor(.primary)
                        Spacer()
                        Text(dm.index.isEmpty ? "无" : "\(dm.index.count) 个 · \(Fmt.bytes(cacheBytes))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary.opacity(0.6))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(GlassTheme.hairline)
                    .frame(height: 0.6)
                    .padding(.horizontal, 14)

                Button {
                    cacheBytes = CacheStore.shared.downloadsSize
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(GlassTheme.accent)
                            .frame(width: 22)
                        Text("刷新占用")
                            .font(.subheadline)
                            .foregroundColor(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(GlassTheme.hairline)
                    .frame(height: 0.6)
                    .padding(.horizontal, 14)

                Button {
                    showClearConfirm = true
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: "trash")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(storageEmpty ? .secondary : .red)
                            .frame(width: 22)
                        Text("清除已下载文件")
                            .font(.subheadline)
                            .foregroundColor(storageEmpty ? .secondary : .red)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(storageEmpty)
                .opacity(storageEmpty ? 0.45 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(cornerRadius: 20, tint: GlassTheme.accent)
        }
        .onAppear { cacheBytes = CacheStore.shared.downloadsSize }
        .onChange(of: dm.index.count) { _ in
            cacheBytes = CacheStore.shared.downloadsSize
        }
        .confirmationDialog("确定清除全部已下载文件？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清除", role: .destructive) {
                CacheStore.shared.clearDownloads()
                DownloadManager.shared.resetAfterClearingDownloads()
                cacheBytes = 0
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会删除所有已下载的 deb / ipa / zip 文件，不能恢复。")
        }
    }
}

struct LogView: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject var store = LogStore.shared
    @State private var shareItem: ShareSheetItem?
    @State private var showClearConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: settings.loggingEnabled ? "record.circle.fill" : "record.circle")
                    .foregroundColor(settings.loggingEnabled ? .green : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("记录运行日志").font(.subheadline)
                    Text(settings.loggingEnabled ? "正在记录新的日志" : "已关闭，不再写入新日志")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Toggle("记录运行日志", isOn: $settings.loggingEnabled)
                    .labelsHidden()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(.secondarySystemBackground))

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if store.lines.isEmpty {
                        Text("暂无日志")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 40)
                    }
                    ForEach(store.lines.indices, id: \.self) { index in
                        Text(store.lines[index])
                            .font(.system(size: 10, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(8)
            }
        }
        .navigationTitle("日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    shareItem = ShareSheetItem(url: LogStore.shared.exportURL)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .confirmationDialog("清空全部日志？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空日志", role: .destructive) {
                LogStore.shared.clear()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会清空当前 app.log 和轮转日志 app.log.1，不能恢复。")
        }
    }
}

// MARK: - 已下载文件

struct DownloadedFileItem: Identifiable {
    let id: String
    let relativePath: String
    let name: String
    let size: Int64
    let modified: Date?
}

struct DownloadedFilesView: View {
    @ObservedObject var dm = DownloadManager.shared
    @State private var query = ""
    @State private var showClearConfirm = false
    @State private var shareItem: ShareSheetItem?

    private var items: [DownloadedFileItem] {
        let docs = CacheStore.shared.documents
        let fm = FileManager.default
        return dm.index.map { key, rel in
            let url = docs.appendingPathComponent(rel)
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let date = attrs?[.modificationDate] as? Date
            return DownloadedFileItem(
                id: key,
                relativePath: rel,
                name: (rel as NSString).lastPathComponent,
                size: size,
                modified: date
            )
        }.sorted { $0.relativePath.localizedCaseInsensitiveCompare($1.relativePath) == .orderedAscending }
    }

    private var filtered: [DownloadedFileItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter { $0.name.lowercased().contains(q) || $0.relativePath.lowercased().contains(q) }
    }

    private var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    private var activeInfos: [ActiveDownloadInfo] { dm.activeDownloadInfos() }

    var body: some View {
        List {
            if !activeInfos.isEmpty {
                Section(header: Text("下载任务（\(activeInfos.count)）"), footer: Text("下载中/已暂停的任务可暂停、继续或停止；失败任务会保留在这里，可重试或移除。切到后台会自动暂停并保存断点。")) {
                    ForEach(activeInfos) { info in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(info.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(2)
                                Spacer()
                                if info.state.phase == .paused {
                                    Text("已暂停")
                                        .font(.caption)
                                        .foregroundColor(.orange)
                                } else if case .failed(_) = info.state.phase {
                                    Text("下载失败")
                                        .font(.caption)
                                        .foregroundColor(.red)
                                } else {
                                    Text("下载中")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                            if case .failed(let message) = info.state.phase {
                                Label(message, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundColor(.red)
                            } else {
                                ProgressView(value: info.state.progress)
                                Text("\(Fmt.bytes(info.state.receivedBytes)) / \(info.state.totalBytes > 0 ? Fmt.bytes(info.state.totalBytes) : "?")")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            DownloadControlBar(dm: dm, key: info.id)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            if items.isEmpty {
                if activeInfos.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("还没有已下载的文件").font(.headline)
                            Text("在项目、网盘或软件源里下载的 deb / ipa / 源码 zip 会保存在这里，可左滑删除单个文件。")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                }
            } else {
                Section(header: Text("共 \(items.count) 个文件 · \(Fmt.bytes(totalSize))")) {
                    ForEach(filtered) { item in
                        DownloadedFileRow(item: item, dm: dm) { url in
                            shareItem = ShareSheetItem(url: url)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                withAnimation { dm.deleteLocal(key: item.id) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            if !items.isEmpty || !activeInfos.isEmpty {
                Section(footer: Text("左滑单个文件可单独删除；删除后不可恢复。清空下载会同时取消并清理所有下载断点。")) {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("删除全部已下载文件", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("已下载文件")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索文件名")
        .confirmationDialog("确定删除全部已下载文件？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("全部删除", role: .destructive) {
                CacheStore.shared.clearDownloads()
                dm.resetAfterClearingDownloads()
                LogStore.shared.info("已删除全部已下载文件")
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会删除所有已下载的 deb / ipa / 源码 zip 文件，共 \(items.count) 个，并清理 \(activeInfos.count) 个下载任务的断点，不能恢复。")
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
    }
}

struct DownloadedFileRow: View {
    let item: DownloadedFileItem
    @ObservedObject var dm: DownloadManager
    var onShare: (URL) -> Void
    @State private var pendingShareURL: URL?
    @State private var shareGateMessage: String?

    private var url: URL { CacheStore.shared.documents.appendingPathComponent(item.relativePath) }
    private var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
    private var ext: String { (item.name as NSString).pathExtension.lowercased() }

    private var icon: String {
        switch ext {
        case "ipa": return "shippingbox.fill"
        case "deb": return "cube.fill"
        case "zip": return "doc.zipper"
        default: return "doc.fill"
        }
    }

    private var tint: Color {
        switch ext {
        case "ipa": return .blue
        case "deb": return .purple
        case "zip": return GlassTheme.accent
        default: return .gray
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(0.15))
                        .frame(width: 34, height: 34)
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(tint)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(item.relativePath)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            HStack(spacing: 10) {
                Text(Fmt.bytes(item.size))
                if let d = item.modified { Text(Fmt.dateTime(d)) }
                if !exists {
                    Label("文件已丢失", systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                }
                Spacer()
                if exists {
                    Button {
                        dm.verify(key: item.id, expected: nil)
                    } label: {
                        Image(systemName: "checkmark.seal")
                    }
                    .buttonStyle(.borderless)

                    Button {
                        requestShare()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderless)
                }
            }
            .font(.caption2)
            .foregroundColor(.secondary)

            if let vs = dm.verifyStates[item.id] {
                VerifyBadge(state: vs)
            }
        }
        .padding(.vertical, 3)
        .alert("文件校验提示", isPresented: Binding(
            get: { shareGateMessage != nil },
            set: { if !$0 { shareGateMessage = nil; pendingShareURL = nil } }
        )) {
            if let target = pendingShareURL {
                Button("仍然分享", role: .destructive) {
                    shareGateMessage = nil
                    pendingShareURL = nil
                    onShare(target)
                }
            }
            Button("取消", role: .cancel) {
                shareGateMessage = nil
                pendingShareURL = nil
            }
        } message: {
            Text(shareGateMessage ?? "")
        }
    }

    /// 已下载文件列表没有保存下载来源的期望 SHA256：即使算出哈希也只能按“未校验”处理，必须用户确认后才能分享。
    private func requestShare() {
        Task { @MainActor in
            let state = await dm.verifyResult(key: item.id, expected: nil)
            switch state {
            case .verified:
                onShare(url)
            case .hashed(let hash):
                pendingShareURL = url
                shareGateMessage = "已计算 SHA256（\(Fmt.shortHash(hash))），但下载索引没有保存期望摘要，无法确认完整性。仍要分享吗？"
            case .mismatch(let exp, let actual):
                pendingShareURL = url
                shareGateMessage = "SHA256 校验不匹配（期望 \(Fmt.shortHash(exp))，实际 \(Fmt.shortHash(actual))）。仍要分享吗？"
            case .failed(let message):
                pendingShareURL = url
                shareGateMessage = "SHA256 校验失败：\(message)。仍要分享吗？"
            }
        }
    }
}
