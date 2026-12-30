import SwiftUI
import UIKit

enum RepoDetailSheet: Identifiable {
    case share(URL)
    case newRelease
    case sourceZip
    case editReadme

    var id: String {
        switch self {
        case .share(let u): return "share-\(u.absoluteString)"
        case .newRelease: return "newRelease"
        case .sourceZip: return "sourceZip"
        case .editReadme: return "editReadme"
        }
    }
}

func repoManageErrorText(_ error: Error) -> String {
    let msg = error.localizedDescription
    let lower = msg.lowercased()
    if lower.contains("workflow") || lower.contains("delete_repo") || lower.contains("must have admin") || lower.contains("http 403") || lower.contains("not accessible") {
        return msg + "\n提示：需要重新授权权限——到「设置」退出登录后再重新登录即可授予 workflow / delete_repo 权限。"
    }
    return msg
}

struct RepoDetailView: View {
    let repo: Repo
    var onUpdated: (() -> Void)? = nil
    var onDeleted: (() -> Void)? = nil

    @EnvironmentObject var auth: AuthManager
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var dm = DownloadManager.shared

    @State private var releases: [Release] = []
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var activeSheet: RepoDetailSheet?

    @State private var editedDescription: String?
    @State private var showEditDesc = false
    @State private var showRenameRepo = false
    @State private var renameRepoText = ""
    @State private var renamingRepo = false
    @State private var showReadme = false
    @State private var descText = ""
    @State private var manageStatus: String?
    @State private var manageError: String?
    @State private var showDeleteRepoConfirm = false
    @State private var deletingRepo = false
    @State private var visibilityPrivate: Bool?
    @State private var visibilityTarget: Bool?
    @State private var changingVisibility = false
    @State private var pendingSourceZipShareURL: URL?
    @State private var sourceZipShareWarning: String?

    private var currentIsPrivate: Bool {
        visibilityPrivate ?? repo.isPrivate
    }

    private var displayDescription: String? {
        editedDescription ?? repo.description
    }

    var body: some View {
        mainList
            .listStyle(.insetGrouped)
            .navigationTitle(repo.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            activeSheet = .newRelease
                        } label: {
                            Label("新建 Release", systemImage: "tag")
                        }
                        Button {
                            activeSheet = .sourceZip
                        } label: {
                            Label("上传源码 zip（自动解压）", systemImage: "doc.zipper")
                        }
                        Button {
                            descText = displayDescription ?? ""
                            showEditDesc = true
                        } label: {
                            Label("编辑项目描述", systemImage: "text.alignleft")
                        }
                        Button {
                            renameRepoText = repo.name
                            showRenameRepo = true
                        } label: {
                            Label(renamingRepo ? "正在重命名…" : "重命名项目", systemImage: "pencil")
                        }
                        .disabled(renamingRepo || deletingRepo)
                        Button {
                            visibilityTarget = !currentIsPrivate
                        } label: {
                            Label(currentIsPrivate ? "设为公开项目" : "设为私有项目", systemImage: currentIsPrivate ? "globe" : "lock.fill")
                        }
                        .disabled(changingVisibility || deletingRepo)
                        Button {
                            activeSheet = .editReadme
                        } label: {
                            Label("编辑 README 说明", systemImage: "doc.richtext")
                        }
                        Divider()
                        Button(role: .destructive) {
                            showDeleteRepoConfirm = true
                        } label: {
                            Label(deletingRepo ? "正在删除项目…" : "删除这个项目", systemImage: "trash")
                        }
                        .disabled(deletingRepo)
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                    Button {
                        Task { await loadReleases(force: true) }
                    } label: {
                        if loading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(loading)
                }
            }
            .refreshable { await loadReleases(force: true) }
            .task { await loadReleases(force: false) }
            .sheet(item: $activeSheet) { item in
                sheetContent(item)
            }
            .alert("编辑项目描述", isPresented: $showEditDesc) {
                TextField("项目描述", text: $descText)
                Button("保存") { Task { await saveDescription() } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会直接更新 GitHub 仓库的 About 描述。")
            }
            .alert("重命名项目", isPresented: $showRenameRepo) {
                TextField("新的项目名", text: $renameRepoText)
                Button("保存") { Task { await renameRepository() } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只修改项目名，不改变可见性和其他设置。重命名后会自动返回项目列表；GitHub 通常会保留旧地址重定向。")
            }
            .confirmationDialog(
                "永久删除整个项目？",
                isPresented: $showDeleteRepoConfirm,
                titleVisibility: .visible
            ) {
                Button("删除 \(repo.name)", role: .destructive) {
                    authenticateForDangerousAction(reason: "验证身份以永久删除 GitHub 仓库 \(repo.fullName)") {
                        await deleteRepository()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会永久删除 GitHub 上的 \(repo.fullName) 整个仓库（含源码、Release 和全部文件），不能恢复。" + (settings.dangerousActionAuthEnabled ? "确认后会再次要求 Face ID / 触控 ID / 锁屏密码验证。" : "当前已关闭「危险操作验证」，确认后会直接执行。"))
            }
            .confirmationDialog(
                visibilityTarget == true ? "设为私有项目？" : "设为公开项目？",
                isPresented: Binding(
                    get: { visibilityTarget != nil },
                    set: { if !$0 { visibilityTarget = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = visibilityTarget {
                    Button(target ? "设为私有" : "设为公开") {
                        let targetValue = target
                        visibilityTarget = nil
                        authenticateForDangerousAction(reason: targetValue ? "验证身份以将仓库设为私有" : "验证身份以将仓库设为公开") {
                            await changeVisibility(to: targetValue)
                        }
                    }
                }
                Button("取消", role: .cancel) { visibilityTarget = nil }
            } message: {
                Text((visibilityTarget == true
                     ? "设为私有后，只有你自己（以及被邀请的协作者）能看到这个仓库。"
                     : "设为公开后，仓库代码、Release 和网盘文件将对所有人可见，请确认没有敏感内容。")
                     + (settings.dangerousActionAuthEnabled ? "确认后会要求本地身份验证。" : "当前已关闭「危险操作验证」，确认后会直接执行。"))
            }
            .alert("分享校验提示", isPresented: Binding(
                get: { sourceZipShareWarning != nil },
                set: { if !$0 { sourceZipShareWarning = nil; pendingSourceZipShareURL = nil } }
            )) {
                if let url = pendingSourceZipShareURL {
                    Button("仍然分享", role: .destructive) {
                        sourceZipShareWarning = nil
                        pendingSourceZipShareURL = nil
                        activeSheet = .share(url)
                    }
                }
                Button("取消", role: .cancel) {
                    sourceZipShareWarning = nil
                    pendingSourceZipShareURL = nil
                }
            } message: {
                Text(sourceZipShareWarning ?? "")
            }
    }

    private var mainList: some View {
        List {
            headerSection
            sourceSection
            statusSections
            if let err = errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }
            releaseSections
        }
    }

    private var sourceZipKey: String { "repo-source-\(repo.id)" }
    private var sourceZipState: DownloadState? { dm.states[sourceZipKey] }
    private var sourceZipURL: URL? { dm.localURL(for: sourceZipKey) }
    private var sourceZipError: String? {
        if let st = sourceZipState, case .failed(let msg) = st.phase { return msg }
        return nil
    }

    private var sourceSection: some View {
        Section(header: Text("源码与文件"), footer: Text("可以像文件管理器一样逐层浏览仓库全部文件，也可以下载默认分支源码 ZIP（保存在「设置 → 已下载文件」）。")) {
            NavigationLink(destination: RepoSourceBrowserView(repo: repo)) {
                Label("浏览全部源码和文件", systemImage: "folder")
            }
            sourceZipRow
        }
    }

    @ViewBuilder
    private var sourceZipRow: some View {
        if let url = sourceZipURL {
            HStack(spacing: 10) {
                Label("源码 ZIP 已下载", systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green)
                    .font(.subheadline)
                Spacer()
                Button("分享") {
                    pendingSourceZipShareURL = url
                    sourceZipShareWarning = "源码 ZIP 没有可用的期望 SHA256，无法校验完整性。仍要分享吗？"
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderless)
            }
        } else if let st = sourceZipState, st.phase == .downloading || st.phase == .paused {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: st.progress)
                Text("\(st.phase == .paused ? "源码 ZIP 已暂停" : "正在下载源码 ZIP") \(Int(st.progress * 100))% · \(Fmt.bytes(st.receivedBytes)) / \(st.totalBytes > 0 ? Fmt.bytes(st.totalBytes) : "?")")
                    .font(.caption)
                    .foregroundColor(.secondary)
                DownloadControlBar(dm: dm, key: sourceZipKey)
            }
            .padding(.vertical, 2)
        } else if let err = sourceZipError {
            VStack(alignment: .leading, spacing: 6) {
                Label("源码下载失败：\(err)", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundColor(.red)
                Button("重试下载源码 ZIP") { startSourceZip() }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        } else {
            Button {
                startSourceZip()
            } label: {
                Label("下载源码 ZIP", systemImage: "arrow.down.doc")
            }
        }
    }

    private func startSourceZip() {
        guard let token = auth.token else { return }
        _ = dm.startRepoArchive(repo: repo, token: token)
    }

    private var headerSection: some View {
        Section(footer: Text("点右上角 + 可管理项目：发布 Release、上传源码 zip、编辑描述 / 重命名 / README、切换公开或私有，或删除项目。")) {
            if let desc = displayDescription, !desc.isEmpty {
                Text(desc).font(.subheadline)
            }
            Button {
                showReadme = true
            } label: {
                HStack {
                    Label("查看说明", systemImage: "doc.text")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.accentColor)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showReadme) {
                RepoReadmeSheet(owner: repo.ownerName, repoName: repo.name, description: displayDescription)
            }
            HStack(spacing: 8) {
                Label(currentIsPrivate ? "私有仓库" : "公开仓库", systemImage: currentIsPrivate ? "lock.fill" : "globe")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(currentIsPrivate ? .orange : .green)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill((currentIsPrivate ? Color.orange : Color.green).opacity(0.12))
                    )
                Spacer()
                if changingVisibility {
                    ProgressView()
                }
            }
            HStack {
                Label(repo.fullName, systemImage: "folder")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                if let urlStr = repo.htmlUrl, let url = URL(string: urlStr) {
                    Button {
                        SchemeHandler.openInSafari(url)
                    } label: {
                        Label("GitHub", systemImage: "safari").font(.caption)
                    }
                }
            }
            Text("更新于 \(Fmt.dateTime(repo.updatedAt))")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    @ViewBuilder
    private var statusSections: some View {
        if let msg = manageStatus {
            Section {
                Label(msg, systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundColor(.green)
            }
        }
        if let err = manageError {
            Section {
                Label(err, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundColor(.red)
            }
        }
    }

    @ViewBuilder
    private var releaseSections: some View {
        if loading && releases.isEmpty {
            Section {
                HStack { Spacer(); ProgressView(); Spacer() }
            }
        } else if releases.isEmpty {
            Section(header: Text("Release")) {
                Text("没有 Release").foregroundColor(.secondary)
            }
        } else {
            Section(header: Text("Release 版本")) {
                ForEach(releases) { release in
                    NavigationLink(destination: ManagedReleaseDetailView(
                        repo: repo,
                        release: release,
                        onChanged: { Task { await loadReleases(force: true) } }
                    )) {
                        ReleaseVersionRow(release: release)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sheetContent(_ item: RepoDetailSheet) -> some View {
        switch item {
        case .share(let url):
            ShareSheet(items: [url])
        case .newRelease:
            NewReleaseSheet(repo: repo, onPublished: {
                manageStatus = "Release 已发布"
                Task { await loadReleases(force: true) }
            })
        case .sourceZip:
            SourceZipUploadSheet(repo: repo, onFinished: {
                manageStatus = "源码上传流程已开始/完成"
            })
        case .editReadme:
            EditReadmeSheet(repo: repo, onSaved: {
                manageStatus = "README 已更新"
                onUpdated?()
            })
        }
    }

    private func loadReleases(force: Bool) async {
        guard let token = auth.token else { return }
        let cacheName = "releases_\(repo.id).json"

        var cached: CachedReleases?
        if let c = CacheStore.shared.load(CachedReleases.self, from: cacheName) {
            cached = c
            releases = c.releases
            if !force, Date().timeIntervalSince(c.fetchedAt) < settings.cacheTTL { return }
        }

        guard !loading else { return }
        loading = true
        defer { loading = false }

        do {
            let result = try await GitHubAPI(token: token).releases(owner: repo.ownerName, repo: repo.name, etag: cached?.etag)
            switch result {
            case .notModified:
                if var c = cached {
                    c.fetchedAt = Date()
                    CacheStore.shared.save(c, to: cacheName)
                }
                LogStore.shared.info("Release 列表未变更（304）: \(repo.fullName)")
            case .ok(let list, let etag):
                releases = list
                CacheStore.shared.save(CachedReleases(releases: list, fetchedAt: Date(), etag: etag), to: cacheName)
                LogStore.shared.info("加载 Release 成功: \(repo.fullName)，共 \(list.count) 个版本")
            }
            errorMessage = nil
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
            if releases.isEmpty {
                LogStore.shared.error("加载 Release 失败: \(error.localizedDescription)")
            }
        }
    }

    /// 高风险操作（删除仓库 / Release 资产、修改可见性）在系统确认弹窗之外，再要求一次本地设备鉴权（Face ID / 触控 ID / 锁屏密码）。
    /// 用户可在「设置 → 安全」关闭「危险操作需要再次验证身份」；关闭后仅保留确认弹窗。
    private func authenticateForDangerousAction(reason: String, action: @escaping () async -> Void) {
        guard settings.dangerousActionAuthEnabled else {
            Task { @MainActor in await action() }
            return
        }
        guard AppLockAuth.canAuthenticate() else {
            manageError = "此操作需要先验证设备锁屏密码 / Face ID，但当前设备未设置锁屏密码，已取消操作。"
            return
        }
        Task { @MainActor in
            let (success, message) = await AppLockAuth.authenticateAsync(reason: reason)
            if success {
                await action()
            } else if let message = message {
                manageError = message
            }
        }
    }

    private func saveDescription() async {
        guard let token = auth.token else { return }
        let clean = descText.trimmingCharacters(in: .whitespacesAndNewlines)
        manageError = nil
        manageStatus = nil
        do {
            let updated = try await GitHubAPI(token: token).updateRepo(
                owner: repo.ownerName,
                repo: repo.name,
                description: clean.isEmpty ? nil : clean
            )
            await MainActor.run {
                editedDescription = updated.description ?? ""
                manageStatus = "项目描述已更新"
            }
            LogStore.shared.info("更新项目描述: \(repo.fullName)")
            onUpdated?()
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            await MainActor.run {
                manageError = "更新描述失败：" + repoManageErrorText(error)
            }
        }
    }

    private func renameRepository() async {
        guard let token = auth.token, !renamingRepo else { return }
        guard let clean = RepoNameRules.normalized(renameRepoText) else {
            manageStatus = nil
            manageError = "项目名只能包含字母、数字、连字符、点和下划线，且长度不超过 100。"
            return
        }
        if clean == repo.name {
            manageError = "新项目名和当前名称相同"
            return
        }
        renamingRepo = true
        manageError = nil
        manageStatus = nil
        do {
            let updated = try await GitHubAPI(token: token).renameRepo(
                owner: repo.ownerName,
                repo: repo.name,
                newName: clean
            )
            let defaults = UserDefaults.standard
            if defaults.string(forKey: "netdisk_repo")?.caseInsensitiveCompare(repo.fullName) == .orderedSame {
                defaults.set(updated.fullName, forKey: "netdisk_repo")
            }
            await MainActor.run { renamingRepo = false }
            LogStore.shared.info("重命名项目: \(repo.fullName) → \(updated.fullName)")
            onUpdated?()
            dismiss()
        } catch APIError.unauthorized {
            await MainActor.run { renamingRepo = false }
            auth.handleUnauthorized()
        } catch {
            await MainActor.run {
                renamingRepo = false
                manageError = "重命名失败：" + repoManageErrorText(error)
            }
        }
    }

    private func changeVisibility(to isPrivate: Bool) async {
        guard let token = auth.token else { return }
        changingVisibility = true
        manageError = nil
        manageStatus = nil
        do {
            let updated = try await GitHubAPI(token: token).setRepoVisibility(
                owner: repo.ownerName,
                repo: repo.name,
                isPrivate: isPrivate
            )
            await MainActor.run {
                changingVisibility = false
                visibilityPrivate = updated.isPrivate
                manageStatus = updated.isPrivate ? "已设为私有项目" : "已设为公开项目"
            }
            LogStore.shared.info("切换项目可见性: \(repo.fullName) → \(updated.isPrivate ? "私有" : "公开")")
            onUpdated?()
        } catch APIError.unauthorized {
            await MainActor.run { changingVisibility = false }
            auth.handleUnauthorized()
        } catch {
            await MainActor.run {
                changingVisibility = false
                manageError = "切换可见性失败：" + repoManageErrorText(error)
            }
        }
    }

    private func deleteRepository() async {
        guard let token = auth.token else { return }
        deletingRepo = true
        manageError = nil
        manageStatus = nil
        do {
            try await GitHubAPI(token: token).deleteRepo(owner: repo.ownerName, repo: repo.name)
            await MainActor.run { deletingRepo = false }
            LogStore.shared.info("已删除项目仓库: \(repo.fullName)")
            onDeleted?()
            dismiss()
        } catch APIError.unauthorized {
            deletingRepo = false
            auth.handleUnauthorized()
        } catch {
            await MainActor.run {
                deletingRepo = false
                manageError = "删除项目失败：" + repoManageErrorText(error)
            }
        }
    }
}

/// 自己仓库里的某个 Release 版本：点进二级页再显示附件，避免项目首页被大量文件撑长。
struct ManagedReleaseDetailView: View {
    let repo: Repo
    let release: Release
    var onChanged: (() -> Void)? = nil

    @EnvironmentObject var auth: AuthManager
    @EnvironmentObject var settings: AppSettings
    @State private var assets: [ReleaseAsset]
    @State private var showOtherAssets = false
    @State private var shareItem: ShareSheetItem?
    @State private var assetToDelete: ReleaseAsset?
    @State private var errorMessage: String?

    init(repo: Repo, release: Release, onChanged: (() -> Void)? = nil) {
        self.repo = repo
        self.release = release
        self.onChanged = onChanged
        _assets = State(initialValue: release.assets)
    }

    private var visibleAssets: [ReleaseAsset] {
        assets.filter { showOtherAssets || $0.packageType != .other }
    }

    private var notes: String {
        (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(GlassTheme.accent.opacity(0.12))
                            .frame(width: 40, height: 40)
                        Image(systemName: "tag.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(GlassTheme.accent)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(release.tagName)
                                .font(.headline)
                                .lineLimit(2)
                            if release.prerelease { Badge(text: "预发布", color: .orange) }
                            if release.draft { Badge(text: "草稿", color: .gray) }
                        }
                        if let name = release.name, !name.isEmpty, name != release.tagName {
                            Text(name)
                                .font(.subheadline)
                                .foregroundColor(.primary)
                        }
                        Text(Fmt.dateTime(release.publishedAt ?? release.createdAt))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            if !notes.isEmpty {
                Section(header: Text("更新说明")) {
                    MarkdownReadmeView(text: notes, owner: repo.ownerName, repoName: repo.name)
                        .padding(.vertical, 4)
                }
            }

            Section(header: Text("附件（\(visibleAssets.count)）")) {
                Toggle("显示其他类型资产（非 deb/ipa）", isOn: $showOtherAssets)
                    .font(.footnote)
                if visibleAssets.isEmpty {
                    Text(assets.isEmpty ? "这个版本没有附件" : "没有 deb / ipa 资产")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                ForEach(visibleAssets) { asset in
                    AssetRowView(
                        asset: asset,
                        repo: repo,
                        release: release,
                        onShare: { url in shareItem = ShareSheetItem(url: url) },
                        onDeleteAsset: { target in assetToDelete = target }
                    )
                }
            }

            if let errorMessage = errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(release.tagName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .confirmationDialog(
            "删除 GitHub 上的这个资产？",
            isPresented: Binding(
                get: { assetToDelete != nil },
                set: { if !$0 { assetToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除资产", role: .destructive) {
                if let asset = assetToDelete {
                    assetToDelete = nil
                    requestDelete(asset)
                } else {
                    assetToDelete = nil
                }
            }
            Button("取消", role: .cancel) { assetToDelete = nil }
        } message: {
            Text("会永久删除 GitHub 上 \(assetToDelete?.name ?? "")，不能恢复。")
        }
    }

    private func requestDelete(_ asset: ReleaseAsset) {
        guard settings.dangerousActionAuthEnabled else {
            Task { await performDelete(asset) }
            return
        }
        guard AppLockAuth.canAuthenticate() else {
            errorMessage = "删除 Release 资产需要先验证设备锁屏密码 / Face ID，但当前设备未设置锁屏密码，已取消操作。"
            return
        }
        Task { @MainActor in
            let (success, message) = await AppLockAuth.authenticateAsync(reason: "验证身份以永久删除 GitHub Release 资产 \(asset.name)")
            if success {
                await performDelete(asset)
            } else if let message = message {
                errorMessage = message
            }
        }
    }

    private func performDelete(_ asset: ReleaseAsset) async {
        guard let token = auth.token else { return }
        errorMessage = nil
        do {
            try await GitHubAPI(token: token).deleteAsset(owner: repo.ownerName, repo: repo.name, assetId: asset.id)
            await MainActor.run {
                assets.removeAll { $0.id == asset.id }
                onChanged?()
            }
            LogStore.shared.info("已删除 GitHub 资产: \(asset.name)")
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            errorMessage = "删除失败：\(error.localizedDescription)"
        }
    }
}

struct AssetRowView: View {
    let asset: ReleaseAsset
    let repo: Repo
    let release: Release
    var onShare: (URL) -> Void
    var onDeleteAsset: (ReleaseAsset) -> Void

    @EnvironmentObject var auth: AuthManager
    @ObservedObject var dm = DownloadManager.shared
    @State private var copiedLink = false
    @State private var pendingShareURL: URL?
    @State private var shareGateMessage: String?

    private var key: String { "asset-\(asset.id)" }

    var body: some View {
        let state = dm.states[key]
        let localURL = dm.localURL(for: key)
        let downloaded = localURL != nil
        let isDownloading = state?.phase == .downloading
        let expected = asset.expectedSHA256

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: typeIcon)
                    .foregroundColor(typeColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(asset.displayName)
                        .font(.subheadline)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Badge(text: asset.packageType.label, color: typeColor)
                        Text(Fmt.bytes(asset.size))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if let exp = expected {
                            Text("digest \(Fmt.shortHash(exp))")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                Spacer()
                Menu {
                    if !repo.isPrivate, let link = asset.browserDownloadUrl {
                        Button {
                            UIPasteboard.general.string = link
                            copiedLink = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                copiedLink = false
                            }
                        } label: {
                            Label(copiedLink ? "已复制直链" : "复制直链", systemImage: "link")
                        }
                    }
                    if downloaded {
                        Button {
                            if let url = localURL { requestShare(url) }
                        } label: {
                            Label("分享文件", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            dm.verify(key: key, expected: expected)
                        } label: {
                            Label("校验 SHA256", systemImage: "checkmark.seal")
                        }
                        Button(role: .destructive) {
                            dm.deleteLocal(key: key)
                        } label: {
                            Label("删除本地文件", systemImage: "trash")
                        }
                    } else if !isDownloading {
                        Button {
                            if let urlStr = asset.browserDownloadUrl, let url = URL(string: urlStr) {
                                SchemeHandler.openInSafari(url)
                            }
                        } label: {
                            Label("在浏览器打开下载页", systemImage: "safari")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        onDeleteAsset(asset)
                    } label: {
                        Label("删除 GitHub 资产", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundColor(.secondary)
                }
            }

            if copiedLink {
                Label("已复制直链到剪贴板", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundColor(.green)
            }

            if let st = state, st.phase == .downloading || st.phase == .paused {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: st.progress)
                    Text("\(st.phase == .paused ? "已暂停" : "下载中") \(Int(st.progress * 100))% · \(Fmt.bytes(st.receivedBytes)) / \(st.totalBytes > 0 ? Fmt.bytes(st.totalBytes) : "?")")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    DownloadControlBar(dm: dm, key: key)
                }
            } else if let st = state, case .failed(let msg) = st.phase {
                Label("下载失败: \(msg)", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundColor(.red)
                Button("重试下载") { startDownload() }
                    .font(.caption)
            } else if downloaded {
                HStack(spacing: 10) {
                    if asset.packageType == .ipa {
                        Button {
                            installIPA(localURL: localURL)
                        } label: {
                            Label("TrollStore 安装", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button {
                            if let url = localURL { requestShare(url) }
                        } label: {
                            Label(asset.packageType == .deb ? "分享到 Sileo" : "分享文件", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button("校验") { dm.verify(key: key, expected: expected) }
                        .buttonStyle(.bordered)
                    Spacer()
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text("已下载")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .font(.caption)
            } else {
                Button {
                    startDownload()
                } label: {
                    Label("下载", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.bordered)
                .font(.caption)
            }

            if let vs = dm.verifyStates[key] {
                VerifyBadge(state: vs)
            }
        }
        .padding(.vertical, 2)
        .alert("文件校验提示", isPresented: Binding(
            get: { shareGateMessage != nil },
            set: { if !$0 { shareGateMessage = nil; pendingShareURL = nil } }
        )) {
            if let url = pendingShareURL {
                Button("仍然分享", role: .destructive) {
                    shareGateMessage = nil
                    pendingShareURL = nil
                    onShare(url)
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

    /// 手动分享/安装同样要经过校验：通过直接继续；不匹配、缺少摘要或失败必须用户明确确认。
    private func requestShare(_ url: URL) {
        let expected = asset.expectedSHA256
        Task { @MainActor in
            let state = await dm.verifyResult(key: key, expected: expected)
            switch state {
            case .verified:
                onShare(url)
            case .mismatch(let exp, let actual):
                pendingShareURL = url
                shareGateMessage = "SHA256 校验不匹配（期望 \(Fmt.shortHash(exp))，实际 \(Fmt.shortHash(actual))）。仍要分享/安装吗？"
            case .hashed:
                pendingShareURL = url
                shareGateMessage = "来源没有提供期望 SHA256，无法确认文件完整性。仍要分享/安装吗？"
            case .failed(let message):
                pendingShareURL = url
                shareGateMessage = "SHA256 校验失败：\(message)。仍要分享/安装吗？"
            }
        }
    }

    private var typeIcon: String {
        switch asset.packageType {
        case .ipa: return "square.and.arrow.down"
        case .deb: return "shippingbox"
        case .other: return "doc"
        }
    }

    private var typeColor: Color {
        switch asset.packageType {
        case .ipa: return .blue
        case .deb: return .purple
        case .other: return .secondary
        }
    }

    private func installIPA(localURL: URL?) {
        // 统一走本地文件的系统分享面板，由用户选择 TrollStore 安装；
        // 不再回退 apple-magnifier:// 远程 scheme（避免误跳放大镜/持久化助手，也绕过本地文件校验）。
        guard let localURL = localURL else { return }
        requestShare(localURL)
    }

    private func startDownload() {
        guard let token = auth.token else { return }
        _ = dm.startReleaseAsset(asset: asset, repo: repo, release: release, token: token)
    }
}

// MARK: - 源码 zip 自动解压工作流

let sourceUnzipWorkflow = #"""
name: source-unzip
on:
  push:
    paths:
      - 'source_upload/**'
permissions:
  contents: write
jobs:
  unzip:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
      - name: Unzip source archive
        run: |
          set -e
          shopt -s nullglob
          files=(source_upload/*.zip)
          if [ ${#files[@]} -eq 0 ]; then
            echo "no zip to process"
            exit 0
          fi
          ZIP="${files[0]}"
          TMP=$(mktemp -d)
          unzip -q -o "$ZIP" -d "$TMP"
          rm -rf "$TMP/__MACOSX"
          find "$TMP" -name '.DS_Store' -delete
          shopt -s dotglob nullglob
          entries=("$TMP"/*)
          if [ ${#entries[@]} -eq 1 ] && [ -d "${entries[0]}" ]; then
            TMP="${entries[0]}"
          fi
          shopt -s dotglob nullglob
          for item in "$TMP"/*; do
            base=$(basename "$item")
            if [ "$base" = ".git" ] || [ "$base" = ".github" ] || [ "$base" = "source_upload" ]; then
              continue
            fi
            rm -rf "./$base"
            cp -R "$item" "./"
          done
          rm -rf source_upload
          git config user.name "github-actions[bot]"
          git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
          git add -A
          if git diff --cached --quiet; then
            echo "no changes"
          else
            git commit -m "feat: upload source zip (auto unzip)"
            git push
          fi
"""#

// MARK: - 上传源码 zip Sheet

struct SourceZipUploadSheet: View {
    let repo: Repo
    var onFinished: (() -> Void)? = nil

    @EnvironmentObject var auth: AuthManager
    @Environment(\.dismiss) private var dismiss

    @State private var importing = false
    @State private var pickedURL: URL?
    @State private var pickedName = ""
    @State private var pickedSize: Int64 = 0
    @State private var working = false
    @State private var statusText: String?
    @State private var errorText: String?

    private let workflowPath = ".github/workflows/source-unzip.yml"

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("上传源码 zip")) {
                    Text("选择一个 zip 源码包，上传后由 GitHub Actions 自动解压到仓库根目录并提交，覆盖同名文件。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Button {
                        errorText = nil
                        DocumentPickerService.pickFiles(allowsMultipleSelection: false) { urls in
                            handlePickedZip(urls)
                        }
                    } label: {
                        Label(importing ? "正在读取…" : (pickedName.isEmpty ? "选择 zip 文件" : pickedName), systemImage: "doc.zipper")
                    }
                    .disabled(working || importing)
                    if !pickedName.isEmpty {
                        Text("大小：\(Fmt.bytes(pickedSize))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Button {
                        Task { await uploadAndUnzip() }
                    } label: {
                        Label(working ? "正在处理…" : "上传并自动解压", systemImage: "arrow.up.doc")
                    }
                    .disabled(working || importing || pickedURL == nil)
                }

                if working || statusText != nil || errorText != nil {
                    Section {
                        if let s = statusText {
                            HStack(spacing: 8) {
                                if working { ProgressView() }
                                Text(s)
                                    .font(.caption)
                                    .foregroundColor(working ? .secondary : .green)
                            }
                        }
                        if let e = errorText {
                            Label(e, systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundColor(.red)
                        }
                    }
                }

                Section(footer: Text("首次使用会在仓库里创建 .github/workflows/source-unzip.yml；压缩包里的 .github 和 source_upload 目录会被忽略；建议 zip 不超过 50 MB。若提示缺少 workflow 权限，请到「设置」退出登录后重新登录授权。")) {
                    EmptyView()
                }
            }
            .navigationTitle("上传源码 zip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") {
                        if let url = pickedURL {
                            FileImportService.removeTemporaryFiles([url])
                        }
                        dismiss()
                    }
                    .disabled(working || importing)
                }
            }
            .interactiveDismissDisabled(working || importing)
            .fileDrop { urls in
                guard !working, !importing else { return }
                errorText = nil
                handlePickedZip(urls)
            }
        }
    }

    private func handlePickedZip(_ urls: [URL]) {
        guard let url = urls.first else { return }
        let name = url.lastPathComponent
        guard name.lowercased().hasSuffix(".zip") else {
            errorText = "只能上传 .zip 文件（选中的是 \(name)）"
            return
        }
        importing = true
        errorText = nil
        statusText = nil
        Task {
            let copied = await FileImportService.copyToTemporary(from: [url], maxBytes: 50 * 1024 * 1024)
            await MainActor.run {
                importing = false
                guard let local = copied.urls.first else {
                    let failed = copied.failedNames.joined(separator: "、")
                    errorText = failed.isEmpty ? "读取所选文件失败" : "读取文件失败或超过 50 MB：\(failed)"
                    return
                }
                pickedURL = local
                pickedName = local.lastPathComponent
                let attrs = try? FileManager.default.attributesOfItem(atPath: local.path)
                pickedSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            }
        }
    }

    private func uploadAndUnzip() async {
        guard let url = pickedURL, let token = auth.token else { return }
        let name = url.lastPathComponent
        guard name.lowercased().hasSuffix(".zip") else {
            errorText = "只能上传 .zip 文件（选中的是 \(name)）"
            return
        }
        working = true
        errorText = nil
        statusText = "正在准备…"

        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            FileImportService.removeTemporaryFiles([url])
        }

        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            guard fileSize > 0 else {
                errorText = "zip 文件是空的或读不到内容"
                working = false
                return
            }
            guard fileSize <= 50 * 1024 * 1024 else {
                errorText = "文件有 \(Fmt.bytes(fileSize))，超过 50 MB 不支持在 App 内上传"
                working = false
                return
            }
            let api = GitHubAPI(token: token)

            statusText = "正在检查 Actions 工作流…"
            if try await api.fileInfo(owner: repo.ownerName, repo: repo.name, path: workflowPath) == nil {
                try await api.putFile(
                    owner: repo.ownerName,
                    repo: repo.name,
                    path: workflowPath,
                    data: Data(sourceUnzipWorkflow.utf8),
                    message: "chore: add source-unzip workflow",
                    sha: nil
                )
            }

            let safeName = CacheStore.sanitizeFilename(name)
            let uploadPath = "source_upload/\(safeName)"
            let existing = try await api.fileInfo(owner: repo.ownerName, repo: repo.name, path: uploadPath)

            statusText = "正在流式上传 \(name)（\(Fmt.bytes(fileSize))）…"
            try await api.putFileFromURL(
                owner: repo.ownerName,
                repo: repo.name,
                path: uploadPath,
                fileURL: url,
                message: "chore: upload source \(name)",
                sha: existing?.sha
            )

            statusText = "上传成功，Actions 正在解压并提交源码（约 1 分钟）…"
            var done = false
            for _ in 0..<24 {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                let remaining = try await api.fileInfo(owner: repo.ownerName, repo: repo.name, path: uploadPath)
                if remaining == nil {
                    done = true
                    break
                }
            }
            if done {
                statusText = "解压完成，源码已自动更新到仓库根目录"
            } else {
                statusText = "上传成功，但 2 分钟内还没检测到 Actions 完成；请确认仓库已启用 Actions，稍后到 GitHub 页面查看。"
            }
            LogStore.shared.info("源码 zip 上传流程结束: \(repo.fullName) / \(name) done=\(done)")
            onFinished?()
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            errorText = "上传失败：" + repoManageErrorText(error)
        }
        working = false
    }
}

// MARK: - 新建 Release Sheet

struct NewReleaseSheet: View {
    let repo: Repo
    var onPublished: () -> Void

    @EnvironmentObject var auth: AuthManager
    @Environment(\.dismiss) private var dismiss

    @State private var tag = ""
    @State private var title = ""
    @State private var notes = ""
    @State private var prerelease = false
    @State private var files: [URL] = []
    @State private var importingFiles = false
    @State private var publishing = false
    @State private var progressText: String?
    @State private var errorText: String?

    private var trimmedTag: String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("版本信息")) {
                    TextField("版本号（必填，如 v1.2.0）", text: $tag)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    TextField("标题（可选）", text: $title)
                    Toggle("预发布版本", isOn: $prerelease)
                }

                Section(header: Text("更新说明")) {
                    TextEditor(text: $notes)
                        .frame(minHeight: 110)
                }

                Section(header: Text("Release 附件（ipa / deb / zip 等，可多选）")) {
                    Button {
                        DocumentPickerService.pickFiles(allowsMultipleSelection: true) { urls in
                            handlePickedReleaseFiles(urls)
                        }
                    } label: {
                        Label(importingFiles ? "正在导入文件…" : "选择要上传的文件", systemImage: "paperclip")
                    }
                    .disabled(publishing || importingFiles)
                    ForEach(files.indices, id: \.self) { idx in
                        HStack(spacing: 8) {
                            Image(systemName: "doc")
                                .foregroundColor(.secondary)
                            Text(files[idx].lastPathComponent)
                                .font(.footnote)
                                .lineLimit(1)
                            Spacer()
                            Button(role: .destructive) {
                                let removed = files.remove(at: idx)
                                FileImportService.removeTemporaryFiles([removed])
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(publishing || importingFiles)
                        }
                    }
                }

                if publishing || progressText != nil || errorText != nil {
                    Section {
                        if let p = progressText {
                            HStack(spacing: 8) {
                                if publishing { ProgressView() }
                                Text(p)
                                    .font(.caption)
                                    .foregroundColor(publishing ? .secondary : .green)
                            }
                        }
                        if let e = errorText {
                            Label(e, systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundColor(.red)
                        }
                    }
                }

                Section {
                    Button {
                        Task { await publish() }
                    } label: {
                        HStack {
                            Spacer()
                            Text(publishing ? "正在发布…" : "发布 Release")
                                .bold()
                            Spacer()
                        }
                    }
                    .disabled(publishing || importingFiles || trimmedTag.isEmpty)
                }
            }
            .navigationTitle("新建 Release")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        cleanupFiles()
                        dismiss()
                    }
                    .disabled(publishing || importingFiles)
                }
            }
            .interactiveDismissDisabled(publishing || importingFiles)
            .fileDrop { urls in
                guard !publishing, !importingFiles else { return }
                handlePickedReleaseFiles(urls)
            }
        }
    }

    private func handlePickedReleaseFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        importingFiles = true
        errorText = nil
        Task {
            let copied = await FileImportService.copyToTemporary(from: urls)
            await MainActor.run {
                importingFiles = false
                for url in copied.urls {
                    if files.contains(where: { $0.lastPathComponent == url.lastPathComponent }) {
                        FileImportService.removeTemporaryFiles([url])
                    } else {
                        files.append(url)
                    }
                }
                if !copied.failedNames.isEmpty {
                    errorText = "部分文件导入失败：\(copied.failedNames.joined(separator: "、"))"
                }
            }
        }
    }

    private func cleanupFiles() {
        FileImportService.removeTemporaryFiles(files)
        files.removeAll()
    }

    private func publish() async {
        guard let token = auth.token else { return }
        let cleanTag = trimmedTag
        guard !cleanTag.isEmpty else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        publishing = true
        errorText = nil
        progressText = "正在创建 Release…"

        do {
            let api = GitHubAPI(token: token)
            let rel = try await api.createRelease(
                owner: repo.ownerName,
                repo: repo.name,
                tag: cleanTag,
                name: cleanTitle.isEmpty ? cleanTag : cleanTitle,
                body: notes,
                prerelease: prerelease
            )

            for (idx, url) in files.enumerated() {
                progressText = "正在上传附件 \(idx + 1)/\(files.count)：\(url.lastPathComponent)"
                let scoped = url.startAccessingSecurityScopedResource()
                do {
                    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                    let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                    guard size > 0 else {
                        throw NSError(domain: "PackageHub", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(url.lastPathComponent) 是空文件或读不到内容"])
                    }
                    _ = try await api.uploadReleaseAsset(
                        owner: repo.ownerName,
                        repo: repo.name,
                        releaseId: rel.id,
                        fileName: url.lastPathComponent,
                        fileURL: url,
                        fileSize: size
                    )
                    if scoped { url.stopAccessingSecurityScopedResource() }
                    FileImportService.removeTemporaryFiles([url])
                } catch {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                    throw error
                }
            }

            progressText = nil
            LogStore.shared.info("发布 Release 成功: \(repo.fullName) \(cleanTag)，附件 \(files.count) 个")
            await MainActor.run {
                publishing = false
                onPublished()
                dismiss()
            }
        } catch APIError.unauthorized {
            publishing = false
            auth.handleUnauthorized()
        } catch {
            await MainActor.run {
                publishing = false
                progressText = nil
                errorText = "发布失败：" + repoManageErrorText(error)
                cleanupFiles()
            }
        }
    }
}

// MARK: - 编辑 README Sheet

struct EditReadmeSheet: View {
    let repo: Repo
    var onSaved: () -> Void

    @EnvironmentObject var auth: AuthManager
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var existingSHA: String?
    @State private var loading = true
    @State private var saving = false
    @State private var loadError: String?
    @State private var saveError: String?

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if loading {
                    Spacer()
                    ProgressView("正在读取 README…")
                    Spacer()
                } else if let err = loadError {
                    Spacer()
                    VStack(spacing: 10) {
                        Text(err)
                            .font(.footnote)
                            .foregroundColor(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Button("重试") { Task { await load() } }
                            .buttonStyle(.bordered)
                    }
                    Spacer()
                } else {
                    TextEditor(text: $text)
                        .font(.system(.footnote, design: .monospaced))
                        .padding(8)
                        .disabled(saving)
                }
                if let err = saveError {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
            }
            .navigationTitle("编辑 README")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(saving ? "保存中…" : "保存") {
                        Task { await save() }
                    }
                    .disabled(loading || saving || loadError != nil)
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        guard let token = auth.token else { return }
        loading = true
        loadError = nil
        do {
            let got = try await GitHubAPI(token: token).getFileText(owner: repo.ownerName, repo: repo.name, path: "README.md")
            await MainActor.run {
                if let got = got {
                    existingSHA = got.sha
                    text = got.text
                } else {
                    existingSHA = nil
                    text = "# \(repo.name)\n\n\(repo.description ?? "")\n"
                }
                loading = false
            }
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            await MainActor.run {
                loading = false
                loadError = "读取 README 失败：\(error.localizedDescription)"
            }
        }
    }

    private func save() async {
        guard let token = auth.token else { return }
        saving = true
        saveError = nil
        do {
            try await GitHubAPI(token: token).putFile(
                owner: repo.ownerName,
                repo: repo.name,
                path: "README.md",
                data: Data(text.utf8),
                message: "docs: update README.md",
                sha: existingSHA
            )
            LogStore.shared.info("更新 README 成功: \(repo.fullName)")
            await MainActor.run {
                saving = false
                onSaved()
                dismiss()
            }
        } catch APIError.unauthorized {
            saving = false
            auth.handleUnauthorized()
        } catch {
            await MainActor.run {
                saving = false
                saveError = "保存失败：" + repoManageErrorText(error)
            }
        }
    }
}

// MARK: - 项目说明（README）查看器

struct RepoReadmeSheet: View {
    let owner: String
    let repoName: String
    let description: String?

    @EnvironmentObject var auth: AuthManager
    @Environment(\.dismiss) private var dismiss

    @State private var loading = true
    @State private var readmeText: String?
    @State private var readmePath = "README.md"
    @State private var errorMessage: String?

    var body: some View {
        NavigationView {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Image(systemName: "shippingbox.fill")
                                    .foregroundColor(GlassTheme.accent)
                                Text("\(owner)/\(repoName)")
                                    .font(.headline)
                                    .lineLimit(1)
                            }
                            if let desc = description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                                Text(desc)
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassCard(cornerRadius: 20, tint: GlassTheme.accent)

                        if loading {
                            HStack(spacing: 10) {
                                ProgressView().tint(GlassTheme.accent)
                                Text("正在读取 README…")
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                                Spacer(minLength: 0)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .glassCard(cornerRadius: 20, tint: GlassTheme.accent)
                        } else if let text = readmeText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            ReadmeDocumentView(text: text, owner: owner, repoName: repoName, readmePath: readmePath)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else if let err = errorMessage {
                            VStack(alignment: .leading, spacing: 10) {
                                Label(err, systemImage: "exclamationmark.triangle.fill")
                                    .font(.footnote)
                                    .foregroundColor(.red)
                                Button("重试") { Task { await load() } }
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .glassCard(cornerRadius: 20, tint: .orange)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("没有找到 README 说明", systemImage: "doc.text")
                                    .font(.subheadline.weight(.semibold))
                                Text("这个项目还没有写 README，可以先看上面的项目描述。")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .glassCard(cornerRadius: 20, tint: GlassTheme.accent)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("项目说明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await load() }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func load() async {
        guard let token = auth.token, !token.isEmpty else {
            await MainActor.run {
                loading = false
                errorMessage = "请先登录 GitHub 后再查看说明"
            }
            return
        }
        await MainActor.run {
            loading = true
            errorMessage = nil
        }
        let api = GitHubAPI(token: token)
        let candidates = ["README.md", "README.markdown", "README.rst", "README.txt", "readme.md", "Readme.md", "README"]
        do {
            for path in candidates {
                if let res = try await api.getFileText(owner: owner, repo: repoName, path: path) {
                    await MainActor.run {
                        readmeText = res.text
                        readmePath = path
                        loading = false
                    }
                    return
                }
            }
            await MainActor.run {
                readmeText = nil
                loading = false
            }
        } catch APIError.unauthorized {
            await MainActor.run { loading = false }
            auth.handleUnauthorized()
        } catch {
            await MainActor.run {
                loading = false
                errorMessage = "读取说明失败：\(error.localizedDescription)"
            }
        }
    }
}


// MARK: - README Markdown 渲染

/// 把 README 转成适合列表卡片展示的纯文本摘要。
/// 把 README 转成适合列表卡片展示的纯文本摘要。
enum ReadmePreviewFormatter {
    static func plainText(from raw: String, limit: Int = 320) -> String {
        var s = raw
        s = s.replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"!\[[^\]]*\]\([^)]+\)"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)+\|?\s*$"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^\s*#{1,6}\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^\s*[-*+]\s+"#, with: "• ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^\s*>\s?"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^\s*([-*_])\1{2,}\s*$"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[`*_~]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s*\|\s*"#, with: " · ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
        if s.count > limit { s = String(s.prefix(limit)) + "…" }
        return s
    }
}

/// README 内容 + 翻译开关：翻译结果只保存在当前查看会话中，可随时切回原文。
struct ReadmeDocumentView: View {
    let text: String
    let owner: String
    let repoName: String
    let readmePath: String

    @State private var translatedText: String?
    @State private var showingTranslation = false
    @State private var translating = false
    @State private var translationError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerCard
            if let err = translationError {
                errorBanner(err)
            }
            contentCard
        }
    }

    private var headerCard: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(GlassTheme.accent.opacity(0.12))
                    .frame(width: 38, height: 38)
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(GlassTheme.accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(readmePath)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text("\(owner)/\(repoName)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if translatedText != nil {
                Button {
                    showingTranslation.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: showingTranslation ? "doc.plaintext" : "character.bubble")
                        Text(showingTranslation ? "显示原文" : "显示翻译")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(GlassTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(GlassTheme.accent.opacity(0.10)))
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    translate()
                } label: {
                    HStack(spacing: 5) {
                        if translating {
                            ProgressView().scaleEffect(0.65)
                        } else {
                            Image(systemName: "character.bubble")
                        }
                        Text(translating ? "正在翻译…" : "翻译为中文")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(translating ? .secondary : GlassTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(GlassTheme.accent.opacity(translating ? 0.06 : 0.10)))
                }
                .buttonStyle(.plain)
                .disabled(translating)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(GlassTheme.surfaceColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(GlassTheme.separatorColor.opacity(0.55), lineWidth: 0.5)
        )
    }

    private var contentCard: some View {
        MarkdownReadmeView(
            text: showingTranslation ? (translatedText ?? text) : text,
            owner: owner,
            repoName: repoName
        )
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(GlassTheme.surfaceColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(GlassTheme.separatorColor.opacity(0.55), lineWidth: 0.5)
        )
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundColor(.orange)
            Text(message)
                .font(.caption)
                .foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.orange.opacity(0.10))
        )
    }

    private func translate() {
        guard !translating else { return }
        translating = true
        translationError = nil
        let source = text
        Task {
            do {
                let translated = try await ReadmeTranslationService.translateToSimplifiedChinese(source)
                await MainActor.run {
                    translatedText = translated
                    showingTranslation = true
                    translating = false
                }
            } catch {
                await MainActor.run {
                    translationError = "翻译失败：\(error.localizedDescription)"
                    translating = false
                }
            }
        }
    }
}

// MARK: - README Markdown 解析

enum ReadmeTableAlignment: Equatable {
    case leading
    case center
    case trailing
}

enum ReadmeMarkdownBlock {
    case heading(String, Int)
    case paragraph(String)
    case code(String)
    case bullet(Int, String)
    case numbered(String, String)
    case quote([String])
    case table(header: [String], rows: [[String]], alignments: [ReadmeTableAlignment])
    case image(String, String)
    case divider
}

enum ReadmeMarkdownParser {
    static func parse(_ raw: String) -> [ReadmeMarkdownBlock] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = preprocessMarkdown(normalized).components(separatedBy: "\n")
        var result: [ReadmeMarkdownBlock] = []
        var paragraph: [String] = []
        var quoteLines: [String] = []
        var codeLines: [String] = []
        var inCode = false

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            result.append(.paragraph(paragraph.joined(separator: " ")))
            paragraph.removeAll()
        }
        func flushQuote() {
            guard !quoteLines.isEmpty else { return }
            result.append(.quote(quoteLines))
            quoteLines.removeAll()
        }
        func flushCode() {
            guard !codeLines.isEmpty || inCode else { return }
            let code = codeLines.joined(separator: "\n")
            if !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(.code(code))
            }
            codeLines.removeAll()
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inCode, let table = parseTable(lines: lines, start: index) {
                flushParagraph()
                flushQuote()
                result.append(table.block)
                index = table.nextIndex
                continue
            }
            index += 1

            if trimmed.hasPrefix("```") {
                if inCode {
                    inCode = false
                    flushCode()
                } else {
                    flushParagraph()
                    flushQuote()
                    inCode = true
                    codeLines.removeAll()
                }
                continue
            }
            if inCode {
                codeLines.append(line)
                continue
            }
            if trimmed.isEmpty {
                flushParagraph()
                flushQuote()
                continue
            }
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" })
                if hashes.count >= 1 && hashes.count <= 6 {
                    let content = trimmed.dropFirst(hashes.count).trimmingCharacters(in: .whitespaces)
                    if !content.isEmpty {
                        flushParagraph()
                        flushQuote()
                        result.append(.heading(content, hashes.count))
                        continue
                    }
                }
            }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                flushQuote()
                result.append(.divider)
                continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph()
                let content = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                quoteLines.append(content)
                continue
            }
            if let item = bulletContent(trimmed) {
                flushParagraph()
                flushQuote()
                let leading = line.prefix(while: { $0 == " " || $0 == "\t" }).count
                result.append(.bullet(min(leading / 2, 3), item))
                continue
            }
            if let (number, item) = numberedContent(trimmed) {
                flushParagraph()
                flushQuote()
                result.append(.numbered(number, item))
                continue
            }
            if let image = imageLine(trimmed) {
                flushParagraph()
                flushQuote()
                result.append(.image(image.alt, image.path))
                continue
            }
            if let src = htmlImageSource(trimmed) {
                flushParagraph()
                flushQuote()
                result.append(.image("", src))
                continue
            }
            flushQuote()
            paragraph.append(trimmed)
        }
        flushParagraph()
        flushQuote()
        if inCode { flushCode() }
        return result
    }

    // MARK: 表格

    private static func parseTable(lines: [String], start: Int) -> (block: ReadmeMarkdownBlock, nextIndex: Int)? {
        guard start + 1 < lines.count else { return nil }
        let headerLine = lines[start].trimmingCharacters(in: .whitespaces)
        let delimiterLine = lines[start + 1].trimmingCharacters(in: .whitespaces)
        guard headerLine.contains("|"), delimiterLine.contains("|") || delimiterLine.contains("-") else { return nil }
        let headerCells = splitTableRow(headerLine)
        let delimiterCells = splitTableRow(delimiterLine)
        guard !headerCells.isEmpty, delimiterCells.count == headerCells.count,
              delimiterCells.allSatisfy({ isTableDelimiter($0) }) else { return nil }
        let alignments = delimiterCells.map(tableAlignment(_:))
        var rows: [[String]] = []
        var index = start + 2
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || !trimmed.contains("|") { break }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("#") { break }
            var cells = splitTableRow(trimmed)
            guard !cells.isEmpty else { break }
            if cells.count < headerCells.count {
                cells.append(contentsOf: Array(repeating: "", count: headerCells.count - cells.count))
            } else if cells.count > headerCells.count {
                cells = Array(cells.prefix(headerCells.count))
            }
            rows.append(cells)
            index += 1
        }
        return (.table(header: headerCells, rows: rows, alignments: alignments), index)
    }

    private static func splitTableRow(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var cells: [String] = []
        var current = ""
        var inCode = false
        var escaped = false
        for ch in trimmed {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == "`" {
                inCode.toggle()
                current.append(ch)
                continue
            }
            if ch == "|" && !inCode {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                continue
            }
            current.append(ch)
        }
        if escaped { current.append("\\") }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        if trimmed.hasPrefix("|"), let first = cells.first, first.isEmpty {
            cells.removeFirst()
        }
        if trimmed.hasSuffix("|"), let last = cells.last, last.isEmpty {
            cells.removeLast()
        }
        return cells
    }

    private static func isTableDelimiter(_ raw: String) -> Bool {
        let cell = raw.trimmingCharacters(in: .whitespaces)
        guard !cell.isEmpty else { return false }
        var dashCount = 0
        for ch in cell {
            if ch == "-" {
                dashCount += 1
            } else if ch != ":" {
                return false
            }
        }
        return dashCount >= 3
    }

    private static func tableAlignment(_ raw: String) -> ReadmeTableAlignment {
        let cell = raw.trimmingCharacters(in: .whitespaces)
        let left = cell.hasPrefix(":")
        let right = cell.hasSuffix(":")
        if left && right { return .center }
        if right { return .trailing }
        return .leading
    }

    // MARK: 行内块

    private static func bulletContent(_ line: String) -> String? {
        for prefix in ["- ", "* ", "+ "] {
            if line.hasPrefix(prefix) {
                let content = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                return content.isEmpty ? nil : content
            }
        }
        return nil
    }

    private static func numberedContent(_ line: String) -> (String, String)? {
        var digits = ""
        var idx = line.startIndex
        while idx < line.endIndex, line[idx].isNumber {
            digits.append(line[idx])
            idx = line.index(after: idx)
        }
        guard !digits.isEmpty, idx < line.endIndex else { return nil }
        let marker = line[idx]
        guard marker == "." || marker == ")" else { return nil }
        let after = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
        guard !after.isEmpty else { return nil }
        return (digits, after)
    }

    private static func imageLine(_ line: String) -> (alt: String, path: String)? {
        guard line.hasPrefix("!["), let sep = line.range(of: "](") else { return nil }
        let alt = String(line[line.index(line.startIndex, offsetBy: 2)..<sep.lowerBound])
        let rest = line[sep.upperBound...]
        guard let close = rest.firstIndex(of: ")") else { return nil }
        var path = String(rest[..<close]).trimmingCharacters(in: .whitespaces)
        if let space = path.firstIndex(of: " ") { path = String(path[..<space]) }
        guard !path.isEmpty else { return nil }
        return (alt, path)
    }

    private static func htmlImageSource(_ line: String) -> String? {
        let lower = line.lowercased()
        guard lower.contains("<img") else { return nil }
        for quote in ["\"", "'"] {
            let token = "src=" + quote
            guard let range = line.range(of: token, options: [.caseInsensitive]) else { continue }
            let rest = line[range.upperBound...]
            if let end = rest.firstIndex(of: Character(quote)) {
                let src = String(rest[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !src.isEmpty { return src }
            }
        }
        return nil
    }

    // MARK: 预处理

    private static func preprocessMarkdown(_ raw: String) -> String {
        var s = raw
        var codeReplacements: [String] = []

        // 0) 先保护代码块与行内代码，避免下面的 HTML/图片预处理破坏代码内容（例如 `--device <id>`）。
        func protectCode(pattern: String) {
            s = replacingMatches(in: s, pattern: pattern) { caps in
                guard let original = caps.first else { return "" }
                let token = "ZXQMD\(codeReplacements.count)QXZ"
                codeReplacements.append(original)
                return token
            }
        }
        protectCode(pattern: "```[\\s\\S]*?```")
        protectCode(pattern: "`[^`\\n]+`")

        // 1) 链接徽章 [![alt](img)](link) -> 直接保留图片
        s = replacingMatches(in: s, pattern: #"\[(!\[[^\]]*\]\([^)]+\))\]\([^)]+\)"#) { caps in
            caps.count > 1 ? caps[1] : caps[0]
        }

        // 2) 把行内 Markdown 图片拆成独立图片块，保证徽章/段落里的图片也能显示
        s = replacingMatches(in: s, pattern: #"!\[[^\]]*\]\([^)]+\)"#) { caps in
            "\n" + caps[0] + "\n"
        }

        // 3) HTML <img src="..."> -> Markdown 图片
        s = replacingMatches(in: s, pattern: #"(?i)<img\b[^>]*>"#) { caps in
            let tag = caps[0]
            guard let src = attributeValue("src", in: tag), !src.isEmpty else { return "" }
            let alt = attributeValue("alt", in: tag) ?? ""
            return "\n![\(alt)](\(src))\n"
        }

        // 4) HTML 链接 -> Markdown 链接
        s = replacingMatches(in: s, pattern: #"(?is)<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#) { caps in
            guard caps.count > 2 else { return caps[0] }
            let href = caps[1]
            let label = strippingHTMLTags(caps[2]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { return "" }
            return "[\(label)](\(href))"
        }
        // 4b) HTML 链接包裹的图片同样直接展开为图片块（不套外链）
        s = replacingMatches(in: s, pattern: #"\[(!\[[^\]]*\]\([^)]+\))\]\([^)]+\)"#) { caps in
            caps.count > 1 ? caps[1] : caps[0]
        }

        // 5) HTML 标题
        s = replacingMatches(in: s, pattern: #"(?is)<h([1-6])[^>]*>(.*?)</h\1>"#) { caps in
            guard caps.count > 2, let level = Int(caps[1]) else { return caps[0] }
            let title = strippingHTMLTags(caps[2]).trimmingCharacters(in: .whitespacesAndNewlines)
            return "\n" + String(repeating: "#", count: level) + " " + title + "\n"
        }

        // 6) HTML 块/列表/换行 -> Markdown 段落与列表
        s = s.replacingOccurrences(of: #"(?i)<li\b[^>]*>"#, with: "\n- ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)</?(p|div|tr|table|ul|ol|li|blockquote)\b[^>]*>"#, with: "\n", options: .regularExpression)

        // 7) 常见行内 HTML 样式 -> Markdown
        s = s.replacingOccurrences(of: #"(?i)<(strong|b)\b[^>]*>"#, with: "**", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)</(strong|b)>"#, with: "**", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)<(em|i)\b[^>]*>"#, with: "*", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)</(em|i)>"#, with: "*", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)<code\b[^>]*>"#, with: "`", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)</code>"#, with: "`", options: .regularExpression)

        // 8) 去掉剩余 HTML 标签并还原常见实体
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        s = decodeHTMLEntities(s)

        // 9) 压缩过多空行
        s = s.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)

        // 10) 还原代码块与行内代码
        for (index, original) in codeReplacements.enumerated().reversed() {
            s = s.replacingOccurrences(of: "ZXQMD\(index)QXZ", with: original)
        }
        return s
    }

    private static func replacingMatches(
        in text: String,
        pattern: String,
        options: NSRegularExpression.Options = [],
        transform: ([String]) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var result = text
        for match in matches.reversed() {
            var captures: [String] = []
            for index in 0..<match.numberOfRanges {
                let range = match.range(at: index)
                captures.append(range.location == NSNotFound ? "" : ns.substring(with: range))
            }
            result = (result as NSString).replacingCharacters(in: match.range, with: transform(captures))
        }
        return result
    }

    private static func attributeValue(_ name: String, in tag: String) -> String? {
        let pattern = "\(name)\\s*=\\s*[\"']([^\"']*)[\"']"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = tag as NSString
        guard let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges > 1 else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }

    private static func strippingHTMLTags(_ text: String) -> String {
        text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        var result = text
        let map = [
            "&nbsp;": " ",
            "&quot;": "\"",
            "&#39;": "'",
            "&apos;": "'",
            "&lt;": "<",
            "&gt;": ">",
            "&amp;": "&"
        ]
        for (key, value) in map {
            result = result.replacingOccurrences(of: key, with: value)
        }
        return result
    }
}

struct MarkdownReadmeView: View {
    let text: String
    let owner: String
    let repoName: String

    private typealias Block = ReadmeMarkdownBlock

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(ReadmeMarkdownParser.parse(text).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            if DeepLinkCenter.shared.handle(url) {
                return .handled
            }
            return .systemAction
        })
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block {
        case .heading(let content, let level):
            VStack(alignment: .leading, spacing: level <= 2 ? 8 : 4) {
                Text(inlineMarkdown(content))
                    .font(headingFont(level))
                    .fontWeight(.bold)
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if level <= 2 {
                    Rectangle()
                        .fill(GlassTheme.separatorColor.opacity(0.75))
                        .frame(height: 1)
                }
            }
            .padding(.top, level == 1 ? 0 : 4)
        case .paragraph(let content):
            Text(inlineMarkdown(content))
                .font(.system(size: 14.5))
                .lineSpacing(4)
                .foregroundColor(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .code(let content):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(content)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(GlassTheme.separatorColor.opacity(0.45), lineWidth: 0.5)
            )
        case .bullet(let level, let content):
            HStack(alignment: .top, spacing: 9) {
                Circle()
                    .fill(GlassTheme.accent)
                    .frame(width: 5, height: 5)
                    .padding(.top, 7)
                Text(inlineMarkdown(content))
                    .font(.system(size: 14))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(level) * 14)
        case .numbered(let number, let content):
            HStack(alignment: .top, spacing: 9) {
                Text("\(number).")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(GlassTheme.accent)
                    .frame(minWidth: 20, alignment: .leading)
                Text(inlineMarkdown(content))
                    .font(.system(size: 14))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        case .quote(let lines):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(GlassTheme.accent.opacity(0.55))
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        if line.isEmpty {
                            Spacer().frame(height: 2)
                        } else {
                            Text(inlineMarkdown(line))
                                .font(.system(size: 13.5))
                                .lineSpacing(3)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.vertical, 10)
                .padding(.trailing, 10)
                Spacer(minLength: 0)
            }
            .padding(.leading, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(GlassTheme.accent.opacity(0.055))
            )
        case .table(let header, let rows, let alignments):
            readmeTable(header: header, rows: rows, alignments: alignments)
        case .image(let alt, let path):
            ReadmeImageView(alt: alt, path: path, owner: owner, repoName: repoName)
        case .divider:
            Rectangle()
                .fill(GlassTheme.separatorColor.opacity(0.7))
                .frame(height: 1)
                .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func readmeTable(header: [String], rows: [[String]], alignments: [ReadmeTableAlignment]) -> some View {
        if header.count <= 2 {
            twoColumnTable(header: header, rows: rows)
        } else {
            gridTable(header: header, rows: rows, alignments: alignments)
        }
    }

    /// 两列表格按「每行一张卡片」展示，窄屏下比横向挤成一团更易读。
    private func twoColumnTable(header: [String], rows: [[String]]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(inlineMarkdown(header.first ?? ""))
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer(minLength: 6)
                Text(inlineMarkdown(header.count > 1 ? header[1] : ""))
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 2)

            if rows.isEmpty {
                Text("表格暂无内容")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 5) {
                        if !(row.first ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                            Text(inlineMarkdown(row[0]))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(GlassTheme.accent)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if row.count > 1 {
                            Text(inlineMarkdown(row[1]))
                                .font(.system(size: 14))
                                .lineSpacing(3.5)
                                .foregroundColor(.primary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(.secondarySystemBackground).opacity(0.72))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(GlassTheme.separatorColor.opacity(0.35), lineWidth: 0.5)
                    )
                }
            }
        }
    }

    /// 三列及以上表格使用可横向滑动的网格，保留表头、对齐方式和斑马纹。
    private func gridTable(header: [String], rows: [[String]], alignments: [ReadmeTableAlignment]) -> some View {
        let columnCount = max(header.count, rows.map { $0.count }.max() ?? 0, 1)
        let columnWidth: CGFloat = 142
        return ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(0..<columnCount, id: \.self) { column in
                        gridCell(
                            column < header.count ? header[column] : "",
                            alignment: alignment(at: column, in: alignments),
                            isHeader: true
                        )
                        .frame(width: columnWidth)
                    }
                }
                .background(GlassTheme.accent.opacity(0.09))

                Divider().opacity(0.6)

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(0..<columnCount, id: \.self) { column in
                            gridCell(
                                column < row.count ? row[column] : "",
                                alignment: alignment(at: column, in: alignments),
                                isHeader: false
                            )
                            .frame(width: columnWidth)
                        }
                    }
                    .background(rowIndex % 2 == 1 ? Color(.secondarySystemBackground).opacity(0.45) : Color.clear)
                    if rowIndex < rows.count - 1 {
                        Divider().opacity(0.35)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(GlassTheme.separatorColor.opacity(0.45), lineWidth: 0.5)
            )
        }
    }

    private func gridCell(_ content: String, alignment: ReadmeTableAlignment, isHeader: Bool) -> some View {
        Text(inlineMarkdown(content))
            .font(.system(size: 12.5, weight: isHeader ? .semibold : .regular))
            .foregroundColor(.primary)
            .multilineTextAlignment(textAlignment(alignment))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: frameAlignment(alignment))
    }

    private func alignment(at column: Int, in alignments: [ReadmeTableAlignment]) -> ReadmeTableAlignment {
        column < alignments.count ? alignments[column] : .leading
    }

    private func frameAlignment(_ alignment: ReadmeTableAlignment) -> Alignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func textAlignment(_ alignment: ReadmeTableAlignment) -> TextAlignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .system(size: 23, weight: .bold)
        case 2: return .system(size: 19, weight: .bold)
        case 3: return .system(size: 16, weight: .semibold)
        default: return .system(size: 14.5, weight: .semibold)
        }
    }

    private func inlineMarkdown(_ raw: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: raw, options: options)) ?? AttributedString(raw)
    }
}

// MARK: - README 图片加载

private final class ReadmeImageMemoryCache {
    static let shared = ReadmeImageMemoryCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 80
    }

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: UIImage, for key: String) {
        cache.setObject(image, forKey: key as NSString)
    }
}

struct ReadmeImageView: View {
    let alt: String
    let path: String
    let owner: String
    let repoName: String

    @EnvironmentObject var auth: AuthManager
    @State private var loadedImage: UIImage?
    @State private var failed = false

    private var isRemote: Bool {
        let lower = path.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("//")
    }

    private var cacheKey: String {
        "\(owner)/\(repoName)|\(path)"
    }

    private static let imageSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    private static let browserUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.1 Mobile/15E148 Safari/604.1"

    var body: some View {
        Group {
            if let image = loadedImage {
                loadedImageView(image)
            } else if failed {
                HStack(spacing: 7) {
                    Image(systemName: "photo")
                        .font(.caption)
                    Text("图片未能加载")
                        .font(.caption)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundColor(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(.tertiarySystemFill).opacity(0.6))
                )
            } else {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.7)
                    Text("正在加载图片…")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                }
                .frame(height: 40)
            }
        }
        .task(id: path) { await loadImage() }
    }

    @ViewBuilder
    private func loadedImageView(_ image: UIImage) -> some View {
        let width = max(image.size.width, 1)
        let height = max(image.size.height, 1)
        let isBadge = height <= 30 || (width / height >= 4 && height <= 66)
        let isSmall = !isBadge && width <= 360 && height <= 240
        if isBadge {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxHeight: 26, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if isSmall {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: min(width, 320), alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func loadImage() async {
        if let cached = ReadmeImageMemoryCache.shared.image(for: cacheKey) {
            await MainActor.run {
                loadedImage = cached
                failed = false
            }
            return
        }

        if isRemote {
            var urlString = path
            if urlString.hasPrefix("//") { urlString = "https:" + urlString }
            for url in candidateURLs(for: urlString) {
                if let image = await fetchImage(url) {
                    await finish(image)
                    return
                }
            }
            await MainActor.run { failed = true }
            return
        }

        let clean = normalizedRelativePath(path)
        guard !clean.isEmpty else {
            await MainActor.run { failed = true }
            return
        }

        // 私有/公开仓库都优先走 GitHub Contents API，图片直接以 base64 返回，不依赖 raw 域名。
        if let token = auth.token, !token.isEmpty {
            do {
                if let res = try await GitHubAPI(token: token).getFileData(owner: owner, repo: repoName, path: clean),
                   !res.data.isEmpty, let image = UIImage(data: res.data) {
                    await finish(image)
                    return
                }
            } catch {
                // API 读取失败时继续尝试其他公开 CDN / raw 地址。
            }
        }

        // 公开仓库兜底：加速前缀 → jsDelivr CDN → raw.githubusercontent.com
        let encodedPath = clean.split(separator: "/").map { part -> String in
            String(part).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(part)
        }.joined(separator: "/")
        let raw = "https://raw.githubusercontent.com/\(owner)/\(repoName)/HEAD/\(encodedPath)"
        let jsdelivr = "https://cdn.jsdelivr.net/gh/\(owner)/\(repoName)@HEAD/\(encodedPath)"

        var relativeCandidates: [String] = []
        if GitHubDownloadProxyConfig.isEnabled,
           let proxied = GitHubDownloadProxyConfig.proxiedURLString(original: raw, prefix: GitHubDownloadProxyConfig.currentPrefix) {
            relativeCandidates.append(proxied)
        }
        relativeCandidates.append(jsdelivr)
        relativeCandidates.append(raw)

        var seen = Set<String>()
        for string in relativeCandidates where !seen.contains(string) {
            seen.insert(string)
            guard let url = URL(string: string) else { continue }
            if let image = await fetchImage(url) {
                await finish(image)
                return
            }
        }
        await MainActor.run { failed = true }
    }

    private func finish(_ image: UIImage) async {
        ReadmeImageMemoryCache.shared.store(image, for: cacheKey)
        await MainActor.run {
            loadedImage = image
            failed = false
        }
    }

    /// 依次返回可尝试的图片地址：GitHub 加速前缀 → 直连 → shields.io 的 PNG 版本 → SVG/其他图片代理转 PNG。
    private func candidateURLs(for original: String) -> [URL] {
        var strings: [String] = []
        if GitHubDownloadProxyConfig.isEnabled,
           let proxied = GitHubDownloadProxyConfig.proxiedURLString(original: original, prefix: GitHubDownloadProxyConfig.currentPrefix) {
            strings.append(proxied)
        }
        strings.append(original)
        if let png = shieldsPNGURLString(original) {
            strings.append(png)
        }
        if isSVGURLString(original), let raster = rasterizedImageURLString(original) {
            strings.append(raster)
        }
        if let proxyRaster = rasterizedImageURLString(original) {
            strings.append(proxyRaster)
        }
        var seen = Set<String>()
        var urls: [URL] = []
        for string in strings where !seen.contains(string) {
            seen.insert(string)
            if let url = URL(string: string) { urls.append(url) }
        }
        return urls
    }

    /// shields.io 默认返回 SVG，UIImage 无法直接解码；把路径改成 .png 再请求。
    private func shieldsPNGURLString(_ raw: String) -> String? {
        guard var comps = URLComponents(string: raw),
              let host = comps.host?.lowercased(),
              host == "img.shields.io" else { return nil }
        var path = comps.path
        if path.hasSuffix(".svg") {
            path = String(path.dropLast(4)) + ".png"
        } else if !path.hasSuffix(".png") {
            path += ".png"
        }
        comps.path = path
        return comps.url?.absoluteString
    }

    private func isSVGURLString(_ raw: String) -> Bool {
        guard let url = URL(string: raw) else { return false }
        let lower = url.path.lowercased()
        return lower.hasSuffix(".svg") || lower.contains(".svg")
    }

    /// 把任意图片交给 images.weserv.nl 转成 PNG；既用于 SVG，也作为原站不可达时的最后兜底。
    private func rasterizedImageURLString(_ raw: String) -> String? {
        guard let comps = URLComponents(string: raw), comps.host != nil else { return nil }
        let withoutScheme = raw
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let encoded = withoutScheme.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return "https://images.weserv.nl/?output=png&url=\(encoded)"
    }

    private func normalizedRelativePath(_ raw: String) -> String {
        var clean = raw.removingPercentEncoding ?? raw
        if let hash = clean.firstIndex(of: "#") { clean = String(clean[..<hash]) }
        if let query = clean.firstIndex(of: "?") { clean = String(clean[..<query]) }
        while clean.hasPrefix("./") { clean.removeFirst(2) }
        while clean.hasPrefix("/") { clean.removeFirst() }
        var parts: [String] = []
        for part in clean.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(String(part))
        }
        return parts.joined(separator: "/")
    }

    private func fetchImage(_ url: URL) async -> UIImage? {
        await fetchImage(url, allowSVGRasterFallback: true)
    }

    private func fetchImage(_ url: URL, allowSVGRasterFallback: Bool) async -> UIImage? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 18
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await Self.imageSession.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty else {
            return nil
        }
        if let image = UIImage(data: data) {
            return image
        }
        if allowSVGRasterFallback,
           looksLikeSVG(data, contentType: http.value(forHTTPHeaderField: "Content-Type")),
           let rasterString = rasterizedImageURLString(url.absoluteString),
           rasterString != url.absoluteString,
           let rasterURL = URL(string: rasterString) {
            return await fetchImage(rasterURL, allowSVGRasterFallback: false)
        }
        return nil
    }

    private func looksLikeSVG(_ data: Data, contentType: String?) -> Bool {
        if let ct = contentType?.lowercased(), ct.contains("svg") { return true }
        guard let prefix = String(data: data.prefix(600), encoding: .utf8)?.lowercased() else { return false }
        return prefix.contains("<svg")
    }
}

struct MarkdownReadmePage: View {
    let title: String
    let text: String
    let owner: String
    let repoName: String

    var body: some View {
        ZStack {
            GlassBackdrop()
            ScrollView {
                ReadmeDocumentView(text: text, owner: owner, repoName: repoName, readmePath: title)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
