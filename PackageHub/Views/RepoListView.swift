import SwiftUI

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
