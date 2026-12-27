import SwiftUI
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
    @ObservedObject private var openSourceStore = OpenSourceStore.shared

    @State private var repos: [Repo] = []
    @State private var nextPage: Int? = 1
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorMessage: String?
    @State private var loaded = false
    @State private var fromCache = false
    @State private var cacheFetchedAt: Date?
    @State private var showCreateRepo = false

    private var privateCount: Int { repos.filter { $0.isPrivate }.count }
    private var publicCount: Int { repos.filter { !$0.isPrivate }.count }

    var body: some View {
        NavigationView {
            ZStack {
                GlassBackdrop()

                ScrollView {
                    VStack(spacing: 16) {
                        if let err = errorMessage {
                            noticeCard(err, icon: "exclamationmark.triangle.fill", color: .red)
                        }
                        if fromCache, let t = cacheFetchedAt {
                            noticeCard("当前显示缓存数据（\(Fmt.dateTime(t)) 获取），下拉可强制刷新", icon: "clock.arrow.circlepath", color: .orange)
                        }

                        heroCard

                        NavigationLink(destination: FavoriteReposView()) {
                            RepoGroupCard(
                                title: "我的收藏",
                                subtitle: "收藏的开源项目，点开查看详情",
                                icon: "star.fill",
                                count: openSourceStore.favorites.count,
                                tint: .yellow
                            )
                        }
                        .buttonStyle(NetdiskPressStyle())

                        NavigationLink(destination: GitHubStarredView()) {
                            RepoGroupCard(
                                title: "我的 GitHub Star",
                                subtitle: "账号标星的开源项目，可直接取消 Star",
                                icon: "star.circle.fill",
                                count: nil,
                                tint: .purple
                            )
                        }
                        .buttonStyle(NetdiskPressStyle())

                        if repos.isEmpty && (loading || !loaded) {
                            loadingCard
                        } else if repos.isEmpty && loaded {
                            emptyReposCard
                        } else {
                            VStack(alignment: .leading, spacing: 12) {
                                sectionHeader("项目分类", subtitle: "点进去查看对应项目")
                                NavigationLink(destination: RepoCollectionView(
                                    filter: .privateOnly,
                                    repos: $repos,
                                    nextPage: $nextPage,
                                    loadingMore: $loadingMore,
                                    onRefresh: { await load(force: true) },
                                    onLoadMore: { page in await loadMore(page) }
                                )) {
                                    RepoGroupCard(
                                        title: "私有项目",
                                        subtitle: "仅自己可见的仓库",
                                        icon: "lock.fill",
                                        count: privateCount,
                                        tint: .orange
                                    )
                                }
                                .buttonStyle(NetdiskPressStyle())

                                NavigationLink(destination: RepoCollectionView(
                                    filter: .publicOnly,
                                    repos: $repos,
                                    nextPage: $nextPage,
                                    loadingMore: $loadingMore,
                                    onRefresh: { await load(force: true) },
                                    onLoadMore: { page in await loadMore(page) }
                                )) {
                                    RepoGroupCard(
                                        title: "公开项目",
                                        subtitle: "所有人可见的开源仓库",
                                        icon: "globe",
                                        count: publicCount,
                                        tint: GlassTheme.accent
                                    )
                                }
                                .buttonStyle(NetdiskPressStyle())
                            }
                        }

                        Text("点分类进入项目列表 · 再点项目卡片进入项目管理")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                            .padding(.top, 2)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
                .refreshable { await load(force: true) }
            }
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
            .sheet(isPresented: $showCreateRepo) {
                CreateRepoSheet { repo in
                    repos.insert(repo, at: 0)
                    errorMessage = nil
                    LogStore.shared.info("新建项目成功: \(repo.fullName)")
                    Task { await load(force: true) }
                }
            }
            .task { await load(force: false) }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    // MARK: - 项目首页 UI

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(GlassTheme.heroIconFill)
                        .frame(width: 46, height: 46)
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(GlassTheme.heroText)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("我的 GitHub 项目")
                        .font(.title3.weight(.bold))
                        .foregroundColor(GlassTheme.heroText)
                        .lineLimit(1)
                    Text(auth.user.map { "GitHub · \($0.login)" } ?? "管理仓库与 Release")
                        .font(.caption)
                        .foregroundColor(GlassTheme.heroSubtext)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if loading {
                    ProgressView().tint(GlassTheme.heroText)
                }
            }

            HStack(spacing: 10) {
                Button {
                    showCreateRepo = true
                } label: {
                    heroActionLabel(icon: "plus.square.fill", title: "新建项目")
                }
                .buttonStyle(NetdiskPressStyle())

                NavigationLink(destination: PublicExploreView()) {
                    heroActionLabel(icon: "globe", title: "发现开源项目")
                }
                .buttonStyle(NetdiskPressStyle())
            }

            if settings.showRateLimit, let info = rateLimit.info {
                HStack(spacing: 8) {
                    Image(systemName: rateLimit.isLow ? "exclamationmark.triangle.fill" : "gauge")
                    Text("API 剩余 \(info.remaining) / \(info.limit)")
                    Spacer(minLength: 4)
                    Text("重置于 \(Fmt.dateTime(info.reset))")
                        .foregroundColor(GlassTheme.heroSubtext)
                }
                .font(.caption)
                .foregroundColor(GlassTheme.heroText)
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(GlassTheme.heroFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(GlassTheme.cardStroke, lineWidth: 1)
        )
    }

    private func heroActionLabel(icon: String, title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(title)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundColor(GlassTheme.accent)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(GlassTheme.accent.opacity(0.10))
        )
    }

    private func sectionHeader(_ title: String, subtitle: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.bold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 2)
    }

    private func noticeCard(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(color)
            Text(text)
                .font(.caption)
                .foregroundColor(.primary)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(color.opacity(0.1))
        )
    }

    private var loadingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text("正在加载项目…")
                .font(.footnote)
                .foregroundColor(.secondary)
            Spacer()
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(GlassTheme.cardFill)
        )
    }

    private var emptyReposCard: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(GlassTheme.accent.opacity(0.12))
                    .frame(width: 72, height: 72)
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundColor(GlassTheme.accent)
            }
            VStack(spacing: 5) {
                Text("还没有项目")
                    .font(.headline)
                Text("新建一个仓库开始管理，或者去发现别人的开源项目")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button {
                showCreateRepo = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "plus")
                    Text("新建项目")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(GlassTheme.accent)
                )
            }
            .buttonStyle(NetdiskPressStyle())

            NavigationLink(destination: PublicExploreView()) {
                Label("发现开源项目", systemImage: "globe")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.blue)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(22)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(GlassTheme.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.clear, lineWidth: 0)
        )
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


struct RepoGroupCard: View {
    let title: String
    let subtitle: String
    let icon: String
    let count: Int?
    let tint: Color

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(tint.opacity(0.20))
                    .frame(width: 46, height: 46)
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let count = count {
                Text("\(count)")
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .foregroundColor(tint)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(tint.opacity(0.12)))
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.secondary.opacity(0.45))
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(GlassTheme.tintedCardFill(tint))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(GlassTheme.tintedCardStroke(tint), lineWidth: 1)
        )
    }
}

struct RepoCollectionView: View {
    let filter: RepoFilter
    @Binding var repos: [Repo]
    @Binding var nextPage: Int?
    @Binding var loadingMore: Bool
    let onRefresh: () async -> Void
    let onLoadMore: (Int) async -> Void

    @State private var query = ""
    @State private var readmeRepo: Repo?

    private var title: String {
        filter == .privateOnly ? "私有项目" : "公开项目"
    }

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
        ZStack {
            GlassBackdrop()

            ScrollView {
                LazyVStack(spacing: 12) {
                    if filteredRepos.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: isSearching ? "magnifyingglass" : (filter == .privateOnly ? "lock.fill" : "globe"))
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundColor(.secondary)
                            Text(isSearching ? "没有匹配的项目" : (filter == .privateOnly ? "还没有私有项目" : "还没有公开项目"))
                                .font(.subheadline.weight(.medium))
                            Text(isSearching ? "换个关键词试试" : "返回上一页可以切换其他分类")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(28)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(GlassTheme.cardFill)
                        )
                    } else {
                        ForEach(filteredRepos) { repo in
                            VStack(spacing: 6) {
                                NavigationLink(destination: RepoDetailView(
                                    repo: repo,
                                    onUpdated: { Task { await onRefresh() } },
                                    onDeleted: {
                                        repos.removeAll { $0.id == repo.id }
                                        Task { await onRefresh() }
                                    }
                                )) {
                                    RepoHomeCard(repo: repo)
                                }
                                .buttonStyle(NetdiskPressStyle())

                                HStack {
                                    Spacer(minLength: 0)
                                    Button {
                                        readmeRepo = repo
                                    } label: {
                                        Label("查看说明", systemImage: "doc.text")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundColor(GlassTheme.accent)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(GlassTheme.accent.opacity(0.12)))
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(.trailing, 4)
                            }
                        }

                        if !isSearching, let page = nextPage {
                            Button {
                                Task { await onLoadMore(page) }
                            } label: {
                                HStack(spacing: 6) {
                                    Spacer()
                                    if loadingMore {
                                        ProgressView()
                                    } else {
                                        Image(systemName: "arrow.down.circle")
                                        Text("加载更多（第 \(page) 页）")
                                    }
                                    Spacer()
                                }
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(.blue)
                                .padding(.vertical, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(GlassTheme.cardFill)
                                )
                            }
                            .buttonStyle(NetdiskPressStyle())
                            .disabled(loadingMore)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .refreshable { await onRefresh() }
        }
        .navigationTitle(title)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索\(title)")
        .sheet(item: $readmeRepo) { repo in
            RepoReadmeSheet(owner: repo.ownerName, repoName: repo.name, description: repo.description)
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


struct RepoHomeCard: View {
    let repo: Repo

    private var tint: Color {
        let colors: [Color] = [.blue, .purple, .teal, .orange, .pink, .indigo]
        let sum = repo.name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return colors[sum % colors.count]
    }

    private func languageColor(_ language: String) -> Color {
        switch language.lowercased() {
        case "swift": return .orange
        case "kotlin": return .purple
        case "java": return .red
        case "python": return .blue
        case "javascript", "typescript": return .yellow
        case "c", "c++", "objective-c", "objective-c++": return .gray
        case "shell", "ruby", "html", "css": return .green
        default: return tint
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 40, height: 40)
                Image(systemName: repo.isPrivate ? "lock.fill" : "shippingbox.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(tint)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(repo.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(repo.isPrivate ? "私有" : "公开")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(repo.isPrivate ? .orange : .green)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill((repo.isPrivate ? Color.orange : Color.green).opacity(0.12))
                        )
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary.opacity(0.45))
                }

                if let desc = repo.description, !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 10) {
                    HStack(spacing: 3) {
                        Image(systemName: "clock")
                        Text("更新于 \(Fmt.day(repo.updatedAt))")
                    }
                    if let lang = repo.language, !lang.isEmpty {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(languageColor(lang))
                                .frame(width: 6, height: 6)
                            Text(lang)
                        }
                    }
                    if let stars = repo.stargazersCount, stars > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "star.fill")
                            Text("\(stars)")
                        }
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
            }
        }
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(GlassTheme.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(GlassTheme.cardStroke, lineWidth: 1)
        )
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

    @State private var showAllRecent = false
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

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sortedAssets: [ReleaseAsset] {
        assets.sorted { $0.createdAt > $1.createdAt }
    }

    private var recentAssets: [ReleaseAsset] {
        let sorted = sortedAssets
        return showAllRecent ? sorted : Array(sorted.prefix(3))
    }

    var body: some View {
        NavigationView {
            ZStack {
                GlassBackdrop()

                ScrollView {
                    LazyVStack(spacing: 16) {
                        if let err = errorMessage {
                            noticeCard(err, icon: "exclamationmark.triangle.fill", color: .red)
                        }

                        heroCard

                        uploadCard

                        if uploading || !uploadQueue.isEmpty {
                            uploadProgressCard
                        }

                        if let m = statusMessage {
                            noticeCard(m, icon: "checkmark.circle.fill", color: .green)
                        }
                        if let e = uploadError {
                            noticeCard(e, icon: "exclamationmark.triangle.fill", color: .red)
                        }

                        if isSearching {
                            searchResultsSection
                        } else {
                            if loadingAssets && assets.isEmpty {
                                loadingCard
                            } else if selectedRepo == nil {
                                noRepoCard
                            } else if assets.isEmpty {
                                emptyNetdiskCard
                            } else {
                                categoriesSection
                            }
                        }

                        Text("文件保存在 Release（tag：\(netdiskTag)）中 · 公开仓库支持浏览器直链，私有仓库仅登录后通过 App 下载")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                            .padding(.top, 2)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
                .refreshable {
                    await fetchRepos(force: true)
                    await loadAssets()
                }
            }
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
            .task {
                consumeBackgroundUploadNotices()
                await initialLoad()
            }
            .onReceive(NotificationCenter.default.publisher(for: .backgroundReleaseUploadDidComplete)) { _ in
                consumeBackgroundUploadNotices()
                if selectedRepo != nil {
                    Task { await loadAssets(silent: true) }
                }
            }
            .onChange(of: uploading) { newValue in
                UIApplication.shared.isIdleTimerDisabled = newValue
            }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
            }
            .onChange(of: selectedFullName) { newValue in
                guard !newValue.isEmpty else { return }
                showAllRecent = false
                UserDefaults.standard.set(newValue, forKey: "netdisk_repo")
                Task { await loadAssets() }
            }
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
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
                    Text("网盘里已有 \(a.displayName)（\(Fmt.bytes(a.size))）。覆盖会先把新文件以临时名上传，成功后再替换旧文件；任一步失败会保留旧文件或临时文件，不会两份都丢。跳过则继续上传队列里的下一个。")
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
                        requestDeleteAssetFromNetdisk(asset)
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

    // MARK: - 网盘 UI

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(GlassTheme.heroIconFill)
                        .frame(width: 46, height: 46)
                    Image(systemName: "externaldrive.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(GlassTheme.heroText)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(selectedRepo?.name ?? "选择网盘仓库")
                        .font(.title3.weight(.bold))
                        .foregroundColor(GlassTheme.heroText)
                        .lineLimit(1)
                    Text(selectedRepo?.fullName ?? "还没有选择仓库")
                        .font(.caption)
                        .foregroundColor(GlassTheme.heroSubtext)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let repo = selectedRepo {
                    Text(repo.isPrivate ? "私有" : "公开")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(GlassTheme.heroText)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(GlassTheme.heroIconFill))
                }
            }

            HStack(spacing: 10) {
                heroStat(icon: "doc.on.doc.fill", value: "\(assets.count)", label: "文件")
                heroStat(
                    icon: "internaldrive.fill",
                    value: loadingAssets && assets.isEmpty ? "…" : Fmt.bytes(totalSize),
                    label: "已用空间"
                )
            }

            HStack(spacing: 10) {
                Menu {
                    if repos.isEmpty {
                        Text("暂无可用仓库")
                    } else {
                        ForEach(repos) { repo in
                            Button {
                                selectedFullName = repo.fullName
                            } label: {
                                if repo.fullName == selectedFullName {
                                    Label(repo.fullName + (repo.isPrivate ? "（私有）" : "（公开）"), systemImage: "checkmark")
                                } else {
                                    Text(repo.fullName + (repo.isPrivate ? "（私有）" : "（公开）"))
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.left.arrow.right")
                        Text("切换仓库")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(GlassTheme.heroText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(GlassTheme.heroButtonFill)
                    )
                }
                .disabled(repos.isEmpty || creatingRepo)
                .opacity((repos.isEmpty || creatingRepo) ? 0.55 : 1)

                Button {
                    newRepoName = "Files"
                    showNewRepoAlert = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.badge.plus")
                        Text("新建仓库")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(GlassTheme.heroText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(GlassTheme.heroButtonFill)
                    )
                }
                .disabled(creatingRepo || loadingRepos)
                .opacity((creatingRepo || loadingRepos) ? 0.55 : 1)
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(GlassTheme.heroFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(GlassTheme.cardStroke, lineWidth: 1)
        )
    }

    private func heroStat(icon: String, value: String, label: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(GlassTheme.heroText.opacity(0.92))
                .frame(width: 28, height: 28)
                .background(Circle().fill(GlassTheme.heroIconFill))
            VStack(alignment: .leading, spacing: 1) {
                Text(value)
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(GlassTheme.heroText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(label)
                    .font(.caption2)
                    .foregroundColor(GlassTheme.heroSubtext)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(GlassTheme.heroInnerFill)
        )
    }

    private var uploadCard: some View {
        Button {
            uploadError = nil
            statusMessage = nil
            DocumentPickerService.pickFiles(allowsMultipleSelection: true) { urls in
                handlePicked(urls)
            }
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(GlassTheme.accent)
                        .frame(width: 46, height: 46)
                    Image(systemName: "arrow.up.doc.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(uploading ? "继续添加文件" : "选择文件上传")
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text("支持多选 · zip / ipa / apk / deb / 图片 · 单文件最大 2 GB")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.blue)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(GlassTheme.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.clear, lineWidth: 0)
            )
        }
        .buttonStyle(NetdiskPressStyle())
        .disabled(selectedRepo == nil || creatingRepo)
        .opacity((selectedRepo == nil || creatingRepo) ? 0.55 : 1)
    }

    private var uploadProgressCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProgressView()
                    .tint(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(uploading ? "正在上传 \(uploadingName ?? "文件")…" : "准备上传队列…")
                        .font(.footnote.weight(.medium))
                    if uploadBatchTotal > 0 {
                        Text("已完成 \(uploadBatchDone)/\(uploadBatchTotal)" + (uploadQueue.isEmpty ? "" : " · 队列还有 \(uploadQueue.count) 个"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Text("使用后台上传通道，切到后台会继续；网络抖动会自动重试")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
            }
            if uploadBatchTotal > 0 {
                ProgressView(value: Double(uploadBatchDone), total: Double(uploadBatchTotal))
                    .tint(.blue)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(GlassTheme.cardFill)
        )
    }

    private func noticeCard(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(color)
            Text(text)
                .font(.caption)
                .foregroundColor(.primary)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(color.opacity(0.1))
        )
    }

    private var loadingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text("正在读取网盘文件…")
                .font(.footnote)
                .foregroundColor(.secondary)
            Spacer()
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(GlassTheme.cardFill)
        )
    }

    private var noRepoCard: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color.blue.opacity(0.1))
                    .frame(width: 74, height: 74)
                Image(systemName: "externaldrive.badge.plus")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundColor(.blue)
            }
            Text("先选择一个网盘仓库")
                .font(.headline)
            Text("可以从上方切换已有仓库，或新建一个私有仓库来存文件")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button {
                newRepoName = "Files"
                showNewRepoAlert = true
            } label: {
                Label("新建私有仓库", systemImage: "folder.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.blue)
                    )
            }
            .buttonStyle(NetdiskPressStyle())
        }
        .frame(maxWidth: .infinity)
        .padding(22)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(GlassTheme.cardFill)
        )
    }

    private var emptyNetdiskCard: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(GlassTheme.accent.opacity(0.12))
                    .frame(width: 88, height: 88)
                Image(systemName: "tray.and.arrow.up.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundColor(.blue)
            }
            VStack(spacing: 6) {
                Text("网盘还是空的")
                    .font(.title3.weight(.bold))
                Text("上传第一个文件，把 GitHub Release 变成你的私人网盘")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 7) {
                ForEach(["ZIP", "IPA", "APK", "DEB", "图片"], id: \.self) { tag in
                    Text(tag)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color(.tertiarySystemFill)))
                }
            }
            Button {
                uploadError = nil
                statusMessage = nil
                DocumentPickerService.pickFiles(allowsMultipleSelection: true) { urls in
                    handlePicked(urls)
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "square.and.arrow.up")
                    Text("上传第一个文件")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(GlassTheme.accent)
                )
            }
            .buttonStyle(NetdiskPressStyle())
            .disabled(selectedRepo == nil || creatingRepo)
            .opacity((selectedRepo == nil || creatingRepo) ? 0.5 : 1)
        }
        .frame(maxWidth: .infinity)
        .padding(22)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(GlassTheme.cardFill)
        )

    }

    private var categoriesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("文件分类", subtitle: "共 \(assets.count) 个文件 · \(Fmt.bytes(totalSize))")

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
                        NetdiskCategoryCard(category: cat, count: catAssets.count, size: catSize, totalSize: totalSize)
                    }
                    .buttonStyle(NetdiskPressStyle())
                }
            }

            if !recentAssets.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("最近上传")
                            .font(.title3.weight(.bold))
                        Text(showAllRecent ? "全部 \(assets.count) 个文件（按上传时间排序）" : "默认显示最近 3 个 · 共 \(assets.count) 个文件")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 8)
                    if assets.count > 3 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showAllRecent.toggle()
                            }
                        } label: {
                            Text(showAllRecent ? "收起" : "查看全部")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.blue)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.blue.opacity(0.1)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 6)
                .padding(.horizontal, 2)

                if let repo = selectedRepo, let rel = currentRelease {
                    ForEach(recentAssets) { asset in
                        assetCard(asset, repo: repo, release: rel)
                    }
                }
            }
        }
    }

    private var searchResultsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("搜索结果", subtitle: "找到 \(filteredAssets.count) 个文件")
            if filteredAssets.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundColor(.secondary)
                    Text("没有匹配「\(query)」的文件")
                        .font(.subheadline.weight(.medium))
                    Text("换个关键词试试，支持按文件名搜索")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(GlassTheme.cardFill)
                )
            } else if let repo = selectedRepo, let rel = currentRelease {
                ForEach(filteredAssets) { asset in
                    assetCard(asset, repo: repo, release: rel)
                }
            }
        }
    }

    private func assetCard(_ asset: ReleaseAsset, repo: Repo, release: Release) -> some View {
        AssetRowView(
            asset: asset,
            repo: repo,
            release: release,
            onShare: { url in shareItem = ShareSheetItem(url: url) },
            onDeleteAsset: { asset in deleteTarget = asset }
        )
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(GlassTheme.cardFill)
        )
    }

    private func sectionHeader(_ title: String, subtitle: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.bold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Load

    /// 消费进程重启后由 BackgroundReleaseUploader 写入的后台上传完成/失败通知。
    @MainActor
    private func consumeBackgroundUploadNotices() {
        var messages: [String] = []
        var hasError = false
        while let notice = BackgroundReleaseUploader.shared.consumePendingNotice() {
            messages.append(notice.message)
            if notice.isError { hasError = true }
        }
        guard !messages.isEmpty else { return }
        let text = messages.joined(separator: "\n")
        if hasError {
            uploadError = text
            statusMessage = nil
        } else {
            statusMessage = text
            uploadError = nil
        }
    }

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
        if let existing = assets.first(where: { $0.displayName == name || $0.name == name }) {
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

    /// 安全覆盖上传：临时名上传新文件 → 删除旧资产 → PATCH 改名回正式名。
    /// - 临时上传失败：旧文件原封不动；
    /// - 删除旧资产失败：回滚删除临时资产，旧文件保留；
    /// - 改名失败：旧文件已删，但保留临时资产（内容完整），刷新列表并明确提示，绝不出现两份都删掉。
    private func overwriteAndUpload(existing: ReleaseAsset, url: URL) {
        guard let token = auth.token, let repo = selectedRepo else { return }
        let originalName = existing.name
        let ext = (originalName as NSString).pathExtension
        let tempName = ext.isEmpty
            ? "packagehub-replace-\(UUID().uuidString.prefix(8))"
            : "packagehub-replace-\(UUID().uuidString.prefix(8)).\(ext)"
        let labelCandidate = (existing.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        let finalLabel = GitHubAPI.releaseAssetLabel(for: labelCandidate.isEmpty ? url.lastPathComponent : labelCandidate)
        uploading = true
        uploadingName = url.lastPathComponent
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
                let maxBytes: Int64 = 2 * 1024 * 1024 * 1024
                guard size > 0 else {
                    throw NSError(domain: "PackageHub.Netdisk", code: 1, userInfo: [NSLocalizedDescriptionKey: "文件是空的或读不到内容"])
                }
                guard size <= maxBytes else {
                    throw NSError(domain: "PackageHub.Netdisk", code: 2, userInfo: [NSLocalizedDescriptionKey: "文件超过 GitHub Release 单文件 2 GB 上限"])
                }
                let api = GitHubAPI(token: token)
                var release = currentRelease
                if release == nil {
                    release = try await api.releaseByTag(owner: repo.ownerName, repo: repo.name, tag: netdiskTag)
                }
                guard let release = release else { throw APIError.invalidResponse }

                // 1) 新内容先以临时名上传到同一个 Release；此步失败旧文件不受影响。
                let tempAsset = try await api.uploadReleaseAsset(
                    owner: repo.ownerName,
                    repo: repo.name,
                    releaseId: release.id,
                    fileName: tempName,
                    fileURL: url,
                    fileSize: size
                )

                // 2) 临时文件上传成功后再删旧资产。
                // DELETE 可能超时但服务端已删除，或旧资产已被其他设备删除（404）。
                // 因此失败后必须先回查旧资产是否仍在：确认旧资产存在才回滚临时文件；
                // 确认已不存在则视为删除成功并继续改名；无法确认时保留临时文件，绝不贸然删掉新内容。
                do {
                    try await api.deleteAsset(owner: repo.ownerName, repo: repo.name, assetId: existing.id)
                } catch let deleteError {
                    let oldStillExists: Bool
                    do {
                        let latest = try await api.releaseAssets(owner: repo.ownerName, repo: repo.name, releaseId: release.id)
                        oldStillExists = latest.contains(where: { $0.id == existing.id })
                    } catch let checkError {
                        await loadAssets(silent: true)
                        throw NSError(
                            domain: "PackageHub.Netdisk",
                            code: 5,
                            userInfo: [NSLocalizedDescriptionKey: "删除旧文件的结果未确认（\(deleteError.localizedDescription)），已保留临时文件 \(tempName) 和新文件内容；旧文件可能仍在。请刷新列表核对后再手动处理（状态回查失败：\(checkError.localizedDescription)）"]
                        )
                    }
                    if oldStillExists {
                        do {
                            try await api.deleteAsset(owner: repo.ownerName, repo: repo.name, assetId: tempAsset.id)
                            await loadAssets(silent: true)
                            throw NSError(domain: "PackageHub.Netdisk", code: 3, userInfo: [NSLocalizedDescriptionKey: "替换已取消：旧文件保留，临时文件已清理（\(deleteError.localizedDescription)）"])
                        } catch let rollbackError as NSError where rollbackError.domain == "PackageHub.Netdisk" {
                            throw rollbackError
                        } catch {
                            await loadAssets(silent: true)
                            throw NSError(domain: "PackageHub.Netdisk", code: 4, userInfo: [NSLocalizedDescriptionKey: "删除旧文件失败，旧文件仍在；临时文件 \(tempName) 清理失败，请刷新后手动确认（\(error.localizedDescription)）"])
                        }
                    } else {
                        LogStore.shared.info("删除旧资产返回错误但回查确认旧资产已不存在，继续完成覆盖: \(deleteError.localizedDescription)")
                    }
                }

                // 3) 删除成功后把临时资产改回正式名称；失败则保留临时资产并刷新提示。
                do {
                    let renamed = try await api.updateReleaseAsset(
                        owner: repo.ownerName,
                        repo: repo.name,
                        assetId: tempAsset.id,
                        name: originalName,
                        label: finalLabel
                    )
                    LogStore.shared.info("网盘安全覆盖成功: \(existing.displayName) → \(renamed.displayName)（\(Fmt.bytes(renamed.size))）")
                    await MainActor.run {
                        uploading = false
                        uploadingName = nil
                        uploadBatchDone += 1
                        statusMessage = "已覆盖上传 \(renamed.displayName)（\(Fmt.bytes(renamed.size))）"
                        currentRelease = release
                        assets.removeAll { $0.id == existing.id || $0.id == tempAsset.id || $0.id == renamed.id }
                        assets.insert(renamed, at: 0)
                        processNextUpload()
                    }
                    await loadAssets(silent: true)
                } catch {
                    LogStore.shared.error("网盘覆盖改名失败，临时资产已保留: \(tempName)（\(error.localizedDescription)）")
                    await loadAssets(silent: true)
                    await MainActor.run {
                        uploading = false
                        uploadingName = nil
                        uploadError = "旧文件已删除、新文件已上传为临时文件 \(tempName)，但改名回 \(originalName) 失败：\(error.localizedDescription)。文件内容完整，已刷新列表，请稍后重试或手动改名。"
                        processNextUpload()
                    }
                }
            } catch {
                LogStore.shared.error("网盘覆盖上传失败: \(error.localizedDescription)")
                await loadAssets(silent: true)
                await MainActor.run {
                    uploading = false
                    uploadingName = nil
                    let ns = error as NSError
                    uploadError = ns.domain == "PackageHub.Netdisk"
                        ? ns.localizedDescription
                        : "覆盖上传失败（旧文件未动）: \(error.localizedDescription)"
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
            // 遇到同名文件时需要把临时文件留给「覆盖上传」确认流程，不能在这里直接清理。
            var keepTemporaryFile = false
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                if !keepTemporaryFile { cleanupPickedTmp(url) }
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

                // 上传前先以服务端最新资产列表为准检查重名：本地列表可能还没刷新，
                // 直接上传同名文件 GitHub 会返回 422（already_exists）。
                if let existing = rel?.assets.first(where: { $0.displayName == name || $0.name == name }) {
                    keepTemporaryFile = true
                    await MainActor.run {
                        uploading = false
                        uploadingName = nil
                        pendingUploadURL = url
                        confirmOverwriteAsset = existing
                        showOverwriteDialog = true
                    }
                    return
                }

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
                LogStore.shared.info("网盘上传成功: \(asset.displayName)（\(Fmt.bytes(asset.size))）→ \(repo.fullName)")
                await MainActor.run {
                    uploading = false
                    uploadingName = nil
                    uploadBatchDone += 1
                    statusMessage = "已上传 \(asset.displayName)（\(Fmt.bytes(asset.size))）"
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
                    var friendly = error.localizedDescription
                    if case APIError.http(let status, _) = error, status == 422 {
                        friendly = "GitHub 拒绝上传（422）：同名文件已存在、文件超过限制或当前账号没有该仓库写入权限"
                    }
                    uploadError = "上传失败（\(name)）: \(friendly)"
                    processNextUpload()
                }
                // 422 / 冲突时同步一次最新资产列表，避免界面文件数与 GitHub 不一致。
                if case APIError.http(let status, _) = error, status == 422 {
                    await loadAssets(silent: true)
                }
            }
        }
    }

    // MARK: - Delete

    private func requestDeleteAssetFromNetdisk(_ asset: ReleaseAsset) {
        guard AppLockAuth.canAuthenticate() else {
            uploadError = "删除 Release 资产需要先验证设备锁屏密码 / Face ID，但当前设备未设置锁屏密码，已取消操作。"
            return
        }
        Task { @MainActor in
            let (success, message) = await AppLockAuth.authenticateAsync(reason: "验证身份以永久删除 GitHub Release 资产 \(asset.name)")
            if success {
                deleteAssetFromNetdisk(asset)
            } else if let message = message {
                uploadError = message
            }
        }
    }

    private func deleteAssetFromNetdisk(_ asset: ReleaseAsset) {
        guard let token = auth.token, let repo = selectedRepo else { return }
        uploadError = nil
        statusMessage = nil
        Task {
            do {
                try await GitHubAPI(token: token).deleteAsset(owner: repo.ownerName, repo: repo.name, assetId: asset.id)
                LogStore.shared.info("网盘删除: \(asset.displayName) → \(repo.fullName)")
                await MainActor.run {
                    assets.removeAll { $0.id == asset.id }
                    statusMessage = "已删除 \(asset.displayName)"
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

struct NetdiskPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct NetdiskCategoryCard: View {
    let category: NetdiskCategory
    let count: Int
    let size: Int64
    var totalSize: Int64 = 0

    private var share: CGFloat {
        guard totalSize > 0, size > 0 else { return 0 }
        return min(1, CGFloat(Double(size) / Double(totalSize)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(category.color.opacity(count > 0 ? 0.92 : 0.22))
                        .frame(width: 40, height: 40)
                    Image(systemName: category.icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(count > 0 ? .white : .secondary)
                }
                Spacer(minLength: 0)
                if count > 0 {
                    Text("\(count) 个")
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundColor(category.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(category.color.opacity(0.12)))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(category.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
                Text(count > 0 ? Fmt.bytes(size) : "暂无文件")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 6) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(category.color.opacity(0.1))
                        Capsule()
                            .fill(category.color.opacity(0.75))
                            .frame(width: max(share > 0 ? 4 : 0, geo.size.width * share))
                    }
                }
                .frame(height: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(category.color.opacity(count > 0 ? 0.7 : 0.3))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 122, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(GlassTheme.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(GlassTheme.tintedCardStroke(category.color), lineWidth: 1)
        )
        .opacity(count == 0 ? 0.72 : 1)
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
            .navigationTitle(asset.displayName)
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
                            .padding(6)
                    }
                }
                Text(asset.displayName)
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
    @State private var batchDownloading = false
    @State private var batchCancelRequested = false
    @State private var batchActiveKey: String?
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
                        requestDelete(asset)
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
                    requestBatchDelete()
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
            if batchDownloading {
                Section {
                    HStack(spacing: 10) {
                        Label(bannerMessage ?? "正在串行批量下载…", systemImage: "arrow.down.circle")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer(minLength: 8)
                        Button("停止队列") {
                            batchCancelRequested = true
                            if let key = batchActiveKey {
                                dm.stopDownload(key: key)
                            }
                            bannerMessage = "正在停止批量下载队列并清理当前文件…"
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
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
                Text(asset.displayName)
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
                    Label(batchDownloading ? "下载中…" : "下载", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.bordered)
                .disabled(selectedIDs.isEmpty || batchDownloading)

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

    /// 批量下载改为串行队列：一次只启动一个文件，完成（成功/失败）后再启动下一个，
    /// 避免同时开多个多连接分段任务占满内存、磁盘和网络；开始前先按 2 倍峰值做一次总空间预检。
    private func batchDownload() {
        guard !batchDownloading else { return }
        guard let token = auth.token else {
            deleteError = "请先登录"
            return
        }
        let chosen = categoryAssets.filter { selectedIDs.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let pending = chosen.filter { dm.localURL(for: "asset-\($0.id)") == nil }
        let skipped = chosen.count - pending.count
        guard !pending.isEmpty else {
            deleteError = nil
            bannerMessage = "所选 \(chosen.count) 个文件都已在本地，无需重复下载"
            isSelecting = false
            selectedIDs.removeAll()
            return
        }

        let requiredBytes: Int64 = pending.reduce(Int64(0)) { total, asset in
            guard let need = DownloadManager.requiredDiskBytes(for: asset.size, factor: 2) else { return total }
            let (sum, overflow) = total.addingReportingOverflow(need)
            return overflow ? Int64.max : sum
        }
        if let available = DownloadManager.availableDiskBytes(), available < requiredBytes {
            deleteError = "可用磁盘空间不足：批量下载至少需要 \(Fmt.bytes(requiredBytes))，当前可用 \(Fmt.bytes(available))。请先清理空间或减少选择。"
            return
        }

        deleteError = nil
        isSelecting = false
        selectedIDs.removeAll()
        batchDownloading = true
        batchCancelRequested = false
        batchActiveKey = nil
        bannerMessage = "准备串行下载 \(pending.count) 个文件（逐个下载，避免占满网络和内存）…"

        Task { @MainActor in
            var completed = 0
            var failed = 0
            var cancelled = false
            var lastError: String?
            var stoppedByMissingTask = false
            var stoppedByPause = false
            downloadLoop: for (idx, asset) in pending.enumerated() {
                if Task.isCancelled || batchCancelRequested {
                    cancelled = true
                    break downloadLoop
                }
                let key = "asset-\(asset.id)"
                if dm.localURL(for: key) != nil {
                    completed += 1
                    continue
                }
                bannerMessage = "正在下载 \(idx + 1)/\(pending.count)：\(asset.displayName)"
                guard let startedKey = dm.startReleaseAsset(asset: asset, repo: repo, release: release, token: token) else {
                    failed += 1
                    lastError = "\(asset.displayName): 无法创建下载任务"
                    continue
                }
                batchActiveKey = startedKey
                var settledChecks = 0
                var missingChecks = 0
                while true {
                    if Task.isCancelled || batchCancelRequested {
                        cancelled = true
                        break downloadLoop
                    }
                    if dm.localURL(for: startedKey) != nil {
                        completed += 1
                        break
                    }
                    if let st = dm.states[startedKey] {
                        missingChecks = 0
                        if st.phase == .paused {
                            cancelled = true
                            stoppedByPause = true
                            lastError = "\(asset.displayName): 下载已暂停，可在下载列表点击「继续」"
                            break downloadLoop
                        }
                        if case .failed(let msg) = st.phase {
                            failed += 1
                            lastError = "\(asset.displayName): \(msg)"
                            break
                        }
                        if st.phase == .completed {
                            settledChecks += 1
                            if settledChecks >= 20 {
                                failed += 1
                                lastError = "\(asset.displayName): 下载状态已完成但未生成本地文件"
                                break
                            }
                        } else {
                            settledChecks = 0
                        }
                    } else {
                        // startReleaseAsset 会同步写入 states；这里变成 nil 说明下载被取消，
                        // 或用户在清理本地文件/清空下载时把状态清掉了，必须退出而不是无限轮询。
                        missingChecks += 1
                        if missingChecks >= 4 {
                            cancelled = true
                            stoppedByMissingTask = true
                            lastError = "\(asset.displayName): 下载任务已取消，或本地下载状态已清空"
                            break downloadLoop
                        }
                    }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
                batchActiveKey = nil
            }
            batchActiveKey = nil
            batchDownloading = false
            batchCancelRequested = false
            if stoppedByPause {
                bannerMessage = "批量下载已暂停：成功 \(completed) 个，失败 \(failed) 个" + (skipped > 0 ? "（\(skipped) 个已在本地）" : "") + (lastError.map { "；\($0)" } ?? "")
                deleteError = nil
            } else if cancelled {
                bannerMessage = "批量下载队列已停止：成功 \(completed) 个，失败 \(failed) 个" + (skipped > 0 ? "（\(skipped) 个已在本地）" : "")
                if stoppedByMissingTask {
                    deleteError = "批量下载已停止：\(lastError ?? "下载任务状态已消失")"
                }
            } else if failed == 0 {
                bannerMessage = "批量下载完成：\(completed) 个文件" + (skipped > 0 ? "（\(skipped) 个已在本地）" : "")
            } else {
                bannerMessage = "批量下载结束：成功 \(completed) 个，失败 \(failed) 个" + (skipped > 0 ? "（\(skipped) 个已在本地）" : "")
                deleteError = "部分批量下载失败：\(lastError ?? "未知错误")"
            }
        }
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
        bannerMessage = "正在下载 \(asset.displayName)，完成后自动打开预览"
    }

    // MARK: - Single delete

    private func requestDelete(_ asset: ReleaseAsset) {
        guard AppLockAuth.canAuthenticate() else {
            deleteError = "删除 Release 资产需要先验证设备锁屏密码 / Face ID，但当前设备未设置锁屏密码，已取消操作。"
            return
        }
        Task { @MainActor in
            let (success, message) = await AppLockAuth.authenticateAsync(reason: "验证身份以永久删除 GitHub Release 资产 \(asset.name)")
            if success {
                delete(asset)
            } else if let message = message {
                deleteError = message
            }
        }
    }

    private func requestBatchDelete() {
        guard !selectedIDs.isEmpty else { return }
        guard AppLockAuth.canAuthenticate() else {
            deleteError = "批量删除 Release 资产需要先验证设备锁屏密码 / Face ID，但当前设备未设置锁屏密码，已取消操作。"
            return
        }
        let count = selectedIDs.count
        Task { @MainActor in
            let (success, message) = await AppLockAuth.authenticateAsync(reason: "验证身份以永久删除 \(count) 个 GitHub Release 资产")
            if success {
                batchDelete()
            } else if let message = message {
                deleteError = message
            }
        }
    }

    private func delete(_ asset: ReleaseAsset) {
        guard let token = auth.token else { return }
        deleting = true
        deleteError = nil
        bannerMessage = nil
        Task {
            do {
                try await GitHubAPI(token: token).deleteAsset(owner: repo.ownerName, repo: repo.name, assetId: asset.id)
                LogStore.shared.info("网盘删除: \(asset.displayName) → \(repo.fullName)")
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


// MARK: - 发现开源项目（打开他人分享的 GitHub 链接 / 搜索公开仓库）

struct GitHubRepoRef: Equatable, Hashable {
    let owner: String
    let repo: String
    var fullName: String { "\(owner)/\(repo)" }
}

private func isValidGitHubSegment(_ s: String) -> Bool {
    guard !s.isEmpty else { return false }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")
    return s.unicodeScalars.allSatisfy { allowed.contains($0) }
}

/// 支持完整 GitHub 链接（带 /tree、/releases 等后缀）以及 owner/repo 简写。
func parseGitHubRepoLink(_ raw: String) -> GitHubRepoRef? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let lower = trimmed.lowercased()
    if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") && !lower.hasPrefix("github.com") && !lower.hasPrefix("www.github.com") {
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count == 2 {
            let owner = String(parts[0])
            let repo = String(parts[1]).replacingOccurrences(of: ".git", with: "")
            if isValidGitHubSegment(owner) && isValidGitHubSegment(repo) {
                return GitHubRepoRef(owner: owner, repo: repo)
            }
        }
        return nil
    }

    var s = trimmed
    if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
        s = "https://" + trimmed
    }
    guard let comps = URLComponents(string: s),
          let host = comps.host?.lowercased(),
          host == "github.com" || host == "www.github.com" else { return nil }
    let parts = comps.path.split(separator: "/").map(String.init)
    guard parts.count >= 2 else { return nil }
    let owner = parts[0]
    let repo = parts[1].replacingOccurrences(of: ".git", with: "")
    guard isValidGitHubSegment(owner), isValidGitHubSegment(repo) else { return nil }
    return GitHubRepoRef(owner: owner, repo: repo)
}

struct PublicExploreView: View {
    @EnvironmentObject var auth: AuthManager
    @ObservedObject private var openSourceStore = OpenSourceStore.shared

    @State private var query = ""
    @State private var results: [Repo] = []
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorMessage: String?
    @State private var searched = false
    @State private var nextPage: Int? = nil
    @State private var totalCount = 0
    @State private var readmeRepo: Repo?
    @State private var showClearHistoryConfirm = false

    private let suggestionKeywords = ["TrollStore", "theos", "Sileo", "SwiftUI"]

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedLink: GitHubRepoRef? {
        parseGitHubRepoLink(trimmedQuery)
    }

    var body: some View {
        List {
            if let ref = parsedLink {
                Section(header: Text("检测到 GitHub 链接")) {
                    NavigationLink(destination: PublicRepoDetailView(owner: ref.owner, repoName: ref.repo)) {
                        HStack(spacing: 12) {
                            Image(systemName: "link.circle.fill")
                                .font(.title2)
                                .foregroundColor(.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ref.fullName).font(.headline).lineLimit(1)
                                Text("点按打开公开仓库，查看源码和 Release")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }

            if trimmedQuery.isEmpty, !openSourceStore.searchHistory.isEmpty {
                Section(header: Text("搜索历史（最近 \(openSourceStore.searchHistory.count) 条，最多保留 10 条）")) {
                    ForEach(openSourceStore.searchHistory, id: \.self) { word in
                        Button {
                            query = word
                            Task { await search(reset: true) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .foregroundColor(.secondary)
                                Text(word)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "arrow.up.left")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                openSourceStore.removeSearch(word)
                            } label: {
                                Label("移除", systemImage: "xmark")
                            }
                        }
                    }
                    Button(role: .destructive) {
                        showClearHistoryConfirm = true
                    } label: {
                        Label("清空搜索历史", systemImage: "trash")
                            .font(.footnote.weight(.semibold))
                    }
                }
            }

            if !searched && parsedLink == nil {
                Section(header: Text("怎么用")) {
                    Label("在顶部搜索框粘贴 github.com/owner/repo 链接，直接打开别人的项目", systemImage: "link")
                        .font(.footnote)
                    Label("或者输入关键词（如 TrollStore、theos）搜索公开仓库", systemImage: "magnifyingglass")
                        .font(.footnote)
                    Label("打开后可浏览源码文件、README 和 Release 资产", systemImage: "shippingbox")
                        .font(.footnote)
                }
                Section(header: Text("试试搜索")) {
                    ForEach(suggestionKeywords, id: \.self) { word in
                        Button {
                            query = word
                            Task { await search(reset: true) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                                Text(word)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                            }
                        }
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

            if loading && results.isEmpty {
                Section {
                    HStack { Spacer(); ProgressView(); Spacer() }
                }
            }

            if searched && parsedLink == nil && !trimmedQuery.isEmpty {
                Section(header: Text(totalCount > 0 ? "找到约 \(totalCount) 个仓库" : "搜索结果")) {
                    if results.isEmpty && !loading {
                        Text("没有找到匹配的开源项目，换个关键词试试")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    ForEach(results) { repo in
                        VStack(alignment: .leading, spacing: 2) {
                            NavigationLink(destination: PublicRepoDetailView(owner: repo.ownerName, repoName: repo.name)) {
                                PublicRepoRow(repo: repo)
                            }
                            HStack(spacing: 8) {
                                Spacer(minLength: 0)
                                favoriteButton(for: repo)
                                Button {
                                    readmeRepo = repo
                                } label: {
                                    Label("查看说明", systemImage: "doc.text")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(GlassTheme.accent)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(GlassTheme.accent.opacity(0.12)))
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(.bottom, 2)
                        }
                    }
                    if let page = nextPage {
                        Button {
                            Task { await loadMore(page) }
                        } label: {
                            HStack {
                                Spacer()
                                if loadingMore { ProgressView() } else { Text("加载更多（第 \(page) 页）") }
                                Spacer()
                            }
                        }
                        .disabled(loadingMore)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("发现开源")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索关键词，或粘贴 GitHub 链接")
        .onSubmit(of: .search) {
            Task { await search(reset: true) }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if loading { ProgressView() }
                NavigationLink(destination: FavoriteReposView()) {
                    Image(systemName: "star")
                }
                .accessibilityLabel("我的收藏")
            }
        }
        .sheet(item: $readmeRepo) { repo in
            RepoReadmeSheet(owner: repo.ownerName, repoName: repo.name, description: repo.description)
        }
        .confirmationDialog("清空全部搜索历史？", isPresented: $showClearHistoryConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) { openSourceStore.clearSearchHistory() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清空本机最近搜索记录，不影响收藏和下载文件。")
        }
    }

    private func favoriteButton(for repo: Repo) -> some View {
        let fav = openSourceStore.isFavorite(repo)
        return Button {
            toggleFavorite(repo)
        } label: {
            Label(fav ? "已收藏" : "收藏", systemImage: fav ? "star.fill" : "star")
                .font(.caption2.weight(.semibold))
                .foregroundColor(fav ? .orange : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill((fav ? Color.orange : Color.secondary).opacity(0.12)))
        }
        .buttonStyle(.borderless)
    }

    private func toggleFavorite(_ repo: Repo) {
        let added = openSourceStore.toggleFavorite(repo)
        LogStore.shared.info(added ? "收藏开源项目: \(repo.fullName)" : "取消收藏开源项目: \(repo.fullName)")
    }

    private func search(reset: Bool) async {
        let q = trimmedQuery
        guard !q.isEmpty, parseGitHubRepoLink(q) == nil, let token = auth.token, !loading else { return }
        loading = true
        errorMessage = nil
        searched = true
        if reset {
            openSourceStore.recordSearch(q)
            results = []
            totalCount = 0
            nextPage = nil
        }
        defer { loading = false }

        do {
            let page = try await GitHubAPI(token: token).searchRepositories(query: q, page: 1)
            results = page.items
            nextPage = page.nextPage
            totalCount = page.totalCount
            LogStore.shared.info("搜索开源仓库「\(q)」成功：\(page.items.count) 个结果")
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
            LogStore.shared.error("搜索开源仓库失败: \(error.localizedDescription)")
        }
    }

    private func loadMore(_ page: Int) async {
        guard let token = auth.token, !loadingMore, !loading else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let res = try await GitHubAPI(token: token).searchRepositories(query: trimmedQuery, page: page)
            let existing = Set(results.map { $0.id })
            results.append(contentsOf: res.items.filter { !existing.contains($0.id) })
            nextPage = res.nextPage
            totalCount = res.totalCount
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct FavoriteReposView: View {
    @ObservedObject private var store = OpenSourceStore.shared

    var body: some View {
        List {
            if store.favorites.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "star")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundColor(.secondary.opacity(0.7))
                        Text("还没有收藏的开源项目")
                            .font(.headline)
                        Text("在「发现开源」搜索结果或项目详情里点收藏，就会出现在这里。")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26)
                }
            } else {
                Section(header: Text("已收藏 \(store.favorites.count) 个开源项目")) {
                    ForEach(store.favorites) { record in
                        NavigationLink(destination: PublicRepoDetailView(owner: record.repo.ownerName, repoName: record.repo.name)) {
                            VStack(alignment: .leading, spacing: 4) {
                                PublicRepoRow(repo: record.repo)
                                Text("收藏于 \(Fmt.dateTime(record.savedAt))")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                store.removeFavorite(id: record.id)
                            } label: {
                                Label("取消收藏", systemImage: "star.slash")
                            }
                        }
                    }
                }
                Section {
                    Text("左滑可取消收藏；收藏只保存在本机，不会改动 GitHub 仓库。")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("我的收藏")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct GitHubStarredView: View {
    @EnvironmentObject var auth: AuthManager
    @State private var repos: [Repo] = []
    @State private var nextPage: Int? = nil
    @State private var loading = false
    @State private var loadingMore = false
    @State private var loaded = false
    @State private var errorMessage: String?
    @State private var actionError: String?
    @State private var query = ""
    @State private var removingIDs: Set<Int64> = []

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filtered: [Repo] {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return repos }
        return repos.filter { repo in
            repo.fullName.lowercased().contains(q)
                || (repo.description ?? "").lowercased().contains(q)
                || (repo.language ?? "").lowercased().contains(q)
        }
    }

    var body: some View {
        List {
            if let err = errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundColor(.red)
                    Button("重新加载") { Task { await loadFirstPage() } }
                        .disabled(loading)
                }
            }

            if loading && repos.isEmpty {
                Section {
                    HStack { Spacer(); ProgressView(); Spacer() }
                }
            } else if loaded && filtered.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: trimmedQuery.isEmpty ? "star" : "magnifyingglass")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundColor(.secondary.opacity(0.7))
                        Text(trimmedQuery.isEmpty ? "还没有 Star 项目" : "没有匹配的 Star 项目")
                            .font(.headline)
                        Text(trimmedQuery.isEmpty ? "在开源项目详情页点「Star 到 GitHub 账号」，项目就会出现在这里。" : "换个关键词试试")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                }
            } else if !repos.isEmpty {
                Section(
                    header: Text(trimmedQuery.isEmpty ? "已加载 \(repos.count) 个 Star 项目" : "找到 \(filtered.count) 个项目"),
                    footer: Text("左滑可以取消 Star，会直接更新 GitHub 账号。列表按 GitHub 返回的 Star 时间排序。")
                ) {
                    ForEach(filtered) { repo in
                        NavigationLink(destination: PublicRepoDetailView(owner: repo.ownerName, repoName: repo.name)) {
                            PublicRepoRow(repo: repo)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                Task { await unstar(repo) }
                            } label: {
                                Label("取消 Star", systemImage: "star.slash")
                            }
                            .disabled(removingIDs.contains(repo.id))
                        }
                    }

                    if trimmedQuery.isEmpty, let page = nextPage {
                        Button {
                            Task { await loadMore(page) }
                        } label: {
                            HStack {
                                Spacer()
                                if loadingMore { ProgressView() } else { Text("加载更多（第 \(page) 页）") }
                                Spacer()
                            }
                            .font(.footnote.weight(.semibold))
                        }
                        .disabled(loadingMore)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("我的 GitHub Star")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索已加载的 Star 项目")
        .refreshable { await loadFirstPage() }
        .task {
            if !loaded { await loadFirstPage() }
        }
        .alert("取消 Star 失败", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("知道了") { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    private func loadFirstPage() async {
        guard let token = auth.token, !loading else { return }
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let page = try await GitHubAPI(token: token).starredRepos(page: 1)
            repos = page.items
            nextPage = page.nextPage
            loaded = true
            LogStore.shared.info("加载 GitHub Star 列表：\(page.items.count) 个")
        } catch APIError.unauthorized {
            loaded = true
            auth.handleUnauthorized()
        } catch {
            loaded = true
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore(_ page: Int) async {
        guard let token = auth.token, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let res = try await GitHubAPI(token: token).starredRepos(page: page)
            let existing = Set(repos.map { $0.id })
            repos.append(contentsOf: res.items.filter { !existing.contains($0.id) })
            nextPage = res.nextPage
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            actionError = "加载更多失败：\(error.localizedDescription)"
        }
    }

    private func unstar(_ repo: Repo) async {
        guard let token = auth.token, !removingIDs.contains(repo.id) else { return }
        removingIDs.insert(repo.id)
        defer { removingIDs.remove(repo.id) }
        do {
            try await GitHubAPI(token: token).setRepoStarred(owner: repo.ownerName, repo: repo.name, starred: false)
            repos.removeAll { $0.id == repo.id }
            LogStore.shared.info("取消 GitHub Star: \(repo.fullName)")
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            actionError = "取消 Star 失败：\(error.localizedDescription)"
        }
    }
}

struct PublicRepoRow: View {
    let repo: Repo

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "shippingbox.fill")
                    .font(.caption)
                    .foregroundColor(.accentColor)
                Text(repo.fullName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            if let d = repo.description, !d.isEmpty {
                Text(d)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 10) {
                if let stars = repo.stargazersCount {
                    Label("\(stars)", systemImage: "star")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                if let forks = repo.forksCount {
                    Label("\(forks)", systemImage: "arrow.triangle.branch")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                if let lang = repo.language, !lang.isEmpty {
                    Text(lang)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text("更新 \(Fmt.day(repo.updatedAt))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

struct PublicRepoDetailView: View {
    let owner: String
    let repoName: String

    @EnvironmentObject var auth: AuthManager
    @ObservedObject private var openSourceStore = OpenSourceStore.shared

    @State private var repo: Repo?
    @State private var releases: [Release] = []
    @State private var readmeText: String?
    @State private var readmePath = "README.md"
    @State private var loadingRepo = false
    @State private var loadingReadme = false
    @State private var loadingReleases = false
    @State private var errorMessage: String?
    @State private var readmeError: String?
    @State private var releaseError: String?
    @State private var showAllReleases = false
    @State private var copiedLink = false
    @State private var shareItem: ShareSheetItem?
    @State private var showReadme = false
    @State private var isRepoStarred = false
    @State private var starStateLoaded = false
    @State private var starWorking = false
    @State private var starError: String?

    private var visibleReleases: [Release] {
        if showAllReleases || releases.count <= 4 { return releases }
        return Array(releases.prefix(4))
    }

    var body: some View {
        List {
            if loadingRepo && repo == nil {
                Section {
                    HStack { Spacer(); ProgressView(); Spacer() }
                }
            }
            if let err = errorMessage, repo == nil {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundColor(.red)
                    Button("重试") { Task { await loadAll() } }
                }
            }
            if let repo = repo {
                repoHeaderSection(repo)
                Section(header: Text("源码")) {
                    NavigationLink(destination: RepoSourceBrowserView(repo: repo)) {
                        Label("浏览源码文件", systemImage: "folder")
                    }
                }
                readmeSection
            }
            releaseSections
        }
        .listStyle(.insetGrouped)
        .navigationTitle(repo?.name ?? repoName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if let repo = repo {
                    Button {
                        toggleFavorite(repo)
                    } label: {
                        Image(systemName: openSourceStore.isFavorite(repo) ? "star.fill" : "star")
                            .foregroundColor(openSourceStore.isFavorite(repo) ? .orange : .accentColor)
                    }
                    .accessibilityLabel(openSourceStore.isFavorite(repo) ? "取消收藏" : "收藏")
                }
                Button {
                    Task { await loadAll() }
                } label: {
                    if loadingRepo || loadingReleases { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(loadingRepo)
            }
        }
        .refreshable { await loadAll() }
        .task {
            if repo == nil { await loadAll() }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .alert("GitHub Star 操作失败", isPresented: Binding(
            get: { starError != nil },
            set: { if !$0 { starError = nil } }
        )) {
            Button("知道了") { starError = nil }
        } message: {
            Text(starError ?? "")
        }
    }

    private func repoHeaderSection(_ repo: Repo) -> some View {
        Section {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(GlassTheme.accent)
                        .frame(width: 42, height: 42)
                    Image(systemName: repo.isPrivate ? "lock.fill" : "shippingbox.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(repo.fullName)
                        .font(.headline)
                        .lineLimit(2)
                    if repo.isPrivate {
                        Badge(text: "私有仓库（你有访问权限）", color: .orange)
                    } else {
                        Badge(text: "公开仓库", color: .green)
                    }
                }
            }
            if let d = repo.description, !d.isEmpty {
                Text(d).font(.subheadline)
            }
            Button {
                toggleFavorite(repo)
            } label: {
                HStack {
                    Label(
                        openSourceStore.isFavorite(repo) ? "已收藏（点按取消）" : "收藏这个开源项目",
                        systemImage: openSourceStore.isFavorite(repo) ? "star.fill" : "star"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(openSourceStore.isFavorite(repo) ? .orange : .accentColor)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if starStateLoaded || starWorking {
                Button {
                    Task { await toggleGitHubStar(repo) }
                } label: {
                    HStack {
                        Label(
                            isRepoStarred ? "已在 GitHub Star（点按取消）" : "Star 到我的 GitHub 账号",
                            systemImage: isRepoStarred ? "star.fill" : "star.circle"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(isRepoStarred ? .yellow : .accentColor)
                        Spacer()
                        if starWorking { ProgressView().scaleEffect(0.75) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(starWorking)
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
                RepoReadmeSheet(owner: repo.ownerName, repoName: repo.name, description: repo.description)
            }
            HStack(spacing: 14) {
                if let stars = repo.stargazersCount {
                    Label("\(stars) Star", systemImage: "star")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if let forks = repo.forksCount {
                    Label("\(forks) Fork", systemImage: "arrow.triangle.branch")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if let lang = repo.language, !lang.isEmpty {
                    Label(lang, systemImage: "chevron.left.forwardslash.chevron.right")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            HStack {
                Text("更新于 \(Fmt.dateTime(repo.updatedAt))")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button {
                    if let link = repo.htmlUrl {
                        UIPasteboard.general.string = link
                        copiedLink = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedLink = false }
                    }
                } label: {
                    Label(copiedLink ? "已复制链接" : "复制链接", systemImage: "link")
                        .font(.caption)
                }
            }
            if let urlStr = repo.htmlUrl, let url = URL(string: urlStr) {
                Button {
                    SchemeHandler.openInSafari(url)
                } label: {
                    Label("在浏览器打开 GitHub", systemImage: "safari")
                }
            }
        }
    }

    @ViewBuilder
    private var readmeSection: some View {
        Section(header: Text("README")) {
            if loadingReadme && readmeText == nil {
                HStack { Spacer(); ProgressView(); Spacer() }
            } else if let text = readmeText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let preview = String(text.prefix(1200))
                VStack(alignment: .leading, spacing: 8) {
                    Text(preview)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(18)
                    NavigationLink(destination: MarkdownReadmePage(title: readmePath, text: text, owner: owner, repoName: repoName)) {
                        Label("查看 README 全文（渲染版）", systemImage: "doc.richtext")
                            .font(.footnote)
                    }
                }
            } else if let err = readmeError {
                Label(err, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundColor(.red)
            } else if !loadingReadme {
                Text("没有找到 README")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder
    private var releaseSections: some View {
        if loadingReleases && releases.isEmpty {
            Section {
                HStack { Spacer(); ProgressView(); Spacer() }
            }
        } else if let err = releaseError {
            Section(header: Text("Release")) {
                Label(err, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundColor(.red)
                if let repo = repo {
                    Button("重新加载 Release") { Task { await loadReleases(repo: repo) } }
                }
            }
        } else if repo != nil && releases.isEmpty && !loadingReleases {
            Section(header: Text("Release")) {
                Text("这个仓库没有发布 Release")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        if let repo = repo {
            ForEach(visibleReleases) { release in
                Section(header: releaseHeader(release)) {
                    if release.assets.isEmpty {
                        Text("这个版本没有可下载附件")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    ForEach(release.assets) { asset in
                        PublicAssetRowView(
                            asset: asset,
                            repo: repo,
                            release: release,
                            onShare: { url in shareItem = ShareSheetItem(url: url) }
                        )
                    }
                }
            }
            if releases.count > 4 {
                Section {
                    Button(showAllReleases ? "收起旧版本" : "显示更早的 \(releases.count - 4) 个版本") {
                        showAllReleases.toggle()
                    }
                }
            }
            if !repo.isPrivate, !releases.isEmpty {
                Section {
                    Label("公开仓库附件和源码 ZIP 下载会优先走 GitHub 加速前缀，失败自动回退直连；可在「设置 → 下载行为」关闭或更换前缀。", systemImage: "bolt.horizontal.circle")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private func toggleFavorite(_ repo: Repo) {
        let added = openSourceStore.toggleFavorite(repo)
        LogStore.shared.info(added ? "收藏开源项目: \(repo.fullName)" : "取消收藏开源项目: \(repo.fullName)")
    }

    private func releaseHeader(_ release: Release) -> some View {
        let date = release.publishedAt ?? release.createdAt
        return HStack(spacing: 6) {
            Text(release.tagName).font(.headline)
            if release.prerelease { Badge(text: "预发布", color: .orange) }
            Spacer()
            Text(Fmt.day(date)).font(.caption).foregroundColor(.secondary)
        }
        .textCase(nil)
    }

    private func loadAll() async {
        guard let token = auth.token, !loadingRepo else { return }
        loadingRepo = true
        errorMessage = nil
        do {
            let r = try await GitHubAPI(token: token).getRepo(owner: owner, repo: repoName)
            repo = r
            loadingRepo = false
            LogStore.shared.info("打开开源仓库: \(r.fullName)")
            await loadGitHubStarState()
            await loadReadme(repo: r)
            await loadReleases(repo: r)
        } catch APIError.unauthorized {
            loadingRepo = false
            auth.handleUnauthorized()
        } catch {
            loadingRepo = false
            errorMessage = error.localizedDescription
            LogStore.shared.error("打开仓库失败 \(owner)/\(repoName): \(error.localizedDescription)")
        }
    }

    private func loadGitHubStarState() async {
        guard let token = auth.token else { return }
        do {
            isRepoStarred = try await GitHubAPI(token: token).isRepoStarred(owner: owner, repo: repoName)
            starStateLoaded = true
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            // Star 状态只是附加信息，读取失败时不阻断 README / Release 展示。
            starStateLoaded = false
        }
    }

    private func toggleGitHubStar(_ repo: Repo) async {
        guard let token = auth.token, !starWorking else { return }
        starWorking = true
        defer { starWorking = false }
        let target = !isRepoStarred
        do {
            try await GitHubAPI(token: token).setRepoStarred(owner: repo.ownerName, repo: repo.name, starred: target)
            isRepoStarred = target
            starStateLoaded = true
            LogStore.shared.info(target ? "Star GitHub 项目: \(repo.fullName)" : "取消 Star GitHub 项目: \(repo.fullName)")
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            starError = "\(target ? "Star" : "取消 Star") 失败：\(error.localizedDescription)"
        }
    }

    private func loadReadme(repo: Repo) async {
        guard let token = auth.token else { return }
        loadingReadme = true
        readmeError = nil
        defer { loadingReadme = false }
        let api = GitHubAPI(token: token)
        let candidates = ["README.md", "README.markdown", "README.rst", "README.txt", "readme.md", "Readme.md", "README"]
        do {
            for path in candidates {
                if let res = try await api.getFileText(owner: repo.ownerName, repo: repo.name, path: path) {
                    readmeText = res.text
                    readmePath = path
                    return
                }
            }
            readmeText = nil
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            readmeError = error.localizedDescription
        }
    }

    private func loadReleases(repo: Repo) async {
        guard let token = auth.token, !loadingReleases else { return }
        loadingReleases = true
        releaseError = nil
        defer { loadingReleases = false }
        do {
            let res = try await GitHubAPI(token: token).releases(owner: repo.ownerName, repo: repo.name, etag: nil)
            switch res {
            case .notModified:
                break
            case .ok(let list, _):
                releases = list
            }
        } catch APIError.http(let status, _) where status == 404 {
            releases = []
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            releaseError = error.localizedDescription
        }
    }
}

struct PublicAssetRowView: View {
    let asset: ReleaseAsset
    let repo: Repo
    let release: Release
    var onShare: (URL) -> Void

    @EnvironmentObject var auth: AuthManager
    @ObservedObject var dm = DownloadManager.shared
    @State private var copiedLink = false
    @State private var pendingShareURL: URL?
    @State private var shareGateMessage: String?

    private var key: String { "asset-\(asset.id)" }

    private var proxyDownloadAvailable: Bool {
        guard !repo.isPrivate,
              let link = asset.browserDownloadUrl,
              !link.isEmpty,
              GitHubDownloadProxyConfig.isEnabled else { return false }
        let rawPrefix = UserDefaults.standard.string(forKey: GitHubDownloadProxyConfig.prefixKey) ?? GitHubDownloadProxyConfig.defaultPrefix
        return GitHubDownloadProxyConfig.proxiedURLString(original: link, prefix: rawPrefix) != nil
    }

    var body: some View {
        let state = dm.states[key]
        let localURL = dm.localURL(for: key)
        let downloaded = localURL != nil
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
                        if proxyDownloadAvailable {
                            Badge(text: "加速", color: .blue)
                        }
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
                    if let link = asset.browserDownloadUrl {
                        Button {
                            UIPasteboard.general.string = link
                            copiedLink = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedLink = false }
                        } label: {
                            Label(copiedLink ? "已复制直链" : "复制直链", systemImage: "link")
                        }
                        if let url = URL(string: link) {
                            Button {
                                SchemeHandler.openInSafari(url)
                            } label: {
                                Label("在浏览器打开下载页", systemImage: "safari")
                            }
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
        // 统一走本地文件的系统分享面板，避免 apple-magnifier:// 误跳放大镜或持久化助手；
        // 不再回退远程 scheme，所有分享/安装都先经过本地文件 SHA256 校验门禁。
        guard let localURL = localURL else { return }
        requestShare(localURL)
    }

    private func startDownload() {
        guard let token = auth.token else { return }
        _ = dm.startReleaseAsset(asset: asset, repo: repo, release: release, token: token)
    }
}

// MARK: - 源码浏览与文件查看

struct PlainTextView: View {
    let title: String
    let text: String
    var monospaced: Bool = true

    var body: some View {
        ScrollView {
            Text(text)
                .font(monospaced ? .system(.footnote, design: .monospaced) : .system(size: 14))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct RepoChildItem: Identifiable {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64?
    var id: String { (isDirectory ? "d:" : "f:") + path }
}

struct RepoSourceBrowserView: View {
    let repo: Repo
    let presetEntries: [GitHubAPI.RepoTreeEntry]?
    let currentPath: String

    @EnvironmentObject var auth: AuthManager
    @State private var entries: [GitHubAPI.RepoTreeEntry] = []
    @State private var loaded = false
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var truncated = false
    @State private var filter = ""

    init(repo: Repo, entries: [GitHubAPI.RepoTreeEntry]? = nil, path: String = "") {
        self.repo = repo
        self.presetEntries = entries
        self.currentPath = path
        _entries = State(initialValue: entries ?? [])
        _loaded = State(initialValue: entries != nil)
    }

    private var allEntries: [GitHubAPI.RepoTreeEntry] {
        presetEntries ?? entries
    }

    private var directoryPrefix: String {
        currentPath.isEmpty ? "" : currentPath + "/"
    }

    private var parentPath: String {
        let comps = currentPath.split(separator: "/")
        guard comps.count > 1 else { return "" }
        return comps.dropLast().joined(separator: "/")
    }

    private var children: [RepoChildItem] {
        let prefix = directoryPrefix
        var dirSet = Set<String>()
        var fileEntries: [GitHubAPI.RepoTreeEntry] = []
        for entry in allEntries {
            guard prefix.isEmpty || entry.path.hasPrefix(prefix) else { continue }
            let rest = prefix.isEmpty ? entry.path : String(entry.path.dropFirst(prefix.count))
            if rest.isEmpty { continue }
            if let slash = rest.firstIndex(of: "/") {
                dirSet.insert(String(rest[..<slash]))
            } else if entry.type == "blob" {
                fileEntries.append(entry)
            }
        }
        let q = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let dirs = dirSet.sorted()
            .filter { q.isEmpty || $0.lowercased().contains(q) }
            .map { RepoChildItem(name: $0, path: prefix + $0, isDirectory: true, size: nil) }
        let files = fileEntries
            .filter {
                q.isEmpty
                    || ($0.path as NSString).lastPathComponent.lowercased().contains(q)
                    || $0.path.lowercased().contains(q)
            }
            .sorted { $0.path < $1.path }
            .map { RepoChildItem(name: ($0.path as NSString).lastPathComponent, path: $0.path, isDirectory: false, size: $0.size) }
        return dirs + files
    }

    var body: some View {
        List {
            if truncated && loaded {
                Section {
                    Label("仓库文件较多，只加载了前一部分文件", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            }
            if let err = errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundColor(.red)
                    Button("重试") { Task { await loadTree() } }
                }
            }
            if loading && !loaded {
                Section {
                    HStack { Spacer(); ProgressView(); Spacer() }
                }
            }
            if loaded {
                if !currentPath.isEmpty {
                    Section {
                        NavigationLink(destination: RepoSourceBrowserView(repo: repo, entries: allEntries, path: parentPath)) {
                            Label("返回上一级", systemImage: "arrow.up.left")
                        }
                    }
                }
                Section(header: Text(currentPath.isEmpty ? "仓库根目录（\(repo.defaultBranch ?? "main")）" : currentPath)) {
                    if children.isEmpty {
                        Text(filter.isEmpty ? "这个目录是空的" : "没有匹配的文件")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    ForEach(children) { child in
                        if child.isDirectory {
                            NavigationLink(destination: RepoSourceBrowserView(repo: repo, entries: allEntries, path: child.path)) {
                                childRow(child)
                            }
                        } else {
                            NavigationLink(destination: RepoFileViewer(repo: repo, path: child.path, size: child.size)) {
                                childRow(child)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(currentPath.isEmpty ? "源码" : (currentPath as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: "筛选当前目录文件")
        .task { await loadTree() }
    }

    private func childRow(_ child: RepoChildItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: child.isDirectory ? "folder.fill" : "doc.text")
                .foregroundColor(child.isDirectory ? .blue : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(child.name)
                    .font(.subheadline)
                    .lineLimit(1)
                if !child.isDirectory, let size = child.size {
                    Text(Fmt.bytes(size))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private func loadTree() async {
        guard !loaded, !loading, let token = auth.token else { return }
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let ref = repo.defaultBranch ?? "main"
            let res = try await GitHubAPI(token: token).repoTree(owner: repo.ownerName, repo: repo.name, ref: ref)
            entries = res.entries
            truncated = res.truncated
            loaded = true
            LogStore.shared.info("加载源码树成功: \(repo.fullName)，\(res.entries.count) 个条目")
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct RepoFileViewer: View {
    let repo: Repo
    let path: String
    let size: Int64?

    @EnvironmentObject var auth: AuthManager
    @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var loaded = false
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var tooLarge = false
    @State private var showEditor = false
    @State private var editText = ""
    @State private var showDeleteConfirm = false
    @State private var fileActionWorking = false
    @State private var fileActionError: String?

    private var fileName: String {
        (path as NSString).lastPathComponent
    }

    private var isTooLarge: Bool {
        (size ?? 0) > 400_000
    }

    private var isOwner: Bool {
        guard let login = auth.user?.login else { return false }
        return login.caseInsensitiveCompare(repo.ownerName) == .orderedSame
    }

    private var browserURL: URL? {
        let branch = repo.defaultBranch ?? "main"
        let encodedBranch = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? branch
        let encodedPath = path.split(separator: "/")
            .map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        return URL(string: "https://github.com/\(repo.ownerName)/\(repo.name)/blob/\(encodedBranch)/\(encodedPath)")
    }

    var body: some View {
        Group {
            if loading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取文件…").font(.caption).foregroundColor(.secondary)
                }
            } else if tooLarge {
                infoView(title: "文件较大（\(Fmt.bytes(size ?? 0))）", message: "为避免卡顿，不在 App 内预览，可去 GitHub 网页查看。")
            } else if let err = errorMessage {
                VStack(spacing: 12) {
                    Label(err, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button("重试") { Task { await load(force: true) } }
                    if let url = browserURL {
                        Button {
                            SchemeHandler.openInSafari(url)
                        } label: {
                            Label("在浏览器打开", systemImage: "safari")
                        }
                    }
                }
            } else if let text = text {
                if text.isEmpty {
                    infoView(title: "无法预览", message: "这个文件可能是二进制文件、空文件或超过 1 MB，可去 GitHub 网页查看。")
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if text.count > 200_000 {
                                Text("文件较长，仅显示前 20 万字符")
                                    .font(.caption2)
                                    .foregroundColor(.orange)
                            }
                            Text(String(text.prefix(200_000)))
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(16)
                    }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(fileName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if isOwner {
                    Menu {
                        Button {
                            editText = text ?? ""
                            showEditor = true
                        } label: {
                            Label("编辑文件", systemImage: "pencil")
                        }
                        .disabled(text == nil || isTooLarge || fileActionWorking)
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("删除文件", systemImage: "trash")
                        }
                        .disabled(fileActionWorking)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                if let url = browserURL {
                    Button {
                        SchemeHandler.openInSafari(url)
                    } label: {
                        Image(systemName: "safari")
                    }
                }
            }
        }
        .sheet(isPresented: $showEditor) { editorSheet }
        .confirmationDialog("删除这个文件？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                Task { await deleteCurrentFile() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会从仓库默认分支删除 \(path)，提交后生效；GitHub 历史里仍可找回。")
        }
        .alert("文件操作失败", isPresented: Binding(
            get: { fileActionError != nil },
            set: { if !$0 { fileActionError = nil } }
        )) {
            Button("知道了", role: .cancel) { fileActionError = nil }
        } message: {
            Text(fileActionError ?? "")
        }
        .task { await load(force: false) }
    }

    private var editorSheet: some View {
        NavigationView {
            TextEditor(text: $editText)
                .font(.system(.footnote, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .padding(8)
                .navigationTitle("编辑 \(fileName)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showEditor = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(fileActionWorking ? "保存中…" : "保存") {
                            Task { await saveFile() }
                        }
                        .disabled(fileActionWorking)
                    }
                }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func saveFile() async {
        guard !fileActionWorking, let token = auth.token else { return }
        await MainActor.run { fileActionWorking = true }
        do {
            let api = GitHubAPI(token: token)
            guard let info = try await api.fileInfo(owner: repo.ownerName, repo: repo.name, path: path) else {
                throw APIError.http(status: 404, message: "文件不存在")
            }
            let data = Data(editText.utf8)
            try await api.putFile(
                owner: repo.ownerName,
                repo: repo.name,
                path: path,
                data: data,
                message: "docs: update \(path)",
                sha: info.sha
            )
            await MainActor.run {
                text = editText
                showEditor = false
                fileActionWorking = false
            }
        } catch {
            await MainActor.run {
                showEditor = false
                fileActionWorking = false
                fileActionError = error.localizedDescription
                if let apiError = error as? APIError, case .unauthorized = apiError { auth.handleUnauthorized() }
            }
        }
    }

    private func deleteCurrentFile() async {
        guard !fileActionWorking, let token = auth.token else { return }
        await MainActor.run { fileActionWorking = true }
        do {
            let api = GitHubAPI(token: token)
            guard let info = try await api.fileInfo(owner: repo.ownerName, repo: repo.name, path: path) else {
                throw APIError.http(status: 404, message: "文件不存在")
            }
            try await api.deleteFile(
                owner: repo.ownerName,
                repo: repo.name,
                path: path,
                message: "chore: delete \(path)",
                sha: info.sha
            )
            await MainActor.run {
                fileActionWorking = false
                dismiss()
            }
        } catch {
            await MainActor.run {
                fileActionWorking = false
                fileActionError = error.localizedDescription
                if let apiError = error as? APIError, case .unauthorized = apiError { auth.handleUnauthorized() }
            }
        }
    }

    private func infoView(title: String, message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text")
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text(title).font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            if let url = browserURL {
                Button {
                    SchemeHandler.openInSafari(url)
                } label: {
                    Label("在浏览器打开", systemImage: "safari")
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
    }

    private func load(force: Bool) async {
        guard !loading else { return }
        if loaded && !force { return }
        errorMessage = nil
        if isTooLarge {
            tooLarge = true
            loaded = true
            return
        }
        tooLarge = false
        loading = true
        defer { loading = false }
        guard let token = auth.token else { return }
        do {
            if let res = try await GitHubAPI(token: token).getFileText(owner: repo.ownerName, repo: repo.name, path: path) {
                text = res.text
                loaded = true
            } else {
                errorMessage = "文件不存在或无法读取"
            }
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
