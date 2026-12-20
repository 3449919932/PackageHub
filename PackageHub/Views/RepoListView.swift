import SwiftUI
import UniformTypeIdentifiers
import UIKit
import AVFoundation
import QuickLook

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
    @State private var showCreateRepo = false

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
                        NavigationLink(destination: RepoDetailView(
                            repo: repo,
                            onUpdated: { Task { await load(force: true) } },
                            onDeleted: {
                                repos.removeAll { $0.id == repo.id }
                                Task { await load(force: true) }
                            }
                        )) {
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
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        showCreateRepo = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    Button {
                        Task { await load(force: true) }
                    } label: {
                        if loading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(loading)
                }
            }
            .sheet(isPresented: $showCreateRepo) {
                CreateRepoSheet { repo in
                    repos.insert(repo, at: 0)
                    errorMessage = nil
                    LogStore.shared.info("新建项目成功: \(repo.fullName)")
                    Task { await load(force: true) }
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

struct NetdiskUploadItem: Identifiable {
    let id = UUID()
    let url: URL
}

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
    @State private var uploadQueue: [NetdiskUploadItem] = []
    @State private var uploadBatchTotal = 0
    @State private var uploadBatchDone = 0
    @State private var statusMessage: String?
    @State private var uploadError: String?

    @State private var confirmOverwriteAsset: ReleaseAsset?
    @State private var pendingUploadURL: URL?
    @State private var showOverwriteDialog = false
    @State private var deleteTarget: ReleaseAsset?
    @State private var shareItem: ShareSheetItem?

    @State private var query = ""
    @State private var selectedCategory: NetdiskCategory?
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

    @ViewBuilder
    private var categoryDestination: some View {
        if let cat = selectedCategory, let repo = selectedRepo, let rel = currentRelease {
            NetdiskCategoryView(category: cat, repo: repo, release: rel, assets: $assets)
        } else {
            EmptyView()
        }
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
                        Label(uploading ? "继续添加文件…" : "选择文件上传（可多选）", systemImage: "square.and.arrow.up.on.square")
                    }
                    .disabled(selectedRepo == nil || creatingRepo)

                    if uploading || !uploadQueue.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                            VStack(alignment: .leading, spacing: 2) {
                                if uploading {
                                    Text("正在上传 \(uploadingName ?? "文件")…")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                } else {
                                    Text("准备上传队列…")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                if uploadBatchTotal > 0 {
                                    Text("本批进度 \(uploadBatchDone)/\(uploadBatchTotal)" + (uploadQueue.isEmpty ? "" : " · 队列还有 \(uploadQueue.count) 个"))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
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

                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section(header: Text("搜索结果（\(filteredAssets.count)）")) {
                        if filteredAssets.isEmpty {
                            Text("没有匹配「\(query)」的文件")
                                .font(.footnote)
                                .foregroundColor(.secondary)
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
                } else {
                    Section(
                        header: Text(currentRelease == nil ? "分类" : "文件分类（共 \(assets.count) 个 · \(Fmt.bytes(totalSize))）"),
                        footer: Text("点分类进入查看该类型的文件；顶部搜索框可以直接搜全部文件。")
                    ) {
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
                        } else if selectedRepo != nil, currentRelease != nil {
                            LazyVGrid(
                                columns: [
                                    GridItem(.flexible(), spacing: 12),
                                    GridItem(.flexible(), spacing: 12)
                                ],
                                spacing: 12
                            ) {
                                ForEach(NetdiskCategory.allCases) { cat in
                                    let catAssets = assets.filter { NetdiskCategory.of($0) == cat }
                                    let catSize = catAssets.reduce(Int64(0)) { $0 + $1.size }
                                    Button {
                                        selectedCategory = cat
                                    } label: {
                                        NetdiskCategoryCard(category: cat, count: catAssets.count, size: catSize)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 4)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .background(
                NavigationLink(
                    destination: categoryDestination,
                    isActive: Binding(
                        get: { selectedCategory != nil },
                        set: { if !$0 { selectedCategory = nil } }
                    )
                ) {
                    EmptyView()
                }
                .hidden()
            )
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
                AnyFilePicker(allowedTypes: [.data], allowsMultiple: true) { urls in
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
                isPresented: $showOverwriteDialog,
                titleVisibility: .visible
            ) {
                Button("覆盖上传", role: .destructive) {
                    if let existing = confirmOverwriteAsset, let url = pendingUploadURL {
                        confirmOverwriteAsset = nil
                        pendingUploadURL = nil
                        showOverwriteDialog = false
                        overwriteAndUpload(existing: existing, url: url)
                    }
                }
                Button("跳过这个文件", role: .cancel) {
                    if let url = pendingUploadURL { cleanupPickedTmp(url) }
                    confirmOverwriteAsset = nil
                    pendingUploadURL = nil
                    showOverwriteDialog = false
                    processNextUpload()
                }
            } message: {
                if let a = confirmOverwriteAsset {
                    Text("网盘里已有 \(a.name)（\(Fmt.bytes(a.size))），覆盖会先删除旧文件再上传新文件；跳过则继续上传队列里的下一个。")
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
        guard !urls.isEmpty else { return }
        if uploadQueue.isEmpty && !uploading {
            uploadBatchTotal = urls.count
            uploadBatchDone = 0
        } else {
            uploadBatchTotal += urls.count
        }
        uploadQueue.append(contentsOf: urls.map { NetdiskUploadItem(url: $0) })
        processNextUpload()
    }

    private func processNextUpload() {
        guard !uploading else { return }
        guard !uploadQueue.isEmpty else {
            if uploadBatchDone > 0 {
                statusMessage = "已上传 \(uploadBatchDone) 个文件"
            }
            uploadBatchTotal = 0
            uploadBatchDone = 0
            return
        }
        let item = uploadQueue.removeFirst()
        let name = item.url.lastPathComponent
        if let existing = assets.first(where: { $0.name == name }) {
            pendingUploadURL = item.url
            confirmOverwriteAsset = existing
            showOverwriteDialog = true
        } else {
            performUpload(item.url)
        }
    }

    private func cleanupPickedTmp(_ url: URL) {
        if url.path.hasPrefix(NSTemporaryDirectory()) {
            try? FileManager.default.removeItem(at: url)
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
                    cleanupPickedTmp(url)
                    processNextUpload()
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
                cleanupPickedTmp(url)
            }
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                guard size > 0 else {
                    await MainActor.run {
                        uploading = false
                        uploadingName = nil
                        uploadError = "文件是空的，或读不到内容（\(name)）"
                        processNextUpload()
                    }
                    return
                }
                let maxBytes: Int64 = 2 * 1024 * 1024 * 1024
                guard size <= maxBytes else {
                    await MainActor.run {
                        uploading = false
                        uploadingName = nil
                        uploadError = "文件有 \(Fmt.bytes(size))，超过 GitHub Release 单文件 2 GB 上限（\(name)）"
                        processNextUpload()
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
                    uploadBatchDone += 1
                    statusMessage = "已上传 \(asset.name)（\(Fmt.bytes(asset.size))）"
                    currentRelease = release
                    assets.removeAll { $0.id == asset.id }
                    assets.insert(asset, at: 0)
                    processNextUpload()
                }
                await loadAssets(silent: true)
            } catch {
                LogStore.shared.error("网盘上传失败: \(error.localizedDescription)")
                await MainActor.run {
                    uploading = false
                    uploadingName = nil
                    uploadError = "上传失败（\(name)）: \(error.localizedDescription)"
                    processNextUpload()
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


// MARK: - 网盘分类

enum NetdiskCategory: String, CaseIterable, Identifiable {
    case image, archive, document, installer, media, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .image: return "图片"
        case .archive: return "压缩包"
        case .document: return "文档"
        case .installer: return "安装包"
        case .media: return "音视频"
        case .other: return "其他"
        }
    }

    var icon: String {
        switch self {
        case .image: return "photo.fill"
        case .archive: return "doc.zipper"
        case .document: return "doc.text.fill"
        case .installer: return "shippingbox.fill"
        case .media: return "play.rectangle.fill"
        case .other: return "ellipsis.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .image: return .blue
        case .archive: return .orange
        case .document: return .green
        case .installer: return .purple
        case .media: return .pink
        case .other: return .gray
        }
    }

    private static let imageExts: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif", "svg", "ico"]
    private static let archiveExts: Set<String> = ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz"]
    private static let documentExts: Set<String> = ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "rtf", "csv", "log", "json", "xml", "html", "htm", "epub"]
    private static let installerExts: Set<String> = ["ipa", "deb", "dmg", "apk", "exe", "msi", "pkg", "xapk"]
    private static let mediaExts: Set<String> = ["mp4", "mov", "mkv", "avi", "m4v", "webm", "mp3", "wav", "flac", "m4a", "aac", "ogg", "opus"]
    private static let audioExts: Set<String> = ["mp3", "wav", "flac", "m4a", "aac", "ogg", "opus"]

    static func isAudio(_ asset: ReleaseAsset) -> Bool {
        let ext = (asset.name as NSString).pathExtension.lowercased()
        let ct = (asset.contentType ?? "").lowercased()
        return audioExts.contains(ext) || ct.hasPrefix("audio/")
    }

    static func of(_ asset: ReleaseAsset) -> NetdiskCategory {
        let ext = (asset.name as NSString).pathExtension.lowercased()
        let ct = (asset.contentType ?? "").lowercased()
        if imageExts.contains(ext) || ct.hasPrefix("image/") { return .image }
        if archiveExts.contains(ext) { return .archive }
        if installerExts.contains(ext) { return .installer }
        if documentExts.contains(ext) || ct.hasPrefix("text/") { return .document }
        if mediaExts.contains(ext) || ct.hasPrefix("audio/") || ct.hasPrefix("video/") { return .media }
        return .other
    }
}

struct NetdiskCategoryCard: View {
    let category: NetdiskCategory
    let count: Int
    let size: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(category.color.opacity(0.16))
                        .frame(width: 36, height: 36)
                    Image(systemName: category.icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(category.color)
                }
                Spacer()
                if count > 0 {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary.opacity(0.6))
                }
            }
            Text(category.title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.primary)
            Text(count > 0 ? "\(count) 个 · \(Fmt.bytes(size))" : "暂无文件")
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.05), lineWidth: 1)
        )
        .opacity(count == 0 ? 0.6 : 1)
    }
}

enum NetdiskSort: String, CaseIterable, Identifiable {
    case newest, name, largest
    var id: String { rawValue }
    var title: String {
        switch self {
        case .newest: return "最新上传"
        case .name: return "名称 A-Z"
        case .largest: return "大小从大到小"
        }
    }
}

enum NetdiskCategorySheet: Identifiable {
    case share(URL)
    case quickLook(URL)
    case image(ReleaseAsset)

    var id: String {
        switch self {
        case .share(let u): return "share-\(u.absoluteString)"
        case .quickLook(let u): return "ql-\(u.absoluteString)"
        case .image(let a): return "img-\(a.id)"
        }
    }
}

struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let vc = QLPreviewController()
        vc.dataSource = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

struct ShareSheetImageItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct NetdiskImagePreviewView: View {
    let asset: ReleaseAsset
    let repo: Repo
    let token: String?

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var loading = true
    @State private var errorText: String?
    @State private var shareItem: ShareSheetImageItem?

    var body: some View {
        NavigationView {
            ZStack {
                Color.black.ignoresSafeArea()
                if let img = image {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: UIScreen.main.bounds.width)
                    }
                } else if loading {
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(.white)
                        Text("正在加载图片…")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.8))
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundColor(.orange)
                        Text(errorText ?? "图片加载失败")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.8))
                        Button("重试") { Task { await load() } }
                            .buttonStyle(.bordered)
                    }
                }
            }
            .navigationTitle(asset.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if let img = image {
                        Button {
                            shareItem = ShareSheetImageItem(image: img)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .task { await load() }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.image])
        }
    }

    private func load() async {
        loading = true
        errorText = nil
        let local = DownloadManager.shared.localURL(for: "asset-\(asset.id)")
        if let local, let img = UIImage(contentsOfFile: local.path) {
            await MainActor.run {
                image = img
                loading = false
            }
            return
        }
        if let img = await NetdiskThumbnailStore.fetchImage(asset: asset, repo: repo, token: token) {
            await MainActor.run {
                image = img
                loading = false
            }
        } else {
            await MainActor.run {
                loading = false
                errorText = "图片加载失败"
            }
        }
    }
}

final class NetdiskThumbnailStore: ObservableObject {
    @Published var thumbs: [Int64: UIImage] = [:]
    @Published var loading: Set<Int64> = []
    @Published var failed: Set<Int64> = []

    private static let maxImageBytes: Int64 = 25 * 1024 * 1024

    func load(asset: ReleaseAsset, repo: Repo, token: String?, force: Bool = false) {
        if !force {
            if thumbs[asset.id] != nil || loading.contains(asset.id) || failed.contains(asset.id) { return }
        }
        loading.insert(asset.id)
        failed.remove(asset.id)
        let cat = NetdiskCategory.of(asset)
        let localURL = DownloadManager.shared.localURL(for: "asset-\(asset.id)")

        Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            var thumb: UIImage?
            if let localURL = localURL {
                if cat == .image {
                    if let img = UIImage(contentsOfFile: localURL.path) {
                        thumb = Self.downscale(img, maxPixel: 500)
                    }
                } else if cat == .media {
                    thumb = Self.videoThumb(url: localURL)
                }
            }
            var triedRemote = false
            if thumb == nil && cat == .image && localURL == nil && asset.size <= Self.maxImageBytes {
                triedRemote = true
                if let img = await Self.fetchImage(asset: asset, repo: repo, token: token) {
                    thumb = Self.downscale(img, maxPixel: 500)
                }
            }
            let result = thumb
            let failedRemote = triedRemote && thumb == nil
            await MainActor.run {
                self.loading.remove(asset.id)
                if let t = result {
                    self.thumbs[asset.id] = t
                } else if failedRemote {
                    self.failed.insert(asset.id)
                }
            }
        }
    }

    static func fetchImage(asset: ReleaseAsset, repo: Repo, token: String?) async -> UIImage? {
        guard let url = URL(string: "https://api.github.com/repos/\(repo.fullName)/releases/assets/\(asset.id)") else { return nil }
        var req = URLRequest(url: url)
        if let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        req.setValue(AppConfig.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("PackageHub", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 120
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            return UIImage(data: data)
        } catch {
            return nil
        }
    }

    static func videoThumb(url: URL) -> UIImage? {
        let asset = AVAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        let time = CMTime(seconds: 0.2, preferredTimescale: 600)
        if let cg = try? gen.copyCGImage(at: time, actualTime: nil) {
            return downscale(UIImage(cgImage: cg), maxPixel: 500)
        }
        return nil
    }

    static func downscale(_ image: UIImage, maxPixel: CGFloat) -> UIImage {
        let w = image.size.width
        let h = image.size.height
        guard w > 0, h > 0 else { return image }
        let scale = min(1, maxPixel / max(w, h))
        if scale >= 1 { return image }
        let size = CGSize(width: max(1, w * scale), height: max(1, h * scale))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

struct NetdiskMediaTile: View {
    let asset: ReleaseAsset
    let repo: Repo
    let token: String?
    let localURL: URL?
    let onTap: () -> Void
    @ObservedObject var store: NetdiskThumbnailStore

    private var cat: NetdiskCategory { NetdiskCategory.of(asset) }

    private var fallbackIcon: String {
        if cat == .image { return "photo" }
        if NetdiskCategory.isAudio(asset) { return "music.note" }
        return "video.fill"
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 4) {
                ZStack {
                    if let img = store.thumbs[asset.id] {
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay(
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                            )
                            .clipped()
                    } else {
                        ZStack {
                            LinearGradient(
                                colors: [cat.color.opacity(0.24), cat.color.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            if store.loading.contains(asset.id) {
                                ProgressView()
                            } else {
                                Image(systemName: fallbackIcon)
                                    .font(.system(size: 24, weight: .semibold))
                                    .foregroundColor(cat.color.opacity(0.85))
                            }
                        }
                        .aspectRatio(1, contentMode: .fit)
                    }
                }
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.primary.opacity(0.05), lineWidth: 1)
                )
                .overlay(alignment: .bottomTrailing) {
                    if cat == .media {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 24))
                            .foregroundColor(.white)
                            .shadow(color: .black.opacity(0.45), radius: 3, x: 0, y: 1)
                            .padding(6)
                    }
                }
                Text(asset.name)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .task { store.load(asset: asset, repo: repo, token: token) }
        .onChange(of: localURL?.path) { newPath in
            if newPath != nil {
                store.load(asset: asset, repo: repo, token: token, force: true)
            }
        }
    }
}

struct NetdiskCategoryView: View {
    let category: NetdiskCategory
    let repo: Repo
    let release: Release
    @Binding var assets: [ReleaseAsset]

    @EnvironmentObject var auth: AuthManager
    @ObservedObject var dm = DownloadManager.shared
    @StateObject private var thumbStore = NetdiskThumbnailStore()

    @State private var query = ""
    @State private var sort: NetdiskSort = .newest
    @State private var deleteTarget: ReleaseAsset?
    @State private var deleting = false
    @State private var deleteError: String?
    @State private var bannerMessage: String?

    @State private var isSelecting = false
    @State private var selectedIDs: Set<Int64> = []
    @State private var showBatchDeleteConfirm = false
    @State private var batchDeleting = false
    @State private var batchProgress: String?

    @State private var pendingPreviewKey: String?
    @State private var sheet: NetdiskCategorySheet?

    private var categoryAssets: [ReleaseAsset] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var list = assets.filter {
            NetdiskCategory.of($0) == category
                && (q.isEmpty || $0.name.lowercased().contains(q))
        }
        switch sort {
        case .newest:
            list.sort { $0.createdAt > $1.createdAt }
        case .name:
            list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .largest:
            list.sort { $0.size > $1.size }
        }
        return list
    }

    private var categoryTotalSize: Int64 {
        assets.filter { NetdiskCategory.of($0) == category }.reduce(Int64(0)) { $0 + $1.size }
    }

    private var totalCountInCategory: Int {
        assets.filter { NetdiskCategory.of($0) == category }.count
    }

    private var isVisualCategory: Bool {
        category == .image || category == .media
    }

    var body: some View {
        mainList
            .listStyle(.insetGrouped)
            .navigationTitle(category.title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索\(category.title)里的文件")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if totalCountInCategory > 0 && !batchDeleting {
                        Button(isSelecting ? "完成" : "选择") {
                            isSelecting.toggle()
                            if !isSelecting { selectedIDs.removeAll() }
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !isSelecting {
                        sortMenu
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                bottomBar
            }
            .sheet(item: $sheet) { item in
                sheetContent(item)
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
                        delete(asset)
                    }
                }
                Button("取消", role: .cancel) { deleteTarget = nil }
            } message: {
                if let a = deleteTarget {
                    Text("会删除 GitHub 上 \(a.name) 这个 Release 资产（\(Fmt.bytes(a.size))），不能恢复。")
                }
            }
            .confirmationDialog(
                "删除选中的 \(selectedIDs.count) 个文件？",
                isPresented: $showBatchDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("删除 \(selectedIDs.count) 个", role: .destructive) {
                    batchDelete()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会依次删除 GitHub 上这些 Release 资产，不能恢复。")
            }
            .onChange(of: dm.index) { _ in
                handleDownloadsChanged()
            }
    }

    private var mainList: some View {
        List {
            headerSection
            if let msg = bannerMessage {
                Section {
                    Label(msg, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }
            if let err = deleteError {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }
            if isVisualCategory && !categoryAssets.isEmpty && !isSelecting {
                previewSection
            }
            filesSection
        }
    }

    private var headerSection: some View {
        Section {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(category.color.opacity(0.16))
                        .frame(width: 44, height: 44)
                    Image(systemName: category.icon)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundColor(category.color)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(category.title)
                        .font(.headline)
                    Text("\(totalCountInCategory) 个文件 · \(Fmt.bytes(categoryTotalSize))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private var previewSection: some View {
        Section(header: Text("缩略图预览（点开查看）")) {
            LazyVGrid(columns: previewColumns, spacing: 10) {
                ForEach(categoryAssets) { asset in
                    previewTile(for: asset)
                }
            }
            .padding(.vertical, 4)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        }
    }

    private var previewColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 8),
            GridItem(.flexible(), spacing: 8),
            GridItem(.flexible(), spacing: 8)
        ]
    }

    private func previewTile(for asset: ReleaseAsset) -> some View {
        NetdiskMediaTile(
            asset: asset,
            repo: repo,
            token: auth.token,
            localURL: dm.localURL(for: "asset-\(asset.id)"),
            onTap: { handlePreviewTap(asset) },
            store: thumbStore
        )
    }

    private var filesSection: some View {
        Section(header: filesSectionHeader) {
            if deleting || batchDeleting {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(batchProgress ?? "正在删除…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            if categoryAssets.isEmpty {
                Text(query.isEmpty ? "这个分类还没有文件" : "没有匹配「\(query)」的文件")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            ForEach(categoryAssets) { asset in
                rowView(for: asset)
            }
        }
    }

    private var filesSectionHeader: Text {
        if query.isEmpty {
            return Text("文件（\(categoryAssets.count)）")
        }
        return Text("匹配 \(categoryAssets.count)/\(totalCountInCategory)")
    }

    @ViewBuilder
    private func rowView(for asset: ReleaseAsset) -> some View {
        if isSelecting {
            Button {
                toggleSelection(asset)
            } label: {
                selectionRowLabel(asset)
            }
            .buttonStyle(.plain)
        } else {
            AssetRowView(
                asset: asset,
                repo: repo,
                release: release,
                onShare: { url in sheet = .share(url) },
                onDeleteAsset: { target in deleteTarget = target }
            )
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if !deleting && !batchDeleting {
                    Button(role: .destructive) {
                        deleteTarget = asset
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
        }
    }

    private func selectionRowLabel(_ asset: ReleaseAsset) -> some View {
        let selected = selectedIDs.contains(asset.id)
        let cat = NetdiskCategory.of(asset)
        return HStack(spacing: 12) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundColor(selected ? .accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(asset.name)
                    .font(.subheadline)
                    .foregroundColor(.primary)
                    .lineLimit(2)
                Text(Fmt.bytes(asset.size))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Image(systemName: cat.icon)
                .foregroundColor(cat.color)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private var sortMenu: some View {
        Menu {
            Picker("排序", selection: $sort) {
                ForEach(NetdiskSort.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        if isSelecting {
            HStack(spacing: 10) {
                Button(selectedIDs.count == categoryAssets.count && !categoryAssets.isEmpty ? "取消全选" : "全选") {
                    selectAll()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button {
                    batchDownload()
                } label: {
                    Label("下载", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.bordered)
                .disabled(selectedIDs.isEmpty)

                Button(role: .destructive) {
                    showBatchDeleteConfirm = true
                } label: {
                    Label("删除", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .disabled(selectedIDs.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial)
        }
    }

    @ViewBuilder
    private func sheetContent(_ item: NetdiskCategorySheet) -> some View {
        switch item {
        case .share(let url):
            ShareSheet(items: [url])
        case .quickLook(let url):
            QuickLookPreview(url: url)
        case .image(let asset):
            NetdiskImagePreviewView(asset: asset, repo: repo, token: auth.token)
        }
    }

    private func handleDownloadsChanged() {
        guard let key = pendingPreviewKey else { return }
        if let local = dm.localURL(for: key) {
            pendingPreviewKey = nil
            bannerMessage = nil
            sheet = .quickLook(local)
        } else if let st = dm.states[key], case .failed(let msg) = st.phase {
            pendingPreviewKey = nil
            bannerMessage = nil
            deleteError = "预览前下载失败: \(msg)"
        }
    }

    // MARK: - Selection / batch

    private func toggleSelection(_ asset: ReleaseAsset) {
        if selectedIDs.contains(asset.id) {
            selectedIDs.remove(asset.id)
        } else {
            selectedIDs.insert(asset.id)
        }
    }

    private func selectAll() {
        let ids = Set(categoryAssets.map { $0.id })
        if selectedIDs == ids {
            selectedIDs.removeAll()
        } else {
            selectedIDs = ids
        }
    }

    private func batchDownload() {
        guard let token = auth.token else {
            deleteError = "请先登录"
            return
        }
        let chosen = categoryAssets.filter { selectedIDs.contains($0.id) }
        guard !chosen.isEmpty else { return }
        var started = 0
        var skipped = 0
        for asset in chosen {
            let key = "asset-\(asset.id)"
            if dm.localURL(for: key) != nil {
                skipped += 1
                continue
            }
            if dm.startReleaseAsset(asset: asset, repo: repo, release: release, token: token) != nil {
                started += 1
            }
        }
        deleteError = nil
        bannerMessage = "已开始下载 \(started) 个文件" + (skipped > 0 ? "（\(skipped) 个已在本地）" : "")
        isSelecting = false
        selectedIDs.removeAll()
    }

    private func batchDelete() {
        let chosen = categoryAssets.filter { selectedIDs.contains($0.id) }
        guard let token = auth.token, !chosen.isEmpty else { return }
        batchDeleting = true
        deleteError = nil
        bannerMessage = nil
        Task {
            var failed = 0
            var lastErr = ""
            for (idx, asset) in chosen.enumerated() {
                await MainActor.run { batchProgress = "正在删除 \(idx + 1)/\(chosen.count)…" }
                do {
                    try await GitHubAPI(token: token).deleteAsset(owner: repo.ownerName, repo: repo.name, assetId: asset.id)
                    let id = asset.id
                    await MainActor.run {
                        withAnimation { assets.removeAll { $0.id == id } }
                    }
                } catch {
                    failed += 1
                    lastErr = error.localizedDescription
                }
            }
            await MainActor.run {
                batchDeleting = false
                batchProgress = nil
                selectedIDs.removeAll()
                if failed > 0 {
                    deleteError = "有 \(failed) 个删除失败: \(lastErr)"
                } else {
                    bannerMessage = "已删除 \(chosen.count) 个文件"
                    isSelecting = false
                }
            }
        }
    }

    // MARK: - Preview

    private func handlePreviewTap(_ asset: ReleaseAsset) {
        if category == .image {
            sheet = .image(asset)
            return
        }
        let key = "asset-\(asset.id)"
        if let local = dm.localURL(for: key) {
            sheet = .quickLook(local)
            return
        }
        guard let token = auth.token else {
            deleteError = "请先登录"
            return
        }
        deleteError = nil
        _ = dm.startReleaseAsset(asset: asset, repo: repo, release: release, token: token)
        pendingPreviewKey = key
        bannerMessage = "正在下载 \(asset.name)，完成后自动打开预览"
    }

    // MARK: - Single delete

    private func delete(_ asset: ReleaseAsset) {
        guard let token = auth.token else { return }
        deleting = true
        deleteError = nil
        bannerMessage = nil
        Task {
            do {
                try await GitHubAPI(token: token).deleteAsset(owner: repo.ownerName, repo: repo.name, assetId: asset.id)
                LogStore.shared.info("网盘删除: \(asset.name) → \(repo.fullName)")
                await MainActor.run {
                    deleting = false
                    withAnimation { assets.removeAll { $0.id == asset.id } }
                }
            } catch {
                await MainActor.run {
                    deleting = false
                    deleteError = "删除失败: \(error.localizedDescription)"
                }
            }
        }
    }
}


// MARK: - 新建项目

struct CreateRepoSheet: View {
    var onCreated: (Repo) -> Void
    @EnvironmentObject var auth: AuthManager
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var desc = ""
    @State private var isPrivate = true
    @State private var creating = false
    @State private var errorText: String?

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("基本信息")) {
                    TextField("仓库名（英文/数字/连字符）", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    TextField("项目描述（可选）", text: $desc)
                    Toggle("私有仓库", isOn: $isPrivate)
                }

                if let err = errorText {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                Section(footer: Text("会自动初始化 README 并创建默认分支；创建后可在项目详情里上传源码 zip、发布 Release 或编辑说明。")) {
                    Button {
                        Task { await create() }
                    } label: {
                        HStack {
                            Spacer()
                            Text(creating ? "正在创建…" : "创建项目")
                                .bold()
                            Spacer()
                        }
                    }
                    .disabled(creating || trimmedName.isEmpty)
                }
            }
            .navigationTitle("新建项目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .disabled(creating)
                }
            }
        }
    }

    private func create() async {
        guard let token = auth.token else { return }
        let cleanName = trimmedName
        let cleanDesc = desc.trimmingCharacters(in: .whitespacesAndNewlines)
        creating = true
        errorText = nil
        do {
            let repo = try await GitHubAPI(token: token).createRepo(
                name: cleanName,
                isPrivate: isPrivate,
                description: cleanDesc.isEmpty ? nil : cleanDesc
            )
            await MainActor.run {
                creating = false
                onCreated(repo)
                dismiss()
            }
        } catch APIError.unauthorized {
            creating = false
            auth.handleUnauthorized()
        } catch {
            await MainActor.run {
                creating = false
                errorText = "创建失败：\(error.localizedDescription)"
            }
        }
    }
}
