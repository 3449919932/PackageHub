import SwiftUI
import UniformTypeIdentifiers

enum RepoFilter: String, CaseIterable, Identifiable {
    case all
    case privateOnly
    case publicOnly

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部"
        case .privateOnly: return "私有"
        case .publicOnly: return "公开"
        }
    }
}

struct RepoListView: View {
    @EnvironmentObject var auth: AuthManager
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var rateLimit: RateLimitCenter

    @State private var repos: [Repo] = []
    @State private var nextPage: Int? = 1
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorMessage: String?
    @State private var loaded = false
    @State private var fromCache = false
    @State private var cacheFetchedAt: Date?
    @State private var query = ""
    @State private var filter: RepoFilter = .all

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || filter != .all
    }

    private var filteredRepos: [Repo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return repos.filter { repo in
            if filter == .privateOnly && !repo.isPrivate { return false }
            if filter == .publicOnly && repo.isPrivate { return false }
            if q.isEmpty { return true }
            return repo.name.lowercased().contains(q)
                || repo.fullName.lowercased().contains(q)
                || (repo.description ?? "").lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationView {
            List {
                if settings.showRateLimit, let info = rateLimit.info {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: rateLimit.isLow ? "exclamationmark.triangle.fill" : "gauge")
                                .foregroundColor(rateLimit.isLow ? .orange : .secondary)
                            Text("API 剩余 \(info.remaining) / \(info.limit)")
                                .font(.footnote)
                            Spacer()
                            Text("重置于 \(Fmt.dateTime(info.reset))")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                if let err = errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                if fromCache, let t = cacheFetchedAt {
                    Section {
                        Text("当前显示缓存数据（\(Fmt.dateTime(t)) 获取），下拉可强制刷新")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                if !repos.isEmpty {
                    Section {
                        Picker("筛选", selection: $filter) {
                            ForEach(RepoFilter.allCases) { f in
                                Text(f.title).tag(f)
                            }
                        }
                        .pickerStyle(.segmented)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    }
                }

                Section(header: repos.isEmpty ? nil : Text(isSearching ? "匹配 \(filteredRepos.count) / 共 \(repos.count) 个项目" : "共 \(repos.count) 个项目")) {
                    if repos.isEmpty && loading {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    } else if repos.isEmpty && loaded {
                        Text("没有仓库").foregroundColor(.secondary)
                    } else if filteredRepos.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("没有匹配的项目").font(.subheadline)
                            Text("换个关键词，或把筛选切回「全部」").font(.caption).foregroundColor(.secondary)
                        }
                        .padding(.vertical, 4)
                    }

                    ForEach(filteredRepos) { repo in
                        NavigationLink(destination: RepoDetailView(repo: repo)) {
                            RepoRow(repo: repo)
                        }
                    }

                    if !isSearching, let page = nextPage, !repos.isEmpty {
                        Button {
                            Task { await loadMore(page) }
                        } label: {
                            HStack {
                                Spacer()
                                if loadingMore {
                                    ProgressView()
                                } else {
                                    Text("加载更多（第 \(page) 页）")
                                }
                                Spacer()
                            }
                        }
                        .disabled(loadingMore)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索项目名称或描述")
            .navigationTitle("我的项目")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await load(force: true) }
                    } label: {
                        if loading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(loading)
                }
            }
            .refreshable { await load(force: true) }
            .task { await load(force: false) }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func load(force: Bool) async {
        guard let token = auth.token else { return }

        if !force, let cached = CacheStore.shared.load(CachedRepoList.self, from: "repos.json") {
            repos = cached.repos
            nextPage = cached.nextPage
            fromCache = true
            cacheFetchedAt = cached.fetchedAt
            loaded = true
            if Date().timeIntervalSince(cached.fetchedAt) < settings.cacheTTL { return }
        }

        guard !loading else { return }
        loading = true
        defer { loading = false }

        do {
            let page = try await GitHubAPI(token: token).repos(page: 1)
            repos = page.items
            nextPage = page.nextPage
            fromCache = false
            cacheFetchedAt = Date()
            errorMessage = nil
            CacheStore.shared.save(
                CachedRepoList(repos: page.items, fetchedAt: Date(), nextPage: page.nextPage, login: auth.user?.login),
                to: "repos.json"
            )
            LogStore.shared.info("加载仓库列表成功：\(page.items.count) 个")
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
            LogStore.shared.error("加载仓库失败: \(error.localizedDescription)")
            fromCache = !repos.isEmpty
        }
        loaded = true
    }

    private func loadMore(_ page: Int) async {
        guard let token = auth.token, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }

        do {
            let result = try await GitHubAPI(token: token).repos(page: page)
            let existing = Set(repos.map { $0.id })
            let newOnes = result.items.filter { !existing.contains($0.id) }
            repos.append(contentsOf: newOnes)
            nextPage = result.nextPage
            CacheStore.shared.save(
                CachedRepoList(repos: repos, fetchedAt: Date(), nextPage: nextPage, login: auth.user?.login),
                to: "repos.json"
            )
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct RepoRow: View {
    let repo: Repo

    private var tint: Color {
        let colors: [Color] = [.blue, .purple, .teal, .orange, .pink, .indigo]
        let sum = repo.name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return colors[sum % colors.count]
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(0.15))
                    .frame(width: 40, height: 40)
                Image(systemName: repo.isPrivate ? "lock.fill" : "shippingbox.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(repo.name)
                        .font(.headline)
                        .lineLimit(1)
                    if repo.isPrivate {
                        Badge(text: "私有", color: .orange)
                    }
                }
                if let desc = repo.description, !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 4) {
                    Image(systemName: "clock").font(.system(size: 10))
                    Text("更新于 \(Fmt.day(repo.updatedAt))")
                }
                .font(.caption2)
                .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}


// MARK: - 网盘（用 GitHub Release 资产存任意文件）

let netdiskTag = "netdisk"

struct NetdiskView: View {
    @EnvironmentObject var auth: AuthManager
    @ObservedObject var dm = DownloadManager.shared

    @State private var repos: [Repo] = []
    @State private var selectedFullName: String = UserDefaults.standard.string(forKey: "netdisk_repo") ?? ""
    @State private var loadingRepos = false
    @State private var creatingRepo = false

    @State private var currentRelease: Release?
    @State private var assets: [ReleaseAsset] = []
    @State private var loadingAssets = false
    @State private var errorMessage: String?

    @State private var showImporter = false
    @State private var uploading = false
    @State private var uploadingName: String?
    @State private var statusMessage: String?
    @State private var uploadError: String?

    @State private var confirmOverwriteAsset: ReleaseAsset?
    @State private var pendingUploadURL: URL?
    @State private var deleteTarget: ReleaseAsset?
    @State private var shareItem: ShareSheetItem?

    @State private var query = ""
    @State private var showNewRepoAlert = false
    @State private var newRepoName = "Files"

    private var selectedRepo: Repo? {
        repos.first { $0.fullName == selectedFullName }
    }

    private var filteredAssets: [ReleaseAsset] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return assets }
        return assets.filter { $0.name.lowercased().contains(q) }
    }

    private var totalSize: Int64 {
        assets.reduce(0) { $0 + $1.size }
    }

    var body: some View {
        NavigationView {
            List {
                if let err = errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                Section(
                    header: Text("网盘仓库"),
                    footer: Text("文件保存在所选仓库的 Release（tag：\(netdiskTag)）里，任意类型、单文件最大 2 GB。公开仓库可直接给浏览器直链；私有仓库仅登录后通过 App 下载。")
                ) {
                    if loadingRepos && repos.isEmpty {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    } else if repos.isEmpty {
                        Text("没有可用仓库，先新建一个").font(.footnote).foregroundColor(.secondary)
                    } else {
                        Picker("仓库", selection: $selectedFullName) {
                            ForEach(repos) { repo in
                                Text(repo.fullName + (repo.isPrivate ? "（私有）" : "（公开）")).tag(repo.fullName)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    Button {
                        newRepoName = "Files"
                        showNewRepoAlert = true
                    } label: {
                        Label("新建私有仓库当网盘", systemImage: "plus.rectangle.on.folder")
                    }
                    .disabled(creatingRepo || loadingRepos)
                }

                Section(header: Text("上传")) {
                    Button {
                        uploadError = nil
                        statusMessage = nil
                        showImporter = true
                    } label: {
                        Label(uploading ? "正在上传…" : "选择文件上传", systemImage: "square.and.arrow.up.on.square")
                    }
                    .disabled(uploading || selectedRepo == nil || creatingRepo)

                    if uploading {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在上传 \(uploadingName ?? "文件")…")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    if let m = statusMessage {
                        Label(m, systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundColor(.green)
                    }
                    if let e = uploadError {
                        Label(e, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }

                Section(header: Text(currentRelease == nil ? "文件" : "文件（\(filteredAssets.count)/\(assets.count) · \(Fmt.bytes(totalSize))）")) {
                    if loadingAssets && assets.isEmpty {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    } else if selectedRepo == nil {
                        Text("先在上面选择或新建一个仓库").font(.footnote).foregroundColor(.secondary)
                    } else if assets.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("网盘还是空的").font(.subheadline)
                            Text("点上面「选择文件上传」，zip / ipa / apk / deb / 图片都可以。").font(.caption).foregroundColor(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else if filteredAssets.isEmpty {
                        Text("没有匹配「\(query)」的文件").font(.footnote).foregroundColor(.secondary)
                    } else if let repo = selectedRepo, let rel = currentRelease {
                        ForEach(filteredAssets) { asset in
                            AssetRowView(
                                asset: asset,
                                repo: repo,
                                release: rel,
                                onShare: { url in shareItem = ShareSheetItem(url: url) },
                                onDeleteAsset: { asset in deleteTarget = asset }
                            )
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("网盘")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索网盘文件")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task {
                            await fetchRepos(force: true)
                            await loadAssets()
                        }
                    } label: {
                        if loadingAssets || loadingRepos { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(loadingAssets || loadingRepos)
                }
            }
            .refreshable {
                await fetchRepos(force: true)
                await loadAssets()
            }
            .task { await initialLoad() }
            .onChange(of: selectedFullName) { newValue in
                guard !newValue.isEmpty else { return }
                UserDefaults.standard.set(newValue, forKey: "netdisk_repo")
                Task { await loadAssets() }
            }
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
            }
            .sheet(isPresented: $showImporter) {
                AnyFilePicker(allowedTypes: [.data]) { urls in
                    showImporter = false
                    handlePicked(urls)
                }
            }
            .alert("新建私有仓库当网盘", isPresented: $showNewRepoAlert) {
                TextField("仓库名（如 Files）", text: $newRepoName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                Button("创建") { Task { await createNetdiskRepo() } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会创建一个带 README 的私有仓库，并设为当前网盘仓库。")
            }
            .confirmationDialog(
                "同名文件已存在",
                isPresented: Binding(
                    get: { confirmOverwriteAsset != nil },
                    set: { if !$0 { confirmOverwriteAsset = nil; pendingUploadURL = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("覆盖上传", role: .destructive) {
                    if let existing = confirmOverwriteAsset, let url = pendingUploadURL {
                        confirmOverwriteAsset = nil
                        pendingUploadURL = nil
                        overwriteAndUpload(existing: existing, url: url)
                    }
                }
                Button("取消", role: .cancel) {
                    confirmOverwriteAsset = nil
                    pendingUploadURL = nil
                }
            } message: {
                if let a = confirmOverwriteAsset {
                    Text("网盘里已有 \(a.name)（\(Fmt.bytes(a.size))），覆盖会先删除旧文件再上传新文件。")
                }
            }
            .confirmationDialog(
                "从网盘删除这个文件？",
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let asset = deleteTarget {
                        deleteTarget = nil
                        deleteAssetFromNetdisk(asset)
                    }
                }
                Button("取消", role: .cancel) { deleteTarget = nil }
            } message: {
                if let a = deleteTarget {
                    Text("会删除 GitHub 上 \(a.name) 这个 Release 资产（\(Fmt.bytes(a.size))），不能恢复。")
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    // MARK: - Load

    private func initialLoad() async {
        await fetchRepos(force: false)
        if selectedRepo == nil {
            let stored = UserDefaults.standard.string(forKey: "netdisk_repo") ?? ""
            if repos.contains(where: { $0.fullName == stored }) {
                selectedFullName = stored
            } else if let ph = repos.first(where: { $0.name.lowercased() == "packagehub" }) {
                selectedFullName = ph.fullName
            } else if let first = repos.first {
                selectedFullName = first.fullName
            }
            if selectedRepo != nil {
                UserDefaults.standard.set(selectedFullName, forKey: "netdisk_repo")
            }
        }
        if selectedRepo != nil {
            await loadAssets()
        }
    }

    private func fetchRepos(force: Bool) async {
        guard let token = auth.token else { return }
        if !force, repos.isEmpty, let cached = CacheStore.shared.load(CachedRepoList.self, from: "repos.json") {
            repos = cached.repos
        }
        if repos.isEmpty { loadingRepos = true }
        defer { loadingRepos = false }
        do {
            let page = try await GitHubAPI(token: token).repos(page: 1)
            repos = page.items
            errorMessage = nil
            CacheStore.shared.save(
                CachedRepoList(repos: page.items, fetchedAt: Date(), nextPage: page.nextPage, login: auth.user?.login),
                to: "repos.json"
            )
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            if repos.isEmpty { errorMessage = error.localizedDescription }
        }
    }

    private func loadAssets(silent: Bool = false) async {
        guard let token = auth.token, let repo = selectedRepo else {
            assets = []
            currentRelease = nil
            return
        }
        if !silent { loadingAssets = true }
        defer { loadingAssets = false }
        do {
            let rel = try await GitHubAPI(token: token).releaseByTag(owner: repo.ownerName, repo: repo.name, tag: netdiskTag)
            currentRelease = rel
            assets = (rel?.assets ?? []).sorted { $0.createdAt > $1.createdAt }
            errorMessage = nil
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            LogStore.shared.error("读取网盘文件失败: \(error.localizedDescription)")
            if !silent { errorMessage = error.localizedDescription }
        }
    }

    // MARK: - Repo

    private func createNetdiskRepo() async {
        let name = newRepoName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token = auth.token else { return }
        guard !name.isEmpty else {
            uploadError = "仓库名不能为空"
            return
        }
        creatingRepo = true
        uploadError = nil
        statusMessage = nil
        do {
            let repo = try await GitHubAPI(token: token).createRepo(name: name, isPrivate: true, description: "PackageHub 网盘存储")
            LogStore.shared.info("新建网盘仓库: \(repo.fullName)")
            await MainActor.run {
                creatingRepo = false
                if !repos.contains(where: { $0.id == repo.id }) {
                    repos.insert(repo, at: 0)
                }
                selectedFullName = repo.fullName
                UserDefaults.standard.set(repo.fullName, forKey: "netdisk_repo")
                statusMessage = "已创建仓库 \(repo.fullName)，可以开始上传了"
            }
            await loadAssets()
        } catch {
            await MainActor.run {
                creatingRepo = false
                uploadError = "创建仓库失败: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Upload

    private func handlePicked(_ urls: [URL]) {
        uploadError = nil
        statusMessage = nil
        guard let url = urls.first else { return }
        let name = url.lastPathComponent
        if let existing = assets.first(where: { $0.name == name }) {
            pendingUploadURL = url
            confirmOverwriteAsset = existing
        } else {
            performUpload(url)
        }
    }

    private func overwriteAndUpload(existing: ReleaseAsset, url: URL) {
        guard let token = auth.token, let repo = selectedRepo else { return }
        uploading = true
        uploadingName = url.lastPathComponent
        uploadError = nil
        statusMessage = nil
        Task {
            do {
                try await GitHubAPI(token: token).deleteAsset(owner: repo.ownerName, repo: repo.name, assetId: existing.id)
                await MainActor.run {
                    assets.removeAll { $0.id == existing.id }
                    performUpload(url)
                }
            } catch {
                await MainActor.run {
                    uploading = false
                    uploadingName = nil
                    uploadError = "覆盖失败: \(error.localizedDescription)"
                }
            }
        }
    }

    private func performUpload(_ url: URL) {
        guard let token = auth.token, let repo = selectedRepo else { return }
        let name = url.lastPathComponent
        uploading = true
        uploadingName = name
        uploadError = nil
        statusMessage = nil
        Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                // 选择器 asCopy 复制的临时文件，上传完清理掉
                if url.path.hasPrefix(NSTemporaryDirectory()) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                guard size > 0 else {
                    await MainActor.run {
                        uploading = false
                        uploadingName = nil
                        uploadError = "文件是空的，或读不到内容"
                    }
                    return
                }
                let maxBytes: Int64 = 2 * 1024 * 1024 * 1024
                guard size <= maxBytes else {
                    await MainActor.run {
                        uploading = false
                        uploadingName = nil
                        uploadError = "文件有 \(Fmt.bytes(size))，超过 GitHub Release 单文件 2 GB 上限"
                    }
                    return
                }
                let api = GitHubAPI(token: token)
                var rel = try await api.releaseByTag(owner: repo.ownerName, repo: repo.name, tag: netdiskTag)
                if rel == nil {
                    rel = try await api.createRelease(
                        owner: repo.ownerName,
                        repo: repo.name,
                        tag: netdiskTag,
                        name: "网盘文件",
                        body: "PackageHub 网盘上传的文件"
                    )
                }
                guard let release = rel else { throw APIError.invalidResponse }
                let asset = try await api.uploadReleaseAsset(
                    owner: repo.ownerName,
                    repo: repo.name,
                    releaseId: release.id,
                    fileName: name,
                    fileURL: url,
                    fileSize: size
                )
                LogStore.shared.info("网盘上传成功: \(asset.name)（\(Fmt.bytes(asset.size))）→ \(repo.fullName)")
                await MainActor.run {
                    uploading = false
                    uploadingName = nil
                    statusMessage = "已上传 \(asset.name)（\(Fmt.bytes(asset.size))）"
                    currentRelease = release
                    assets.removeAll { $0.id == asset.id }
                    assets.insert(asset, at: 0)
                }
                await loadAssets(silent: true)
            } catch {
                LogStore.shared.error("网盘上传失败: \(error.localizedDescription)")
                await MainActor.run {
                    uploading = false
                    uploadingName = nil
                    uploadError = "上传失败: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Delete

    private func deleteAssetFromNetdisk(_ asset: ReleaseAsset) {
        guard let token = auth.token, let repo = selectedRepo else { return }
        uploadError = nil
        statusMessage = nil
        Task {
            do {
                try await GitHubAPI(token: token).deleteAsset(owner: repo.ownerName, repo: repo.name, assetId: asset.id)
                LogStore.shared.info("网盘删除: \(asset.name) → \(repo.fullName)")
                await MainActor.run {
                    assets.removeAll { $0.id == asset.id }
                    statusMessage = "已删除 \(asset.name)"
                }
            } catch {
                await MainActor.run {
                    uploadError = "删除失败: \(error.localizedDescription)"
                }
            }
        }
    }
}
