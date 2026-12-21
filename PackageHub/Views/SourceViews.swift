import SwiftUI
import UIKit
import UniformTypeIdentifiers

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

/// 包显示名称（别名）本地存储：key = sourceID|真实包名，只存本机，不改源仓库。
final class PackageAliasStore: ObservableObject {
    static let shared = PackageAliasStore()

    @Published private(set) var aliases: [String: String] = [:]
    private let fileName = "package_aliases.json"

    private init() {
        if let dict = CacheStore.shared.load([String: String].self, from: fileName) {
            aliases = dict
        }
    }

    private func key(_ source: RepoSource, _ packageName: String) -> String {
        "\(source.id.uuidString)|\(packageName)"
    }

    func alias(for source: RepoSource, packageName: String) -> String? {
        aliases[key(source, packageName)]
    }

    func setAlias(_ alias: String?, for source: RepoSource, packageName: String) {
        let k = key(source, packageName)
        let clean = (alias ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            aliases[k] = nil
        } else {
            aliases[k] = clean
        }
        CacheStore.shared.save(aliases, to: fileName)
    }
}

struct SourceListView: View {
    @ObservedObject var store = SourcesStore.shared
    @State private var showAdd = false
    @State private var deleteTarget: RepoSource?
    @State private var copiedLabel: String?

    var body: some View {
        NavigationView {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()

                ScrollView {
                    LazyVStack(spacing: 16) {
                        if let label = copiedLabel {
                            noticeCard("已复制「\(label)」的源地址到剪贴板", icon: "checkmark.circle.fill", color: .green)
                        }

                        heroCard

                        if store.sources.isEmpty {
                            emptySourcesCard
                        } else {
                            sectionHeader("已添加的源", subtitle: "共 \(store.sources.count) 个源 · 点卡片查看软件包")

                            ForEach(store.sources) { source in
                                sourceCard(source)
                            }
                        }

                        Text("源地址需要包含 Packages 或 Packages.gz，且包的 Filename 能通过「源地址/Filename」直接访问")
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
            }
            .navigationTitle("软件源")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAdd = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showAdd) {
                AddSourceSheet()
            }
            .confirmationDialog(
                "移除这个软件源？",
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("移除", role: .destructive) {
                    if let target = deleteTarget {
                        deleteTarget = nil
                        removeSource(target)
                    }
                }
                Button("取消", role: .cancel) { deleteTarget = nil }
            } message: {
                if let target = deleteTarget {
                    Text("将从本机移除「\(target.label)」，不会影响 GitHub 上的源仓库。")
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    // MARK: - 软件源首页 UI

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 46, height: 46)
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("我的软件源")
                        .font(.title3.weight(.bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text("管理越狱源 · 浏览与同步软件包")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.78))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("越狱源")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.18)))
            }

            HStack(spacing: 10) {
                sourceStat(icon: "tray.full.fill", value: "\(store.sources.count)", label: "已添加源")
                sourceStat(icon: "doc.text.fill", value: "Packages", label: "支持索引")
            }

            Button {
                showAdd = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "plus.circle.fill")
                    Text("添加软件源")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.2))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
            }
            .buttonStyle(NetdiskPressStyle())
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.04, green: 0.55, blue: 0.62),
                            Color(red: 0.08, green: 0.48, blue: 0.90),
                            Color(red: 0.25, green: 0.35, blue: 0.92)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .shadow(color: Color.teal.opacity(0.22), radius: 16, x: 0, y: 8)
    }

    private func sourceStat(icon: String, value: String, label: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.92))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.white.opacity(0.14)))
            VStack(alignment: .leading, spacing: 1) {
                Text(value)
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(label)
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.72))
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.12))
        )
    }

    private var emptySourcesCard: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.teal.opacity(0.16), Color.blue.opacity(0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 88, height: 88)
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundColor(.teal)
            }
            VStack(spacing: 6) {
                Text("还没有配置越狱源")
                    .font(.title3.weight(.bold))
                Text("普通 App 在沙盒里读不到 Sileo 的本地源列表，需要手动添加源地址。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 7) {
                ForEach(["Packages", "Packages.gz", "HTTPS"], id: \.self) { tag in
                    Text(tag)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color(.tertiarySystemFill)))
                }
            }
            Button {
                showAdd = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "plus.circle.fill")
                    Text("添加第一个软件源")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.teal, Color.blue],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                )
            }
            .buttonStyle(NetdiskPressStyle())
        }
        .frame(maxWidth: .infinity)
        .padding(22)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.teal.opacity(0.1), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.04), radius: 10, x: 0, y: 4)
    }

    private func sourceCard(_ source: RepoSource) -> some View {
        HStack(spacing: 0) {
            NavigationLink(destination: SourceDetailView(source: source)) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color.teal.opacity(0.95), Color.blue.opacity(0.72)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 44, height: 44)
                            .shadow(color: Color.teal.opacity(0.22), radius: 6, x: 0, y: 3)
                        Image(systemName: "tray.full.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(source.label)
                            .font(.headline)
                            .lineLimit(1)
                        Text(source.baseUrl)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 4) {
                            Image(systemName: "shippingbox.fill")
                                .font(.system(size: 9))
                            Text("查看软件包")
                            if let host = URL(string: source.baseUrl)?.host, !host.isEmpty {
                                Text("·")
                                Text(host).lineLimit(1)
                            }
                        }
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.secondary.opacity(0.45))
                }
                .padding(.vertical, 13)
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(NetdiskPressStyle())

            Menu {
                Button {
                    copySourceURL(source)
                } label: {
                    Label("复制源地址", systemImage: "doc.on.doc")
                }
                Divider()
                Button(role: .destructive) {
                    deleteTarget = source
                } label: {
                    Label("移除软件源", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.secondary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color(.tertiarySystemFill)))
            }
            .padding(.trailing, 12)
        }
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.teal.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.04), radius: 8, x: 0, y: 3)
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

    private func copySourceURL(_ source: RepoSource) {
        UIPasteboard.general.string = source.baseUrl
        copiedLabel = source.label
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if copiedLabel == source.label {
                copiedLabel = nil
            }
        }
    }

    private func removeSource(_ source: RepoSource) {
        if let idx = store.sources.firstIndex(where: { $0.id == source.id }) {
            store.remove(at: IndexSet(integer: idx))
        }
    }
}

struct AddSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var urlText = ""
    @State private var error: String?

    var body: some View {
        NavigationView {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        VStack(spacing: 10) {
                            ZStack {
                                Circle()
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.teal.opacity(0.18), Color.blue.opacity(0.1)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 72, height: 72)
                                Image(systemName: "tray.full.fill")
                                    .font(.system(size: 28, weight: .semibold))
                                    .foregroundColor(.teal)
                            }
                            Text("添加软件源")
                                .font(.title3.weight(.bold))
                            Text("填写标签和包含 Packages 的源地址")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                        .padding(.top, 8)

                        VStack(alignment: .leading, spacing: 14) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("标签")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.secondary)
                                TextField("例如：大飞鱼源", text: $label)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled(true)
                                    .padding(13)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(Color(.tertiarySystemFill))
                                    )
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                Text("源地址")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.secondary)
                                TextField("https://you.github.io/repo", text: $urlText)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled(true)
                                    .keyboardType(.URL)
                                    .padding(13)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(Color(.tertiarySystemFill))
                                    )
                            }
                        }
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )
                        .shadow(color: Color.black.opacity(0.04), radius: 8, x: 0, y: 3)

                        if let err = error {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.red)
                                Text(err)
                                    .font(.caption)
                                    .foregroundColor(.primary)
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Color.red.opacity(0.1))
                            )
                        }

                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "info.circle.fill")
                                .foregroundColor(.blue)
                            Text("源需包含 Packages 或 Packages.gz，且包的 Filename 能通过「源地址 + / + Filename」直接访问。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )

                        Button {
                            save()
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "checkmark.circle.fill")
                                Text("保存软件源")
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.teal, Color.blue],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                            )
                        }
                        .buttonStyle(NetdiskPressStyle())
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("添加软件源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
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

// MARK: - Source detail

enum SourceRepoResolver {
    /// 把 GitHub Pages / GitHub 仓库地址解析成 owner/repo。
    static func parse(_ baseUrl: String) -> (owner: String, repo: String)? {
        guard let url = URL(string: baseUrl), let host = url.host?.lowercased() else { return nil }
        if host.hasSuffix(".github.io") {
            let owner = String(host.dropLast(".github.io".count))
            guard !owner.isEmpty, !owner.contains(".") else { return nil }
            let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            let repo = parts.first ?? "\(owner).github.io"
            return (owner, repo)
        }
        if host == "github.com" {
            let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            if parts.count >= 2 {
                return (parts[0], parts[1].replacingOccurrences(of: ".git", with: ""))
            }
        }
        return nil
    }
}

private struct PendingSourceUpload: Identifiable {
    let id = UUID()
    let name: String
    let data: Data
    let existingSHA: String?
}

struct SourceDetailView: View {
    let source: RepoSource
    @EnvironmentObject var auth: AuthManager
    @ObservedObject var dm = DownloadManager.shared
    @ObservedObject var aliasStore = PackageAliasStore.shared

    @State private var packages: [SourcePackage] = []
    @State private var fetchedAt: Date?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var shareItem: ShareSheetItem?
    @State private var query = ""

    @State private var showImporter = false
    @State private var uploading = false
    @State private var uploadStatus: String?
    @State private var uploadError: String?
    @State private var pendingUpload: PendingSourceUpload?
    @State private var showOverwriteConfirm = false
    @State private var deleteTarget: SourcePackage?
    @State private var deleting = false
    @State private var manageMessage: String?
    @State private var manageError: String?

    private var repoRef: (owner: String, repo: String)? { SourceRepoResolver.parse(source.baseUrl) }

    private var canManage: Bool {
        guard let r = repoRef, let login = auth.user?.login, auth.token != nil else { return false }
        return login.lowercased() == r.owner.lowercased()
    }

    private var filteredPackages: [SourcePackage] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return packages }
        return packages.filter {
            $0.name.lowercased().contains(q)
                || (aliasStore.alias(for: source, packageName: $0.name) ?? "").lowercased().contains(q)
                || $0.version.lowercased().contains(q)
                || ($0.description ?? "").lowercased().contains(q)
                || $0.filename.lowercased().contains(q)
                || $0.architecture.lowercased().contains(q)
        }
    }

    private var groupedPackages: [(name: String, items: [SourcePackage])] {
        let dict = Dictionary(grouping: filteredPackages, by: { $0.name })
        return dict.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { (name: $0, items: dict[$0] ?? []) }
    }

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

            if canManage, let ref = repoRef {
                Section(
                    header: Text("源管理"),
                    footer: Text("直接提交到 GitHub 仓库 \(ref.owner)/\(ref.repo) 的 debs/ 目录，提交后由 Actions 自动重建索引（约 1 分钟）。支持 .deb，最大 50 MB。")
                ) {
                    Button {
                        uploadError = nil
                        uploadStatus = nil
                        manageMessage = nil
                        manageError = nil
                        showImporter = true
                    } label: {
                        Label(uploading ? "正在上传…" : "上传 deb 到源", systemImage: "square.and.arrow.up")
                    }
                    .disabled(uploading || deleting)

                    if uploading || deleting {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(uploading ? "正在上传并提交到仓库…" : "正在删除并提交…")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    if let msg = uploadStatus {
                        Label(msg, systemImage: "checkmark.circle").font(.caption).foregroundColor(.green)
                    }
                    if let msg = manageMessage {
                        Label(msg, systemImage: "checkmark.circle").font(.caption).foregroundColor(.green)
                    }
                    if let err = uploadError {
                        Label(err, systemImage: "exclamationmark.triangle").font(.caption).foregroundColor(.red)
                    }
                    if let err = manageError {
                        Label(err, systemImage: "exclamationmark.triangle").font(.caption).foregroundColor(.red)
                    }
                }
            } else if let ref = repoRef {
                Section {
                    Text("这个源对应 GitHub 仓库 \(ref.owner)/\(ref.repo)，用该仓库 owner 账号登录后即可在这里上传 / 删除包。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            if packages.isEmpty {
                Section(header: Text("包列表")) {
                    Text(loading ? "正在读取索引…" : "暂无包数据，点击「同步索引」")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            } else if filteredPackages.isEmpty {
                Section(header: Text("包列表（0 / \(packages.count)）")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("没有匹配「\(query)」的包").font(.subheadline)
                        Text("试试搜索包名（com.xxx）、版本、架构或描述").font(.caption).foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Section(header: Text("包列表（\(groupedPackages.count) 个包名 · \(filteredPackages.count) 个文件）")) {
                    ForEach(groupedPackages, id: \.name) { group in
                        NavigationLink(destination: PackageGroupDetailView(
                            source: source,
                            packageName: group.name,
                            packages: $packages,
                            canManage: canManage,
                            deleting: deleting,
                            manageMessage: manageMessage ?? uploadStatus,
                            manageError: manageError ?? uploadError,
                            onDelete: { pkg in deletePackage(pkg) },
                            onShare: { url in shareItem = ShareSheetItem(url: url) }
                        )) {
                            PackageGroupRow(source: source, name: group.name, items: group.items)
                        }
                    }
                }
            }

            Section {
                Text(canManage
                     ? "提示：左滑某个包可以把它从源里删除；上传/删除后会等 GitHub Actions 自动重建 Packages，约 1 分钟内生效。"
                     : "上传新 deb / 删除旧包需要用仓库 owner 账号登录；或者在仓库的 GitHub Actions 里重建索引。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(source.label)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索包名 / 别名 / 版本 / 描述")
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
        .sheet(isPresented: $showImporter) {
            AnyFilePicker(allowedTypes: [.data]) { urls in
                showImporter = false
                handlePicked(urls)
            }
        }
        .confirmationDialog("同名文件已存在", isPresented: $showOverwriteConfirm, titleVisibility: .visible) {
            Button("覆盖上传", role: .destructive) {
                if let item = pendingUpload { performUpload(item) }
            }
            Button("取消", role: .cancel) { pendingUpload = nil }
        } message: {
            Text(pendingUpload.map { "源里已有 \($0.name)，要覆盖吗？" } ?? "")
        }
        .confirmationDialog(
            "从源中删除这个包？",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let pkg = deleteTarget {
                    deleteTarget = nil
                    deletePackage(pkg)
                }
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            if let pkg = deleteTarget {
                Text("会删除仓库里的 \(pkg.filename)，并触发 Actions 重建索引。会立即影响软件源，不能撤销。")
            }
        }
    }

    // MARK: - Sync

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

    // MARK: - Upload

    private func handlePicked(_ urls: [URL]) {
        uploadError = nil
        uploadStatus = nil
        manageMessage = nil
        manageError = nil

        guard let url = urls.first else { return }
        let name = url.lastPathComponent
        guard name.lowercased().hasSuffix(".deb") else {
            uploadError = "只能上传 .deb 文件（选中的是 \(name)）"
            return
        }
        guard let ref = repoRef, let token = auth.token else {
            uploadError = "请先用仓库 owner 账号登录"
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 50 * 1024 * 1024 else {
                uploadError = "文件有 \(Fmt.bytes(Int64(data.count)))，超过 50 MB 不支持在 App 内上传"
                return
            }
            Task {
                do {
                    let info = try await GitHubAPI(token: token).fileInfo(owner: ref.owner, repo: ref.repo, path: "debs/\(name)")
                    await MainActor.run {
                        let item = PendingSourceUpload(name: name, data: data, existingSHA: info?.sha)
                        pendingUpload = item
                        if info != nil {
                            showOverwriteConfirm = true
                        } else {
                            performUpload(item)
                        }
                    }
                } catch {
                    await MainActor.run { uploadError = "检查同名文件失败: \(error.localizedDescription)" }
                }
            }
        } catch {
            uploadError = "读取文件失败: \(error.localizedDescription)"
        }
    }

    private func performUpload(_ item: PendingSourceUpload) {
        guard let ref = repoRef, let token = auth.token else { return }
        uploading = true
        uploadError = nil
        uploadStatus = nil
        manageMessage = nil
        manageError = nil
        Task {
            do {
                try await GitHubAPI(token: token).putFile(
                    owner: ref.owner,
                    repo: ref.repo,
                    path: "debs/\(item.name)",
                    data: item.data,
                    message: "feat(src): upload \(item.name)",
                    sha: item.existingSHA
                )
                LogStore.shared.info("源上传成功: \(item.name)（\(item.data.count) bytes）→ \(ref.owner)/\(ref.repo)")
                await MainActor.run {
                    uploading = false
                    pendingUpload = nil
                    uploadStatus = "已上传 \(item.name)，Actions 正在重建索引，稍后自动刷新…"
                }
                scheduleRebuildCheck(expectFileName: item.name, expectGoneName: nil)
            } catch {
                LogStore.shared.error("源上传失败: \(error.localizedDescription)")
                await MainActor.run {
                    uploading = false
                    uploadError = "上传失败: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Delete

    private func deletePackage(_ pkg: SourcePackage) {
        guard let ref = repoRef, let token = auth.token else { return }
        let path = pkg.filename
        guard !path.isEmpty else {
            manageError = "这个包没有 Filename 字段，无法定位仓库文件"
            return
        }
        deleting = true
        manageError = nil
        manageMessage = nil
        uploadError = nil
        uploadStatus = nil
        Task {
            do {
                let api = GitHubAPI(token: token)
                guard let info = try await api.fileInfo(owner: ref.owner, repo: ref.repo, path: path) else {
                    await MainActor.run {
                        deleting = false
                        manageError = "仓库里找不到 \(path)，可能已经被删过"
                    }
                    return
                }
                try await api.deleteFile(
                    owner: ref.owner,
                    repo: ref.repo,
                    path: path,
                    message: "chore(src): delete \(path)",
                    sha: info.sha
                )
                LogStore.shared.info("源删除成功: \(path)")
                await MainActor.run {
                    deleting = false
                    withAnimation { packages.removeAll { $0.id == pkg.id } }
                    manageMessage = "已删除 \(path)，Actions 正在重建索引…"
                }
                scheduleRebuildCheck(expectFileName: nil, expectGoneName: (path as NSString).lastPathComponent)
            } catch {
                LogStore.shared.error("源删除失败: \(error.localizedDescription)")
                await MainActor.run {
                    deleting = false
                    manageError = "删除失败: \(error.localizedDescription)"
                }
            }
        }
    }

    /// 上传/删除后后台轮询 Packages，等 Actions 重建完成自动刷新。
    private func scheduleRebuildCheck(expectFileName: String?, expectGoneName: String?) {
        Task {
            for _ in 0..<12 {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                await sync(force: true)
                var done = false
                if let want = expectFileName {
                    done = packages.contains { ($0.filename as NSString).lastPathComponent == want }
                } else if let gone = expectGoneName {
                    done = !packages.contains { ($0.filename as NSString).lastPathComponent == gone }
                }
                if done {
                    await MainActor.run {
                        uploadStatus = nil
                        manageMessage = "索引已更新（共 \(packages.count) 个包）"
                    }
                    break
                }
            }
        }
    }
}

struct SourcePackageRow: View {
    let pkg: SourcePackage
    let source: RepoSource
    var onShare: (URL) -> Void

    @ObservedObject var dm = DownloadManager.shared

    private var key: String { "source-\(source.id.uuidString)-\(pkg.filename)" }

    private var variantTags: [(String, Color)] {
        let desc = (pkg.description ?? "").lowercased()
        let file = pkg.filename.lowercased()
        let arch = pkg.architecture.lowercased()
        var tags: [(String, Color)] = []

        let mentionsRootHide = desc.contains("roothide") || desc.contains("root hide") || file.contains("roothide")
        let mentionsRootless = desc.contains("rootless") || desc.contains("无根") || file.contains("rootless")
        let mentionsRootful = desc.contains("rootful") || desc.contains("rooted") || desc.contains("影根") || file.contains("rootful")

        if mentionsRootHide && mentionsRootless {
            // 简介同时写「支持 rootless / roothide」时是兼容说明，实际变体按文件名或架构区分：
            // iphoneos-arm64e 对应 RootHide，iphoneos-arm64 对应 Rootless
            let isRootHideVariant = file.contains("roothide") || arch.contains("arm64e")
            tags.append(isRootHideVariant ? ("RootHide", .orange) : ("Rootless", .blue))
        } else if mentionsRootHide {
            tags.append(("RootHide", .orange))
        } else if mentionsRootless {
            tags.append(("Rootless", .blue))
        } else if mentionsRootful {
            tags.append(("Rootful", .purple))
        }

        if arch.contains("arm64e") {
            tags.append(("arm64e", .teal))
        } else if arch == "iphoneos-arm64" || arch == "iphoneos-arm" {
            tags.append((arch == "iphoneos-arm" ? "arm" : "arm64", .gray))
        } else if !arch.isEmpty {
            tags.append((pkg.architecture, .gray))
        }
        return tags
    }

    var body: some View {
        let state = dm.states[key]
        let local = dm.localURL(for: key)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(pkg.version).font(.subheadline.weight(.semibold))
                ForEach(Array(variantTags.enumerated()), id: \.offset) { _, tag in
                    Badge(text: tag.0, color: tag.1)
                }
                Spacer()
            }
            if let d = pkg.description, !d.isEmpty {
                Text(d)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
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


// MARK: - 包分组列表行 / 包详情页

struct PackageGroupRow: View {
    let source: RepoSource
    let name: String
    let items: [SourcePackage]
    @ObservedObject var aliasStore = PackageAliasStore.shared

    private var alias: String? { aliasStore.alias(for: source, packageName: name) }
    private var displayName: String { alias ?? name }

    private var summary: String {
        if let d = items.compactMap({ $0.description }).first(where: { !$0.isEmpty }) {
            return d
        }
        return "暂无简介"
    }

    private var tint: Color {
        let colors: [Color] = [.blue, .purple, .teal, .orange, .pink, .indigo]
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return colors[sum % colors.count]
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(0.15))
                    .frame(width: 40, height: 40)
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(tint)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(displayName)
                        .font(.headline)
                        .lineLimit(1)
                    if alias != nil {
                        Image(systemName: "pencil.circle.fill")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 4)
                    Text("\(items.count) 个包")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(tint.opacity(0.15))
                        .foregroundColor(tint)
                        .clipShape(Capsule())
                }
                if alias != nil {
                    Text(name)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Text(summary)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
}

struct PackageGroupDetailView: View {
    let source: RepoSource
    let packageName: String
    @Binding var packages: [SourcePackage]
    let canManage: Bool
    let deleting: Bool
    let manageMessage: String?
    let manageError: String?
    var onDelete: (SourcePackage) -> Void
    var onShare: (URL) -> Void

    @ObservedObject var aliasStore = PackageAliasStore.shared
    @State private var showRename = false
    @State private var renameText = ""
    @State private var deleteTarget: SourcePackage?
    @State private var copied = false

    private var items: [SourcePackage] {
        packages.filter { $0.name == packageName }
            .sorted { $0.version.localizedStandardCompare($1.version) == .orderedDescending }
    }

    private var alias: String? { aliasStore.alias(for: source, packageName: packageName) }
    private var displayName: String { alias ?? packageName }

    private var summary: String? {
        items.compactMap { $0.description }.first(where: { !$0.isEmpty })
    }

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.accentColor.opacity(0.15))
                            .frame(width: 48, height: 48)
                        Image(systemName: "shippingbox.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(.accentColor)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayName)
                            .font(.title3.bold())
                        Button {
                            UIPasteboard.general.string = packageName
                            copied = true
                        } label: {
                            HStack(spacing: 4) {
                                Text(packageName)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc")
                                    .font(.caption2)
                                    .foregroundColor(copied ? .green : .secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Button {
                        renameText = alias ?? ""
                        showRename = true
                    } label: {
                        Label("改名", systemImage: "pencil")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
                if let d = summary {
                    Text(d)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                HStack(spacing: 8) {
                    Label("共 \(items.count) 个包", systemImage: "shippingbox")
                    if let section = items.compactMap({ $0.section }).first(where: { !$0.isEmpty }) {
                        Text("·")
                        Text(section)
                    }
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }

            if let msg = manageMessage, !msg.isEmpty {
                Section {
                    Label(msg, systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }
            if let err = manageError, !err.isEmpty {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }

            Section(header: Text("版本（\(items.count) 个包）")) {
                if deleting {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在删除并提交…")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                if items.isEmpty {
                    Text("这个包已经没有版本了（可能刚被删除）")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                ForEach(items) { pkg in
                    SourcePackageRow(pkg: pkg, source: source, onShare: onShare)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if canManage && !deleting {
                                Button(role: .destructive) {
                                    deleteTarget = pkg
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                        .contextMenu {
                            if canManage && !deleting {
                                Button(role: .destructive) {
                                    deleteTarget = pkg
                                } label: {
                                    Label("从源中删除", systemImage: "trash")
                                }
                            }
                            Button {
                                UIPasteboard.general.string = pkg.name
                            } label: {
                                Label("复制包名", systemImage: "doc.on.doc")
                            }
                        }
                }
            }

            Section {
                Text("点右上角「改名」可以给这个包起一个好记的显示名称，只保存在本机，不会改动源里的真实包名。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(displayName)
        .navigationBarTitleDisplayMode(.inline)
        .alert("修改显示名称", isPresented: $showRename) {
            TextField("显示名称，如 AirBridge 全家桶", text: $renameText)
            Button("保存") {
                aliasStore.setAlias(renameText, for: source, packageName: packageName)
                LogStore.shared.info("修改包显示名称: \(packageName) → \(renameText)")
            }
            Button("恢复默认", role: .destructive) {
                aliasStore.setAlias(nil, for: source, packageName: packageName)
                LogStore.shared.info("恢复包默认名称: \(packageName)")
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只改 App 里显示的名字；留空保存或点「恢复默认」会还原成真实包名。")
        }
        .confirmationDialog(
            "从源中删除这个包？",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let pkg = deleteTarget {
                    deleteTarget = nil
                    onDelete(pkg)
                }
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            if let pkg = deleteTarget {
                Text("会删除仓库里的 \(pkg.filename)，并触发 Actions 重建索引。会立即影响软件源，不能撤销。")
            }
        }
    }
}
