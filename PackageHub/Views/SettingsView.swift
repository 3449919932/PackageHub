import SwiftUI
import Foundation
import UniformTypeIdentifiers

@MainActor
final class AppUpdateChecker: ObservableObject {
    static let releasePageURL = URL(string: "https://github.com/3449919932/PackageHub/releases/tag/ci-latest")!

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
    @EnvironmentObject var rateLimit: RateLimitCenter
    @EnvironmentObject var update: AppUpdateChecker

    @State private var activeDialog: SettingsDialog?
    @State private var clientID: String = UserDefaults.standard.string(forKey: "oauth_client_id") ?? ""
    @State private var proxyPrefix: String = ""
    @State private var didRefreshProfile = false
    @State private var lockWorking = false
    @State private var lockStatus: String?
    @State private var lockError: String?

    @State private var backupShareItem: ShareSheetItem?
    @State private var showImporter = false
    @State private var pendingImport: PackageHubConfigBackup?
    @State private var backupStatus: String?
    @State private var backupError: String?

    var body: some View {
        NavigationView {
            ZStack {
                GlassBackdrop()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        appearanceSection
                        accountSection
                        securitySection
                        apiSection
                        downloadSection
                        updateSection
                        SettingsStorageSection()
                        backupSection
                        developerSection
                        logSection
                        aboutSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 36)
                }
            }
            .navigationTitle("设置")
            .task {
                if proxyPrefix.isEmpty { proxyPrefix = settings.githubProxyPrefix }
                if !didRefreshProfile {
                    didRefreshProfile = true
                    await auth.refreshProfile()
                }
                await update.check(token: auth.token)
            }
            .onChange(of: clientID) { newValue in
                UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "oauth_client_id")
            }
            .onChange(of: proxyPrefix) { newValue in
                settings.githubProxyPrefix = newValue
            }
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
                dialogTitle,
                isPresented: Binding(
                    get: { activeDialog != nil },
                    set: { if !$0 { activeDialog = nil } }
                ),
                titleVisibility: .visible,
                presenting: activeDialog
            ) { dialog in
                switch dialog {
                case .logout:
                    Button("退出登录", role: .destructive) { auth.logout() }
                    Button("取消", role: .cancel) {}
                case .importBackup:
                    Button("覆盖当前配置", role: .destructive) { applyImportBackup() }
                    Button("取消", role: .cancel) { pendingImport = nil }
                }
            } message: { dialog in
                switch dialog {
                case .logout:
                    Text("会删除 Keychain 里的令牌并清空元数据缓存")
                case .importBackup:
                    Text("将用备份替换当前软件源列表、包别名和本地设置，不会退出 GitHub 登录。")
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    // MARK: - 分区

    private var appearanceSection: some View {
        settingsCard("外观模式", footer: "深色为默认玻璃风格；浅色使用浅色玻璃背景；跟随系统会随设备外观自动切换。") {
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

    private var accountSection: some View {
        settingsCard(
            "GitHub 账号",
            footer: "项目管理里的源码 zip 上传（Actions 自动解压）需要 workflow 权限，删除项目需要 delete_repo 权限。旧登录如果提示权限不足，退出登录后重新登录即可授予新权限。"
        ) {
            profileRow
            rowDivider()
            actionRow(icon: "rectangle.portrait.and.arrow.right", title: "退出登录", tint: .red, iconTint: .red) {
                activeDialog = .logout
            }
        }
    }

    private var securitySection: some View {
        settingsCard(
            "安全",
            footer: "开启后，每次重新进入 App 或从后台回来都需要通过 Face ID / 触控 ID 或锁屏密码解锁；关闭应用锁同样需要先验证。"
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

    private var apiSection: some View {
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

    private var downloadSection: some View {
        settingsCard(
            "下载行为",
            footer: "ipa 下载后弹出系统分享面板，选择 TrollStore 即可安装。不再依赖 apple-magnifier://，避免误跳到系统放大镜或被持久化助手接管。公开仓库的 Release 附件和源码 ZIP 会优先走 GitHub 加速前缀（只拼接原始链接，不会把 GitHub Token 发给第三方）；代理失败或文件大小不一致会自动回退官方直连。私有仓库始终直连官方 API。"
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
                Label("前缀格式无效，当前公开仓库也会直接走官方直连", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundColor(.orange)
            }
            Text("把 https:// 前缀拼在 https://github.com/... 原链接前面；可填写任意同类前缀代理。")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var updateSection: some View {
        settingsCard(
            "软件更新",
            footer: "更新来源为 GitHub 仓库 3449919932/PackageHub 的 ci-latest Release；点「前往下载更新」会打开 Release 页面，下载 IPA 后交给 TrollStore 安装。"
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
            } else if update.hasUpdate, let asset = update.latestAsset {
                rowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("发现新的全量包")
                        .font(.subheadline.weight(.semibold))
                    if let date = update.latestDate {
                        Text("构建于 \(Fmt.dateTime(date)) · \(asset.displayName) · \(Fmt.bytes(asset.size))")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Button {
                        SchemeHandler.openInSafari(AppUpdateChecker.releasePageURL)
                    } label: {
                        Label("前往下载更新", systemImage: "arrow.down.circle")
                            .font(.footnote.weight(.semibold))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }

    private var backupSection: some View {
        settingsCard(
            "备份与恢复",
            footer: "备份文件是 JSON，包含软件源列表（含图标）、包别名以及外观/缓存/下载/日志设置，不包含 GitHub 登录令牌。当前仓库只有 Android 的 APK，没有 Android 工程源码可备份；之后找到 Android 工程建议推送到私有仓库。"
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
                    Text("iOS 源码已保存在 GitHub 私有仓库；Android 目前只有 APK，还没有工程源码。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    private var developerSection: some View {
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

    private var logSection: some View {
        settingsCard(
            "日志",
            footer: "关闭后不再写入新日志（已有日志仍可查看 / 导出），可随时重新开启。"
        ) {
            toggleRow(icon: "doc.text", title: "记录运行日志", isOn: $settings.loggingEnabled)
            rowDivider()
            navRow(icon: "doc.text.magnifyingglass", title: "日志查看 / 导出") {
                LogView()
            }
        }
    }

    private var aboutSection: some View {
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

    private func navRow<Destination: View>(
        icon: String,
        title: String,
        trailing: String? = nil,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination()) {
            HStack(spacing: 11) {
                iconTitle(icon, title)
                Spacer()
                if let trailing = trailing {
                    Text(trailing)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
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

    // MARK: - 应用锁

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

    // MARK: - 配置备份与恢复

    private var dialogTitle: String {
        switch activeDialog {
        case .logout: return "确定退出登录？"
        case .importBackup: return "导入配置备份？"
        case .none: return ""
        }
    }

    private func exportConfig() {
        backupError = nil
        backupStatus = nil
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmm"
        let fileName = "PackageHub-配置备份-\(fmt.string(from: Date())).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        let payload = PackageHubConfigBackup(
            schemaVersion: 1,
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
                netdiskRepo: UserDefaults.standard.string(forKey: "netdisk_repo")
            )
        )
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(payload)
            try data.write(to: url, options: .atomic)
            backupShareItem = ShareSheetItem(url: url)
            backupStatus = "已生成备份：\(payload.sources.count) 个软件源、\(payload.aliases.count) 条包别名"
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
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let backup = try decoder.decode(PackageHubConfigBackup.self, from: data)
            guard backup.schemaVersion == 1 else {
                backupError = "备份版本不支持（schemaVersion=\(backup.schemaVersion)）"
                return
            }
            pendingImport = backup
            activeDialog = .importBackup
        } catch {
            backupError = "导入失败：\(error.localizedDescription)"
        }
    }

    private func applyImportBackup() {
        guard let backup = pendingImport else { return }
        SourcesStore.shared.replaceAll(backup.sources)
        PackageAliasStore.shared.replaceAll(backup.aliases)
        settings.appearanceMode = AppAppearanceMode(rawValue: backup.settings.appearanceMode) ?? .dark
        settings.showRateLimit = backup.settings.showRateLimit
        settings.cacheTTLMinutes = backup.settings.cacheTTLMinutes
        settings.autoVerify = backup.settings.autoVerify
        settings.autoOpenIPA = backup.settings.autoOpenIPA
        settings.autoShareDeb = backup.settings.autoShareDeb
        settings.loggingEnabled = backup.settings.loggingEnabled
        if let repo = backup.settings.netdiskRepo, !repo.isEmpty {
            UserDefaults.standard.set(repo, forKey: "netdisk_repo")
        } else {
            UserDefaults.standard.removeObject(forKey: "netdisk_repo")
        }
        pendingImport = nil
        backupStatus = "已恢复 \(backup.sources.count) 个软件源、\(backup.aliases.count) 条包别名及本地设置"
        LogStore.shared.info("已导入配置备份: \(backup.sources.count) 个软件源")
    }

    // MARK: - 账号信息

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

    private func ttlLabel(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时"
    }
}

private enum SettingsDialog: String, Identifiable {
    case logout
    case importBackup

    var id: String { rawValue }
}

private struct SettingsStorageSection: View {
    @ObservedObject var dm = DownloadManager.shared
    @State private var cacheBytes: Int64 = 0
    @State private var showClearConfirm = false

    var body: some View {
        let storageEmpty = cacheBytes == 0 && dm.index.isEmpty
        VStack(alignment: .leading, spacing: 9) {
            Text("本地存储")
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
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    shareItem = ShareSheetItem(url: LogStore.shared.exportURL)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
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

    var body: some View {
        List {
            if items.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("还没有已下载的文件").font(.headline)
                        Text("在项目、网盘或软件源里下载的 deb / ipa / 源码 zip 会保存在这里，可左滑删除单个文件。")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 6)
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

                Section(footer: Text("左滑单个文件可单独删除；删除后不可恢复。")) {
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
            Text("会删除所有已下载的 deb / ipa / 源码 zip 文件，共 \(items.count) 个，不能恢复。")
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
                        onShare(url)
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
    }
}
