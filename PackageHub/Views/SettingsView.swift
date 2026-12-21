import SwiftUI
import Foundation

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

    @State private var showLogoutConfirm = false
    @State private var showClearConfirm = false
    @State private var cacheBytes: Int64 = 0
    @State private var clientID: String = UserDefaults.standard.string(forKey: "oauth_client_id") ?? ""
    @State private var didRefreshProfile = false
    @ObservedObject var dm = DownloadManager.shared

    var body: some View {
        NavigationView {
            ZStack {
                GlassBackdrop()

                Form {
                Section(
                    header: Text("外观模式"),
                    footer: Text("深色为默认玻璃风格；浅色使用浅色玻璃背景；跟随系统会随设备外观自动切换。")
                ) {
                    Picker("外观模式", selection: $settings.appearanceMode) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .listRowBackground(GlassRowBackground())
                .listRowSeparator(.hidden)

                Section(
                    header: Text("GitHub 账号"),
                    footer: Text("项目管理里的源码 zip 上传（Actions 自动解压）需要 workflow 权限，删除项目需要 delete_repo 权限。旧登录如果提示权限不足，退出登录后重新登录即可授予新权限。")
                ) {
                    profileRow
                    Button("退出登录", role: .destructive) { showLogoutConfirm = true }
                }
                .listRowBackground(GlassRowBackground())
                .listRowSeparator(.hidden)

                Section(header: Text("API 与缓存")) {
                    Toggle("显示 API 剩余配额", isOn: $settings.showRateLimit)
                    if settings.showRateLimit, let info = rateLimit.info {
                        HStack {
                            Text("剩余 \(info.remaining) / \(info.limit)")
                            Spacer()
                            Text("重置于 \(Fmt.dateTime(info.reset))")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        .font(.footnote)
                    }
                    Picker("元数据缓存过期时间", selection: $settings.cacheTTLMinutes) {
                        ForEach([10, 30, 60, 120, 360], id: \.self) { minutes in
                            Text(ttlLabel(minutes)).tag(minutes)
                        }
                    }
                }
                .listRowBackground(GlassRowBackground())
                .listRowSeparator(.hidden)

                Section(
                    header: Text("下载行为"),
                    footer: Text("ipa 优先走 TrollStore 的 apple-magnifier:// URL Scheme（需在 TrollStore 设置里打开 URL Scheme Enabled）；私有仓没有直链时会回退到分享面板。")
                ) {
                    Toggle("下载后自动校验 SHA256", isOn: $settings.autoVerify)
                    Toggle("ipa 下载后唤起 TrollStore", isOn: $settings.autoOpenIPA)
                    Toggle("deb 下载后分享 Sileo", isOn: $settings.autoShareDeb)
                }
                .listRowBackground(GlassRowBackground())
                .listRowSeparator(.hidden)

                Section(
                    header: Text("软件更新"),
                    footer: Text("更新来源为 GitHub 仓库 3449919932/PackageHub 的 ci-latest Release；点「前往下载更新」会打开 Release 页面，下载 IPA 后交给 TrollStore 安装。")
                ) {
                    Button {
                        Task { await update.check(token: auth.token, force: true) }
                    } label: {
                        HStack {
                            Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if update.isChecking {
                                ProgressView()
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
                    }
                    .disabled(update.isChecking)

                    if let msg = update.errorMessage {
                        Label(msg, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundColor(.red)
                    } else if update.hasUpdate, let asset = update.latestAsset {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("发现新的全量包")
                                .font(.subheadline.weight(.semibold))
                            if let date = update.latestDate {
                                Text("构建于 \(Fmt.dateTime(date)) · \(asset.name) · \(Fmt.bytes(asset.size))")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Button {
                                SchemeHandler.openInSafari(AppUpdateChecker.releasePageURL)
                            } label: {
                                Label("前往下载更新", systemImage: "arrow.down.circle")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listRowBackground(GlassRowBackground())
                .listRowSeparator(.hidden)

                Section(header: Text("本地存储")) {
                    NavigationLink(destination: DownloadedFilesView()) {
                        HStack {
                            Label("已下载文件", systemImage: "arrow.down.circle")
                            Spacer()
                            Text(dm.index.isEmpty ? "无" : "\(dm.index.count) 个 · \(Fmt.bytes(cacheBytes))")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                    Button("刷新占用") { cacheBytes = CacheStore.shared.downloadsSize }
                    Button("清除已下载文件", role: .destructive) { showClearConfirm = true }
                        .disabled(cacheBytes == 0 && dm.index.isEmpty)
                }
                .listRowBackground(GlassRowBackground())
                .listRowSeparator(.hidden)

                Section(header: Text("开发者")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("OAuth Client ID").font(.footnote)
                        TextField("OAuth App Client ID", text: $clientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                        Text("当前生效：\(AppConfig.isClientIDConfigured ? "已配置" : "未配置")（留空使用内置默认）")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        if !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("恢复默认 Client ID") {
                                clientID = ""
                                UserDefaults.standard.removeObject(forKey: "oauth_client_id")
                            }
                            .font(.caption)
                        }
                    }
                }
                .listRowBackground(GlassRowBackground())
                .listRowSeparator(.hidden)

                Section(
                    header: Text("日志"),
                    footer: Text("关闭后不再写入新日志（已有日志仍可查看 / 导出），可随时重新开启。")
                ) {
                    Toggle("记录运行日志", isOn: $settings.loggingEnabled)
                    NavigationLink(destination: LogView()) {
                        Label("日志查看 / 导出", systemImage: "doc.text.magnifyingglass")
                    }
                }
                .listRowBackground(GlassRowBackground())
                .listRowSeparator(.hidden)

                Section(
                    header: Text("关于"),
                    footer: Text("PackageHub 由大飞鱼开发，仅供个人学习与交流使用，不做静默安装；GitHub 及相关商标归其权利人所有。")
                ) {
                    HStack {
                        Label("作者", systemImage: "person.fill")
                        Spacer()
                        Text("大飞鱼").foregroundColor(.secondary)
                    }
                    HStack {
                        Label("版权", systemImage: "c.circle")
                        Spacer()
                        Text("© 2026 大飞鱼 保留所有权利")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Label("版本", systemImage: "info.circle")
                        Spacer()
                        Text("\(Bundle.main.shortVersion) (\(Bundle.main.buildNumber))").foregroundColor(.secondary)
                    }
                    HStack {
                        Label("定位", systemImage: "shippingbox.fill")
                        Spacer()
                        Text("个人 GitHub 包管理工具")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .listRowBackground(GlassRowBackground())
                .listRowSeparator(.hidden)
                }
                .glassScrollBackground()
                .background(Color.clear)
            }
            .navigationTitle("设置")
            .onAppear { cacheBytes = CacheStore.shared.downloadsSize }
            .task {
                if !didRefreshProfile {
                    didRefreshProfile = true
                    await auth.refreshProfile()
                }
                await update.check(token: auth.token)
            }
            .onChange(of: clientID) { newValue in
                UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "oauth_client_id")
            }
            .confirmationDialog("确定退出登录？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
                Button("退出登录", role: .destructive) { auth.logout() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会删除 Keychain 里的令牌并清空元数据缓存")
            }
            .confirmationDialog("确定清除全部已下载文件？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清除", role: .destructive) {
                    CacheStore.shared.clearDownloads()
                    DownloadManager.shared.resetAfterClearingDownloads()
                    cacheBytes = 0
                }
                Button("取消", role: .cancel) {}
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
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
        .padding(.vertical, 4)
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
                        Text("在项目或软件源里下载的 deb / ipa 会保存在这里，可左滑删除单个文件。")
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
            Text("会删除所有已下载的 deb / ipa 文件，共 \(items.count) 个，不能恢复。")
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
        default: return "doc.fill"
        }
    }

    private var tint: Color {
        switch ext {
        case "ipa": return .blue
        case "deb": return .purple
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
