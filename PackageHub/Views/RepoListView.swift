import SwiftUI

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

                Section {
                    if repos.isEmpty && loading {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    } else if repos.isEmpty && loaded {
                        Text("没有仓库").foregroundColor(.secondary)
                    }

                    ForEach(repos) { repo in
                        NavigationLink(destination: RepoDetailView(repo: repo)) {
                            RepoRow(repo: repo)
                        }
                    }

                    if let page = nextPage, !repos.isEmpty {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: repo.isPrivate ? "lock.fill" : "book.closed")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(repo.name)
                    .font(.headline)
                    .lineLimit(1)
                if repo.isPrivate {
                    Badge(text: "私有", color: .orange)
                }
            }
            if let desc = repo.description, !desc.isEmpty {
                Text(desc)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Text("更新于 \(Fmt.day(repo.updatedAt))")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
    }
}
