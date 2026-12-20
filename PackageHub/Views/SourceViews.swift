import SwiftUI

final class SourcesStore: ObservableObject {
    static let shared = SourcesStore()

    @Published var sources: [RepoSource] = []
    private let fileName = "sources.json"

    private init() {
        if let list = CacheStore.shared.load([RepoSource].self, from: fileName) {
            sources = list
        }
    }

    func add(label: String, baseUrl: String) {
        let url = SourceService.normalizedBase(baseUrl)
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = URL(string: url)?.host ?? url
        let source = RepoSource(label: cleanLabel.isEmpty ? fallback : cleanLabel, baseUrl: url)
        sources.append(source)
        persist()
        LogStore.shared.info("添加软件源: \(source.label) → \(source.baseUrl)")
    }

    func remove(at offsets: IndexSet) {
        for i in offsets {
            let s = sources[i]
            CacheStore.shared.remove("source_\(s.id.uuidString).json")
        }
        sources.remove(atOffsets: offsets)
        persist()
    }

    private func persist() {
        CacheStore.shared.save(sources, to: fileName)
    }
}

struct SourceListView: View {
    @ObservedObject var store = SourcesStore.shared
    @State private var showAdd = false

    var body: some View {
        NavigationView {
            List {
                if store.sources.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("还没有配置越狱源").font(.headline)
                            Text("普通 App 在沙盒里读不到 Sileo 的本地源列表，这里需要手动添加源地址（例如 https://you.github.io/repo）。")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }

                ForEach(store.sources) { source in
                    NavigationLink(destination: SourceDetailView(source: source)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(source.label).font(.headline)
                            Text(source.baseUrl)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .onDelete { store.remove(at: $0) }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("软件源")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAdd = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showAdd) {
                AddSourceSheet()
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}

struct AddSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var urlText = ""
    @State private var error: String?

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("源信息")) {
                    TextField("标签（如 My Repo）", text: $label)
                    TextField("源地址（https://...）", text: $urlText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                }
                if let err = error {
                    Section {
                        Text(err).foregroundColor(.red).font(.footnote)
                    }
                }
                Section {
                    Text("源需包含 Packages 或 Packages.gz，且包的 Filename 能通过「源地址 + / + Filename」直接访问。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("添加软件源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
        }
    }

    private func save() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil else {
            error = "请输入合法的 http/https 地址"
            return
        }
        SourcesStore.shared.add(label: label, baseUrl: trimmed)
        dismiss()
    }
}

struct SourceDetailView: View {
    let source: RepoSource
    @ObservedObject var dm = DownloadManager.shared

    @State private var packages: [SourcePackage] = []
    @State private var fetchedAt: Date?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var shareItem: ShareSheetItem?

    var body: some View {
        List {
            Section {
                HStack {
                    Text("标签")
                    Spacer()
                    Text(source.label).foregroundColor(.secondary)
                }
                HStack {
                    Text("地址")
                    Spacer()
                    Text(source.baseUrl)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                HStack {
                    Text("状态")
                    Spacer()
                    if loading {
                        ProgressView()
                    } else if errorMessage != nil {
                        Label("解析失败", systemImage: "xmark.octagon.fill")
                            .font(.caption)
                            .foregroundColor(.red)
                    } else if fetchedAt != nil {
                        Label("已读取 \(packages.count) 个包", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundColor(.green)
                    } else {
                        Text("未同步").font(.caption).foregroundColor(.secondary)
                    }
                }
            }

            Section {
                Button {
                    Task { await sync(force: true) }
                } label: {
                    Label("同步索引（Packages）", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(loading)
                if let t = fetchedAt {
                    Text("上次同步：\(Fmt.dateTime(t))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            if let err = errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }

            Section(header: Text("包列表（\(packages.count)）")) {
                if packages.isEmpty && !loading {
                    Text("暂无包数据，点击「同步索引」")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                ForEach(packages) { pkg in
                    SourcePackageRow(pkg: pkg, source: source, onShare: { url in
                        shareItem = ShareSheetItem(url: url)
                    })
                }
            }

            Section {
                Text("上传新 deb / 清理旧包建议放到仓库的 GitHub Actions 里完成（dpkg-deb -f 读取元数据 + dpkg-scanpackages 重建 Packages 并推 Pages）。当前版本 App 内只做只读解析与下载。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(source.label)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await sync(force: true) }
                } label: {
                    if loading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(loading)
            }
        }
        .refreshable { await sync(force: true) }
        .task { await sync(force: false) }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
    }

    private func sync(force: Bool) async {
        let cacheName = "source_\(source.id.uuidString).json"

        if !force, let cached = CacheStore.shared.load(CachedSourcePackages.self, from: cacheName) {
            packages = cached.packages
            fetchedAt = cached.fetchedAt
            errorMessage = nil
            if Date().timeIntervalSince(cached.fetchedAt) < 3600 { return }
        }

        guard !loading else { return }
        loading = true
        defer { loading = false }

        do {
            let list = try await SourceService.fetchPackages(baseUrl: source.baseUrl)
            packages = list
            fetchedAt = Date()
            errorMessage = nil
            CacheStore.shared.save(CachedSourcePackages(packages: list, fetchedAt: Date()), to: cacheName)
            LogStore.shared.info("软件源索引同步成功: \(source.label)，共 \(list.count) 个包")
        } catch {
            errorMessage = error.localizedDescription
            LogStore.shared.error("软件源索引同步失败: \(error.localizedDescription)")
        }
    }
}

struct SourcePackageRow: View {
    let pkg: SourcePackage
    let source: RepoSource
    var onShare: (URL) -> Void

    @ObservedObject var dm = DownloadManager.shared

    private var key: String { "source-\(source.id.uuidString)-\(pkg.filename)" }

    var body: some View {
        let state = dm.states[key]
        let local = dm.localURL(for: key)

        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(pkg.name).font(.subheadline.bold())
                Text("\(pkg.version) · \(pkg.architecture)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                if let d = pkg.description, !d.isEmpty {
                    Text(d)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            }

            if let st = state, st.phase == .downloading {
                ProgressView(value: st.progress)
                Text("下载中 \(Int(st.progress * 100))%")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            } else if let st = state, case .failed(let msg) = st.phase {
                Label("失败: \(msg)", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundColor(.red)
                Button("重试") { _ = dm.startSourcePackage(pkg, source: source) }
                    .font(.caption)
            } else if let url = local {
                HStack(spacing: 8) {
                    Button {
                        onShare(url)
                    } label: {
                        Label("分享到 Sileo", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                    Button("校验") {
                        dm.verify(key: key, expected: pkg.sha256?.lowercased())
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                }
                .font(.caption)
            } else {
                Button {
                    _ = dm.startSourcePackage(pkg, source: source)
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
}
