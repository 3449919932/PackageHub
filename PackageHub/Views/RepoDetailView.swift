import SwiftUI
import UIKit

struct RepoDetailView: View {
    let repo: Repo
    @EnvironmentObject var auth: AuthManager
    @EnvironmentObject var settings: AppSettings

    @State private var releases: [Release] = []
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var showOldReleases = false
    @State private var showOtherAssets = false
    @State private var assetToDelete: ReleaseAsset?
    @State private var shareItem: ShareSheetItem?

    private var visibleReleases: [Release] {
        if showOldReleases || releases.count <= 3 { return releases }
        return Array(releases.prefix(3))
    }

    var body: some View {
        List {
            Section {
                if let desc = repo.description, !desc.isEmpty {
                    Text(desc).font(.subheadline)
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

            if let err = errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }

            if loading && releases.isEmpty {
                Section {
                    HStack { Spacer(); ProgressView(); Spacer() }
                }
            } else if releases.isEmpty {
                Section {
                    Text("没有 Release").foregroundColor(.secondary)
                }
            }

            ForEach(visibleReleases) { release in
                Section(header: releaseHeader(release)) {
                    let assets = release.assets.filter { showOtherAssets || $0.packageType != .other }
                    if assets.isEmpty {
                        Text("没有 deb / ipa 资产")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    ForEach(assets) { asset in
                        AssetRowView(
                            asset: asset,
                            repo: repo,
                            release: release,
                            onShare: { url in shareItem = ShareSheetItem(url: url) },
                            onDeleteAsset: { asset in assetToDelete = asset }
                        )
                    }
                }
            }

            if releases.count > 3 {
                Section {
                    Button(showOldReleases ? "收起旧版本" : "显示更早的 \(releases.count - 3) 个版本") {
                        showOldReleases.toggle()
                    }
                }
            }

            Section {
                Toggle("显示其他类型资产（非 deb/ipa）", isOn: $showOtherAssets)
                    .font(.footnote)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(repo.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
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
                if let a = assetToDelete {
                    Task { await deleteAsset(a) }
                }
                assetToDelete = nil
            }
            Button("取消", role: .cancel) { assetToDelete = nil }
        } message: {
            Text(assetToDelete?.name ?? "")
        }
    }

    private func releaseHeader(_ release: Release) -> some View {
        let date = release.publishedAt ?? release.createdAt
        return HStack(spacing: 6) {
            Text(release.tagName).font(.headline)
            if release.prerelease { Badge(text: "预发布", color: .orange) }
            if release.draft { Badge(text: "草稿", color: .gray) }
            Spacer()
            Text(Fmt.day(date)).font(.caption).foregroundColor(.secondary)
        }
        .textCase(nil)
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

    private func deleteAsset(_ asset: ReleaseAsset) async {
        guard let token = auth.token else { return }
        do {
            try await GitHubAPI(token: token).deleteAsset(owner: repo.ownerName, repo: repo.name, assetId: asset.id)
            LogStore.shared.info("已删除 GitHub 资产: \(asset.name)")
            await loadReleases(force: true)
        } catch APIError.unauthorized {
            auth.handleUnauthorized()
        } catch {
            errorMessage = "删除失败: \(error.localizedDescription)"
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
                    Text(asset.name)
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
                            if let url = localURL { onShare(url) }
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

            if let st = state, st.phase == .downloading {
                VStack(alignment: .leading, spacing: 2) {
                    ProgressView(value: st.progress)
                    Text("下载中 \(Int(st.progress * 100))% · \(Fmt.bytes(st.receivedBytes)) / \(st.totalBytes > 0 ? Fmt.bytes(st.totalBytes) : "?")")
                        .font(.caption2)
                        .foregroundColor(.secondary)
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
                            if let url = localURL { onShare(url) }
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
        // 公开仓：TrollStore 可以直接从 browser_download_url 下载安装
        if !repo.isPrivate,
           let urlStr = asset.browserDownloadUrl,
           let remote = URL(string: urlStr),
           let tsURL = SchemeHandler.trollStoreInstallURL(for: remote) {
            SchemeHandler.open(tsURL)
            return
        }
        // 私有仓 / 无直链：把沙盒里的本地文件共享给 TrollStore
        if let localURL = localURL {
            onShare(localURL)
        }
    }

    private func startDownload() {
        guard let token = auth.token else { return }
        _ = dm.startReleaseAsset(asset: asset, repo: repo, release: release, token: token)
    }
}