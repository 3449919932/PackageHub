import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PhotosUI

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

    func updateLabel(id: UUID, label: String) {
        let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[idx].label = clean
        persist()
    }

    func setIconData(id: UUID, data: Data?) {
        guard let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[idx].iconData = data
        persist()
    }

    func setIconData(baseUrl: String, data: Data?) {
        let normalized = SourceService.normalizedBase(baseUrl)
        guard let idx = sources.firstIndex(where: { SourceService.normalizedBase($0.baseUrl) == normalized }) else { return }
        sources[idx].iconData = data
        persist()
    }

    func setIconDataIfNeeded(id: UUID, data: Data) {
        guard data.count <= 512 * 1024, let idx = sources.firstIndex(where: { $0.id == id }), sources[idx].iconData == nil else { return }
        sources[idx].iconData = data
        persist()
    }

    func replaceAll(_ list: [RepoSource]) {
        sources = list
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

    func replaceAll(_ dict: [String: String]) {
        aliases = dict
        CacheStore.shared.save(aliases, to: fileName)
    }
}

struct SourceListView: View {
    @ObservedObject var store = SourcesStore.shared
    @State private var showAdd = false
    @State private var showBuilder = false
    @State private var deleteTarget: RepoSource?
    @State private var copiedLabel: String?

    var body: some View {
        NavigationView {
            ZStack {
                GlassBackdrop()

                ScrollView {
                    LazyVStack(spacing: 16) {
                        if let label = copiedLabel {
                            noticeCard("已复制「\(label)」的源地址到剪贴板", icon: "checkmark.circle.fill", color: .green)
                        }

                        heroCard

                        builderCard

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

    private var builderCard: some View {
        Button {
            showBuilder = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 52, height: 52)
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("一键创建我的越狱源")
                        .font(.headline)
                        .foregroundColor(.white)
                    Text("自定义名字、图标、背景 · 自动生成 GitHub Pages 源")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.82))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(GlassTheme.greenGlass)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.46), Color.white.opacity(0.10)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(NetdiskPressStyle())
        .sheet(isPresented: $showBuilder) {
            SourceBuilderSheet()
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(GlassTheme.heroIconFill)
                        .frame(width: 46, height: 46)
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(GlassTheme.heroText)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("我的软件源")
                        .font(.title3.weight(.bold))
                        .foregroundColor(GlassTheme.heroText)
                        .lineLimit(1)
                    Text("管理越狱源 · 浏览与同步软件包")
                        .font(.caption)
                        .foregroundColor(GlassTheme.heroSubtext)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("越狱源")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(GlassTheme.heroText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(GlassTheme.heroIconFill))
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
                .foregroundColor(GlassTheme.heroText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(GlassTheme.heroButtonFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(GlassTheme.heroButtonStroke, lineWidth: 1)
                )
            }
            .buttonStyle(NetdiskPressStyle())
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

    private func sourceStat(icon: String, value: String, label: String) -> some View {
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
                .fill(GlassTheme.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.teal.opacity(0.1), lineWidth: 1)
        )
    }

    private func sourceCard(_ source: RepoSource) -> some View {
        HStack(spacing: 0) {
            NavigationLink(destination: SourceDetailView(source: source)) {
                HStack(spacing: 12) {
                    SourceIconView(source: source, size: 44)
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
                .fill(GlassTheme.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(GlassTheme.cardStroke, lineWidth: 1)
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
                GlassBackdrop()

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
                                .fill(GlassTheme.cardFill)
                        )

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
                                .fill(GlassTheme.cardFill)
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
    @ObservedObject var sourceStore = SourcesStore.shared

    @State private var packages: [SourcePackage] = []
    @State private var fetchedAt: Date?
    @State private var loading = false
    @State private var syncing = false
    @State private var errorMessage: String?
    @State private var shareItem: ShareSheetItem?
    @State private var query = ""

    @State private var showImporter = false
    @State private var showEditor = false
    @State private var uploading = false
    @State private var uploadStatus: String?
    @State private var uploadError: String?
    @State private var pendingUploads: [PendingSourceUpload] = []
    @State private var pendingSkipped: [String] = []
    @State private var showOverwriteConfirm = false
    @State private var deleteTarget: SourcePackage?
    @State private var deleting = false
    @State private var manageMessage: String?
    @State private var manageError: String?
    @State private var buildRun: GitHubAPI.WorkflowRun?
    @State private var buildStatusLoading = false

    private var repoRef: (owner: String, repo: String)? { SourceRepoResolver.parse(source.baseUrl) }

    private var currentSource: RepoSource {
        sourceStore.sources.first(where: { $0.id == source.id }) ?? source
    }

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
                    Text(currentSource.label).foregroundColor(.secondary)
                }
                HStack {
                    Text("地址")
                    Spacer()
                    Text(currentSource.baseUrl)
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
                    footer: Text("上传/删除会提交到 \(ref.owner)/\(ref.repo)，Actions 自动重建索引（通常 30–60 秒）。应用内直接读取仓库最新 Packages，不再被 Pages 缓存拖慢。支持 .deb，最大 50 MB。")
                ) {
                    Button {
                        showEditor = true
                    } label: {
                        Label("编辑源名称、简介与图片", systemImage: "pencil.and.scribble")
                    }
                    .disabled(uploading || deleting)
                    .sheet(isPresented: $showEditor) {
                        SourceEditSheet(
                            source: currentSource,
                            owner: ref.owner,
                            repo: ref.repo
                        )
                    }

                    Button {
                        uploadError = nil
                        uploadStatus = nil
                        manageMessage = nil
                        manageError = nil
                        showImporter = true
                    } label: {
                        Label(uploading ? "正在上传…" : "上传 deb 到源（可多选）", systemImage: "square.and.arrow.up")
                    }
                    .disabled(uploading || deleting)

                    if uploading || deleting {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(uploading ? (uploadStatus ?? "正在上传并提交到仓库…") : "正在删除并提交…")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    buildStatusView(ref: ref)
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
                     ? "提示：左滑某个包可以把它从源里删除；上传/删除后会自动等待 Actions 重建索引（通常 30–60 秒），完成后自动刷新，也可以随时下拉强制刷新。"
                     : "上传新 deb / 删除旧包需要用仓库 owner 账号登录；也可以在仓库的 GitHub Actions 里重建索引。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(currentSource.label)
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
        .task {
            await sync(force: false)
            await refreshBuildStatus()
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .sheet(isPresented: $showImporter) {
            AnyFilePicker(
                allowedTypes: [.data],
                allowsMultiple: true,
                onPick: { urls in
                    showImporter = false
                    handlePicked(urls)
                },
                onCancel: {
                    showImporter = false
                }
            )
        }
        .confirmationDialog("同名文件已存在", isPresented: $showOverwriteConfirm, titleVisibility: .visible) {
            Button("覆盖并上传 \(pendingUploads.count) 个", role: .destructive) {
                let batch = pendingUploads
                let skipped = pendingSkipped
                pendingUploads = []
                pendingSkipped = []
                performUploadBatch(batch, skipped: skipped)
            }
            Button("取消", role: .cancel) {
                pendingUploads = []
                pendingSkipped = []
                uploading = false
                uploadStatus = nil
            }
        } message: {
            Text("源里已有这些同名文件：\(pendingUploads.map { $0.name }.joined(separator: "、"))。覆盖后旧包会被替换。")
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

    private func sync(force: Bool, silent: Bool = false) async {
        let cacheName = "source_\(source.id.uuidString).json"

        if !force, let cached = CacheStore.shared.load(CachedSourcePackages.self, from: cacheName) {
            packages = cached.packages
            fetchedAt = cached.fetchedAt
            errorMessage = nil
            if Date().timeIntervalSince(cached.fetchedAt) < 15 { return }
        }

        guard !syncing else { return }
        syncing = true
        if !silent { loading = true }
        defer {
            syncing = false
            if !silent { loading = false }
        }

        do {
            let list = try await SourceService.fetchPackages(
                baseUrl: source.baseUrl,
                token: auth.token,
                repoRef: repoRef
            )
            packages = list
            fetchedAt = Date()
            errorMessage = nil
            CacheStore.shared.save(CachedSourcePackages(packages: list, fetchedAt: Date()), to: cacheName)
            LogStore.shared.info("软件源索引同步成功: \(source.label)，共 \(list.count) 个包")
        } catch {
            if packages.isEmpty {
                errorMessage = error.localizedDescription
            }
            LogStore.shared.error("软件源索引同步失败: \(error.localizedDescription)")
        }
    }

    // MARK: - Upload

    private func handlePicked(_ urls: [URL]) {
        uploadError = nil
        uploadStatus = nil
        manageMessage = nil
        manageError = nil

        guard !urls.isEmpty else { return }
        guard let ref = repoRef, let token = auth.token else {
            uploadError = "请先用仓库 owner 账号登录"
            return
        }

        let debURLs = urls.filter { $0.lastPathComponent.lowercased().hasSuffix(".deb") }
        guard !debURLs.isEmpty else {
            uploadError = "只能上传 .deb 文件"
            return
        }

        var skipped: [String] = []
        let invalidCount = urls.count - debURLs.count
        if invalidCount > 0 { skipped.append("\(invalidCount) 个非 .deb 文件") }

        var items: [PendingSourceUpload] = []
        for url in debURLs {
            let name = url.lastPathComponent
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                if data.isEmpty {
                    skipped.append("\(name)（空文件）")
                } else if data.count > 50 * 1024 * 1024 {
                    skipped.append("\(name)（超过 50 MB）")
                } else {
                    items.append(PendingSourceUpload(name: name, data: data, existingSHA: nil))
                }
            } catch {
                skipped.append("\(name)（读取失败）")
            }
        }

        guard !items.isEmpty else {
            uploadError = "没有可上传的 .deb 文件" + (skipped.isEmpty ? "" : "（已跳过：\(skipped.joined(separator: "、"))）")
            return
        }

        uploading = true
        uploadStatus = "正在检查 \(items.count) 个文件的同名冲突…"
        Task {
            do {
                let api = GitHubAPI(token: token)
                var checked: [PendingSourceUpload] = []
                var duplicates: [String] = []
                for item in items {
                    let info = try await api.fileInfo(owner: ref.owner, repo: ref.repo, path: "debs/\(item.name)")
                    checked.append(PendingSourceUpload(name: item.name, data: item.data, existingSHA: info?.sha))
                    if info != nil { duplicates.append(item.name) }
                }
                await MainActor.run {
                    uploading = false
                    if !duplicates.isEmpty {
                        pendingUploads = checked
                        pendingSkipped = skipped
                        uploadStatus = "发现 \(duplicates.count) 个同名包，等待确认覆盖"
                        showOverwriteConfirm = true
                    } else {
                        performUploadBatch(checked, skipped: skipped)
                    }
                }
            } catch {
                await MainActor.run {
                    uploading = false
                    uploadStatus = nil
                    uploadError = "检查同名文件失败: \(error.localizedDescription)"
                }
            }
        }
    }

    private func performUploadBatch(_ items: [PendingSourceUpload], skipped: [String]) {
        guard !items.isEmpty else { return }
        guard let ref = repoRef, let token = auth.token else { return }
        uploading = true
        uploadError = nil
        uploadStatus = items.count > 1 ? "准备上传 \(items.count) 个包…" : "正在上传 \(items[0].name)…"
        manageMessage = nil
        manageError = nil

        Task {
            let api = GitHubAPI(token: token)
            var uploaded: [String] = []
            var failureText: String?
            for (idx, item) in items.enumerated() {
                await MainActor.run {
                    uploadStatus = items.count > 1
                        ? "正在上传 \(idx + 1)/\(items.count)：\(item.name)"
                        : "正在上传 \(item.name)…"
                }
                do {
                    var sha = item.existingSHA
                    if sha == nil {
                        sha = try? await api.fileInfo(owner: ref.owner, repo: ref.repo, path: "debs/\(item.name)")?.sha
                    }
                    try await api.putFile(
                        owner: ref.owner,
                        repo: ref.repo,
                        path: "debs/\(item.name)",
                        data: item.data,
                        message: "feat(src): upload \(item.name)",
                        sha: sha
                    )
                    uploaded.append(item.name)
                    LogStore.shared.info("源上传成功: \(item.name)（\(item.data.count) bytes）→ \(ref.owner)/\(ref.repo)")
                } catch {
                    failureText = "\(item.name): \(error.localizedDescription)"
                    LogStore.shared.error("源上传失败: \(failureText ?? "")")
                    break
                }
            }

            await MainActor.run {
                uploading = false
                if uploaded.isEmpty {
                    uploadStatus = nil
                    uploadError = "上传失败" + (failureText.map { "（\($0)）" } ?? "")
                    return
                }
                var msg: String
                if uploaded.count == 1 {
                    msg = "已上传 \(uploaded[0])"
                } else {
                    msg = "已上传 \(uploaded.count) 个包：\(uploaded.joined(separator: "、"))"
                }
                if !skipped.isEmpty {
                    msg += "；已跳过：\(skipped.joined(separator: "、"))"
                }
                if let failureText = failureText {
                    uploadError = "部分上传失败：\(failureText)"
                }
                uploadStatus = msg + "，正在等待 Actions 重建索引（通常 30–60 秒）…"
            }
            if !uploaded.isEmpty {
                scheduleRebuildCheck(expectFileNames: uploaded, expectGoneName: nil)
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
                    manageMessage = "已删除 \(path)，正在等待 Actions 重建索引（通常 30–60 秒）…"
                }
                scheduleRebuildCheck(expectFileNames: [], expectGoneName: (path as NSString).lastPathComponent)
            } catch {
                LogStore.shared.error("源删除失败: \(error.localizedDescription)")
                await MainActor.run {
                    deleting = false
                    manageError = "删除失败: \(error.localizedDescription)"
                }
            }
        }
    }

    /// 上传/删除后轮询仓库最新 Packages，等 Actions 重建完成自动刷新。
    /// 同时检查 Actions 运行状态，构建失败时直接显示失败并给日志入口，不再只提示等待。
    private func scheduleRebuildCheck(expectFileNames: [String], expectGoneName: String?) {
        Task {
            var finished = false
            var failedBuild = false
            for attempt in 0..<60 {
                try? await Task.sleep(nanoseconds: attempt == 0 ? 3_000_000_000 : 4_000_000_000)
                if Task.isCancelled { return }
                await sync(force: true, silent: true)
                var done = false
                if !expectFileNames.isEmpty {
                    done = expectFileNames.allSatisfy { name in
                        packages.contains { ($0.filename as NSString).lastPathComponent == name }
                    }
                } else if let gone = expectGoneName {
                    done = !packages.contains { ($0.filename as NSString).lastPathComponent == gone }
                }
                if done {
                    finished = true
                    await MainActor.run {
                        uploadStatus = nil
                        manageMessage = "索引已更新（共 \(packages.count) 个包）"
                    }
                    _ = await refreshBuildStatus()
                    break
                }
                if attempt == 15 || attempt == 30 || attempt == 45 {
                    let run = await refreshBuildStatus()
                    if let run = run, run.status == "completed",
                       ["failure", "cancelled", "startup_failure"].contains(run.conclusion ?? "") {
                        failedBuild = true
                        let failMsg = "Actions 构建失败（\(conclusionTitle(run.conclusion))），点上方「查看日志」定位原因"
                        await MainActor.run {
                            if uploadStatus != nil { uploadStatus = failMsg }
                            if manageMessage != nil { manageMessage = failMsg }
                        }
                        break
                    }
                    await MainActor.run {
                        let msg = "Actions 正在重建索引，继续等待自动刷新…"
                        if uploadStatus != nil { uploadStatus = msg }
                        if manageMessage != nil { manageMessage = msg }
                    }
                }
            }
            if !finished && !failedBuild {
                await MainActor.run {
                    if uploadStatus != nil {
                        uploadStatus = "索引仍未更新，可稍后下拉刷新，或点上方「查看日志」看构建状态"
                    }
                    if manageMessage != nil {
                        manageMessage = "索引仍未更新，可稍后下拉刷新，或点上方「查看日志」看构建状态"
                    }
                }
            }
            _ = await refreshBuildStatus()
        }
    }

    // MARK: - Actions 构建状态

    private func conclusionTitle(_ conclusion: String?) -> String {
        switch conclusion ?? "" {
        case "success": return "成功"
        case "failure": return "失败"
        case "cancelled": return "已取消"
        case "startup_failure": return "启动失败"
        case "skipped": return "已跳过"
        case "timed_out": return "超时"
        default: return conclusion ?? "未知"
        }
    }

    private var buildStatusTitle: String {
        guard let run = buildRun else { return buildStatusLoading ? "检查中…" : "暂无记录" }
        switch run.status {
        case "completed": return conclusionTitle(run.conclusion)
        case "in_progress": return "构建中…"
        case "queued": return "排队中…"
        case "waiting": return "等待中…"
        case "requested": return "已请求…"
        default: return run.status
        }
    }

    private var buildStatusColor: Color {
        guard let run = buildRun else { return .secondary }
        if run.status != "completed" { return .orange }
        switch run.conclusion ?? "" {
        case "success": return .green
        case "failure", "startup_failure", "timed_out": return .red
        case "cancelled": return .orange
        default: return .secondary
        }
    }

    private var buildStatusIcon: String {
        guard let run = buildRun else { return "clock" }
        if run.status != "completed" { return "arrow.triangle.2.circlepath" }
        switch run.conclusion ?? "" {
        case "success": return "checkmark.circle.fill"
        case "failure", "startup_failure", "timed_out": return "xmark.octagon.fill"
        case "cancelled": return "slash.circle.fill"
        default: return "info.circle"
        }
    }

    @ViewBuilder
    private func buildStatusView(ref: (owner: String, repo: String)) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: buildStatusIcon)
                    .foregroundColor(buildStatusColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("最近构建：\(buildStatusTitle)")
                        .font(.caption)
                    if let run = buildRun, run.status == "completed",
                       ["failure", "cancelled", "startup_failure", "timed_out"].contains(run.conclusion ?? "") {
                        Text("构建失败时索引不会更新")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                if let urlStr = buildRun?.htmlUrl, let url = URL(string: urlStr) {
                    Button("查看日志") { SchemeHandler.openInSafari(url) }
                        .font(.caption.weight(.semibold))
                }
                Button {
                    Task { await refreshBuildStatus() }
                } label: {
                    if buildStatusLoading { ProgressView().scaleEffect(0.7) }
                    else { Image(systemName: "arrow.clockwise").font(.caption) }
                }
                .buttonStyle(.borderless)
                .disabled(buildStatusLoading)
            }
        }
        .padding(.vertical, 2)
    }

    @discardableResult
    private func refreshBuildStatus() async -> GitHubAPI.WorkflowRun? {
        guard canManage, let ref = repoRef, let token = auth.token else { return nil }
        await MainActor.run { buildStatusLoading = true }
        do {
            let run = try await GitHubAPI(token: token).latestWorkflowRun(
                owner: ref.owner,
                repo: ref.repo,
                workflowFile: "build-repo.yml"
            )
            await MainActor.run {
                buildRun = run
                buildStatusLoading = false
            }
            return run
        } catch {
            await MainActor.run { buildStatusLoading = false }
            return nil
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


// MARK: - 一键建源：外观选项、图片处理、相册选择与创建表单

enum SourceBuilderError: LocalizedError {
    case notLoggedIn
    case invalidName
    case invalidRepoName
    case repoExists(String)
    case imageFailed
    case gzipFailed

    var errorDescription: String? {
        switch self {
        case .notLoggedIn:
            return "请先登录 GitHub 账号，再创建自己的越狱源"
        case .invalidName:
            return "源名称不能为空，且不超过 60 个字"
        case .invalidRepoName:
            return "仓库名只能包含英文、数字、-、_、.，且不能以符号开头（最多 100 个字符）"
        case .repoExists(let name):
            return "仓库「\(name)」已存在且不是本工具创建的源，请换一个仓库名，避免覆盖已有项目"
        case .imageFailed:
            return "图片处理失败，请换一张图标或背景图再试"
        case .gzipFailed:
            return "生成 Packages.gz 失败"
        }
    }
}

enum SourceAccent: String, CaseIterable, Identifiable {
    case emerald
    case mint
    case ocean
    case violet
    case amber
    case rose

    var id: String { rawValue }

    var title: String {
        switch self {
        case .emerald: return "荧光绿"
        case .mint: return "薄荷青"
        case .ocean: return "深海蓝"
        case .violet: return "紫罗兰"
        case .amber: return "琥珀金"
        case .rose: return "玫红"
        }
    }

    var hex: String {
        switch self {
        case .emerald: return "#34E092"
        case .mint: return "#3EE6C4"
        case .ocean: return "#3B9CFF"
        case .violet: return "#A078FF"
        case .amber: return "#FFB648"
        case .rose: return "#FF6E9C"
        }
    }

    private var rgb: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .emerald: return (0.20, 0.88, 0.57)
        case .mint: return (0.24, 0.90, 0.77)
        case .ocean: return (0.23, 0.61, 1.00)
        case .violet: return (0.63, 0.47, 1.00)
        case .amber: return (1.00, 0.71, 0.28)
        case .rose: return (1.00, 0.43, 0.61)
        }
    }

    var uiColor: UIColor {
        UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }

    var color: Color { Color(uiColor) }
}

enum SourceAssetFactory {
    static func makeIcon(title: String, accent: UIColor) -> UIImage {
        let size = CGSize(width: 512, height: 512)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let colors = [
                UIColor(red: 0.025, green: 0.065, blue: 0.05, alpha: 1).cgColor,
                accent.withAlphaComponent(0.55).cgColor,
                UIColor(red: 0.01, green: 0.015, blue: 0.015, alpha: 1).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.55, 1]) {
                cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            cg.setFillColor(accent.withAlphaComponent(0.34).cgColor)
            cg.fillEllipse(in: CGRect(x: 235, y: -110, width: 390, height: 390))

            let rect = CGRect(x: 78, y: 78, width: 356, height: 356)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 92)
            cg.saveGState()
            path.addClip()
            cg.setFillColor(UIColor.white.withAlphaComponent(0.13).cgColor)
            cg.fill(rect)
            cg.restoreGState()
            UIColor.white.withAlphaComponent(0.34).setStroke()
            path.lineWidth = 5
            path.stroke()

            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let glyph = String(trimmed.prefix(1)).uppercased()
            let text = glyph.isEmpty ? "S" : glyph
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 168, weight: .heavy),
                .foregroundColor: UIColor.white.withAlphaComponent(0.95)
            ]
            let ns = text as NSString
            let ts = ns.size(withAttributes: attrs)
            ns.draw(at: CGPoint(x: (size.width - ts.width) / 2, y: (size.height - ts.height) / 2), withAttributes: attrs)
        }
    }

    static func makeBanner(title: String, accent: UIColor) -> UIImage {
        let size = CGSize(width: 1200, height: 765)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let colors = [
                UIColor(red: 0.035, green: 0.075, blue: 0.06, alpha: 1).cgColor,
                UIColor(red: 0.012, green: 0.022, blue: 0.02, alpha: 1).cgColor,
                UIColor.black.cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.55, 1]) {
                cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            cg.setFillColor(accent.withAlphaComponent(0.46).cgColor)
            cg.fillEllipse(in: CGRect(x: 640, y: -190, width: 780, height: 780))
            cg.setFillColor(accent.withAlphaComponent(0.22).cgColor)
            cg.fillEllipse(in: CGRect(x: 850, y: 310, width: 520, height: 520))

            // 半透明玻璃板
            cg.saveGState()
            cg.translateBy(x: 310, y: 360)
            cg.rotate(by: -0.32)
            let panel = UIBezierPath(roundedRect: CGRect(x: -170, y: -130, width: 620, height: 350), cornerRadius: 54)
            cg.setFillColor(UIColor.white.withAlphaComponent(0.075).cgColor)
            cg.addPath(panel.cgPath)
            cg.fillPath()
            cg.setStrokeColor(UIColor.white.withAlphaComponent(0.20).cgColor)
            cg.setLineWidth(3)
            cg.addPath(panel.cgPath)
            cg.strokePath()
            cg.restoreGState()

            cg.saveGState()
            cg.translateBy(x: 700, y: 410)
            cg.rotate(by: 0.24)
            let greenPanel = UIBezierPath(roundedRect: CGRect(x: -190, y: -140, width: 520, height: 320), cornerRadius: 50)
            cg.setFillColor(accent.withAlphaComponent(0.24).cgColor)
            cg.addPath(greenPanel.cgPath)
            cg.fillPath()
            cg.setStrokeColor(UIColor.white.withAlphaComponent(0.26).cgColor)
            cg.setLineWidth(3)
            cg.addPath(greenPanel.cgPath)
            cg.strokePath()
            cg.restoreGState()
        }
    }

    static func crop(_ image: UIImage, to size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let scale = max(size.width / max(image.size.width, 1), size.height / max(image.size.height, 1))
            let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let origin = CGPoint(x: (size.width - drawSize.width) / 2, y: (size.height - drawSize.height) / 2)
            image.draw(in: CGRect(origin: origin, size: drawSize))
        }
    }

    /// 把图片方向摆正并统一到 scale=1，方便裁剪时按像素坐标计算。
    static func normalize(_ image: UIImage) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// 按指定裁剪区域输出目标尺寸图片（图标 512×512 / 背景 1200×765）。
    static func renderCropped(_ image: UIImage, cropRect: CGRect, to outputSize: CGSize, opaque: Bool) -> UIImage? {
        let normalized = normalize(image)
        let bounds = CGRect(origin: .zero, size: normalized.size)
        let rect = cropRect.intersection(bounds)
        guard rect.width > 1, rect.height > 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: outputSize, format: format).image { _ in
            let scale = max(outputSize.width / rect.width, outputSize.height / rect.height)
            let drawSize = CGSize(width: normalized.size.width * scale, height: normalized.size.height * scale)
            let origin = CGPoint(
                x: -(rect.minX * scale) + (outputSize.width - rect.width * scale) / 2,
                y: -(rect.minY * scale) + (outputSize.height - rect.height * scale) / 2
            )
            normalized.draw(in: CGRect(origin: origin, size: drawSize))
        }
    }

    static func iconData(_ image: UIImage) -> Data? {
        let size = CGSize(width: 512, height: 512)
        if abs(image.size.width - size.width) < 1, abs(image.size.height - size.height) < 1 {
            return image.pngData()
        }
        return crop(image, to: size).pngData()
    }

    static func bannerData(_ image: UIImage) -> Data? {
        let size = CGSize(width: 1200, height: 765)
        if abs(image.size.width - size.width) < 1, abs(image.size.height - size.height) < 1 {
            return image.jpegData(compressionQuality: 0.82)
        }
        return crop(image, to: size).jpegData(compressionQuality: 0.82)
    }
}

struct SourcePhotoPicker: UIViewControllerRepresentable {
    let onPick: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: SourcePhotoPicker
        init(_ parent: SourcePhotoPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
                DispatchQueue.main.async { self.parent.onPick(nil) }
                return
            }
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                DispatchQueue.main.async {
                    self.parent.onPick(object as? UIImage)
                }
            }
        }
    }
}

private enum BuilderImageTarget: String, Identifiable {
    case icon
    case banner
    var id: String { rawValue }

    var cropKind: SourceCropKind {
        self == .icon ? .icon : .banner
    }
}

private enum BuilderImageRoute: Identifiable {
    case picker(BuilderImageTarget)
    case crop(UIImage, BuilderImageTarget)

    var id: String {
        switch self {
        case .picker(let t): return "picker-\(t.rawValue)"
        case .crop(_, let t): return "crop-\(t.rawValue)"
        }
    }
}

enum SourceCropKind {
    case icon
    case banner

    var aspect: CGFloat {
        switch self {
        case .icon: return 1
        case .banner: return 1200.0 / 765.0
        }
    }

    var outputSize: CGSize {
        switch self {
        case .icon: return CGSize(width: 512, height: 512)
        case .banner: return CGSize(width: 1200, height: 765)
        }
    }

    var opaque: Bool { self == .banner }

    var title: String {
        switch self {
        case .icon: return "裁剪源图标"
        case .banner: return "裁剪源背景图"
        }
    }

    var maxPreviewWidth: CGFloat {
        switch self {
        case .icon: return 300
        case .banner: return 340
        }
    }
}

/// 图片裁剪：默认自动居中裁剪；也可以拖动、双指缩放手动裁剪。
struct SourceCropSheet: View {
    let image: UIImage
    let kind: SourceCropKind
    let onDone: (UIImage?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var normalizedImage: UIImage?
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private var workingImage: UIImage { normalizedImage ?? image }

    var body: some View {
        NavigationView {
            ZStack {
                Color.black.ignoresSafeArea()
                GeometryReader { geo in
                    let w = max(120, min(geo.size.width - 32, kind.maxPreviewWidth))
                    let h = w / kind.aspect
                    let viewport = CGSize(width: w, height: h)

                    VStack(spacing: 16) {
                        Spacer(minLength: 6)

                        Text("拖动图片调整位置，双指缩放进行手动裁剪")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.72))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 18)

                        ZStack {
                            Color.black.opacity(0.55)
                            let drawSize = displayedSize(in: viewport)
                            Image(uiImage: workingImage)
                                .resizable()
                                .frame(width: drawSize.width, height: drawSize.height)
                                .offset(offset)
                        }
                        .frame(width: w, height: h)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: kind == .icon ? 22 : 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: kind == .icon ? 22 : 14, style: .continuous)
                                .stroke(Color.white.opacity(0.9), lineWidth: 2)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: kind == .icon ? 22 : 14, style: .continuous)
                                .stroke(Color.black.opacity(0.35), lineWidth: 1)
                                .padding(-1)
                        )
                        .contentShape(Rectangle())
                        .gesture(dragGesture(viewport: viewport))
                        .simultaneousGesture(magnificationGesture(viewport: viewport))

                        HStack(spacing: 10) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.65))
                            Text("缩放 \(String(format: "%.1f", zoom))×")
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.white.opacity(0.65))
                            Spacer()
                            Button {
                                resetCrop()
                            } label: {
                                Label("复位", systemImage: "arrow.counterclockwise")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Capsule().fill(Color.white.opacity(0.12)))
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(width: w)

                        Spacer(minLength: 8)

                        HStack(spacing: 10) {
                            Button {
                                applyAutoCrop(viewport: viewport)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "wand.and.stars")
                                    Text("自动裁剪")
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(Color.white.opacity(0.12))
                                )
                            }
                            .buttonStyle(.plain)

                            Button {
                                applyManualCrop(viewport: viewport)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark")
                                    Text("完成裁剪")
                                }
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(GlassTheme.greenGlass)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundColor(.white)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("恢复默认") {
                        resetToDefault()
                    }
                    .foregroundColor(.white.opacity(0.75))
                }
            }
        }
        .preferredColorScheme(.dark)
        .navigationViewStyle(StackNavigationViewStyle())
        .onAppear {
            if normalizedImage == nil {
                normalizedImage = SourceAssetFactory.normalize(image)
            }
        }
    }

    private func displayedSize(in viewport: CGSize) -> CGSize {
        let img = workingImage.size
        guard img.width > 0, img.height > 0 else { return viewport }
        let fit = max(viewport.width / img.width, viewport.height / img.height)
        return CGSize(width: img.width * fit * zoom, height: img.height * fit * zoom)
    }

    private func clampOffset(_ candidate: CGSize, viewport: CGSize) -> CGSize {
        let img = workingImage.size
        guard img.width > 0, img.height > 0 else { return .zero }
        let fit = max(viewport.width / img.width, viewport.height / img.height)
        let rw = img.width * fit * zoom
        let rh = img.height * fit * zoom
        let maxX = max(0, (rw - viewport.width) / 2)
        let maxY = max(0, (rh - viewport.height) / 2)
        return CGSize(
            width: min(max(candidate.width, -maxX), maxX),
            height: min(max(candidate.height, -maxY), maxY)
        )
    }

    private func dragGesture(viewport: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let candidate = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
                offset = clampOffset(candidate, viewport: viewport)
            }
            .onEnded { _ in
                lastOffset = offset
            }
    }

    private func magnificationGesture(viewport: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let next = min(max(lastZoom * value, 1), 4)
                zoom = next
                offset = clampOffset(offset, viewport: viewport)
            }
            .onEnded { _ in
                lastZoom = zoom
                lastOffset = offset
            }
    }

    private func resetCrop() {
        zoom = 1
        lastZoom = 1
        offset = .zero
        lastOffset = .zero
    }

    private func resetToDefault() {
        onDone(nil)
        dismiss()
    }

    private func applyAutoCrop(viewport: CGSize) {
        let img = workingImage
        guard img.size.width > 0, img.size.height > 0 else { return }
        let fit = max(viewport.width / img.size.width, viewport.height / img.size.height)
        let cropW = viewport.width / fit
        let cropH = viewport.height / fit
        let rect = CGRect(
            x: (img.size.width - cropW) / 2,
            y: (img.size.height - cropH) / 2,
            width: cropW,
            height: cropH
        )
        guard let out = SourceAssetFactory.renderCropped(img, cropRect: rect, to: kind.outputSize, opaque: kind.opaque) else { return }
        onDone(out)
        dismiss()
    }

    private func applyManualCrop(viewport: CGSize) {
        let img = workingImage
        guard img.size.width > 0, img.size.height > 0 else { return }
        let fit = max(viewport.width / img.size.width, viewport.height / img.size.height)
        let total = fit * zoom
        let renderedW = img.size.width * total
        let renderedH = img.size.height * total
        let originX = (viewport.width - renderedW) / 2 + offset.width
        let originY = (viewport.height - renderedH) / 2 + offset.height
        let rect = CGRect(
            x: -originX / total,
            y: -originY / total,
            width: viewport.width / total,
            height: viewport.height / total
        )
        guard let out = SourceAssetFactory.renderCropped(img, cropRect: rect, to: kind.outputSize, opaque: kind.opaque) else { return }
        onDone(out)
        dismiss()
    }
}

struct SourceBuilderSheet: View {
    @EnvironmentObject var auth: AuthManager
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store = SourcesStore.shared

    @State private var name = ""
    @State private var repoName = "my-source"
    @State private var summary = ""
    @State private var accent: SourceAccent = .emerald
    @State private var iconImage: UIImage?
    @State private var bannerImage: UIImage?
    @State private var imageRoute: BuilderImageRoute?
    @State private var working = false
    @State private var step = ""
    @State private var errorMessage: String?
    @State private var createdURL: String?
    @State private var createdName = ""
    @State private var copied = false
    @State private var didPrefill = false

    private var login: String { auth.user?.login ?? "" }

    private var cleanName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var cleanRepo: String {
        repoName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var cleanSummary: String {
        summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var previewRepo: String {
        cleanRepo.isEmpty ? "my-source" : cleanRepo
    }

    private var previewURL: String {
        SourceRepoContent.pagesBaseURL(owner: login.isEmpty ? "owner" : login, repo: previewRepo)
    }

    private var canSubmit: Bool {
        !working && !login.isEmpty && !cleanName.isEmpty && !cleanRepo.isEmpty
    }

    var body: some View {
        NavigationView {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    VStack(spacing: 16) {
                        previewCard

                        if let url = createdURL {
                            successCard(url: url)
                        } else {
                            basicCard
                            appearanceCard
                            tipsCard
                            if let err = errorMessage {
                                errorCard(err)
                            }
                            if working {
                                progressCard
                            }
                            submitButton
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 30)
                }
            }
            .navigationTitle("一键创建越狱源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                        .disabled(working)
                }
            }
            .sheet(item: $imageRoute) { route in
                switch route {
                case .picker(let target):
                    SourcePhotoPicker { image in
                        imageRoute = nil
                        guard let image = image else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            imageRoute = .crop(image, target)
                        }
                    }
                case .crop(let image, let target):
                    SourceCropSheet(image: image, kind: target.cropKind) { cropped in
                        if let cropped = cropped {
                            if target == .icon { iconImage = cropped } else { bannerImage = cropped }
                        } else {
                            if target == .icon { iconImage = nil } else { bannerImage = nil }
                        }
                        imageRoute = nil
                    }
                }
            }
            .onAppear { prefillIfNeeded() }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    // MARK: - 预览

    private var previewCard: some View {
        ZStack(alignment: .bottomLeading) {
            GeometryReader { geo in
                Group {
                    if let bannerImage = bannerImage {
                        Image(uiImage: bannerImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    } else {
                        ZStack {
                            LinearGradient(
                                colors: [
                                    accent.color.opacity(0.70),
                                    Color(red: 0.04, green: 0.12, blue: 0.09),
                                    Color.black
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Circle()
                                .fill(accent.color.opacity(0.28))
                                .frame(width: 220, height: 220)
                                .offset(x: geo.size.width * 0.28, y: -54)
                            RoundedRectangle(cornerRadius: 28, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                                .frame(width: 190, height: 110)
                                .rotationEffect(.degrees(-16))
                                .offset(x: -60, y: 26)
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
            }
            .frame(height: 190)

            LinearGradient(
                colors: [.clear, Color.black.opacity(0.78)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 150)

            HStack(spacing: 13) {
                iconPreview(size: 62)
                VStack(alignment: .leading, spacing: 3) {
                    Text(cleanName.isEmpty ? "我的越狱源" : cleanName)
                        .font(.headline)
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(cleanSummary.isEmpty ? "自定义源名称、图标与背景" : cleanSummary)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.80))
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Text("预览")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.16)))
            }
            .padding(16)
        }
        .frame(height: 190)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(GlassTheme.cardStroke, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func iconPreview(size: CGFloat) -> some View {
        Group {
            if let iconImage = iconImage {
                Image(uiImage: iconImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [accent.color.opacity(0.92), GlassTheme.accentDeep],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .foregroundColor(.white.opacity(0.94))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .stroke(Color.white.opacity(0.34), lineWidth: 1)
        )
    }

    // MARK: - 表单卡片

    private var basicCard: some View {
        formCard("基本信息") {
            VStack(alignment: .leading, spacing: 6) {
                Text("源名称").font(.caption).foregroundColor(.secondary)
                fieldBox {
                    TextField("例如：大飞鱼的源", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("仓库名（会创建为公开仓库）").font(.caption).foregroundColor(.secondary)
                fieldBox {
                    TextField("my-source", text: $repoName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }
                Text("源地址：\(previewURL)")
                    .font(.caption2)
                    .foregroundColor(GlassTheme.accent)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("简介").font(.caption).foregroundColor(.secondary)
                fieldBox {
                    TextField("一句话介绍你的源", text: $summary)
                        .autocorrectionDisabled(true)
                }
            }
        }
    }

    private var appearanceCard: some View {
        formCard("外观") {
            HStack(spacing: 12) {
                iconPreview(size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("源图标").font(.subheadline.weight(.semibold))
                    Text("512×512 · 支持自动 / 手动裁剪").font(.caption2).foregroundColor(.secondary)
                }
                Spacer(minLength: 4)
                Button(iconImage == nil ? "选择" : "更换") {
                    imageRoute = .picker(.icon)
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(GlassTheme.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(GlassTheme.accent.opacity(0.14)))
                .buttonStyle(.plain)
                if let icon = iconImage {
                    Button {
                        imageRoute = .crop(icon, .icon)
                    } label: {
                        Image(systemName: "crop")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(GlassTheme.accent)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(GlassTheme.accent.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    Button {
                        iconImage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 12) {
                Group {
                    if let bannerImage = bannerImage {
                        Image(uiImage: bannerImage)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            LinearGradient(
                                colors: [accent.color.opacity(0.70), Color.black.opacity(0.65)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Image(systemName: "photo.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(.white.opacity(0.85))
                        }
                    }
                }
                .frame(width: 88, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.22), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text("源背景图").font(.subheadline.weight(.semibold))
                    Text("网页背景 / 精选横幅 · 自动 / 手动裁剪").font(.caption2).foregroundColor(.secondary)
                }
                Spacer(minLength: 4)
                Button(bannerImage == nil ? "选择" : "更换") {
                    imageRoute = .picker(.banner)
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(GlassTheme.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(GlassTheme.accent.opacity(0.14)))
                .buttonStyle(.plain)
                if let banner = bannerImage {
                    Button {
                        imageRoute = .crop(banner, .banner)
                    } label: {
                        Image(systemName: "crop")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(GlassTheme.accent)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(GlassTheme.accent.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    Button {
                        bannerImage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("主题色").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Text(accent.title).font(.caption.weight(.semibold)).foregroundColor(accent.color)
                }
                HStack(spacing: 10) {
                    ForEach(SourceAccent.allCases) { item in
                        Button {
                            accent = item
                        } label: {
                            Circle()
                                .fill(item.color)
                                .frame(width: 28, height: 28)
                                .overlay(
                                    Circle()
                                        .stroke(accent == item ? Color.white.opacity(0.95) : GlassTheme.hairline, lineWidth: accent == item ? 2.5 : 1)
                                )
                                .padding(3)
                                .background(
                                    Circle()
                                        .fill(accent == item ? GlassTheme.subtleFill : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var tipsCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundColor(GlassTheme.accent)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("一键建源会做什么")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)
                Text("在 \(login.isEmpty ? "你的 GitHub" : login) 下创建公开仓库，上传图标、背景、玻璃风网页、Packages / Release，并开启 GitHub Pages 与自动重建索引工作流。首次部署约 1 分钟。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 18, tint: GlassTheme.accent)
    }

    private func errorCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
                .padding(.top, 1)
            Text(text)
                .font(.caption)
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 18, tint: .orange)
    }

    private var progressCard: some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(GlassTheme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.isEmpty ? "正在创建越狱源…" : step)
                    .font(.footnote.weight(.semibold))
                Text("大约需要 15–30 秒，请不要关闭页面")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .glassCard(cornerRadius: 18, tint: GlassTheme.accent)
    }

    private var submitButton: some View {
        Button {
            Task { await createSource() }
        } label: {
            HStack(spacing: 8) {
                Spacer()
                if working {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "sparkles")
                }
                Text(working ? "正在创建…" : "一键创建并发布源")
                    .font(.subheadline.weight(.bold))
                Spacer()
            }
            .foregroundColor(.white)
            .padding(.vertical, 15)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(GlassTheme.greenGlass)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.35), lineWidth: 1)
            )
            .opacity(canSubmit ? 1 : 0.55)
        }
        .buttonStyle(NetdiskPressStyle())
        .disabled(!canSubmit)
    }

    private func successCard(url: String) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundColor(GlassTheme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("越狱源已创建")
                        .font(.headline)
                    Text("「\(createdName)」已加入你的软件源列表")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
            }

            Text(url)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(GlassTheme.accent)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(GlassTheme.fieldFill)
                )
                .textSelection(.enabled)

            Text("GitHub Pages 首次部署通常需要约 1 分钟。稍后进入该源下拉刷新，就能看到 Packages 索引；之后上传 deb 会自动重建。")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = url
                    copied = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        Text(copied ? "已复制" : "复制源地址")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(GlassTheme.heroText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(GlassTheme.subtleFill)
                    )
                }
                .buttonStyle(NetdiskPressStyle())

                Button {
                    dismiss()
                } label: {
                    Text("完成")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(GlassTheme.greenGlass)
                        )
                }
                .buttonStyle(NetdiskPressStyle())
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 22, tint: GlassTheme.accent)
    }

    private func formCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 22, tint: accent.color)
    }

    private func fieldBox<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(GlassTheme.fieldFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(GlassTheme.hairline, lineWidth: 1)
            )
    }

    // MARK: - 逻辑

    private func prefillIfNeeded() {
        guard !didPrefill else { return }
        didPrefill = true
        if name.isEmpty {
            if let n = auth.user?.name, !n.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = "\(n) 的越狱源"
            } else {
                name = "我的越狱源"
            }
        }
        if summary.isEmpty {
            summary = "精选越狱插件与工具 · Rootless / RootHide"
        }
    }

    private func isValidRepoName(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 100 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard raw.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        guard let first = raw.unicodeScalars.first, first != "-".unicodeScalars.first, first != ".".unicodeScalars.first else { return false }
        return true
    }

    private func createSource() async {
        guard !working else { return }
        errorMessage = nil
        createdURL = nil
        copied = false

        guard let token = auth.token, let owner = auth.user?.login, !owner.isEmpty else {
            errorMessage = SourceBuilderError.notLoggedIn.errorDescription
            return
        }
        let sourceName = cleanName
        let repo = cleanRepo
        let desc = cleanSummary.isEmpty ? "精选越狱插件与工具" : cleanSummary
        guard !sourceName.isEmpty, sourceName.count <= 60 else {
            errorMessage = SourceBuilderError.invalidName.errorDescription
            return
        }
        guard isValidRepoName(repo) else {
            errorMessage = SourceBuilderError.invalidRepoName.errorDescription
            return
        }

        working = true
        step = "准备图标与背景图…"
        errorMessage = nil

        let selectedAccent = accent
        do {
            let icon = iconImage ?? SourceAssetFactory.makeIcon(title: sourceName, accent: selectedAccent.uiColor)
            let banner = bannerImage ?? SourceAssetFactory.makeBanner(title: sourceName, accent: selectedAccent.uiColor)
            guard let iconData = SourceAssetFactory.iconData(icon),
                  let bannerData = SourceAssetFactory.bannerData(banner) else {
                throw SourceBuilderError.imageFailed
            }

            let baseUrl = SourceRepoContent.pagesBaseURL(owner: owner, repo: repo)
            let packages = Data()
            guard let gz = SourceRepoContent.gzip(packages) else {
                throw SourceBuilderError.gzipFailed
            }

            let api = GitHubAPI(token: token)
            var branch = "main"
            if let existing = try await api.repoOrNil(owner: owner, repo: repo) {
                guard try await api.fileInfo(owner: owner, repo: repo, path: "source.json") != nil else {
                    throw SourceBuilderError.repoExists(repo)
                }
                branch = existing.defaultBranch ?? "main"
                await MainActor.run { step = "更新已有越狱源配置…" }
            } else {
                await MainActor.run { step = "创建公开仓库 \(owner)/\(repo)…" }
                let created = try await api.createRepo(
                    name: repo,
                    isPrivate: false,
                    description: desc
                )
                branch = created.defaultBranch ?? "main"
            }

            await MainActor.run { step = "上传图标与背景图…" }
            try await api.upsertFile(owner: owner, repo: repo, path: "CydiaIcon.png", data: iconData, message: "feat(source): upload source icon")
            try await api.upsertFile(owner: owner, repo: repo, path: "banner.jpg", data: bannerData, message: "feat(source): upload source banner")

            await MainActor.run { step = "生成 Packages / Release 与网页…" }
            try await api.upsertFile(
                owner: owner, repo: repo, path: "source.json",
                data: SourceRepoContent.makeSourceJSON(name: sourceName, description: desc, accentHex: selectedAccent.hex),
                message: "feat(source): configure source metadata"
            )
            try await api.upsertFile(owner: owner, repo: repo, path: "Packages", data: packages, message: "feat(source): init Packages")
            try await api.upsertFile(owner: owner, repo: repo, path: "Packages.gz", data: gz, message: "feat(source): init Packages.gz")
            try await api.upsertFile(
                owner: owner, repo: repo, path: "Release",
                data: SourceRepoContent.makeRelease(name: sourceName, description: desc, url: baseUrl, packages: packages, packagesGz: gz),
                message: "feat(source): init Release"
            )
            try await api.upsertFile(
                owner: owner, repo: repo, path: "index.html",
                data: SourceRepoContent.makeIndexHTML(name: sourceName, description: desc, url: baseUrl, accentHex: selectedAccent.hex),
                message: "feat(source): add glass landing page"
            )
            try await api.upsertFile(
                owner: owner, repo: repo, path: "sileo-featured.json",
                data: SourceRepoContent.makeFeaturedJSON(name: sourceName, url: baseUrl),
                message: "feat(source): add Sileo featured banner"
            )
            try await api.upsertFile(
                owner: owner, repo: repo, path: "scripts/build_source.py",
                data: SourceRepoContent.makeBuildScript(),
                message: "feat(source): add index rebuild script"
            )

            await MainActor.run { step = "开启 GitHub Pages…" }
            _ = try await api.configurePages(owner: owner, repo: repo, branch: branch)

            await MainActor.run { step = "写入自动重建索引工作流…" }
            try await api.upsertFile(
                owner: owner, repo: repo, path: SourceRepoContent.workflowPath,
                data: SourceRepoContent.makeWorkflowYML(),
                message: "chore(source): add auto rebuild workflow"
            )

            await MainActor.run {
                let normalized = SourceService.normalizedBase(baseUrl)
                if let existing = store.sources.first(where: { SourceService.normalizedBase($0.baseUrl) == normalized }) {
                    store.updateLabel(id: existing.id, label: sourceName)
                } else {
                    store.add(label: sourceName, baseUrl: baseUrl)
                }
                store.setIconData(baseUrl: baseUrl, data: iconData)
                createdName = sourceName
                createdURL = baseUrl
                working = false
                step = ""
            }
            LogStore.shared.info("一键建源成功: \(sourceName) → \(baseUrl)")
        } catch APIError.unauthorized {
            await MainActor.run {
                working = false
                step = ""
                errorMessage = "GitHub 登录已失效，请重新登录后再试"
                auth.handleUnauthorized()
            }
        } catch {
            await MainActor.run {
                working = false
                step = ""
                errorMessage = error.localizedDescription
            }
            LogStore.shared.error("一键建源失败: \(error.localizedDescription)")
        }
    }
}

// MARK: - 编辑已有越狱源（名称 / 简介 / 主题色 / 图标与背景图裁剪）

struct SourceEditSheet: View {
    let source: RepoSource
    let owner: String
    let repo: String

    @EnvironmentObject var auth: AuthManager
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store = SourcesStore.shared

    @State private var name = ""
    @State private var summary = ""
    @State private var accent: SourceAccent = .emerald
    @State private var iconImage: UIImage?
    @State private var bannerImage: UIImage?
    @State private var imageRoute: BuilderImageRoute?
    @State private var loading = true
    @State private var didLoad = false
    @State private var loadError: String?
    @State private var saving = false
    @State private var step = ""
    @State private var errorMessage: String?

    private var baseUrl: String {
        SourceRepoContent.pagesBaseURL(owner: owner, repo: repo)
    }

    private var cleanName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var cleanSummary: String {
        summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationView {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    VStack(spacing: 16) {
                        previewCard
                        if loading {
                            progressCard("正在读取源配置与图片…")
                        } else if let err = loadError {
                            loadErrorCard(err)
                        } else {
                            basicCard
                            appearanceCard
                            if let err = errorMessage {
                                errorCard(err)
                            }
                            if saving {
                                progressCard(step.isEmpty ? "正在保存修改…" : step)
                            }
                            saveButton
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 30)
                }
            }
            .navigationTitle("编辑越狱源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                        .disabled(saving)
                }
            }
            .sheet(item: $imageRoute) { route in
                switch route {
                case .picker(let target):
                    SourcePhotoPicker { image in
                        imageRoute = nil
                        guard let image = image else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            imageRoute = .crop(image, target)
                        }
                    }
                case .crop(let image, let target):
                    SourceCropSheet(image: image, kind: target.cropKind) { cropped in
                        if let cropped = cropped {
                            if target == .icon { iconImage = cropped } else { bannerImage = cropped }
                        } else {
                            if target == .icon { iconImage = nil } else { bannerImage = nil }
                        }
                        imageRoute = nil
                    }
                }
            }
            .task {
                if !didLoad { await loadExisting() }
            }
            .interactiveDismissDisabled(saving)
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    // MARK: - 预览

    private var previewCard: some View {
        ZStack(alignment: .bottomLeading) {
            GeometryReader { geo in
                Group {
                    if let bannerImage = bannerImage {
                        Image(uiImage: bannerImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    } else {
                        ZStack {
                            LinearGradient(
                                colors: [
                                    accent.color.opacity(0.70),
                                    Color(red: 0.04, green: 0.12, blue: 0.09),
                                    Color.black
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Circle()
                                .fill(accent.color.opacity(0.28))
                                .frame(width: 220, height: 220)
                                .offset(x: geo.size.width * 0.28, y: -54)
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
            }
            .frame(height: 190)

            LinearGradient(colors: [.clear, Color.black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                .frame(height: 150)

            HStack(spacing: 13) {
                iconPreview(size: 62)
                VStack(alignment: .leading, spacing: 3) {
                    Text(cleanName.isEmpty ? source.label : cleanName)
                        .font(.headline)
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(cleanSummary.isEmpty ? "自定义源名称、图标与背景" : cleanSummary)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.80))
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Text("预览")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.16)))
            }
            .padding(16)
        }
        .frame(height: 190)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(GlassTheme.cardStroke, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func iconPreview(size: CGFloat) -> some View {
        Group {
            if let iconImage = iconImage {
                Image(uiImage: iconImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [accent.color.opacity(0.92), GlassTheme.accentDeep],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .foregroundColor(.white.opacity(0.94))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .stroke(Color.white.opacity(0.34), lineWidth: 1)
        )
    }

    // MARK: - 表单

    private var basicCard: some View {
        formCard("基本信息") {
            VStack(alignment: .leading, spacing: 6) {
                Text("源名称").font(.caption).foregroundColor(.secondary)
                fieldBox {
                    TextField("例如：大飞鱼的源", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("简介").font(.caption).foregroundColor(.secondary)
                fieldBox {
                    TextField("一句话介绍你的源", text: $summary)
                        .autocorrectionDisabled(true)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("仓库与源地址").font(.caption).foregroundColor(.secondary)
                Text("\(owner)/\(repo)")
                    .font(.subheadline.weight(.medium))
                Text(baseUrl)
                    .font(.caption2)
                    .foregroundColor(GlassTheme.accent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("仓库名和源地址保持不变，避免已经添加源的设备失效。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var appearanceCard: some View {
        formCard("外观与图片") {
            HStack(spacing: 12) {
                iconPreview(size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("源图标").font(.subheadline.weight(.semibold))
                    Text("512×512 · 支持自动 / 手动裁剪").font(.caption2).foregroundColor(.secondary)
                }
                Spacer(minLength: 4)
                Button(iconImage == nil ? "选择" : "更换") {
                    imageRoute = .picker(.icon)
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(GlassTheme.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(GlassTheme.accent.opacity(0.14)))
                .buttonStyle(.plain)
                if let icon = iconImage {
                    Button {
                        imageRoute = .crop(icon, .icon)
                    } label: {
                        Image(systemName: "crop")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(GlassTheme.accent)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(GlassTheme.accent.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    Button {
                        iconImage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 12) {
                Group {
                    if let bannerImage = bannerImage {
                        Image(uiImage: bannerImage)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            LinearGradient(
                                colors: [accent.color.opacity(0.70), Color.black.opacity(0.65)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Image(systemName: "photo.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(.white.opacity(0.85))
                        }
                    }
                }
                .frame(width: 88, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.22), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text("源背景图").font(.subheadline.weight(.semibold))
                    Text("网页背景 / 精选横幅 · 自动 / 手动裁剪").font(.caption2).foregroundColor(.secondary)
                }
                Spacer(minLength: 4)
                Button(bannerImage == nil ? "选择" : "更换") {
                    imageRoute = .picker(.banner)
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(GlassTheme.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(GlassTheme.accent.opacity(0.14)))
                .buttonStyle(.plain)
                if let banner = bannerImage {
                    Button {
                        imageRoute = .crop(banner, .banner)
                    } label: {
                        Image(systemName: "crop")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(GlassTheme.accent)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(GlassTheme.accent.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    Button {
                        bannerImage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("主题色").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Text(accent.title).font(.caption.weight(.semibold)).foregroundColor(accent.color)
                }
                HStack(spacing: 10) {
                    ForEach(SourceAccent.allCases) { item in
                        Button {
                            accent = item
                        } label: {
                            Circle()
                                .fill(item.color)
                                .frame(width: 28, height: 28)
                                .overlay(
                                    Circle()
                                        .stroke(accent == item ? Color.white.opacity(0.95) : GlassTheme.hairline, lineWidth: accent == item ? 2.5 : 1)
                                )
                                .padding(3)
                                .background(
                                    Circle()
                                        .fill(accent == item ? GlassTheme.subtleFill : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func progressCard(_ text: String) -> some View {
        HStack(spacing: 12) {
            ProgressView().tint(GlassTheme.accent)
            Text(text)
                .font(.footnote.weight(.semibold))
            Spacer(minLength: 0)
        }
        .padding(14)
        .glassCard(cornerRadius: 18, tint: GlassTheme.accent)
    }

    private func loadErrorCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundColor(.red)
            Button("重试") {
                Task { await loadExisting() }
            }
            .font(.caption.weight(.semibold))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 18, tint: .orange)
    }

    private func errorCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
                .padding(.top, 1)
            Text(text)
                .font(.caption)
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 18, tint: .orange)
    }

    private var saveButton: some View {
        Button {
            Task { await save() }
        } label: {
            HStack(spacing: 8) {
                Spacer()
                if saving {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                }
                Text(saving ? "正在保存…" : "保存并发布更新")
                    .font(.subheadline.weight(.bold))
                Spacer()
            }
            .foregroundColor(.white)
            .padding(.vertical, 15)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(GlassTheme.greenGlass)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.35), lineWidth: 1)
            )
            .opacity((saving || cleanName.isEmpty) ? 0.55 : 1)
        }
        .buttonStyle(NetdiskPressStyle())
        .disabled(saving || cleanName.isEmpty)
    }

    private func formCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title).font(.caption.weight(.semibold)).foregroundColor(.secondary)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 22, tint: accent.color)
    }

    private func fieldBox<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(GlassTheme.fieldFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(GlassTheme.hairline, lineWidth: 1)
            )
    }

    // MARK: - 加载与保存

    private func loadExisting() async {
        guard let token = auth.token, !token.isEmpty else {
            await MainActor.run {
                loading = false
                loadError = "请先登录 GitHub 账号再编辑源"
            }
            return
        }
        await MainActor.run {
            loading = true
            loadError = nil
        }
        let api = GitHubAPI(token: token)
        do {
            let cfg = try await api.getFileText(owner: owner, repo: repo, path: "source.json")
            var loadedName = source.label
            var loadedSummary = ""
            var loadedAccent: SourceAccent = .emerald
            if let text = cfg?.text,
               let data = text.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let n = obj["name"] as? String, !n.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    loadedName = n
                }
                if let d = obj["description"] as? String {
                    loadedSummary = d
                }
                if let hex = obj["accent"] as? String,
                   let matched = SourceAccent.allCases.first(where: { $0.hex.caseInsensitiveCompare(hex) == .orderedSame }) {
                    loadedAccent = matched
                }
            }
            var iconBytes: Data?
            do {
                if let res = try await api.getFileData(owner: owner, repo: repo, path: "CydiaIcon.png") {
                    iconBytes = res.data
                }
            } catch {}
            var bannerBytes: Data?
            do {
                if let res = try await api.getFileData(owner: owner, repo: repo, path: "banner.jpg") {
                    bannerBytes = res.data
                }
            } catch {}
            let loadedIcon = iconBytes.flatMap { UIImage(data: $0) }
            let loadedBanner = bannerBytes.flatMap { UIImage(data: $0) }
            await MainActor.run {
                name = loadedName
                summary = loadedSummary
                accent = loadedAccent
                if let img = loadedIcon { iconImage = img }
                if let img = loadedBanner { bannerImage = img }
                didLoad = true
                loading = false
            }
        } catch APIError.unauthorized {
            await MainActor.run {
                loading = false
                loadError = "GitHub 登录已失效，请重新登录后再试"
            }
            auth.handleUnauthorized()
        } catch {
            await MainActor.run {
                loading = false
                loadError = "读取源配置失败：\(error.localizedDescription)"
            }
        }
    }

    private func save() async {
        guard !saving else { return }
        let sourceName = cleanName
        guard !sourceName.isEmpty, sourceName.count <= 60 else {
            errorMessage = SourceBuilderError.invalidName.errorDescription
            return
        }
        guard let token = auth.token, !token.isEmpty else {
            errorMessage = SourceBuilderError.notLoggedIn.errorDescription
            return
        }
        let desc = cleanSummary.isEmpty ? "精选越狱插件与工具" : cleanSummary
        let selectedAccent = accent

        await MainActor.run {
            saving = true
            errorMessage = nil
            step = "准备图标与背景图…"
        }

        do {
            let icon = iconImage ?? SourceAssetFactory.makeIcon(title: sourceName, accent: selectedAccent.uiColor)
            let banner = bannerImage ?? SourceAssetFactory.makeBanner(title: sourceName, accent: selectedAccent.uiColor)
            guard let iconData = SourceAssetFactory.iconData(icon),
                  let bannerData = SourceAssetFactory.bannerData(banner) else {
                throw SourceBuilderError.imageFailed
            }

            let api = GitHubAPI(token: token)
            let url = baseUrl
            await MainActor.run { step = "上传图标与背景图…" }
            try await api.upsertFile(owner: owner, repo: repo, path: "CydiaIcon.png", data: iconData, message: "feat(source): update source icon")
            try await api.upsertFile(owner: owner, repo: repo, path: "banner.jpg", data: bannerData, message: "feat(source): update source banner")

            await MainActor.run { step = "更新源配置与网页…" }
            try await api.upsertFile(
                owner: owner, repo: repo, path: "source.json",
                data: SourceRepoContent.makeSourceJSON(name: sourceName, description: desc, accentHex: selectedAccent.hex),
                message: "feat(source): update source metadata"
            )
            try await api.upsertFile(
                owner: owner, repo: repo, path: "index.html",
                data: SourceRepoContent.makeIndexHTML(name: sourceName, description: desc, url: url, accentHex: selectedAccent.hex),
                message: "feat(source): update source landing page"
            )
            try await api.upsertFile(
                owner: owner, repo: repo, path: "sileo-featured.json",
                data: SourceRepoContent.makeFeaturedJSON(name: sourceName, url: url),
                message: "feat(source): update featured banner"
            )

            await MainActor.run {
                store.updateLabel(id: source.id, label: sourceName)
                store.setIconData(id: source.id, data: iconData)
                saving = false
                step = ""
            }
            LogStore.shared.info("编辑越狱源成功: \(sourceName) → \(url)")
            await MainActor.run { dismiss() }
        } catch APIError.unauthorized {
            await MainActor.run {
                saving = false
                step = ""
                errorMessage = "GitHub 登录已失效，请重新登录后再试"
                auth.handleUnauthorized()
            }
        } catch {
            await MainActor.run {
                saving = false
                step = ""
                errorMessage = error.localizedDescription
            }
            LogStore.shared.error("编辑越狱源失败: \(error.localizedDescription)")
        }
    }
}


// MARK: - 软件源真实图标

/// 优先显示本地缓存/编辑后的 CydiaIcon.png；没有时从源地址拉取一次并缓存。
struct SourceIconView: View {
    let source: RepoSource
    var size: CGFloat = 44

    @State private var remoteImage: UIImage?

    private var localImage: UIImage? {
        guard let data = source.iconData else { return nil }
        return UIImage(data: data)
    }

    var body: some View {
        Group {
            if let image = localImage ?? remoteImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .fill(GlassTheme.accent.opacity(0.86))
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: size * 0.39, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
        )
        .task(id: "icon-\(source.id.uuidString)-\(source.iconData == nil ? "remote" : "local")") {
            guard source.iconData == nil, remoteImage == nil else { return }
            let base = SourceService.normalizedBase(source.baseUrl)
            guard let url = URL(string: base + "/CydiaIcon.png") else { return }
            let config = URLSessionConfiguration.ephemeral
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 12
            let session = URLSession(configuration: config)
            var req = URLRequest(url: url)
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            guard let (data, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return }
            await MainActor.run {
                remoteImage = image
                SourcesStore.shared.setIconDataIfNeeded(id: source.id, data: data)
            }
        }
    }
}
